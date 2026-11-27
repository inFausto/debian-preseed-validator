#!/usr/bin/env python3
"""Preseed Validator MCP server: stdio JSON-RPC (one message per line), standard library only.

A thin layer over the generator and the VM harness, like bin/preseed-validator:

    default_profile    the default profile, to edit
    check_profile      validation + install-tested coverage (tests/matrix-results.json)
    generate_preseed   profile -> preseed.cfg text
    test_preseed       a real unattended install in a VM (tools/test-install.sh): minutes, needs QEMU/KVM

    bin/preseed-validator mcp     (e.g. claude mcp add preseed-validator -- /path/to/bin/preseed-validator mcp)
"""
import json
import os
import signal
import subprocess
import sys
import tempfile
import threading

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import generator as g  # noqa: E402

VERSION = open(os.path.join(g.REPO, "VERSION")).read().strip()
PROFILE = {"type": "object", "description": "Profile JSON (default_profile gives the full structure)"}
STRICT = {"type": "boolean", "description": "Option values no passing install test covers are errors", "default": False}
TOOLS = [
    {"name": "default_profile", "description": "The default profile: edit it, then check_profile / generate_preseed.",
     "inputSchema": {"type": "object", "properties": {}}},
    {"name": "check_profile",
     "description": "Validate a profile and report which option values passed a real VM install "
                    "(errors, warnings, coverage). Nothing is generated.",
     "inputSchema": {"type": "object", "properties": {"profile": PROFILE, "strict": STRICT}, "required": ["profile"]}},
    {"name": "generate_preseed",
     "description": "Profile -> Debian 13 trixie preseed.cfg (passwords as SHA-512 hashes). Refused if the "
                    "profile has errors. Meant for this project's ISO (test_preseed with iso).",
     "inputSchema": {"type": "object", "properties": {"profile": PROFILE, "strict": STRICT}, "required": ["profile"]}},
    {"name": "test_preseed",
     "description": "Prove a preseed: fully unattended install in a QEMU VM, then boot the installed disk. "
                    "PASS = install ended by itself and the system answered (SSH banner or login prompt). "
                    "Takes 5-40 minutes; needs QEMU (KVM recommended) on this machine.",
     "inputSchema": {"type": "object", "required": ["preseed"], "properties": {
         "preseed": {"type": "string", "description": "preseed.cfg contents"},
         "iso": {"type": "string", "description": "Path to an ISO built by this project: its installer instead of "
                                                  "Debian netboot (needed for generated preseeds)"},
         "dist": {"type": "string", "description": "Netboot release (default trixie)"},
         "uefi": {"type": "boolean", "description": "UEFI firmware instead of BIOS"},
         "disk_bus": {"type": "string", "enum": ["virtio", "sata", "nvme"]},
         "disks": {"type": "integer", "minimum": 1, "maximum": 4},
         "no_network": {"type": "boolean", "description": "Install without a network card"},
         "passphrase": {"type": "string", "description": "Encrypted disk: typed at the unlock prompt of the 1st boot"},
         "tpm": {"type": "boolean", "description": "Give the VM a TPM 2.0 (for install.tpm_unlock; use with uefi)"},
         "timeout": {"type": "integer", "minimum": 1, "maximum": 240, "description": "Minutes (default 40)"}}}},
]
RUNNING = {}                    # request id -> Popen of a running test_preseed
CANCELLED = set()
OUT_LOCK = threading.Lock()
EXIT = {0: "PASS", 1: "FAIL: install did not finish", 2: "FAIL: installed system did not boot",
        3: "ERROR: usage or missing tools", 4: "FAIL: playbook"}


def text(s, error=False):
    return {"content": [{"type": "text", "text": s}], "isError": error}


def test_preseed(a, mid=None):
    # typed options only: no free-form harness flags (e.g. --playbook runs Ansible on this host)
    opts = []
    for key, flag in (("iso", "--iso"), ("dist", "--dist"), ("disk_bus", "--disk-bus"),
                      ("disks", "--disks"), ("timeout", "--timeout"), ("passphrase", "--passphrase")):
        if a.get(key) is not None:
            opts += [flag, str(a[key])]
    opts += [f for key, f in (("uefi", "--uefi"), ("no_network", "--no-network"), ("tpm", "--tpm")) if a.get(key)]
    with tempfile.NamedTemporaryFile("w", suffix=".cfg") as f:
        f.write(a["preseed"])
        f.flush()
        # own process group: a cancel kills the harness and its QEMU together
        proc = subprocess.Popen([os.path.join(g.REPO, "tools", "test-install.sh"), "--preseed", f.name, *opts],
                                stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                text=True, start_new_session=True)
        RUNNING[mid] = proc
        if mid in CANCELLED:                  # cancelled before it started
            kill(proc)
        try:
            output = proc.communicate()[0]
        finally:
            RUNNING.pop(mid, None)
    out = "\n".join(output.splitlines()[-150:])
    return text(f"{EXIT.get(proc.returncode, f'exit {proc.returncode}')}\n\n{out}", proc.returncode != 0)


def kill(proc):
    try:
        os.killpg(proc.pid, signal.SIGTERM)
    except ProcessLookupError:
        pass


def call(name, a, mid=None):
    if name == "default_profile":
        return text(json.dumps(g.default_profile(), indent=2, ensure_ascii=False))
    if name in ("check_profile", "generate_preseed"):
        v = g.validate(a["profile"], a.get("strict", False))
        if name == "check_profile":
            return text(json.dumps(v, indent=2, ensure_ascii=False), bool(v["errors"]))
        if v["errors"]:
            return text("invalid profile:\n" + "\n".join(f"{e['field']}: {e['msg']}" for e in v["errors"]), True)
        return text(g.gen_preseed(g.read_repo(g.PRESEED), g.normalize(a["profile"])))
    if name == "test_preseed":
        return test_preseed(a, mid)
    raise KeyError(name)


def handle(msg):
    """One JSON-RPC message -> the response, or None for a notification."""
    mid, method = msg.get("id"), msg.get("method")
    if mid is None:
        if method == "notifications/cancelled":
            rid = (msg.get("params") or {}).get("requestId")
            CANCELLED.add(rid)
            if rid in RUNNING:
                kill(RUNNING[rid])
        return None
    if method == "initialize":
        result = {"protocolVersion": msg.get("params", {}).get("protocolVersion", "2025-06-18"),
                  "capabilities": {"tools": {}},
                  "serverInfo": {"name": "preseed-validator", "version": VERSION}}
    elif method == "ping":
        result = {}
    elif method == "tools/list":
        result = {"tools": TOOLS}
    elif method == "tools/call":
        p = msg.get("params", {})
        if p.get("name") not in {t["name"] for t in TOOLS}:
            return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32602, "message": f"unknown tool {p.get('name')}"}}
        try:
            result = call(p["name"], p.get("arguments") or {}, mid)
        except (KeyError, TypeError, ValueError, AttributeError, g.GenError, OSError) as e:
            result = text(f"{type(e).__name__}: {e}", True)   # bad arguments: a tool error the model can read
    else:
        return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": f"method not found: {method}"}}
    return {"jsonrpc": "2.0", "id": mid, "result": result}


def reply(msg):
    resp = handle(msg)
    if resp is None or resp.get("id") in CANCELLED:     # no answer to a cancelled request
        return
    with OUT_LOCK:
        sys.stdout.write(json.dumps(resp) + "\n")
        sys.stdout.flush()


def main():
    for line in sys.stdin:
        if not line.strip():
            continue
        try:
            msg = json.loads(line)
        except ValueError:
            msg = None
        if not isinstance(msg, dict):
            with OUT_LOCK:
                sys.stdout.write(json.dumps({"jsonrpc": "2.0", "id": None,
                                             "error": {"code": -32700, "message": "parse error"}}) + "\n")
                sys.stdout.flush()
        elif msg.get("method") == "tools/call" and (msg.get("params") or {}).get("name") == "test_preseed":
            # minutes long: in a thread, so pings, other calls and cancels are still answered
            threading.Thread(target=reply, args=(msg,), daemon=True).start()
        else:
            reply(msg)
    for proc in list(RUNNING.values()):      # client gone: no VM left behind
        kill(proc)


if __name__ == "__main__":
    main()

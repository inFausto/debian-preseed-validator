#!/usr/bin/env python3
"""Preseed Validator generator: profile (JSON) -> customised copy of the repo tree.

The build script reads the preseed, the package list and the files added to the
system (rootfs/) from the repo tree. The generator copies that tree to a staging
directory and rewrites the files a profile touches; the build then runs on the
staged copy exactly as `make iso-amd64` runs on the repo.

Every edit of an existing file is anchored: if the anchor is not found exactly
once the generator stops (GenError) instead of producing a half-patched image,
the same "every assumption checked" rule the build script follows.

    python3 validator/generator.py PROFILE.json OUT_DIR    # stage + tools/check.sh
    python3 validator/generator.py --default > profile.json
    python3 validator/generator.py --preseed PROFILE.json > preseed.cfg   # only the preseed
"""
import copy
import difflib
import json
import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
PRESEED = "build/amd64/live-build/includes.installer/preseed.cfg"
PACKAGES = "build/amd64/live-build/package-lists/base.list.chroot"


class GenError(Exception):
    pass


# --------------------------------------------------------------------------
# Languages, keyboards
# --------------------------------------------------------------------------
# locale -> regional defaults
LOCALES = {
    "it_IT": {"label": "Italiano", "keyboard": "it", "timezone": "Europe/Rome"},
    "en_US": {"label": "English (US)", "keyboard": "us", "timezone": "America/New_York"},
    "en_GB": {"label": "English (UK)", "keyboard": "gb", "timezone": "Europe/London"},
    "de_DE": {"label": "Deutsch", "keyboard": "de", "timezone": "Europe/Berlin"},
    "fr_FR": {"label": "Français", "keyboard": "fr", "timezone": "Europe/Paris"},
    "es_ES": {"label": "Español", "keyboard": "es", "timezone": "Europe/Madrid"},
    "pt_PT": {"label": "Português", "keyboard": "pt", "timezone": "Europe/Lisbon"},
    "pt_BR": {"label": "Português (Brasil)", "keyboard": "br", "timezone": "America/Sao_Paulo"},
    "nl_NL": {"label": "Nederlands", "keyboard": "nl", "timezone": "Europe/Amsterdam"},
    "pl_PL": {"label": "Polski", "keyboard": "pl", "timezone": "Europe/Warsaw"},
}
KEYBOARDS = {
    "it": "Italian", "us": "US", "gb": "UK", "de": "German", "fr": "French",
    "es": "Spanish", "pt": "Portuguese", "br": "Brazilian", "nl": "Dutch", "pl": "Polish",
    "ch": "Swiss", "be": "Belgian", "latam": "Latin American",
}
PARTITIONING = {"atomic": "Everything in one partition", "home": "Separate /home", "multi": "Separate /home, /var, /tmp"}
RESERVED_USERS = {"root", "daemon", "bin", "sys", "sync", "games", "man", "lp", "mail", "news", "uucp",
                  "proxy", "www-data", "backup", "list", "irc", "nobody", "systemd-network", "messagebus",
                  "sshd", "sudo", "admin"}


# --------------------------------------------------------------------------
# Profile
# --------------------------------------------------------------------------
def default_profile():
    return {
        "profile_name": "debian",
        "system": {"locale": "it_IT", "keyboard": "it", "timezone": "Europe/Rome",
                   "hostname": "debian", "domain": "lan"},
        # user "" = no user; lock_root = no root password (the user always gets sudo then)
        "accounts": {"root_password": "", "lock_root": False, "user": "", "password": "", "user_sudo": True},
        # ansible = ready for Ansible: python3, key login, passwordless sudo for the user
        "services": {"ssh": True, "ssh_password_auth": True, "ssh_keys": "", "auto_updates": False,
                     "ansible": False},
        "packages": {"extra": []},
        # lvm: the same layout, as logical volumes (resizable later)
        "install": {"partitioning": "atomic", "lvm": False, "after_install": "poweroff"},
    }


def merge(base, over):
    """Profile from the UI/file over the defaults: unknown keys dropped, missing keys defaulted."""
    out = copy.deepcopy(base)
    for k, v in (over or {}).items():
        if k not in out:
            continue
        out[k] = merge(out[k], v) if isinstance(out[k], dict) and isinstance(v, dict) else v
    return out


def normalize(profile):
    p = merge(default_profile(), profile)
    if isinstance(p["packages"]["extra"], str):
        p["packages"]["extra"] = p["packages"]["extra"].split()
    return p


# --------------------------------------------------------------------------
# Validation: list of {"field": dotted path, "msg": text}; warnings separate
# --------------------------------------------------------------------------
RE_HOST = re.compile(r"^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$")
RE_USER = re.compile(r"^[a-z_][a-z0-9_-]{0,31}$")
RE_TZ = re.compile(r"^(UTC|[A-Z][A-Za-z_]+(/[A-Za-z0-9_+-]+){1,2})$")
RE_PKG = re.compile(r"^[a-z0-9][a-z0-9+.-]+$")


def validate(profile):
    p = normalize(profile)
    err, warn = [], []
    E = lambda f, m: err.append({"field": f, "msg": m})
    W = lambda f, m: warn.append({"field": f, "msg": m})
    s, acc, sv = p["system"], p["accounts"], p["services"]

    if s["locale"] not in LOCALES:
        E("system.locale", "unsupported language")
    if s["keyboard"] not in KEYBOARDS:
        E("system.keyboard", "unsupported keyboard layout")
    if not RE_TZ.match(s["timezone"]) or (os.path.isdir("/usr/share/zoneinfo") and
                                          not os.path.isfile(os.path.join("/usr/share/zoneinfo", s["timezone"]))):
        E("system.timezone", "unknown time zone (e.g. Europe/Rome)")
    if not RE_HOST.match(s["hostname"]):
        E("system.hostname", "hostname: lowercase letters, digits and '-' (max 63)")
    if s["domain"] == "local" or not re.match(r"^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$", s["domain"]):
        E("system.domain", "invalid domain ('local' is reserved for mDNS)")

    if not acc["lock_root"] and len(acc["root_password"]) < 6:
        E("accounts.root_password", "root password: at least 6 characters")
    if acc["user"]:
        if not RE_USER.match(acc["user"]) or acc["user"] in RESERVED_USERS:
            E("accounts.user", "invalid or reserved Linux user name")
        if len(acc["password"]) < 8:
            E("accounts.password", "user password: at least 8 characters")
    elif acc["lock_root"]:
        E("accounts.user", "root locked: a user is needed (it gets sudo), or nobody can log in")

    if p["install"]["partitioning"] not in PARTITIONING:
        E("install.partitioning", "unknown partitioning scheme")
    if p["install"]["after_install"] not in ("poweroff", "reboot"):
        E("install.after_install", "after installation: poweroff or reboot")
    for pkg in p["packages"]["extra"]:
        if not RE_PKG.match(pkg):
            E("packages.extra", f"invalid package name: {pkg}")
    for i, line in enumerate(sv["ssh_keys"].splitlines()):
        if line.strip() and not re.match(r"^(ssh-(ed25519|rsa|dss)|ecdsa-sha2-\S+|sk-\S+) \S+", line.strip()):
            E("services.ssh_keys", f"line {i + 1}: does not look like an SSH public key")
    if sv["ssh"] and not sv["ssh_password_auth"] and not sv["ssh_keys"].strip():
        E("services.ssh_keys", "without SSH passwords you need at least one key, or you will be locked out")
    if sv["ansible"]:
        if not acc["user"]:
            E("accounts.user", "Ansible: a user is needed (Ansible logs in as the user and uses sudo)")
        elif not (acc["user_sudo"] or acc["lock_root"]):
            E("accounts.user_sudo", "Ansible: the user needs sudo")
        if not sv["ssh"]:
            E("services.ssh", "Ansible: SSH is needed")
        if not sv["ssh_keys"].strip():
            E("services.ssh_keys", "Ansible: at least one SSH key is needed")
        W("services.ansible", "Ansible: the user gets sudo WITHOUT a password (needed for unattended runs)")
    if sv["ssh"] and not acc["user"] and not sv["ssh_keys"].strip():
        W("services.ssh", "no user and no SSH keys: Debian refuses root password logins over SSH")
    return {"errors": err, "warnings": warn}


# --------------------------------------------------------------------------
# Rendering helpers
# --------------------------------------------------------------------------
def replace_once(text, old, new, where):
    n = text.count(old)
    if n != 1:
        raise GenError(f"{where}: anchor not found exactly once ({n}): {old[:70]!r}")
    return text.replace(old, new)


def sub_once(text, pattern, repl, where, flags=re.M):
    new, n = re.subn(pattern, lambda m: repl, text, flags=flags)
    if n != 1:
        raise GenError(f"{where}: pattern found {n} times: {pattern}")
    return new


def hash_password(pw):
    try:
        r = subprocess.run(["openssl", "passwd", "-6", "-stdin"], input=pw + "\n",
                           capture_output=True, text=True, check=True)
    except (OSError, subprocess.CalledProcessError) as e:
        raise GenError(f"openssl passwd -6 not available: {e}")
    return r.stdout.strip()


# --------------------------------------------------------------------------
# Generated files
# --------------------------------------------------------------------------
def gen_preseed(text, p):
    W = "preseed.cfg"
    s, acc, loc = p["system"], p["accounts"], p["system"]["locale"] + ".UTF-8"
    kb = s["keyboard"]
    text = sub_once(text, r"^d-i debian-installer/locale string .*$", f"d-i debian-installer/locale string {loc}", W)
    text = sub_once(text, r"^d-i localechooser/supported-locales multiselect .*$",
                    f"d-i localechooser/supported-locales multiselect {loc}", W)
    text = sub_once(text, r"^d-i keyboard-configuration/xkb-keymap select .*$",
                    f"d-i keyboard-configuration/xkb-keymap select {kb}", W)
    text = sub_once(text, r"^d-i keyboard-configuration/layoutcode string .*$",
                    f"d-i keyboard-configuration/layoutcode string {kb}", W)
    text = sub_once(text, r"^d-i console-setup/layoutcode string .*$", f"d-i console-setup/layoutcode string {kb}", W)
    text = sub_once(text, r"^d-i netcfg/get_hostname string .*$", f"d-i netcfg/get_hostname string {s['hostname']}", W)
    text = sub_once(text, r"^d-i netcfg/get_domain string .*$", f"d-i netcfg/get_domain string {s['domain']}", W)
    text = sub_once(text, r"^d-i time/zone string .*$", f"d-i time/zone string {s['timezone']}", W)
    if p["install"]["lvm"]:
        text = sub_once(text, r"^d-i partman-auto/method string regular$", "d-i partman-auto/method string lvm", W)
    text = sub_once(text, r"^d-i partman-auto/choose_recipe select .*$",
                    f"d-i partman-auto/choose_recipe select {p['install']['partitioning']}", W)
    # passwords: hashes only, never the clear text
    root_pw = r"^d-i passwd/root-password password .*\nd-i passwd/root-password-again password .*$"
    if acc["lock_root"]:
        # d-i: no root password -> the user is put in the sudo group
        text = sub_once(text, r"^d-i passwd/root-login boolean true$", "d-i passwd/root-login boolean false", W)
        text = sub_once(text, root_pw + r"\n", "", W)
    else:
        text = sub_once(text, root_pw, f"d-i passwd/root-password-crypted password {hash_password(acc['root_password'])}", W)
    if acc["user"]:
        text = sub_once(text, r"^d-i passwd/make-user boolean false$",
                        "d-i passwd/make-user boolean true\n"
                        f"d-i passwd/user-fullname string {acc['user']}\n"
                        f"d-i passwd/username string {acc['user']}\n"
                        f"d-i passwd/user-password-crypted password {hash_password(acc['password'])}", W)
    user_sudo = acc["user"] and acc["user_sudo"] and not acc["lock_root"]   # lock_root: d-i adds it itself
    if p["install"]["after_install"] == "reboot":
        text = sub_once(text, r"^d-i debian-installer/exit/poweroff boolean true$",
                        "d-i debian-installer/exit/poweroff boolean false", W)
        text = replace_once(text, "# Shutdown after install (remove USB before the 1st boot)",
                            "# Reboot after install: the USB must not boot first", W)
    # Debian 13: /etc/locale.conf is the real file; tmpfiles (debian.conf, L+) replaces
    # /etc/default/locale with a link to it at every boot. d-i in "live" mode leaves it
    # at C.UTF-8 (seen in a VM install): set it explicitly
    late = [f"in-target sh -c 'echo LANG={loc} > /etc/locale.conf'"]
    if user_sudo:
        late.append(f"in-target usermod -aG sudo {acc['user']}")
    if not p["services"]["ssh"]:
        text = replace_once(text, "in-target sh -c 'systemctl enable ssh || systemctl enable ssh.socket || true'; \\",
                            "in-target sh -c 'systemctl disable ssh ssh.socket || true'; \\", W)
    text = replace_once(text, "    ln -sf /run/systemd/resolve/stub-resolv.conf /target/etc/resolv.conf\n",
                        "    ln -sf /run/systemd/resolve/stub-resolv.conf /target/etc/resolv.conf; \\\n"
                        + "; \\\n".join("    " + l for l in late) + "\n", W)
    return text


def read_repo(rel):
    with open(os.path.join(REPO, rel)) as f:
        return f.read()


def stage_files(p):
    """{relpath: content} + {relpath: mode} for the new files."""
    files, modes = {}, {}
    sv = p["services"]
    files[PRESEED] = gen_preseed(read_repo(PRESEED), p)
    extra = list(p["packages"]["extra"]) + (["unattended-upgrades"] if sv["auto_updates"] else []) \
        + (["python3"] if sv["ansible"] else [])
    pl = read_repo(PACKAGES)
    if extra:
        pl += "# profile: extra packages\n" + "".join(x + "\n" for x in extra)
    files[PACKAGES] = pl
    if sv["ssh_keys"].strip():
        keys = "".join(l.strip() + "\n" for l in sv["ssh_keys"].splitlines() if l.strip())
        # skel: the user created by d-i; /root: root logs in with keys only (prohibit-password)
        for d in ("rootfs/etc/skel/.ssh", "rootfs/root/.ssh"):
            files[d + "/authorized_keys"] = keys
            modes[d + "/authorized_keys"] = 0o600
            modes[d] = 0o700
    if sv["ssh"] and not sv["ssh_password_auth"]:
        files["rootfs/etc/ssh/sshd_config.d/10-keys-only.conf"] = \
            "# key-only SSH login\nPasswordAuthentication no\nKbdInteractiveAuthentication no\n"
    if sv["ansible"]:
        user, s = p["accounts"]["user"], p["system"]
        files["rootfs/etc/sudoers.d/90-ansible"] = f"# Ansible become without a password\n{user} ALL=(ALL) NOPASSWD:ALL\n"
        modes["rootfs/etc/sudoers.d/90-ansible"] = 0o440
        files["ansible-inventory.ini"] = (f"[debian]\n{s['hostname']} ansible_host={s['hostname']}.{s['domain']} "
                                          f"ansible_user={user} ansible_python_interpreter=/usr/bin/python3\n")
    if sv["auto_updates"]:
        files["rootfs/etc/apt/apt.conf.d/20auto-upgrades"] = \
            'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n'
    return files, modes


# --------------------------------------------------------------------------
# Staging, preview
# --------------------------------------------------------------------------
STAGE_SKIP = {".git", "out", "validator", ".github", ".claude", "compose.yaml", "Dockerfile", ".dockerignore"}


def redacted(p):
    r = copy.deepcopy(p)
    r["accounts"]["root_password"] = "***" if r["accounts"]["root_password"] else ""
    r["accounts"]["password"] = "***" if r["accounts"]["password"] else ""
    return r


def stage(profile, dest, run_check=True):
    v = validate(profile)
    if v["errors"]:
        raise GenError("invalid profile: " + "; ".join(f"{e['field']}: {e['msg']}" for e in v["errors"]))
    p = normalize(profile)
    files, modes = stage_files(p)
    if os.path.exists(dest) and os.listdir(dest):
        raise GenError(f"{dest} is not empty")
    os.makedirs(dest, exist_ok=True)
    for name in sorted(os.listdir(REPO)):
        if name in STAGE_SKIP:
            continue
        src, dst = os.path.join(REPO, name), os.path.join(dest, name)
        if os.path.isdir(src):
            shutil.copytree(src, dst, symlinks=True, ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
        else:
            shutil.copy2(src, dst)
    for rel, content in files.items():
        path = os.path.join(dest, rel)
        old_mode = os.stat(path).st_mode & 0o777 if os.path.exists(path) else 0o644
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w") as f:
            f.write(content)
        os.chmod(path, modes.get(rel, old_mode))
    for rel, mode in modes.items():
        os.chmod(os.path.join(dest, rel), mode)
    with open(os.path.join(dest, "profile.json"), "w") as f:
        json.dump(redacted(p), f, indent=2, ensure_ascii=False)
    check = None
    if run_check:
        r = subprocess.run(["bash", "tools/check.sh"], cwd=dest, capture_output=True, text=True)
        check = {"ok": r.returncode == 0, "output": (r.stdout + r.stderr).strip()}
    return {"warnings": v["warnings"], "check": check, "files": sorted(files)}


def preview(profile):
    """Generated files with a unified diff against the repo version."""
    p = normalize(profile)
    p["accounts"]["root_password"] = p["accounts"]["root_password"] or "x"   # preview only: hashes are not shown
    p["accounts"]["password"] = p["accounts"]["password"] or "x"
    files, _ = stage_files(p)
    out = []
    for rel in sorted(files):
        new = files[rel]
        path = os.path.join(REPO, rel)
        old = read_repo(rel) if os.path.exists(path) else None
        if rel == PRESEED:
            new = re.sub(r"(password-crypted password ).*", r"\1<hash SHA-512>", new)
        diff = "".join(difflib.unified_diff((old or "").splitlines(True), new.splitlines(True),
                                            f"a/{rel}", f"b/{rel}", n=2))
        out.append({"path": rel, "status": "new" if old is None else ("changed" if diff else "same"),
                    "content": new, "diff": diff})
    return out


def main(argv):
    if argv[1:2] == ["--preseed"] and len(argv) == 3:
        with open(argv[2]) as f:
            profile = json.load(f)
        v = validate(profile)
        if v["errors"]:
            print("ERROR: " + "; ".join(f"{e['field']}: {e['msg']}" for e in v["errors"]), file=sys.stderr)
            return 1
        sys.stdout.write(gen_preseed(read_repo(PRESEED), normalize(profile)))
        return 0
    if argv[1:2] == ["--default"]:
        json.dump(default_profile(), sys.stdout, indent=2, ensure_ascii=False)
        print()
        return 0
    if len(argv) != 3:
        print(__doc__.strip())
        return 2
    with open(argv[1]) as f:
        profile = json.load(f)
    try:
        r = stage(profile, argv[2])
    except GenError as e:
        print(f"ERROR: {e}", file=sys.stderr)
        return 1
    for w in r["warnings"]:
        print(f"warning: {w['field']}: {w['msg']}")
    print(r["check"]["output"])
    print(f"tree ready: {argv[2]}")
    return 0 if r["check"]["ok"] else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))

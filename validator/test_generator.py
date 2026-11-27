"""python3 -m unittest discover -s validator   (from the repo root)"""
import contextlib
import io
import json
import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import generator as g  # noqa: E402

REPO = g.REPO


def stock(rel):
    with open(os.path.join(REPO, rel)) as f:
        return f.read()


def profile(**over):
    """Default profile with a root password: the smallest valid one."""
    p = g.default_profile()
    p["accounts"]["root_password"] = "CHANGE_ME"
    for path, v in over.items():
        d = p
        keys = path.split("__")
        for k in keys[:-1]:
            d = d[k]
        d[keys[-1]] = v
    return p


def preseed(p):
    return g.stage_files(g.normalize(p))[0][g.PRESEED]


class Preseed(unittest.TestCase):
    def test_default_only_root_hash_and_locale(self):
        new = preseed(profile())
        self.assertNotIn("CHANGE_ME", new)
        self.assertRegex(new, r"d-i passwd/root-password-crypted password \$6\$")
        self.assertIn("in-target sh -c 'echo LANG=it_IT.UTF-8 > /etc/locale.conf'", new)
        skip = lambda l: "root-password" in l or "/etc/locale.conf" in l or "stub-resolv.conf" in l
        old = [l for l in stock(g.PRESEED).splitlines() if not skip(l)]
        self.assertEqual([l for l in new.splitlines() if not skip(l)], old)

    def test_default_files(self):
        files, _ = g.stage_files(g.normalize(profile()))
        self.assertEqual(sorted(files), sorted([g.PACKAGES, g.PRESEED]))
        self.assertEqual(files[g.PACKAGES], stock(g.PACKAGES))

    def test_language_and_names(self):
        ps = preseed(profile(system__locale="de_DE", system__keyboard="de", system__timezone="Europe/Berlin",
                             system__hostname="heimserver", install__partitioning="home"))
        for line in ("d-i debian-installer/locale string de_DE.UTF-8", "xkb-keymap select de",
                     "get_hostname string heimserver", "time/zone string Europe/Berlin",
                     "choose_recipe select home", "echo LANG=de_DE.UTF-8 > /etc/locale.conf"):
            self.assertIn(line, ps)

    def test_user_and_locked_root(self):
        ps = preseed(profile(accounts__root_password="", accounts__lock_root=True,
                             accounts__user="anna", accounts__password="segreto123"))
        self.assertIn("d-i passwd/root-login boolean false", ps)
        self.assertNotIn("root-password", ps)
        self.assertIn("d-i passwd/make-user boolean true\nd-i passwd/user-fullname string anna\n"
                      "d-i passwd/username string anna\n", ps)
        self.assertRegex(ps, r"d-i passwd/user-password-crypted password \$6\$")
        self.assertNotIn("segreto123", ps)

    def test_lvm(self):
        self.assertIn("d-i partman-auto/method string regular", preseed(profile()))
        ps = preseed(profile(install__lvm=True, install__partitioning="home"))
        self.assertIn("d-i partman-auto/method string lvm", ps)
        self.assertIn("choose_recipe select home", ps)

    def test_ssh_off_reboot(self):
        ps = preseed(profile(services__ssh=False, install__after_install="reboot"))
        self.assertIn("systemctl disable ssh ssh.socket", ps)
        self.assertIn("d-i debian-installer/exit/poweroff boolean false", ps)

    def test_keys_only_and_extras(self):
        p = profile(services__ssh_password_auth=False, services__ssh_keys="ssh-ed25519 AAAA me@pc\n",
                    services__auto_updates=True, packages__extra=["vim", "tmux"])
        files, modes = g.stage_files(g.normalize(p))
        self.assertEqual(files["rootfs/root/.ssh/authorized_keys"], "ssh-ed25519 AAAA me@pc\n")
        self.assertEqual(modes["rootfs/etc/skel/.ssh"], 0o700)
        self.assertIn("PasswordAuthentication no", files["rootfs/etc/ssh/sshd_config.d/10-keys-only.conf"])
        self.assertTrue(files[g.PACKAGES].endswith("vim\ntmux\nunattended-upgrades\n"))


    def test_user_sudo(self):
        ps = preseed(profile(accounts__user="anna", accounts__password="segreto123"))
        self.assertIn("in-target usermod -aG sudo anna", ps)
        ps = preseed(profile(accounts__user="anna", accounts__password="segreto123", accounts__user_sudo=False))
        self.assertNotIn("usermod", ps)

    def test_ansible_ready(self):
        p = profile(accounts__user="anna", accounts__password="segreto123", services__ansible=True,
                    services__ssh_keys="ssh-ed25519 AAAA me@pc")
        self.assertEqual(g.validate(p)["errors"], [])
        files, modes = g.stage_files(g.normalize(p))
        self.assertIn("anna ALL=(ALL) NOPASSWD:ALL", files["rootfs/etc/sudoers.d/90-ansible"])
        self.assertEqual(modes["rootfs/etc/sudoers.d/90-ansible"], 0o440)
        self.assertTrue(files[g.PACKAGES].endswith("python3\n"))
        self.assertIn("ansible_user=anna", files["ansible-inventory.ini"])


class Validation(unittest.TestCase):
    def fields(self, p):
        return {e["field"] for e in g.validate(p)["errors"]}

    def test_default_needs_root_password(self):
        self.assertIn("accounts.root_password", self.fields(g.default_profile()))
        self.assertEqual(self.fields(profile()), set())

    def test_locked_root_needs_user(self):
        self.assertIn("accounts.user", self.fields(profile(accounts__root_password="", accounts__lock_root=True)))
        self.assertEqual(self.fields(profile(accounts__root_password="", accounts__lock_root=True,
                                             accounts__user="anna", accounts__password="segreto123")), set())

    def test_bad_values(self):
        p = profile(system__hostname="Bad_Host", system__domain="local", accounts__user="root",
                    accounts__password="short", packages__extra=["ok", "Bad Pkg"])
        self.assertTrue({"system.hostname", "system.domain", "accounts.user", "accounts.password",
                         "packages.extra"} <= self.fields(p))

    def test_ansible_needs_user_sudo_key(self):
        f = self.fields(profile(services__ansible=True))
        self.assertTrue({"accounts.user", "services.ssh_keys"} <= f)
        f = self.fields(profile(services__ansible=True, accounts__user="anna", accounts__password="segreto123",
                                accounts__user_sudo=False, services__ssh_keys="ssh-ed25519 AAAA me@pc"))
        self.assertEqual(f, {"accounts.user_sudo"})

    def test_keys_only_needs_keys(self):
        self.assertIn("services.ssh_keys", self.fields(profile(services__ssh_password_auth=False)))
        self.assertIn("services.ssh_keys", self.fields(profile(services__ssh_keys="not a key")))


class Coverage(unittest.TestCase):
    """tests/matrix-results.json -> which option values count as install-tested."""

    def results(self, *cases):
        return {"date": "2026-01-01", "installer": "x",
                "cases": [{"name": n, "options": o, "result": r, "profile": p, "base_profile": b}
                          for n, o, r, p, b in cases]}

    def test_untested_without_results(self):
        c = g.coverage(profile(), {"cases": []})
        self.assertEqual(c["summary"], {"tested": False})
        self.assertIn("system.locale", {u["field"] for u in c["untested"]})

    def test_passed_values_count(self):
        base = profile()
        de = profile(system__locale="de_DE")
        r = self.results(("a", "", "PASS", base, base), ("b", "--uefi", "PASS", de, base))
        self.assertEqual(g.coverage(de, r)["untested"], [])
        self.assertTrue(g.coverage(base, r)["summary"]["tested"])
        self.assertEqual(g.coverage(base, r)["summary"]["hardware"]["firmware"], ["BIOS", "UEFI"])
        fr = g.coverage(profile(system__locale="fr_FR"), r)
        self.assertEqual([(u["field"], u["value"]) for u in fr["untested"]], [("system.locale", "fr_FR")])

    def test_failed_value_is_an_error(self):
        base, lvm = profile(), profile(install__lvm=True)
        r = self.results(("a", "", "PASS", base, base), ("b", "", "FAIL", lvm, base))
        self.assertEqual([f["value"] for f in g.coverage(lvm, r)["failing"]], ["atomic + LVM"])

    def test_iso_facets_come_from_the_base(self):
        # a case may switch Ansible off in its preseed, but the ISO it ran on was built Ansible-ready
        ans = profile(accounts__user="anna", accounts__password="segreto123", services__ansible=True,
                      services__ssh_keys="ssh-ed25519 AAAA me@pc")
        plain_case = profile(accounts__user="anna", accounts__password="segreto123")
        r = self.results(("a", "", "PASS", plain_case, ans))
        self.assertIn(("services.ansible", "off"),
                      [(u["field"], u["value"]) for u in g.coverage(plain_case, r)["untested"]])

    def test_newlines_and_bad_names_rejected(self):
        bad = {"accounts.user": profile(accounts__user="anna\n", accounts__password="segreto123"),
               "system.hostname": profile(system__hostname="box\n"),
               "system.domain": profile(system__domain="lan\n"),
               "accounts.root_password": profile(accounts__root_password="ab\nsecretlong"),
               "profile_name": profile(profile_name='x"\r\nSet-Cookie: a=b')}
        for field, p in bad.items():
            self.assertIn(field, [e["field"] for e in g.validate(p)["errors"]], field)
        self.assertIn("packages.extra", [e["field"] for e in g.validate(profile(packages__extra=["vim\n"]))["errors"]])

    def test_encrypted_disk(self):
        p = profile(install__encrypt=True, install__passphrase="disk-secret-1")
        new = preseed(p)
        self.assertIn("d-i partman-auto/method string crypto", new)
        self.assertIn("d-i partman-crypto/passphrase-again password disk-secret-1", new)
        self.assertEqual(g.facets(p)["partitioning"], "atomic + encrypted")
        self.assertEqual(g.redacted(g.normalize(p))["install"]["passphrase"], "***")
        shown = next(f["content"] for f in g.preview(p) if f["path"] == g.PRESEED)
        self.assertNotIn("disk-secret-1", shown)
        for bad in ("short", " disk-secret-1", "disk\nsecret-1", "disk-secret-1\\"):
            self.assertIn("install.passphrase", [e["field"] for e in
                                                 g.validate(profile(install__encrypt=True, install__passphrase=bad))["errors"]])

    def test_tpm_unlock(self):
        p = profile(install__encrypt=True, install__passphrase="disk-secret-1", install__tpm_unlock=True)
        new = preseed(p)
        self.assertIn("in-target systemctl enable preseed-tpm-bind.service || rm -f /target/root/.preseed-key", new)
        self.assertEqual(new.count("disk-secret-1"), 2)      # only the two partman-crypto lines, never in a command
        self.assertEqual(g.facets(p)["tpm_unlock"], "on")
        self.assertIn("install.tpm_unlock", [e["field"] for e in g.validate(profile(install__tpm_unlock=True))["errors"]])
        self.assertTrue(os.access(os.path.join(REPO, "rootfs/usr/local/sbin/preseed-tpm-bind"), os.X_OK))
        self.assertIn("ExecStart=/usr/local/sbin/preseed-tpm-bind",
                      stock("rootfs/etc/systemd/system/preseed-tpm-bind.service"))

    def test_wrong_types_are_errors_not_crashes(self):
        for p, field in ((profile(system__hostname=None), "system.hostname"),
                         (profile(accounts__lock_root="false"), "accounts.lock_root"),
                         (profile(packages__extra=["vim", 5]), "packages.extra"),
                         (dict(profile(), system="x"), "system"), ([], "profile")):
            self.assertEqual([e["field"] for e in g.validate(p)["errors"]], [field])
        self.assertEqual(g.validate(profile(packages__extra="vim curl"))["errors"], [])

    def test_strict_turns_warnings_into_errors(self):
        p = profile(system__locale="fr_FR")
        loose, strict = g.validate(p), g.validate(p, strict=True)
        untested = [w for w in loose["warnings"] if "not covered" in w["msg"]]
        if untested:   # depends on the committed results; nothing to compare if fr_FR passed there
            self.assertTrue(any("not covered" in e["msg"] for e in strict["errors"]))


class Stage(unittest.TestCase):
    def test_stage_and_check(self):
        with tempfile.TemporaryDirectory() as t:
            r = g.stage(profile(services__ssh_keys="ssh-ed25519 AAAA me@pc"), os.path.join(t, "tree"))
            self.assertTrue(r["check"]["ok"], r["check"]["output"])
            with open(os.path.join(t, "tree", "profile.json")) as f:
                prof = json.load(f)
            self.assertEqual(prof["accounts"]["root_password"], "***")
            self.assertFalse(os.path.exists(os.path.join(t, "tree", "validator")))
            self.assertEqual(os.stat(os.path.join(t, "tree", "rootfs/root/.ssh")).st_mode & 0o777, 0o700)


class Cli(unittest.TestCase):
    def check(self, p, *flags):
        with tempfile.NamedTemporaryFile("w", suffix=".json") as f:
            json.dump(p, f)
            f.flush()
            with contextlib.redirect_stdout(io.StringIO()):
                return g.main(["generator.py", *flags, "--check", f.name])

    def test_check_exit_codes(self):
        self.assertEqual(self.check(profile()), 0)
        self.assertEqual(self.check(profile(accounts__root_password="")), 1)
        # no test results: every value is untested, a warning that --strict makes an error
        no_results = {"cases": []}
        orig, g.load_results = g.load_results, lambda path=g.RESULTS: no_results
        try:
            self.assertEqual(self.check(profile()), 0)
            self.assertEqual(self.check(profile(), "--strict"), 1)
        finally:
            g.load_results = orig


class Mcp(unittest.TestCase):
    def call(self, name, **args):
        import mcp_server
        r = mcp_server.handle({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                               "params": {"name": name, "arguments": args}})
        return r["result"]["isError"], r["result"]["content"][0]["text"]

    def test_protocol(self):
        import mcp_server
        init = mcp_server.handle({"jsonrpc": "2.0", "id": 1, "method": "initialize",
                                  "params": {"protocolVersion": "2025-06-18"}})
        self.assertEqual(init["result"]["protocolVersion"], "2025-06-18")
        self.assertIsNone(mcp_server.handle({"jsonrpc": "2.0", "method": "notifications/initialized"}))
        names = [t["name"] for t in mcp_server.handle({"jsonrpc": "2.0", "id": 2, "method": "tools/list"})
                 ["result"]["tools"]]
        self.assertEqual(names, ["default_profile", "check_profile", "generate_preseed", "test_preseed"])
        self.assertEqual(mcp_server.handle({"jsonrpc": "2.0", "id": 3, "method": "nope"})["error"]["code"], -32601)

    def test_tools(self):
        err, out = self.call("default_profile")
        self.assertFalse(err)
        self.assertEqual(json.loads(out), g.default_profile())
        err, out = self.call("check_profile", profile=profile(accounts__root_password=""))
        self.assertTrue(err)
        self.assertIn("accounts.root_password", out)
        err, out = self.call("generate_preseed", profile=profile())
        self.assertFalse(err)
        self.assertRegex(out, r"d-i passwd/root-password-crypted password \$6\$")
        self.assertNotIn("CHANGE_ME", out)
        self.assertTrue(self.call("generate_preseed", profile="not a profile")[0])
        self.assertTrue(self.call("check_profile")[0])   # missing argument: a tool error, not a crash

    def test_cancel_kills_the_running_test(self):
        import subprocess
        import mcp_server
        proc = subprocess.Popen(["sleep", "60"], start_new_session=True)
        mcp_server.RUNNING[7] = proc
        try:
            mcp_server.handle({"jsonrpc": "2.0", "method": "notifications/cancelled", "params": {"requestId": 7}})
            self.assertIsNotNone(proc.wait(5))
            self.assertIn(7, mcp_server.CANCELLED)
        finally:
            mcp_server.RUNNING.pop(7, None)
            proc.kill()


class WebApp(unittest.TestCase):
    """The web app starts privileged builds: its two guards must hold."""
    def test_job_ids_cannot_leave_the_data_dir(self):
        import server
        for jid in ("../x", "20261124-152723-a7e612/../..", "", "20261124-152723-A7E612"):
            self.assertRaises(KeyError, server.job_path, jid)
        self.assertTrue(server.job_path("20261124-152723-a7e612").startswith(server.OUT))

    def test_unknown_host_refused(self):   # DNS rebinding: a web site that resolves to 127.0.0.1
        import server
        h = server.Handler.__new__(server.Handler)
        for host, ok in (("localhost:8765", True), ("127.0.0.1", True), ("[::1]:8765", True),
                         ("evil.example:8765", False), ("", False)):
            h.headers = {"Host": host}
            self.assertEqual(h.host_ok(), ok, host)


if __name__ == "__main__":
    unittest.main()

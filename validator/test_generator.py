"""python3 -m unittest discover -s validator   (from the repo root)"""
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


if __name__ == "__main__":
    unittest.main()

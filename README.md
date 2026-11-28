# debian-preseed-validator

Make a USB stick that installs Debian 13 "trixie" **by itself**, with no questions asked, and know that it works
before you plug it into a real machine.

You describe the system you want in a small file (a *profile*: language, user, disk layout, SSH, encryption...).
The tool turns it into a *preseed* (the answer file the Debian installer reads instead of asking you) and builds a
bootable installer ISO with it. Every option it offers has been proven by real, fully unattended installs in
virtual machines, and the tool can run the same test on your own ISO.

- **CLI**: `bin/preseed-validator`, for everything below.
- **Web app**: the same in a browser form.
- **GitHub Action**: test a preseed or a profile in your own CI.
- **MCP server**: let an AI assistant (Claude Code, OpenCode...) check, generate and test preseeds.

Status: Debian 13 trixie, amd64 (64-bit PC). 32 test installs pass in CI (`tests/matrix-results.md`): BIOS and
UEFI firmware, virtio/SATA/NVMe disks, USB and CD, with and without network, LVM, encrypted disks, TPM2 unlock,
and an Ansible playbook. CI runs them again every week and whenever Debian publishes a new installer.

## Contents

- [Quick start](#quick-start): from zero to a USB stick
- [What you need](#what-you-need)
- [The profile](#the-profile): every option
- [What happens on the target machine](#what-happens-on-the-target-machine)
- [Encrypted disk and TPM unlock](#encrypted-disk-and-tpm-unlock)
- [Testing in a virtual machine](#testing-in-a-virtual-machine)
- [Only install-tested options](#only-install-tested-options)
- [Web app](#web-app) · [GitHub Action](#github-action) · [MCP server](#mcp-server) · [Ansible](#ansible)
- [Troubleshooting](#troubleshooting)
- [For developers](#for-developers)

## Quick start

On a Linux machine with Docker (see [What you need](#what-you-need)):

**1. Get the tool**

```sh
git clone https://github.com/inFausto/debian-preseed-validator.git
cd debian-preseed-validator
```

**2. Write a profile.** Start from the default and edit it:

```sh
bin/preseed-validator default > my.json
```

At least set a root password (or a user, see [The profile](#the-profile)). The default language is Italian:
change `system.locale`, `keyboard` and `timezone` if you want another one. For example:

```json
{
  "profile_name": "office-pc",
  "system": {"locale": "en_US", "keyboard": "us", "timezone": "Europe/Berlin", "hostname": "office-pc", "domain": "lan"},
  "accounts": {"root_password": "", "lock_root": true, "user": "anna", "password": "a-long-password", "user_sudo": true},
  "services": {"ssh": true, "ssh_password_auth": false, "ssh_keys": "ssh-ed25519 AAAA... anna@laptop"}
}
```

Options you leave out keep their default.

**3. Check it**

```sh
bin/preseed-validator check my.json
```

It lists errors (fix them) and warnings, and says whether every option you chose has passed a real test install.
Add `--strict` to turn "not tested yet" into an error.

**4. Build the ISO** (about 15 minutes, downloads about 1 GB the first time)

```sh
bin/preseed-validator iso my.json out/my
```

The ISO is `out/my/iso/debian-preseed-<version>-amd64.iso`.

**5. Optional, but this is the point: test it in a virtual machine** (about 5 minutes with KVM)

```sh
bin/preseed-validator test --iso out/my/iso/*.iso           # add --uefi for a UEFI machine
```

`PASS` means the install finished by itself and the new system booted and answered on SSH.

**6. Write it to a USB stick.** This erases the stick. Find its name with `lsblk` (e.g. `/dev/sdb`, the
whole stick, not a partition like `/dev/sdb1`), and double-check it: the wrong name erases another disk.

```sh
sudo dd if=out/my/iso/debian-preseed-*-amd64.iso of=/dev/sdX bs=4M status=progress conv=fsync
```

**7. Install.** Boot the target machine from the stick (usually a key like F12, F11 or Esc at power-on opens the
boot menu). **The install erases the machine's first disk** without asking. See
[What happens on the target machine](#what-happens-on-the-target-machine).

## What you need

| For | You need |
|---|---|
| Profile, check, preseed | Linux (or any system with Python 3), `python3`, `openssl` |
| Building the ISO | Docker (your user in the `docker` group) or Podman with sudo (`ENGINE="sudo podman"`). The build runs in a throwaway privileged `debian:trixie` container. |
| Testing in a VM | `qemu-system-x86_64`, `qemu-img`, `curl`, `cpio`, `gzip`, `python3`. KVM (`/dev/kvm`) strongly recommended: without it a test takes hours. Also `gpgv` + `debian-archive-keyring` for netboot tests, `bsdtar` (libarchive) for `--iso`, OVMF for `--uefi`, `swtpm` for `--tpm`, `ansible-playbook` for `--playbook`. |

On Debian/Ubuntu: `sudo apt install python3 openssl docker.io qemu-system-x86 qemu-utils ovmf cpio gpgv
debian-archive-keyring libarchive-tools swtpm swtpm-tools`. On Arch: `sudo pacman -S python openssl docker qemu-base
edk2-ovmf cpio libarchive swtpm debian-archive-keyring`.

## The profile

A JSON file. Every field is optional: what you leave out keeps its default (`bin/preseed-validator default`
prints them all). `check` explains every mistake by field name.

| Field | Default | What it does |
|---|---|---|
| `profile_name` | `debian` | A name for your files (letters, digits, `.`, `_`, `-`). |
| `system.locale` | `it_IT` | Language: `it_IT`, `en_US`, `en_GB`, `de_DE`, `fr_FR`, `es_ES`, `pt_PT`, `pt_BR`, `nl_NL`, `pl_PL`. |
| `system.keyboard` | `it` | Keyboard layout: `it`, `us`, `gb`, `de`, `fr`, `es`, `pt`, `br`, `nl`, `pl`, `ch`, `be`, `latam`. |
| `system.timezone` | `Europe/Rome` | Time zone, e.g. `Europe/Berlin`, `America/New_York`, `UTC`. |
| `system.hostname` | `debian` | Machine name: lowercase letters, digits, `-`. |
| `system.domain` | `lan` | Network domain. Not `local` (reserved for mDNS). |
| `accounts.root_password` | empty | Root password, at least 6 characters. Needed unless `lock_root` is on. Stored only as a hash. |
| `accounts.lock_root` | `false` | No root password: the user gets sudo instead (then a user is needed). |
| `accounts.user` | empty | A normal user; empty = no user. |
| `accounts.password` | empty | The user's password, at least 8 characters. Stored only as a hash. |
| `accounts.user_sudo` | `true` | The user may use sudo. |
| `services.ssh` | `true` | SSH server on port 22. |
| `services.ssh_password_auth` | `true` | Allow SSH logins with a password. `false` = keys only. |
| `services.ssh_keys` | empty | Public SSH keys (one per line) allowed to log in, as root and as the user. |
| `services.auto_updates` | `false` | Install security updates automatically (unattended-upgrades). |
| `services.ansible` | `false` | Ready for Ansible: python3, passwordless sudo for the user, needs a user and an SSH key. See [Ansible](#ansible). |
| `packages.extra` | none | Extra Debian packages, a list (`["htop", "vim"]`) or a string (`"htop vim"`). |
| `install.partitioning` | `atomic` | `atomic` = everything in one partition, `home` = separate `/home`, `multi` = separate `/home`, `/var`, `/tmp`. |
| `install.lvm` | `false` | The same layout as LVM logical volumes (resizable later). |
| `install.after_install` | `poweroff` | `poweroff` (then remove the USB stick) or `reboot`. |
| `install.encrypt` | `false` | Encrypt the disk. See [Encrypted disk](#encrypted-disk-and-tpm-unlock). |
| `install.passphrase` | empty | The disk passphrase, at least 8 characters, no backslashes. |
| `install.tpm_unlock` | `false` | Also unlock the encrypted disk with the machine's TPM 2.0. |

Debian refuses root password logins over SSH: to log in remotely, add a user or an SSH key.

## What happens on the target machine

1. The stick boots straight into the installer (after 5 seconds), on BIOS and UEFI machines.
2. The installer asks nothing. It **erases the first disk that is not the USB stick**, installs, and powers off
   (or reboots, if you chose `reboot`).
3. Remove the stick, then power on. At the first boot the system creates its own SSH host keys (unique per
   machine), gets an address by DHCP, and starts SSH.
4. Log in: `ssh <user>@<hostname>.<domain>` (e.g. `ssh anna@office-pc.lan`), or at the screen.

No network cable during the install? It still works: the installer and every package come from the stick, and the
system uses the network once a cable is in. Wi-Fi is not set up.

Passwords and keys are inside the ISO (passwords only as hashes). Treat the ISO like a key to the machines it
installs.

## Encrypted disk and TPM unlock

```json
"install": {"encrypt": true, "passphrase": "a-long-passphrase", "tpm_unlock": false}
```

The disk is encrypted (LUKS, with LVM inside; any partitioning layout). The passphrase is asked at every boot.

**The passphrase is stored in clear text inside the ISO** (the Debian installer has no hashed form for it). Keep
the ISO private, and change the passphrase after the install:

```sh
sudo cryptsetup luksChangeKey /dev/<encrypted partition>      # lsblk -f shows it: type crypto_LUKS
```

### TPM unlock: no passphrase at boot

With `"tpm_unlock": true` the disk is also tied to the machine's TPM 2.0 chip, so it opens by itself at boot. The
passphrase keeps working as a fallback. For UEFI machines with a TPM 2.0 (most PCs since 2016; it may have to be
turned on in the firmware settings, often called "TPM", "PTT" or "fTPM").

- **The passphrase is asked once, at the first boot.** That boot ties the disk to the TPM; later boots open by
  themselves. No TPM: the disk simply keeps asking the passphrase.
- **What it protects:** a disk taken out of this machine and read elsewhere. **Not** someone who can boot another
  system on this machine: with Secure Boot off, any live USB stick can ask the TPM for the key; with Secure Boot on,
  so can a live system signed like Debian's (e.g. Ubuntu).
- **After a firmware or Secure Boot update** the TPM may stop giving the key, and the passphrase is asked again.
  Type it, then tie the disk to the TPM again:

  ```sh
  sudo clevis luks list -d /dev/<encrypted partition>                 # shows the slot number, e.g. "1: tpm2 ..."
  sudo clevis luks regen -d /dev/<encrypted partition> -s <slot>
  ```

Technically: clevis, bound to PCR 7 (the TPM's record of the Secure Boot setup), by `preseed-tpm-bind.service` at
the first boot.

## Testing in a virtual machine

`bin/preseed-validator test` (the same as `tools/test-install.sh`) runs a real, unattended install in QEMU and
then boots the new disk:

```sh
bin/preseed-validator test --iso out/my/iso/*.iso                     # an ISO built here
bin/preseed-validator test --preseed my-preseed.cfg                   # any preseed, with Debian's netboot installer
bin/preseed-validator test --iso out/my/iso/*.iso --preseed other.cfg # the ISO's installer with another preseed
```

**PASS** = the install finished by itself, and the installed system booted and answered (SSH banner, or a login
prompt with `--serial-target`). Exit codes: 0 pass, 1 install failed, 2 installed system did not boot, 3 wrong
options or missing tools, 4 playbook failed.

| Option | What it does |
|---|---|
| `--uefi` | UEFI firmware (OVMF) instead of BIOS. |
| `--disk-bus virtio\|sata\|nvme`, `--disks N`, `--disk GB` | The virtual disks (default one 20 GB virtio disk). |
| `--media usb\|cdrom` | How the ISO is attached (default: USB stick). |
| `--no-network` | No network card during the install. |
| `--passphrase P` | Encrypted disk: type P at the unlock prompt of the first boot. |
| `--tpm` | A software TPM 2.0. With `--passphrase`: a second boot must come up without it. |
| `--tpm-reset` | With `--tpm`: a new TPM for the second boot, where the passphrase must still work. |
| `--ssh USER --key FILE` | Log in after the boot and check passwordless sudo and python3 (what Ansible needs). |
| `--playbook FILE` | With `--ssh`: run an Ansible playbook twice; the second run must change nothing. |
| `--serial-target` | A serial console on the installed system, to check systems without SSH. |
| `--dist NAME`, `--timeout MIN`, `--boot-args "..."`, `--keep` | Netboot release, time limit (default 40 min), extra installer options, keep the disk image. |

The installer boots like from a USB stick, with its own kernel and boot options, on its normal screen console
(QEMU starts the kernel directly, not through the firmware's boot loaders; only the TPM's record of the boot
differs). Its log, with every question it asks, goes to `out/test/<date>/installer.log`. Netboot files are
checked against Debian's signed release files.

## Only install-tested options

`tests/matrix-results.json` records which option values passed a real install in CI. `check`, the web app and the
Action compare your profile with it: a value no test has covered is a warning (an error with `--strict`), a value
that failed is always an error. Each value of these options must have passed at least once: language,
partitioning (with LVM or encryption), TPM unlock, after installation, root account, user (none / with sudo /
without sudo), SSH on/off, SSH login, Ready for Ansible, automatic updates. Hostname, domain, time zone, keyboard,
passwords and extra packages are not part of it (extra packages are checked when the ISO is built).

The test cases are in `tests/matrix.tsv` (an Ansible-ready base, `tests/base-profile.json`) and
`tests/matrix-plain.tsv` (a plain base, `tests/base-profile-plain.json`). `tools/ci-matrix.sh` runs them all
(about 1.5 hours with KVM).

## Web app

```sh
bin/preseed-validator web        # then open http://localhost:8765
```

A form for the profile, a live check, a preview of the generated files, and the ISO build with its log. Building
from the browser needs Docker or Podman and root or passwordless sudo; otherwise the page shows the command to run.
The server listens on localhost only. In a container: `docker build --network=host -t preseed-validator:latest .`
then `docker compose up -d` (see `compose.yaml`).

## GitHub Action

Test a preseed, or a whole profile, in your own repository's CI. GitHub's Linux runners have KVM.

```yaml
jobs:
  preseed:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@v4
      - uses: inFausto/debian-preseed-validator@v1
        with:
          preseed: preseed.cfg        # a preseed: installed with Debian's netboot installer
          # profile: my.json          # or a profile: checked, built into an ISO, installed (~20 min)
          # strict: "true"            # profile: refuse options no install test has covered
          # args: --uefi --timeout 30 # more test options, see "Testing in a virtual machine"
```

`@v1` is always the latest 1.x release; use `@v1.2.0` to stay on one version. On a failure the installer log, a
screenshot and the serial logs are uploaded as an artifact.

## MCP server

Lets an AI assistant check, generate and test preseeds. Standard library only, on stdio.

```sh
claude mcp add preseed-validator -- /path/to/debian-preseed-validator/bin/preseed-validator mcp   # Claude Code
```

OpenCode (`opencode.json`):

```json
{"mcp": {"preseed-validator": {"type": "local", "command": ["/path/to/bin/preseed-validator", "mcp"], "enabled": true}}}
```

| Tool | What it does |
|---|---|
| `default_profile` | The default profile. |
| `check_profile` | Errors, warnings and test coverage of a profile. |
| `generate_preseed` | A profile turned into preseed text (for an ISO built here). |
| `test_preseed` | A real install in a VM on the machine running the server (5-40 minutes). Options: `iso`, `uefi`, `disk_bus`, `disks`, `no_network`, `dist`, `timeout`, `passphrase`, `tpm`. |

Long installs need a longer tool timeout in the client (Claude Code: `MCP_TOOL_TIMEOUT`, in milliseconds). Other
calls are still answered during an install, and cancelling the call stops the VM.

## Ansible

With `"services": {"ansible": true}` the installed system is ready for Ansible: python3, a user with passwordless
sudo and SSH key login. The generated build tree also gets an `ansible-inventory.ini`.

Test your own playbook on a fresh install. It runs twice: both runs must succeed, and the second must change
nothing (so it is safe to run again):

```sh
bin/preseed-validator test --iso out/my/iso/*.iso --ssh anna --key ~/.ssh/id_ed25519 --playbook site.yml
```

## Troubleshooting

- **`check` shows errors**: each names the field (e.g. `accounts.password`) and what is wrong.
- **"not covered by a passing install test yet"**: a warning, not an error. The value may well work, but no CI
  test has proven it. `--strict` refuses it.
- **A test says FAIL: install did not finish**: it prints the question the installer was waiting on, the end of
  its log, and a screenshot (`screen.png` in the work directory it names).
- **FAIL: no SSH banner**: the install finished but the system did not answer. The work directory has the serial
  console log of the boot.
- **The ISO build fails**: the end of `out/<dir>/build.log` says why. Docker needs your user in the `docker`
  group; with Podman use `ENGINE="sudo podman"`.
- **No `/dev/kvm`**: tests still run, about 4 times slower or worse. Enable virtualization (VT-x/AMD-V) in the
  firmware and load the `kvm` module.

## For developers

```sh
make check          # syntax of every script + unit tests
```

| Part | Where |
|---|---|
| CLI | `bin/preseed-validator` |
| Profile checks, coverage, preseed generation | `validator/generator.py` |
| ISO build | `tools/build-profile-iso.sh` (container), `build/amd64/build-iso.sh` (live-build) |
| Files added to the installed system | `rootfs/` |
| VM test, test matrix | `tools/test-install.sh`, `tools/test-matrix.sh`, `tools/ci-matrix.sh`, `tests/` |
| Web app, MCP server, Action | `validator/server.py`, `validator/mcp_server.py`, `action.yml` |
| Unit tests | `validator/test_generator.py` |

CI: `check` (every push: unit tests, and a netboot install on BIOS and UEFI through the Action) and `matrix` (all
32 test installs plus the Action's profile mode: weekly, by hand, and whenever Debian publishes a new trixie
installer; it commits the new results).

## License

GPL-3.0-or-later, see `LICENSE` and `NOTICE`.

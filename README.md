# debian-preseed-validator

**Declarative, test-proven, zero-touch provisioning for Debian 13 "trixie".**

Describe a machine role once in a versioned profile. debian-preseed-validator validates it, renders the Debian
installer answer file (preseed), builds a self-contained installer ISO, and proves the result with a fully
unattended install in a virtual machine, before any real hardware is touched. Every option it offers is
backed by real installs that CI re-runs continuously.

```
profile.json ──► validate ──► preseed ──► installer ISO ──► VM proof ──► USB / fleet
 (declarative)   (+ coverage)  (rendered)   (offline-capable)  (PASS/FAIL)   (zero-touch)
```

| | |
|---|---|
| **Target** | Debian 13 trixie, amd64; BIOS and UEFI |
| **Interfaces** | CLI, web app, GitHub Action, MCP server |
| **Proof** | 32 unattended installs in CI ([`tests/matrix-results.md`](tests/matrix-results.md)), re-run weekly and on every new Debian installer release |
| **Covered** | virtio / SATA / NVMe disks, USB and CD media, online and offline installs, LVM, LUKS encryption, TPM2 unlock, Ansible hand-off |
| **License** | GPL-3.0-or-later |

## Contents

1. [Why](#why)
2. [Quick start](#quick-start)
3. [Requirements](#requirements)
4. [Profile reference](#profile-reference)
5. [Deployment behaviour](#deployment-behaviour)
6. [Security model](#security-model)
7. [Disk encryption and TPM2 unlock](#disk-encryption-and-tpm2-unlock)
8. [Validation in a virtual machine](#validation-in-a-virtual-machine)
9. [Install-tested options](#install-tested-options)
10. [Provisioning workflows](#provisioning-workflows): CI gating, Ansible hand-off, AI assistants
11. [Web app](#web-app)
12. [Troubleshooting](#troubleshooting)
13. [Development](#development)

## Why

Preseeding works, but it fails late and silently: a missing answer stops an unattended install at a question
nobody sees, and the cost shows up at the machine, not at the desk. This project moves that failure to the
start of the pipeline.

- **Declarative.** A machine role is a small JSON profile, kept in version control and reviewed like code.
- **Validated.** Every field is checked before anything is built; values the installer would misread are
  rejected up front.
- **Proven.** Option values count as supported only after they have passed a real unattended install. `--strict`
  refuses anything that has not.
- **Self-contained.** The ISO carries the installer and every package: installs work without a network.
- **Reproducible.** The same profile produces the same system, and the same test proves it, locally or in CI.

## Quick start

From a Linux workstation with Docker and QEMU ([Requirements](#requirements)).

**1. Get the tool**

```sh
git clone https://github.com/inFausto/debian-preseed-validator.git
cd debian-preseed-validator
```

**2. Define the role.** Start from the defaults:

```sh
bin/preseed-validator default > office-pc.json
```

Fields you omit keep their defaults; the default locale is Italian. A typical workstation profile:

```json
{
  "profile_name": "office-pc",
  "system": {"locale": "en_US", "keyboard": "us", "timezone": "Europe/Berlin", "hostname": "office-pc", "domain": "lan"},
  "accounts": {"root_password": "", "lock_root": true, "user": "anna", "password": "a-long-password", "user_sudo": true},
  "services": {"ssh": true, "ssh_password_auth": false, "ssh_keys": "ssh-ed25519 AAAA... anna@laptop"}
}
```

**3. Validate**

```sh
bin/preseed-validator check office-pc.json            # add --strict to require install-tested values only
```

Errors name the field and the rule. The last line reports whether every chosen value is covered by a passing
install.

**4. Build the installer ISO** (about 15 minutes; about 1 GB of downloads on the first build)

```sh
bin/preseed-validator iso office-pc.json out/office-pc
```

Output: `out/office-pc/iso/debian-preseed-<version>-amd64.iso`.

**5. Prove it in a VM** (about 5 minutes with KVM)

```sh
bin/preseed-validator test --iso out/office-pc/iso/*.iso              # --uefi for UEFI targets
```

`PASS` means the install completed unattended and the installed system booted and answered on SSH.

**6. Write the installation media.** This erases the target stick. Identify it with `lsblk` and use the whole
device (`/dev/sdb`), not a partition (`/dev/sdb1`).

```sh
sudo dd if=out/office-pc/iso/debian-preseed-*-amd64.iso of=/dev/sdX bs=4M status=progress conv=fsync
```

**7. Deploy.** Boot the target from the stick (usually F12, F11 or Esc opens the firmware boot menu).
**The first internal disk is erased without confirmation.** See [Deployment behaviour](#deployment-behaviour).

## Requirements

| Task | Requirements |
|---|---|
| Profiles, validation, preseed rendering | `python3`, `openssl` |
| ISO build | Docker (user in the `docker` group) or Podman with sudo (`ENGINE="sudo podman"`). Builds run in a throwaway privileged `debian:trixie` container. |
| VM validation | `qemu-system-x86_64`, `qemu-img`, `curl`, `cpio`, `gzip`, `python3`; KVM (`/dev/kvm`) strongly recommended. Additionally: `gpgv` + `debian-archive-keyring` (netboot), `bsdtar` (`--iso`), OVMF (`--uefi`), `swtpm` (`--tpm`), `ansible-playbook` (`--playbook`). |

Debian / Ubuntu:

```sh
sudo apt install python3 openssl docker.io qemu-system-x86 qemu-utils ovmf cpio gpgv \
    debian-archive-keyring libarchive-tools swtpm swtpm-tools
```

Arch Linux:

```sh
sudo pacman -S python openssl docker qemu-base edk2-ovmf cpio libarchive swtpm debian-archive-keyring
```

## Profile reference

A profile is JSON. Every field is optional; omitted fields take the default shown
(`bin/preseed-validator default` prints the complete profile). Unknown fields are ignored; values of the wrong
type are errors.

**System**

| Field | Default | Description |
|---|---|---|
| `profile_name` | `debian` | Identifier used in file names. `[A-Za-z0-9._-]`, max 40. |
| `system.locale` | `it_IT` | `it_IT`, `en_US`, `en_GB`, `de_DE`, `fr_FR`, `es_ES`, `pt_PT`, `pt_BR`, `nl_NL`, `pl_PL`. |
| `system.keyboard` | `it` | `it`, `us`, `gb`, `de`, `fr`, `es`, `pt`, `br`, `nl`, `pl`, `ch`, `be`, `latam`. |
| `system.timezone` | `Europe/Rome` | IANA time zone, e.g. `Europe/Berlin`, `America/New_York`, `UTC`. |
| `system.hostname` | `debian` | Lowercase letters, digits, `-`; max 63. |
| `system.domain` | `lan` | DNS domain. `local` is rejected (reserved for mDNS). |

**Accounts**

| Field | Default | Description |
|---|---|---|
| `accounts.root_password` | empty | Min. 6 characters; required unless `lock_root`. Stored as a SHA-512 hash only. |
| `accounts.lock_root` | `false` | No root password; the user receives sudo (a user is then required). |
| `accounts.user` | empty | Unprivileged user; empty means none. |
| `accounts.password` | empty | Min. 8 characters. Stored as a SHA-512 hash only. |
| `accounts.user_sudo` | `true` | Grant the user sudo. |

**Services**

| Field | Default | Description |
|---|---|---|
| `services.ssh` | `true` | OpenSSH server on port 22. |
| `services.ssh_password_auth` | `true` | Allow password logins; `false` enforces key-only access. |
| `services.ssh_keys` | empty | Authorized public keys, one per line, for root and the user. |
| `services.auto_updates` | `false` | Automatic security updates (unattended-upgrades). |
| `services.ansible` | `false` | Ansible-ready: python3, passwordless sudo for the user; requires a user and a key. See [Ansible hand-off](#ansible-hand-off). |
| `packages.extra` | none | Additional Debian packages, as a list (`["htop", "vim"]`) or a space-separated string. |

**Storage and install**

| Field | Default | Description |
|---|---|---|
| `install.partitioning` | `atomic` | `atomic` (single root), `home` (separate `/home`), `multi` (separate `/home`, `/var`, `/tmp`). |
| `install.lvm` | `false` | Same layout on LVM logical volumes. |
| `install.after_install` | `poweroff` | `poweroff` (remove the media, then power on) or `reboot`. |
| `install.encrypt` | `false` | LUKS full-disk encryption with LVM. See [Disk encryption](#disk-encryption-and-tpm2-unlock). |
| `install.passphrase` | empty | Disk passphrase: min. 8 characters, no line breaks, backslashes or surrounding spaces. |
| `install.tpm_unlock` | `false` | Additionally unlock the disk with the TPM 2.0 (requires `encrypt`, UEFI). |

Debian refuses SSH password logins for root: for remote access, define a user or an SSH key.

## Deployment behaviour

1. **Boot.** The media boots into the installer automatically after 5 seconds, on BIOS and UEFI.
2. **Install.** No prompts. The installer selects the **first disk that is not the installation media**, erases
   it, installs, and powers off (or reboots with `after_install: reboot`).
3. **First boot.** Remove the media and power on. The system generates unique SSH host keys, obtains an address
   by DHCP (systemd-networkd), and starts SSH.
4. **Access.** `ssh <user>@<hostname>.<domain>`, e.g. `ssh anna@office-pc.lan`.

Installs are offline-capable: the installer and all packages come from the media, and the network is used once a
cable is connected. Wi-Fi is not configured. Apt sources point to the official Debian mirror and security archive.

## Security model

- **The ISO is a credential.** It contains password hashes, authorized SSH keys and, with encryption, the disk
  passphrase in clear text. Store and distribute it like a secret; rebuild it to rotate credentials.
- **Passwords** are stored only as SHA-512 crypt hashes; clear text never reaches the preseed.
- **SSH host keys** are generated on each machine at first boot, never shipped in the image.
- **Generated trees and previews** hide passwords and passphrases; the web app never keeps them in browser
  storage and exports them only on explicit confirmation.
- **Downloads are verified**: apt checks package signatures during the ISO build, and the VM harness checks
  netboot images against Debian's signed release files (gpgv).
- **The web app** listens on localhost only and rejects foreign `Host` headers (DNS rebinding).

## Disk encryption and TPM2 unlock

```json
"install": {"encrypt": true, "passphrase": "a-long-passphrase", "tpm_unlock": false}
```

The system disk is encrypted with LUKS (LVM inside, any partitioning layout); the passphrase is requested at
every boot. The Debian installer has no hashed form for it, so **the passphrase is embedded in clear text in the
ISO**. Keep the ISO private and rotate the passphrase after deployment:

```sh
sudo cryptsetup luksChangeKey /dev/<luks partition>          # lsblk -f: FSTYPE crypto_LUKS
```

### TPM2 unlock

With `"tpm_unlock": true` the disk is also bound to the machine's TPM 2.0 (clevis, PCR 7) and unlocks without
operator input; the passphrase remains valid as a fallback. Requires UEFI and an enabled TPM 2.0 (firmware
setting usually named TPM, PTT or fTPM).

- **Enrollment** happens at the first boot (`preseed-tpm-bind.service`), which therefore requires the passphrase
  once. Binding at first boot, not during installation, ensures the TPM measures the same boot path as every
  later boot. Without a TPM the disk remains passphrase-only.
- **Threat model.** PCR 7 reflects the Secure Boot configuration. It protects a disk removed from the machine. It
  does **not** protect against someone able to boot another operating system on the same machine: with Secure
  Boot disabled any live medium yields the same PCR 7, and with Secure Boot enabled so does a live system signed
  like Debian's boot loader.
- **Firmware updates.** Updating the firmware or the Secure Boot revocation list (dbx), e.g. through fwupd,
  changes PCR 7: the disk asks for the passphrase again. Enter it, then re-bind:

  ```sh
  sudo clevis luks list -d /dev/<luks partition>               # shows the slot, e.g. "1: tpm2 ..."
  sudo clevis luks regen -d /dev/<luks partition> -s <slot>
  ```

## Validation in a virtual machine

`bin/preseed-validator test` (`tools/test-install.sh`) performs a real unattended install in QEMU and then boots
the installed disk.

```sh
bin/preseed-validator test --iso out/office-pc/iso/*.iso                    # an ISO built here
bin/preseed-validator test --preseed my-preseed.cfg                         # any preseed, Debian netboot installer
bin/preseed-validator test --iso out/office-pc/iso/*.iso --preseed alt.cfg  # this ISO's installer, another preseed
```

**PASS** requires both: the install finished without intervention, and the installed system answered (SSH
banner, or a login prompt with `--serial-target`). Exit codes: `0` pass, `1` install failed, `2` installed system
did not come up, `3` invalid options or missing tools, `4` playbook failed.

| Option | Effect |
|---|---|
| `--uefi` | UEFI firmware (OVMF) instead of BIOS. |
| `--disk-bus virtio\|sata\|nvme`, `--disks N`, `--disk GB` | Virtual disks (default: one 20 GB virtio disk). |
| `--media usb\|cdrom` | How the ISO is attached (default: USB). |
| `--no-network` | No network adapter during the install. |
| `--passphrase P` | Encrypted disk: enter P at the unlock prompt of the first boot. |
| `--tpm` | Software TPM 2.0. With `--passphrase`: a second boot must unlock without it. |
| `--tpm-reset` | With `--tpm`: a new TPM for the second boot; the passphrase fallback must work. |
| `--ssh USER --key FILE` | Log in after boot; verify passwordless sudo and python3. |
| `--playbook FILE` | With `--ssh`: run an Ansible playbook twice; the second run must report `changed=0`. |
| `--serial-target` | Serial console on the installed system, for profiles without SSH. |
| `--dist`, `--timeout MIN`, `--boot-args`, `--keep` | Netboot release, time limit (default 40), extra installer options, keep the disk image. |

The installer is started like from USB media, with its own kernel and boot options on the normal console, so
the same questions are asked. QEMU loads the kernel directly rather than through the firmware boot loaders; only
the TPM's boot measurements differ from physical media. The installer log, including every debconf question, is
written to `out/test/<timestamp>/installer.log`.

## Install-tested options

`tests/matrix-results.json` records which option values passed a real install in CI. `check`, the web app and the
GitHub Action evaluate every profile against it: an untested value is a warning (an error with `--strict`), a
value that failed is always an error.

Tracked options, each value of which must have passed at least once: locale, partitioning (with LVM or
encryption), TPM unlock, post-install action, root account, user (none / with sudo / without sudo), SSH on/off,
SSH authentication, Ansible readiness, automatic updates. Hostname, domain, time zone, keyboard, credentials and
extra packages are not tracked (extra packages are verified during the ISO build).

Test cases: `tests/matrix.tsv` (Ansible-ready base, `tests/base-profile.json`) and `tests/matrix-plain.tsv` (plain
base, `tests/base-profile-plain.json`). `tools/ci-matrix.sh` runs the complete matrix (about 1.5 hours with KVM).

## Provisioning workflows

### CI gating with the GitHub Action

Validate preseeds or complete profiles on every change, in your own repository. GitHub-hosted Linux runners
provide KVM.

```yaml
jobs:
  provision-test:
    runs-on: ubuntu-24.04
    steps:
      - uses: actions/checkout@v4
      - uses: inFausto/debian-preseed-validator@v1
        with:
          profile: roles/office-pc.json   # checked, built into an ISO, installed (~20 min)
          strict: "true"                  # only install-tested option values
          # preseed: preseed.cfg          # alternatively: a preseed, installed with Debian netboot
          # args: --uefi --timeout 30     # VM options, see "Validation in a virtual machine"
```

`@v1` tracks the latest 1.x release; pin `@v1.2.0` for a fixed version. On failure, the installer log, a
screenshot and the serial logs are uploaded as a workflow artifact.

### Ansible hand-off

With `"services": {"ansible": true}` the installed system is ready for configuration management: python3, a user
with passwordless sudo, key-based SSH. The generated build tree includes an `ansible-inventory.ini`.

Prove a playbook against a fresh install. It runs twice; both runs must succeed and the second must change
nothing, so it is safe to re-apply:

```sh
bin/preseed-validator test --iso out/office-pc/iso/*.iso --ssh anna --key ~/.ssh/id_ed25519 --playbook site.yml
```

### AI assistants (MCP)

An MCP server (stdio, Python standard library only) exposes validation, rendering and VM testing to AI coding
assistants.

```sh
claude mcp add preseed-validator -- /path/to/debian-preseed-validator/bin/preseed-validator mcp   # Claude Code
```

OpenCode (`opencode.json`):

```json
{"mcp": {"preseed-validator": {"type": "local", "command": ["/path/to/bin/preseed-validator", "mcp"], "enabled": true}}}
```

| Tool | Purpose |
|---|---|
| `default_profile` | Return the default profile. |
| `check_profile` | Errors, warnings and install-test coverage of a profile. |
| `generate_preseed` | Render a profile to preseed text (for an ISO built by this project). |
| `test_preseed` | Unattended install in a VM on the server host (5-40 min). Options: `iso`, `uefi`, `disk_bus`, `disks`, `no_network`, `dist`, `timeout`, `passphrase`, `tpm`. |

VM tests need a longer client tool timeout (Claude Code: `MCP_TOOL_TIMEOUT`, in milliseconds). The server keeps
answering during a test, and cancelling the call stops the VM.

## Web app

```sh
bin/preseed-validator web        # http://localhost:8765
```

A guided form with live validation, a diff preview of every generated file, and ISO builds with a streaming log.
Building from the browser requires Docker or Podman plus root or passwordless sudo; otherwise the page shows the
equivalent command. Containerised: `docker build --network=host -t preseed-validator:latest .`, then
`docker compose up -d` (see `compose.yaml`).

## Troubleshooting

| Symptom | Action |
|---|---|
| `check` reports errors | Each error names the field (e.g. `accounts.password`) and the rule it breaks. |
| "not covered by a passing install test yet" | A warning: the value has not been proven in CI. `--strict` refuses it. |
| Test FAIL: install did not finish | The output shows the pending installer question, the end of the installer log and a screenshot (`screen.png` in the work directory). |
| Test FAIL: no SSH banner | The install completed but the system did not answer; see the boot serial log in the work directory. |
| ISO build fails | See the end of `<output dir>/build.log`. Docker requires membership in the `docker` group; for Podman set `ENGINE="sudo podman"`. |
| No `/dev/kvm` | Tests fall back to emulation, at least 4x slower. Enable VT-x/AMD-V in the firmware and load the `kvm` module. |
| Encrypted disk asks the passphrase after an update | Firmware or Secure Boot change: re-bind the TPM, see [TPM2 unlock](#tpm2-unlock). |

## Development

```sh
make check          # shell and Python syntax, unit tests
```

| Component | Location |
|---|---|
| CLI | `bin/preseed-validator` |
| Validation, coverage, preseed rendering | `validator/generator.py` |
| ISO build | `tools/build-profile-iso.sh` (container), `build/amd64/build-iso.sh` (live-build) |
| Files added to the installed system | `rootfs/` |
| VM harness, test matrix | `tools/test-install.sh`, `tools/test-matrix.sh`, `tools/ci-matrix.sh`, `tests/` |
| Web app, MCP server, GitHub Action | `validator/server.py`, `validator/mcp_server.py`, `action.yml` |
| Unit tests | `validator/test_generator.py` |

Continuous integration: `check` on every push (unit tests plus netboot installs on BIOS and UEFI through the
Action) and `matrix` (the full install matrix and the Action's profile mode; weekly, on demand, and on every new
trixie installer release, committing the refreshed results).

## License

GPL-3.0-or-later. See [`LICENSE`](LICENSE) and [`NOTICE`](NOTICE).

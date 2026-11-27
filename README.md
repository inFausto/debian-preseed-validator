# debian-preseed-validator

Generate Debian 13 "trixie" installer preseeds from structured options, and prove they work by running a
fully unattended install in a VM. Only option combinations that passed a real install are offered.

Interfaces: a CLI (`bin/preseed-validator`: profile in, preseed + ISO out, VM test), a GitHub Action, an MCP
server and a web app.

## Status

v1.0: every option the generator offers is checked against real unattended installs (`tests/matrix-results.md`:
BIOS and UEFI, virtio/SATA/NVMe, USB and CD, online and offline, LVM, an Ansible playbook run twice).
CI re-runs the whole matrix weekly and whenever Debian publishes a new trixie installer.

| Part | Where |
|---|---|
| CLI | `bin/preseed-validator` |
| Profile validation, install-tested coverage | `validator/generator.py` (`validate`, `coverage`) |
| Preseed generation | `validator/generator.py` (`gen_preseed`) |
| ISO build (live-build in a throwaway `debian:trixie` container) | `tools/build-profile-iso.sh`, `build/amd64/build-iso.sh` |
| Files added to the installed system | `rootfs/` (networkd DHCP, per-machine SSH host keys) |
| VM harness, test matrix | `tools/test-install.sh`, `tools/test-matrix.sh`, `tools/ci-matrix.sh`, `tests/` |
| GitHub Action, MCP server, web app | `action.yml`, `validator/mcp_server.py`, `validator/server.py` |
| Tests | `validator/test_generator.py` (`make check`) |

Not covered yet: Debian releases other than 13 trixie, architectures other than amd64.

## Encrypted disks

`"install": {"encrypt": true, "passphrase": "..."}`: LUKS with LVM inside, any partitioning scheme; the
passphrase is asked at every boot. d-i has no hashed form for it, so **the passphrase is in clear text in the
preseed inside the ISO**: keep the ISO private and change the passphrase after the install
(`cryptsetup luksChangeKey /dev/<partition>`). Every ISO carries `cryptsetup`, so encryption is a preseed-level
option the matrix tests on the plain base. The harness proves it with `--passphrase P`: it types P at the unlock
prompt of the first boot, on the serial console (so `--passphrase` implies `--serial-target`).

### TPM2 unlock

`"install": {"encrypt": true, "passphrase": "...", "tpm_unlock": true}`: the disk is also bound to the machine's
TPM 2.0 (clevis, PCR 7), so it unlocks by itself; the passphrase keeps working as a fallback. UEFI machines with
a TPM 2.0. The passphrase is needed **once, at the first boot**: the binding is made then
(`preseed-tpm-bind.service`), because the TPM measures the boot path and only the installed system's own boot
gives the value its later boots will have. Without a TPM the disk simply keeps asking the passphrase.

**What PCR 7 protects:** a disk taken out of this machine and read elsewhere. **Not** someone who can boot
another system on this machine: with Secure Boot off any live USB gives the same PCR 7, and with Secure Boot on so
does any live system signed like Debian's boot loader (e.g. Ubuntu); such a system can ask the TPM for the key.

The harness proves it with `--tpm --passphrase P` (a software TPM, swtpm): the first boot types P and binds,
a second boot must come up without it. `--tpm-reset` gives the second boot a new TPM: the passphrase must still
work.

## CLI

```sh
bin/preseed-validator default > profile.json          # the default profile, to edit
bin/preseed-validator check [--strict] profile.json   # validate + install-tested coverage
bin/preseed-validator preseed profile.json > preseed.cfg
bin/preseed-validator iso [--strict] profile.json out/my   # -> out/my/iso/*.iso (~15 min)
bin/preseed-validator test --iso out/my/iso/*.iso [--uefi ...]
```

Also `tree` (only the generated build tree), `matrix` (`tools/test-matrix.sh`), `web` (the web app) and `mcp`.
`bin/preseed-validator` with no arguments prints the full usage. Exit status 1 = invalid profile or failed
install (`test` has its own codes, below).

## GitHub Action

```yaml
jobs:
  preseed:
    runs-on: ubuntu-24.04          # needs /dev/kvm: GitHub's Linux runners have it
    steps:
      - uses: actions/checkout@v4
      - uses: inFausto/debian-preseed-validator@v1
        with:
          preseed: preseed.cfg      # netboot install; or profile: profile.json (check, build the ISO, install it)
          # strict: "true"          # profile: refuse option values no passing install test covers
          # args: --uefi --timeout 30
```

On a failure the installer log, screenshot and serial logs are uploaded as an artifact. This repo's own `check`
workflow uses the action for its netboot self-check.

## MCP server

```sh
claude mcp add preseed-validator -- /path/to/debian-preseed-validator/bin/preseed-validator mcp
```

Stdio, standard library only. Tools: `default_profile`, `check_profile` (validation + install-tested coverage),
`generate_preseed` (profile -> preseed.cfg) and `test_preseed` (a real install in a VM on the machine running the
server: 5-40 minutes, needs QEMU/KVM; a generated preseed needs `iso`, an ISO built here). `test_preseed` takes
typed options only (`uefi`, `disk_bus`, `disks`, `no_network`, `dist`, `timeout`, `passphrase`, `tpm`): no free-form harness flags.
For long installs, raise the client's tool timeout (Claude Code: `MCP_TOOL_TIMEOUT`, in ms). An install
runs in the background of the server: other calls are still answered, and cancelling the call (or closing the
client) stops the VM.

Any MCP client with stdio servers works; tested with Claude Code and OpenCode (a 4-minute `test_preseed` install
included). OpenCode, `opencode.json`:

```json
{"mcp": {"preseed-validator": {"type": "local", "command": ["/path/to/bin/preseed-validator", "mcp"], "enabled": true}}}
```

## Testing a preseed in a VM

Any `preseed.cfg` (netboot installer, the file injected into its initrd) or an ISO built here:

```sh
tools/test-install.sh --preseed path/to/preseed.cfg   # Debian trixie netboot, --dist to change
tools/test-install.sh --iso out/amd64/debian-preseed-1.1.1-amd64.iso
```

The installer boots as from a USB stick: its own kernel and boot options, normal screen console (QEMU starts
the kernel directly, not through the firmware's boot loaders: only measured boot, the TPM's record, differs
from a real USB boot). No serial
console and no `priority=critical`, because both change which questions get asked (on a serial console
d-i only offers English). Only logging is added: the installer's syslog, with every debconf question,
is sent to the harness. Extra boot options are opt-in with `--boot-args`.

PASS means the install finished by itself and the installed disk answered with an SSH banner (or a
serial login prompt). On a timeout it prints the pending debconf question and the end of the installer log.
Netboot files are verified through Debian's signed `InRelease` (gpgv + `debian-archive-keyring`). A failed
install also leaves a screenshot of the installer (`screen.png`). Needs QEMU (KVM recommended), curl, cpio,
gzip, python3, gpgv, and bsdtar for `--iso`. Logs go to `out/test/`.

More options: `--uefi` (OVMF), `--disks N`, `--disk-bus virtio|sata|nvme`, `--media usb|cdrom`,
`--no-network` (install without a network card), `--tpm` / `--tpm-reset` (software TPM 2.0, see TPM2 unlock), `--serial-target` (login prompt on the serial port of the
installed system, for profiles without SSH), `--passphrase P` (encrypted disk: type P at the unlock prompt), and
`--iso X --preseed P`
(the ISO's own installer with another preseed, to test preseed-level options without a rebuild).
`--ssh USER --key FILE` logs in after the boot and checks what Ansible needs: passwordless sudo, python3.

## Test matrix and CI

```sh
tools/test-matrix.sh --iso BASE.iso --profile BASE.json [--ssh USER --key FILE] [-j 3]
```

Runs every case of `tests/matrix.tsv` (profile overrides + harness options) as a real install on the base ISO
and writes `out/matrix/<timestamp>/results.md`. `tools/ci-matrix.sh` does the whole proof in one command: base ISO
from `tests/base-profile.json`, every case, the example playbook, `tests/matrix-results.md`.

GitHub Actions: `check` (every push: tests + netboot self-check, BIOS and UEFI) and `matrix` (`tools/ci-matrix.sh`
weekly, by hand, and whenever Debian publishes a new trixie installer; commits the refreshed results). Only preseed-level options can vary per case: packages and files
added to the system come from the base ISO.

## Install-tested options

`tests/matrix-results.json` (written by `tools/ci-matrix.sh`, refreshed by CI) says which option values passed a
real install. The generator checks every profile against it: a value no passing case covers is a warning (an
error with `--strict`, or "Only install-tested options" in the web app), a value that failed is always an error.

What counts: language, partitioning (+ LVM or encrypted), TPM unlock, after installation, root account, user (none / with sudo /
without sudo), SSH on/off, SSH login, Ready for Ansible, automatic updates. Each value must have passed at least
once; independent options are not multiplied out. The matrix swaps only the preseed of a base ISO, so values the
ISO carries itself (SSH login, Ansible, automatic updates) count from the base profile that was installed. Two
bases cover both sides: Ansible-ready (`tests/base-profile.json`) and plain (`tests/base-profile-plain.json`).
Hostname, domain, time zone, keyboard, passwords and extra packages are not facets (extra packages are checked
by the ISO build itself).

```sh
python3 validator/generator.py --strict profile.json out/tree
```

## Ansible

The profile option "Ready for Ansible" adds python3, gives the user passwordless sudo, requires an SSH key
and writes `ansible-inventory.ini` into the generated tree. Ansible takes over after the install.

```sh
tools/test-install.sh --iso X.iso --ssh USER --key KEY --playbook site.yml
```

After the boot the harness runs the playbook (`hosts: all`) on the fresh VM twice: both runs must succeed
and the second must report `changed=0`, so the playbook is proven safe to re-run on a machine installed
from this preseed. `tests/playbooks/` has one playbook that must pass and one that must fail this check.
`tools/test-matrix.sh` passes `--playbook` to every case.

## Web app

```sh
bin/preseed-validator web          # -> http://localhost:8765; ISO builds from the browser need root or passwordless sudo
docker compose up -d               # or in a container, see compose.yaml
make check                         # syntax, tests
```

## License

GPL-3.0-or-later, see `LICENSE` and `NOTICE`.

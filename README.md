# debian-preseed-validator

Generate Debian 13 "trixie" installer preseeds from structured options, and prove they work by running a
fully unattended install in a VM. Only option combinations that passed a real install are offered.

Planned interfaces: a CLI (`profile.json` in, preseed + ISO out) and a thin MCP server on top of it.

## Status

Early. A web app and generator turn a profile into a preseed and build an unattended installer ISO;
a VM harness proves any preseed with a real install. The test matrix is not written yet.

| Part | Where |
|---|---|
| Profile validation | `validator/generator.py` (`validate`) |
| Preseed generation | `validator/generator.py` (`gen_preseed`) |
| ISO build (live-build in a throwaway `debian:trixie` container) | `validator/server.py`, `build/amd64/build-iso.sh` |
| Files added to the installed system | `rootfs/` (networkd DHCP, per-machine SSH host keys) |
| Tests | `validator/test_generator.py` |

## Roadmap

1. ~~VM test harness~~: `tools/test-install.sh` (any preseed via netboot, or a built ISO). Both modes
   pass on trixie with KVM; UEFI (OVMF) still to add.
2. Test matrix: disks (one/two, plain/LVM/crypto), BIOS/UEFI, disk types, locales, network/no network.
3. Generate only tested combinations.
4. Scheduled re-runs on every Debian point release.
5. CLI, then MCP server.

## Testing a preseed in a VM

Any `preseed.cfg` (netboot installer, the file injected into its initrd) or an ISO built here:

```sh
tools/test-install.sh --preseed path/to/preseed.cfg   # Debian trixie netboot, --dist to change
tools/test-install.sh --iso out/amd64/debian-preseed-0.1.0-amd64.iso
```

The installer boots exactly as from a USB stick: same boot options, normal screen console. No serial
console and no `priority=critical`, because both change which questions get asked (on a serial console
d-i only offers English). Only logging is added: the installer's syslog, with every debconf question,
is sent to the harness. Extra boot options are opt-in with `--boot-args`.

PASS means the install finished by itself and the installed disk answered with an SSH banner (or a
serial login prompt). On a timeout it prints the pending debconf question and the end of the installer log.
Needs QEMU (KVM recommended), curl, cpio, gzip, python3, and bsdtar for `--iso`. Logs go to `out/test/`.

## Running the current web app

```sh
sudo python3 validator/server.py   # -> http://localhost:8765
make check                         # syntax, tests
```

## License

GPL-3.0-or-later, see `LICENSE` and `NOTICE`.

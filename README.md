# debian-preseed-validator

Generate Debian 13 "trixie" installer preseeds from structured options, and prove they work by running a
fully unattended install in a VM. Only option combinations that passed a real install are offered.

Planned interfaces: a CLI (`profile.json` in, preseed + ISO out) and a thin MCP server on top of it.

## Status

Early. A web app and generator turn a profile into a preseed and build an unattended installer ISO;
the VM validation is not written yet.

| Part | Where |
|---|---|
| Profile validation | `validator/generator.py` (`validate`) |
| Preseed generation | `validator/generator.py` (`gen_preseed`) |
| ISO build (live-build in a throwaway `debian:trixie` container) | `validator/server.py`, `build/amd64/build-iso.sh` |
| Files added to the installed system | `rootfs/` (networkd DHCP, per-machine SSH host keys) |
| Tests | `validator/test_generator.py` |

## Roadmap

1. VM test harness: QEMU/KVM + netboot initrd with the preseed injected, `DEBCONF_DEBUG=5` on a serial
   console, pass = install powers off and the installed system boots; fail = timeout + the unanswered question.
2. Test matrix: disks (one/two, plain/LVM/crypto), BIOS/UEFI, disk types, locales, network/no network.
3. Generate only tested combinations.
4. Scheduled re-runs on every Debian point release.
5. CLI, then MCP server.

## Running the current web app

```sh
sudo python3 validator/server.py   # -> http://localhost:8765
make check                         # syntax, tests
```

## License

GPL-3.0-or-later, see `LICENSE` and `NOTICE`.

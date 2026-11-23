# debian-preseed-validator

Generate Debian 13 "trixie" installer preseeds from structured options, and prove they work by running a
fully unattended install in a VM. Only option combinations that passed a real install are offered.

Planned interfaces: a CLI (`profile.json` in, preseed + ISO out) and a thin MCP server on top of it.

## Status

Early. The code is an import of an existing image builder and still carries its home-server stack
(`stack/`, `extras/`, `rootfs/`, app catalog), which will be removed. What stays:

| Part | Where |
|---|---|
| Profile validation | `validator/generator.py` (`validate`) |
| Preseed generation | `validator/generator.py` (`gen_preseed`) |
| ISO build (live-build in a throwaway `debian:trixie` container) | `validator/server.py`, `build/` |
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
make check                         # syntax, overlay dry run, tests
```

## License

GPL-3.0-or-later, see `LICENSE` and `NOTICE`.

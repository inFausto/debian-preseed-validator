# Test matrix results

Run 2026-12-14 by `tools/ci-matrix.sh` on ip-10-0-137-1, Debian 13 trixie installer
`cf5f674acf58a239e6273527cf61aa863e31e5444b048ae6a9ba3dc69a15c4c1` (sha256 of its SHA256SUMS). Each case = generated preseed injected into the base ISO's
installer, ISO attached as a USB stick unless `--media cdrom`. Machine-readable: `matrix-results.json`.

## Ansible-ready base (`tests/base-profile.json`, `tests/matrix.tsv`)

User `tester`, SSH with keys only; `tests/playbooks/example.yml` run twice, the second with changed=0.

| case | options | result | install | detail |
|---|---|---|---|---|
| bios | — | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| uefi | --uefi | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| sata | --disk-bus sata | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| nvme-uefi | --uefi --disk-bus nvme | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| part-home | — | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| part-multi-uefi | --uefi | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| two-disks | --disks 2 | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| lock-root | — | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| en-us-reboot | — | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| de-uefi | --uefi | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| bios-cdrom | --media cdrom | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| lvm | — | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| lvm-multi-uefi | --uefi --disk-bus nvme | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| offline | --no-network | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| ssh-off | --serial-target --no-ansible | PASS | ~3 min | login prompt on the serial console |
| offline-uefi | --no-network --uefi | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| lvm-home | — | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |

## Plain base (`tests/base-profile-plain.json`, `tests/matrix-plain.tsv`)

Default profile: root only, no Ansible, automatic updates. Checked by the SSH banner.

| case | options | result | install | detail |
|---|---|---|---|---|
| plain-bios | — | PASS | ~3 min | SSH banner on port 22 |
| plain-uefi | --uefi | PASS | ~3 min | SSH banner on port 22 |
| user-no-sudo | — | PASS | ~3 min | SSH banner on port 22 |
| fr | — | PASS | ~3 min | SSH banner on port 22 |
| es-uefi | --uefi | PASS | ~3 min | SSH banner on port 22 |
| pt | — | PASS | ~3 min | SSH banner on port 22 |
| pt-br | — | PASS | ~3 min | SSH banner on port 22 |
| nl-uefi | --uefi | PASS | ~3 min | SSH banner on port 22 |
| pl | — | PASS | ~3 min | SSH banner on port 22 |
| en-gb | — | PASS | ~3 min | SSH banner on port 22 |
| crypt | --passphrase test-passphrase | PASS | ~4 min | login prompt on the serial console |
| crypt-home-uefi | --uefi --passphrase test-passphrase | PASS | ~4 min | SSH banner on port 22 |
| crypt-multi-nvme | --disk-bus nvme --passphrase test-passphrase | PASS | ~4 min | login prompt on the serial console |
| tpm-uefi | --uefi --tpm --passphrase test-passphrase | PASS | ~4 min | login prompt on the serial console |
| tpm-fallback-uefi | --uefi --tpm --tpm-reset --passphrase test-passphrase | PASS | ~4 min | login prompt on the serial console |

# Test matrix results

Run 2026-11-23 by `tools/ci-matrix.sh` on runnervmeozm8, Debian 13 trixie installer
`cf5f674acf58a239e6273527cf61aa863e31e5444b048ae6a9ba3dc69a15c4c1` (sha256 of its SHA256SUMS).
Base ISO from `tests/base-profile.json` (Ansible-ready, user `tester`, key login); each case of
`tests/matrix.tsv` = generated preseed injected into the ISO's installer, ISO attached as a USB stick
unless `--media cdrom`, then `tests/playbooks/example.yml` run twice (the second with changed=0).

| case | options | result | install | detail |
|---|---|---|---|---|
| bios | — | PASS | ~5 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| uefi | --uefi | PASS | ~6 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| sata | --disk-bus sata | PASS | ~6 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| nvme-uefi | --uefi --disk-bus nvme | PASS | ~5 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| part-home | — | PASS | ~5 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| part-multi-uefi | --uefi | PASS | ~6 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| two-disks | --disks 2 | PASS | ~5 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| lock-root | — | PASS | ~5 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| en-us-reboot | — | PASS | ~5 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| de-uefi | --uefi | PASS | ~5 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| bios-cdrom | --media cdrom | PASS | ~5 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| lvm | — | PASS | ~5 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| lvm-multi-uefi | --uefi --disk-bus nvme | PASS | ~6 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| offline | --no-network | PASS | ~6 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |
| ssh-off | --serial-target --no-ansible | PASS | ~5 min | login prompt on the serial console |
| offline-uefi | --no-network --uefi | PASS | ~5 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5; ok=4 changed=0 unreachable=0 failed=0 skipped=0 rescued=0 ignored=0 |

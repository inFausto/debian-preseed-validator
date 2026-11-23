# Test matrix results

Run 2026-11-23 on arci (KVM), Debian 13 trixie, `tools/test-matrix.sh` with `tests/matrix.tsv`.
Base ISO: Ansible-ready profile (user `tester`, key login); each case = generated preseed injected
into the ISO's installer, ISO attached as a USB stick unless `--media cdrom`.

| case | options | result | install | detail |
|---|---|---|---|---|
| bios | — | PASS | ~2 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5  |
| uefi | --uefi | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5  |
| sata | --disk-bus sata | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5  |
| nvme-uefi | --uefi --disk-bus nvme | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5  |
| part-home | — | PASS | ~2 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5  |
| part-multi-uefi | --uefi | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5  |
| two-disks | --disks 2 | PASS | ~2 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5  |
| lock-root | — | PASS | ~2 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5  |
| en-us-reboot | — | PASS | ~2 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5  |
| de-uefi | --uefi | PASS | ~3 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5  |
| bios-cdrom | --media cdrom | PASS | ~2 min | SSH banner on port 22; ssh tester with the key, sudo ok python 3.13.5  |

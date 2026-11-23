# Test matrix results

Run 2026-11-23 on arci (KVM), Debian 13 trixie, `tools/test-matrix.sh` with `tests/matrix.tsv` and
`--playbook tests/playbooks/example.yml` (run twice, the second with changed=0). Base ISO: Ansible-ready profile
(user `tester`, key login); each case = generated preseed injected into the ISO's installer, ISO attached
as a USB stick unless `--media cdrom`.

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

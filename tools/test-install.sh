#!/bin/bash
# =============================================================================
# test-install.sh — prove a preseed by running the real installer in a VM.
#
#   tools/test-install.sh --preseed FILE [opts]   any preseed.cfg: Debian netboot installer,
#                                                 FILE injected into its initrd (/preseed.cfg)
#   tools/test-install.sh --iso FILE [opts]       an ISO with the preseed inside (make iso-amd64):
#                                                 its own installer kernel/initrd + the ISO as cdrom
#   tools/test-install.sh --iso FILE --preseed P  the ISO's installer with preseed P instead of its own
#                                                 (test preseed-level options without rebuilding the ISO)
# opts:
#   --dist NAME        netboot release (default trixie)
#   --timeout MIN      install timeout (default 40; x4 without KVM)
#   --disk GB          virtual disk size (default 20)
#   --uefi             boot with UEFI firmware (OVMF) instead of BIOS
#   --media usb|cdrom  how the ISO is attached (default usb: a stick, which is also a disk for d-i)
#   --disks N          number of virtual disks (default 1)
#   --disk-bus BUS     virtio (default, /dev/vda), sata (/dev/sda) or nvme (/dev/nvme0n1)
#   --ssh USER --key FILE  after the boot: log in with the key and check what Ansible needs
#                      (passwordless sudo, python3); also makes a missing SSH banner a failure
#   --playbook FILE    with --ssh/--key: run an Ansible playbook (hosts: all) on the fresh VM, twice:
#                      both runs must succeed and the second must report changed=0 (safe to re-run)
#   --no-network       install without a network card (the 1st boot has one again); no installer
#                      log then: a failure is shown by the screenshot only
#   --serial-target    give the INSTALLED system a serial console, so a system without SSH can be checked
#                      by its login prompt: appends "debian-installer/add-kernel-opts" to the preseed (any
#                      console=ttyS on the installer's own command line moves d-i to serial = English only)
#   --passphrase P     encrypted disk: at the 1st boot, type P at the unlock prompt. Implies --serial-target
#                      (the prompt goes to the serial console, where the harness can answer it)
#   --tpm              give the VM a TPM 2.0 (swtpm), kept from the install to the last boot. With --passphrase:
#                      a 2nd boot follows, which must unlock by itself (install.tpm_unlock binds at the 1st boot)
#   --tpm-reset        with --tpm --passphrase: a new TPM for the 2nd boot, where the passphrase must still work
#   --boot-args "..."  extra installer boot options (e.g. "auto=true priority=critical")
#   --keep             keep the disk image after a pass
#
# The installer boots as from a USB stick (same boot options, normal screen console; QEMU starts its kernel
# directly, so only measured boot, the TPM's record, differs from a real USB boot):
# a serial console or a lower debconf priority would change which questions are asked
# (on a serial console d-i only offers English). Only logging is added: the installer's
# syslog is sent to the harness (log_host/log_port), with every debconf question (DEBCONF_DEBUG=5).
#
# PASS = the install ends by itself (power off or reboot) AND the installed disk answers with
#        an SSH banner (or a login prompt, if the installed system has a serial console).
# FAIL = timeout/crash: the pending debconf question, the end of the installer log and a
#        screenshot of the installer (screen.png in the work dir).
# Exit: 0 pass, 1 install failed, 2 installed system did not boot (or no SSH login),
#       3 usage/missing tools, 4 playbook failed or not idempotent.
# Work dir: out/test/<timestamp>/ (serial logs, disk), printed at the end.
# Needs: qemu-system-x86_64 qemu-img curl cpio gzip sha256sum python3; netboot: gpgv + debian-archive-keyring;
#        bsdtar for --iso; OVMF for --uefi;
#        /dev/kvm recommended.
# =============================================================================
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"

PRESEED= ISO= DIST=trixie TIMEOUT=40 DISK=20 KEEP=0 USER_ARGS= UEFI=0 DISKS=1 BUS=virtio SSH_USER= SSH_KEY= MEDIA=usb PLAYBOOK= NONET=0 SERIAL_TARGET=0 PASSPHRASE= TPM=0 TPM_RESET=0
while [ $# -gt 0 ]; do
    case "$1" in
        --preseed) PRESEED=$(realpath "$2"); shift ;;
        --iso) ISO=$(realpath "$2"); shift ;;
        --dist) DIST=$2; shift ;;
        --timeout) TIMEOUT=$2; shift ;;
        --disk) DISK=$2; shift ;;
        --boot-args) USER_ARGS=$2; shift ;;
        --keep) KEEP=1 ;;
        --uefi) UEFI=1 ;;
        --no-network) NONET=1 ;;
        --tpm) TPM=1 ;;
        --tpm-reset) TPM_RESET=1 ;;
        --serial-target) SERIAL_TARGET=1 ;;
        --passphrase) PASSPHRASE=$2; SERIAL_TARGET=1; shift ;;
        --media) MEDIA=$2; shift ;;
        --ssh) SSH_USER=$2; shift ;;
        --playbook) PLAYBOOK=$(realpath "$2"); shift ;;
        --key) SSH_KEY=$(realpath "$2"); shift ;;
        --disks) DISKS=$2; shift ;;
        --disk-bus) BUS=$2; shift ;;
        *) sed -n '2,/^# ====/p' "$0" | sed 's/^# \{0,1\}//'; exit 3 ;;
    esac
    shift
done
[ -n "$PRESEED$ISO" ] || { echo "ERROR: give --preseed FILE and/or --iso FILE"; exit 3; }
for f in $PRESEED $ISO; do [ -f "$f" ] || { echo "ERROR: $f not found"; exit 3; }; done
[[ "$TIMEOUT" =~ ^[0-9]+$ && "$DISK" =~ ^[0-9]+$ && "$DIST" =~ ^[a-z]+$ && "$DISKS" =~ ^[1-4]$ ]] \
    || { echo "ERROR: bad --timeout/--disk/--dist/--disks (1-4)"; exit 3; }
[ -z "$SSH_USER$SSH_KEY" ] || { [[ "$SSH_USER" =~ ^[a-z_][a-z0-9_-]*$ ]] && [ -f "$SSH_KEY" ]; } \
    || { echo "ERROR: --ssh USER and --key FILE go together"; exit 3; }
if [ -n "$PLAYBOOK" ]; then
    [ -f "$PLAYBOOK" ] && [ -n "$SSH_USER" ] || { echo "ERROR: --playbook needs an existing file and --ssh/--key"; exit 3; }
    command -v ansible-playbook >/dev/null || { echo "ERROR: ansible-playbook missing (ansible-core)"; exit 3; }
fi
case "$MEDIA" in usb|cdrom) ;; *) echo "ERROR: --media usb or cdrom"; exit 3 ;; esac
case "$BUS" in virtio|sata|nvme) ;; *) echo "ERROR: --disk-bus virtio, sata or nvme"; exit 3 ;; esac
OVMF_CODE= OVMF_VARS=
if [ "$UEFI" = 1 ]; then
    # Arch (edk2-ovmf), Debian/Ubuntu (ovmf), Fedora (edk2-ovmf)
    for pair in /usr/share/edk2/x64/OVMF_CODE.4m.fd:/usr/share/edk2/x64/OVMF_VARS.4m.fd \
                /usr/share/OVMF/OVMF_CODE_4M.fd:/usr/share/OVMF/OVMF_VARS_4M.fd \
                /usr/share/OVMF/OVMF_CODE.fd:/usr/share/OVMF/OVMF_VARS.fd \
                /usr/share/edk2/ovmf/OVMF_CODE.fd:/usr/share/edk2/ovmf/OVMF_VARS.fd; do
        if [ -f "${pair%%:*}" ] && [ -f "${pair#*:}" ]; then OVMF_CODE=${pair%%:*} OVMF_VARS=${pair#*:}; break; fi
    done
    [ -n "$OVMF_CODE" ] || { echo "ERROR: --uefi needs OVMF firmware (package edk2-ovmf or ovmf)"; exit 3; }
fi
need="qemu-system-x86_64 qemu-img curl cpio gzip sha256sum python3"
[ -z "$ISO" ] && need="$need gpgv"
[ -n "$ISO" ] && need="$need bsdtar"
[ "$TPM" = 1 ] && need="$need swtpm"
for c in $need; do command -v "$c" >/dev/null || { echo "ERROR: $c missing"; exit 3; }; done

W="$REPO/out/test/$(date +%Y%m%d-%H%M%S)-$$"
mkdir -p "$W"
ACCEL=(-accel kvm -cpu host)
if [ ! -w /dev/kvm ]; then
    echo "warning: no /dev/kvm: software emulation, very slow (timeout x4)"
    ACCEL=(-accel tcg); TIMEOUT=$((TIMEOUT * 4))
fi
# installer syslog -> UDP on the host (10.0.2.2 = host loopback under QEMU user networking)
LOGPORT=$(( 20000 + RANDOM % 20000 ))
LOG_ARGS="log_host=10.0.2.2 log_port=$LOGPORT DEBCONF_DEBUG=5"

# -----------------------------------------------------------------------------
# 1. Installer kernel + initrd (+ kernel command line)
# -----------------------------------------------------------------------------
EXTRA=()
if [ -z "$ISO" ]; then
    C="${XDG_CACHE_HOME:-$HOME/.cache}/debian-preseed-validator/netboot-$DIST"
    U="https://deb.debian.org/debian/dists/$DIST/main/installer-amd64/current/images"
    mkdir -p "$C"
    # trust chain: InRelease (signed by the Debian archive keys) -> SHA256SUMS -> linux, initrd.gz
    KEYRING=
    for k in /usr/share/keyrings/debian-archive-keyring.pgp /usr/share/keyrings/debian-archive-keyring.gpg; do
        [ -f "$k" ] && { KEYRING=$k; break; }
    done
    [ -n "$KEYRING" ] || { echo "ERROR: Debian archive keyring missing (package debian-archive-keyring)"; exit 3; }
    curl -fsSL "https://deb.debian.org/debian/dists/$DIST/InRelease" -o "$C/InRelease"
    # like apt: at least one good signature by a trusted key and no bad one. InRelease is signed by
    # several archive keys; an older keyring may lack the newest, and then gpgv alone exits non-zero
    rm -f "$C/Release"
    gpgv --status-fd 3 --keyring "$KEYRING" --output "$C/Release" "$C/InRelease" 3> "$C/gpgv.status" 2> "$C/gpgv.log" || true
    if ! grep -q '^\[GNUPG:\] GOODSIG ' "$C/gpgv.status" || grep -q '^\[GNUPG:\] BADSIG ' "$C/gpgv.status" \
        || [ ! -s "$C/Release" ]; then
        echo "ERROR: InRelease signature check failed:"; cat "$C/gpgv.log"; exit 3
    fi
    rsum=$(awk '/^SHA256:/ {f = 1; next} /^[^ ]/ {f = 0}
                f && $3 == "main/installer-amd64/current/images/SHA256SUMS" {print $1}' "$C/Release")
    [ -n "$rsum" ] || { echo "ERROR: installer SHA256SUMS not listed in the $DIST Release file"; exit 3; }
    curl -fsSL "$U/SHA256SUMS" -o "$C/SHA256SUMS.new"
    echo "$rsum  $C/SHA256SUMS.new" | sha256sum -c --quiet \
        || { echo "ERROR: SHA256SUMS does not match the signed Release file"; exit 3; }
    for f in linux initrd.gz; do
        sum=$(awk -v p="./netboot/debian-installer/amd64/$f" '$2 == p {print $1}' "$C/SHA256SUMS.new")
        [ -n "$sum" ] || { echo "ERROR: $f not in SHA256SUMS"; exit 3; }
        if ! echo "$sum  $C/$f" | sha256sum -c --quiet >/dev/null 2>&1; then
            echo "downloading netboot $f ($DIST)"
            curl -fsSL "$U/netboot/debian-installer/amd64/$f" -o "$C/$f"
            echo "$sum  $C/$f" | sha256sum -c --quiet || { echo "ERROR: checksum mismatch for $f"; exit 3; }
        fi
    done
    mv -f "$C/SHA256SUMS.new" "$C/SHA256SUMS"
    KERNEL="$C/linux"
    INITRD="$C/initrd.gz"
    APPEND="vga=788 $USER_ARGS $LOG_ARGS --- quiet"     # Debian netboot's default entry + logging
else
    # live-build ISO: installer in install/, boot entry "installstart" in isolinux/install.cfg
    mkdir -p "$W/iso"
    bsdtar -xf "$ISO" -C "$W/iso" install/vmlinuz install/initrd.gz isolinux/install.cfg \
        || { echo "ERROR: install/vmlinuz, install/initrd.gz or isolinux/install.cfg not in the ISO"; exit 3; }
    KERNEL="$W/iso/install/vmlinuz" INITRD="$W/iso/install/initrd.gz"
    # the ISO's own default boot options (what a USB boot gets); logging goes before "---"
    orig=$(awk '/^label installstart/{f=1} f && $1=="append"{$1=""; print; exit}' "$W/iso/isolinux/install.cfg")
    [ -n "$orig" ] || { echo "ERROR: no append line for label installstart in isolinux/install.cfg"; exit 3; }
    case "$orig" in
        *" --- "*) APPEND="${orig%% --- *} $USER_ARGS $LOG_ARGS --- ${orig#* --- }" ;;
        *) APPEND="$orig $USER_ARGS $LOG_ARGS" ;;
    esac
    if [ "$MEDIA" = cdrom ]; then EXTRA=(-cdrom "$ISO")
    else EXTRA=(-drive "if=none,id=stick,format=raw,readonly=on,file=$ISO" -device qemu-xhci -device usb-storage,drive=stick,removable=on)
    fi
fi
if [ "$SERIAL_TARGET" = 1 ] && [ -z "$PRESEED" ]; then
    # the ISO's own preseed, to append to it below
    zcat "$INITRD" | (cd "$W" && cpio -i --quiet --to-stdout preseed.cfg) > "$W/iso-preseed.cfg" \
        && [ -s "$W/iso-preseed.cfg" ] || { echo "ERROR: no /preseed.cfg in the ISO's installer"; exit 3; }
    PRESEED="$W/iso-preseed.cfg"
fi
if [ -n "$PRESEED" ]; then
    # syntax first: cheap, catches malformed lines (format only, not the questions)
    if command -v debconf-set-selections >/dev/null; then
        debconf-set-selections -c "$PRESEED" || { echo "FAIL: debconf-set-selections -c"; exit 1; }
    fi
    # initrd preseeding: d-i loads /preseed.cfg from the initrd by itself. The kernel unpacks
    # concatenated cpio archives in order, so an appended /preseed.cfg replaces the ISO's own
    cat "$INITRD" > "$W/initrd.gz"            # not cp: files extracted from an ISO are read-only
    mkdir -p "$W/inject" && cp "$PRESEED" "$W/inject/preseed.cfg"
    if [ "$SERIAL_TARGET" = 1 ]; then
        printf '\n# added by test-install.sh --serial-target: login prompt on the serial port\n%s\n' \
            "d-i debian-installer/add-kernel-opts string console=tty0 console=ttyS0,115200n8" >> "$W/inject/preseed.cfg"
    fi
    (cd "$W/inject" && echo preseed.cfg | cpio -H newc -o --quiet | gzip) >> "$W/initrd.gz"
    INITRD="$W/initrd.gz"
fi

# -----------------------------------------------------------------------------
# 2. Unattended install
# -----------------------------------------------------------------------------
VM=(qemu-system-x86_64 "${ACCEL[@]}" -m 2048 -smp 2 -display none -no-reboot)
if [ "$TPM" = 1 ]; then
    # TPM state in the work dir, kept from the install to the 1st boot; socket in a short dir (108 bytes)
    TPMS=$(mktemp -d /tmp/pv-tpm.XXXXXX)
    mkdir -p "$W/tpm"
    VM+=(-chardev "socket,id=chrtpm,path=$TPMS/sock" -tpmdev emulator,id=tpm0,chardev=chrtpm -device tpm-tis,tpmdev=tpm0)
fi
tpm_clean() { [ "$TPM" = 0 ] || { pkill -f "$TPMS/sock" 2>/dev/null || true; rm -rf "$TPMS"; }; }   # also on failures
tpm_up() {   # one swtpm per VM run: --terminate ends it with QEMU
    [ "$TPM" = 1 ] || return 0
    rm -f "$TPMS/sock"
    swtpm socket --tpm2 --tpmstate "dir=$W/tpm" --ctrl "type=unixio,path=$TPMS/sock" --terminate --daemon
    for _ in $(seq 1 50); do [ -S "$TPMS/sock" ] && return 0; sleep 0.1; done
    echo "ERROR: swtpm did not start"; exit 3
}
[ "$BUS" = sata ] && VM+=(-device ahci,id=ahci)
for i in $(seq 1 "$DISKS"); do
    qemu-img create -q -f qcow2 "$W/disk$i.qcow2" "${DISK}G"
    case "$BUS" in
        virtio) VM+=(-drive "file=$W/disk$i.qcow2,if=virtio,format=qcow2") ;;
        sata) VM+=(-drive "id=d$i,file=$W/disk$i.qcow2,if=none,format=qcow2" -device "ide-hd,drive=d$i,bus=ahci.$((i - 1))") ;;
        nvme) VM+=(-drive "id=d$i,file=$W/disk$i.qcow2,if=none,format=qcow2" -device "nvme,serial=disk$i,drive=d$i") ;;
    esac
done
if [ "$UEFI" = 1 ]; then
    cp "$OVMF_VARS" "$W/efivars.fd"          # the installer's boot entry lives here, kept for the 1st boot
    VM+=(-drive "if=pflash,format=raw,readonly=on,file=$OVMF_CODE" -drive "if=pflash,format=raw,file=$W/efivars.fd")
fi
what="${ISO:-netboot $DIST}${PRESEED:+ + $PRESEED}"
echo "install: $what ($([ "$UEFI" = 1 ] && echo UEFI || echo BIOS), $DISKS x $BUS disk${ISO:+, ISO as $MEDIA}$([ "$NONET" = 1 ] && echo ", no network")) (timeout ${TIMEOUT} min)"
echo "  boot options: $APPEND"
echo "  follow it: tail -f $W/installer.log"
python3 -c '
import socket, sys
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", int(sys.argv[1])))
with open(sys.argv[2], "ab", 0) as f:
    while True:
        f.write(s.recv(65535).rstrip(b"\n") + b"\n")
' "$LOGPORT" "$W/installer.log" &
LPID=$!
NIC=(-nic user,model=virtio-net-pci)
[ "$NONET" = 1 ] && NIC=(-nic none)
# unix socket paths max 108 bytes: a short dir, not the work dir (deep paths on CI runners)
MON=$(mktemp -d /tmp/pv-mon.XXXXXX)
start=$(date +%s)
tpm_up
"${VM[@]}" "${EXTRA[@]}" "${NIC[@]}" -monitor "unix:$MON/sock,server,nowait" \
    -serial "file:$W/serial-install.log" -kernel "$KERNEL" -initrd "$INITRD" -append "$APPEND" \
    2>"$W/qemu-install.err" &
IPID=$!
trap 'kill $LPID $IPID 2>/dev/null || true; rm -rf "$MON"; tpm_clean' EXIT
rc=0
while kill -0 $IPID 2>/dev/null; do
    if [ "$(date +%s)" -ge $((start + TIMEOUT * 60)) ]; then
        # screenshot of the stuck installer (QEMU monitor screendump, PPM -> PNG with the stdlib)
        python3 - "$W" "$MON/sock" <<'PY' || echo "(no screenshot: QEMU monitor not answering)"
import socket, struct, sys, time, zlib, os
w = sys.argv[1]
s = socket.socket(socket.AF_UNIX); s.settimeout(10); s.connect(sys.argv[2])
time.sleep(0.5); s.recv(65536)
s.sendall(("screendump %s/screen.ppm\n" % w).encode()); time.sleep(2)
d = open(w + "/screen.ppm", "rb").read()
_, size, _, px = d.split(b"\n", 3)
x, y = map(int, size.split())
raw = b"".join(b"\0" + px[r * x * 3:(r + 1) * x * 3] for r in range(y))
c = lambda t, b: struct.pack(">I", len(b)) + t + b + struct.pack(">I", zlib.crc32(t + b) & 0xffffffff)
open(w + "/screen.png", "wb").write(b"\x89PNG\r\n\x1a\n" + c(b"IHDR", struct.pack(">IIBBBBB", x, y, 8, 2, 0, 0, 0))
                                   + c(b"IDAT", zlib.compress(raw)) + c(b"IEND", b""))
os.remove(w + "/screen.ppm")
PY
        kill $IPID 2>/dev/null || true
        rc=124
        break
    fi
    sleep 5
done
[ "$rc" = 124 ] || wait $IPID || rc=$?
wait $IPID 2>/dev/null || true
mins=$(( ($(date +%s) - start + 59) / 60 ))
if [ "$rc" != 0 ]; then
    if [ "$rc" = 124 ]; then echo "FAIL: install did not finish in ${TIMEOUT} min"
    else echo "FAIL: qemu exited with $rc"; cat "$W/qemu-install.err"; fi
    [ -f "$W/screen.png" ] && echo "screenshot of the installer: $W/screen.png"
    # debconf protocol in the syslog: "<-- INPUT high localechooser/languagelist" then "<-- GO"
    q=$(grep -ao 'INPUT [a-z]* [^ ]*' "$W/installer.log" | tail -1 | awk '{print $3 " (priority " $2 ")"}')
    echo "pending question: ${q:-none seen (no installer log: no network, or it never came up)}"
    echo "---- last lines of the installer log ----"
    grep -av 'debconf (developer)' "$W/installer.log" | tail -12
    echo "work dir: $W"
    exit 1
fi
kill $LPID 2>/dev/null || true
rm -rf "$MON"
trap - EXIT
echo "install ok: ended by itself after ~${mins} min"

# -----------------------------------------------------------------------------
# 3. First boot of the installed disk: login prompt on the serial console, or SSH banner
# -----------------------------------------------------------------------------
PORT=$(( 20000 + RANDOM % 20000 ))
boot() {   # LOG: start the installed disk, serial console into LOG; with PASSPHRASE also a socket to answer on
    SERIAL=(-serial "file:$1")
    if [ -n "$PASSPHRASE" ]; then
        MON=$(mktemp -d /tmp/pv-mon.XXXXXX)
        SERIAL=(-chardev "socket,id=s0,path=$MON/serial,server=on,wait=off,logfile=$1" -serial chardev:s0)
    fi
    tpm_up
    "${VM[@]}" -monitor none -nic "user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:$PORT-:22" \
        "${SERIAL[@]}" 2>/dev/null &
    QPID=$!
    trap 'kill $QPID 2>/dev/null || true; [ -z "$PASSPHRASE" ] || rm -rf "$MON"; tpm_clean' EXIT
}
type_passphrase() {   # cryptsetup's prompt "Please unlock disk vda5_crypt:" on the serial socket; P via the environment
    PV_PASSPHRASE=$PASSPHRASE python3 - "$MON/serial" <<'PY' &
import os, socket, sys, time
for _ in range(50):
    try:
        s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); break
    except OSError:
        time.sleep(0.2)
buf, end = b"", time.time() + 300
s.settimeout(5)
while time.time() < end and b"unlock disk" not in buf.lower():
    try:
        buf = (buf + s.recv(4096))[-4096:]
    except socket.timeout:
        pass
s.sendall(os.environ["PV_PASSPHRASE"].encode() + b"\n")
time.sleep(2)
PY
}
wait_boot() {   # LOG: sets how= once the system answers (SSH banner, or a serial login prompt without --ssh)
    how=
    for _ in $(seq 1 100); do                      # ~5 min
        sleep 3
        kill -0 $QPID 2>/dev/null || break
        if [ -z "$SSH_USER" ] && grep -aq 'login:' "$1" 2>/dev/null; then
            how="login prompt on the serial console"; break
        fi
        banner=$(timeout 3 bash -c "exec 3<>/dev/tcp/127.0.0.1/$PORT && head -c 7 <&3" 2>/dev/null || true)
        if [ "$banner" = "SSH-2.0" ]; then how="SSH banner on port 22"; break; fi
    done
}
boot "$W/serial-boot.log"
[ -z "$PASSPHRASE" ] || type_passphrase
wait_boot "$W/serial-boot.log"
ansible=
if [ -n "$how" ] && [ -n "$SSH_USER" ]; then
    # throwaway VM: its host key is new on every run, so it is not checked or remembered
    ansible=$(ssh -n -q -i "$SSH_KEY" -p "$PORT" -o BatchMode=yes -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 "$SSH_USER@127.0.0.1" \
        'sudo -n true && echo "sudo ok" && python3 -c "import sys; print(\"python\", sys.version.split()[0])"' 2>&1 \
        | tr '\n' ' ') || ansible="FAILED: $ansible"
fi
if [ -n "$SSH_USER" ] && [[ -z "$ansible" || "$ansible" == FAILED* ]]; then
    echo "FAIL: ssh $SSH_USER with the key: ${ansible:-no SSH banner}"
    echo "work dir: $W"
    exit 2
fi
if [ -z "$how" ]; then
    echo "FAIL: no SSH banner (or serial login prompt) in ~5 min: did the system boot, is openssh-server installed?"
    echo "---- last lines of the boot serial console ----"
    tr -d '\r' < "$W/serial-boot.log" | grep -av '^[[:space:]]*$' | tail -15
    echo "work dir: $W"
    exit 2
fi
echo "boot ok: $how"
[ -z "$ansible" ] || echo "ansible ok: ssh $SSH_USER with the key, $ansible"

if [ "$TPM" = 1 ] && [ -n "$PASSPHRASE" ]; then
    # 2nd boot: the 1st one bound an install.tpm_unlock disk to the TPM (preseed-tpm-bind.service, before SSH).
    # It must unlock by itself; with --tpm-reset (a new TPM) the passphrase must still work
    kill $QPID 2>/dev/null || true; wait $QPID 2>/dev/null || true; rm -rf "$MON"
    [ "$TPM_RESET" = 1 ] && rm -rf "$W/tpm" && mkdir "$W/tpm"
    boot "$W/serial-boot2.log"
    [ "$TPM_RESET" = 0 ] || type_passphrase
    wait_boot "$W/serial-boot2.log"
    if [ -z "$how" ]; then
        echo "FAIL: 2nd boot did not come up$([ "$TPM_RESET" = 0 ] && echo " without the passphrase (TPM unlock)")"
        echo "---- last lines of the 2nd boot serial console ----"
        tr -d '\r' < "$W/serial-boot2.log" | grep -av '^[[:space:]]*$' | tail -15
        echo "work dir: $W"
        exit 2
    fi
    echo "tpm ok: 2nd boot $([ "$TPM_RESET" = 0 ] && echo "unlocked by the TPM" || echo "with a new TPM: passphrase fallback"), $how"
fi

# -----------------------------------------------------------------------------
# 4. Playbook, twice: the second run must change nothing
# -----------------------------------------------------------------------------
if [ -n "$PLAYBOOK" ]; then
    for run in 1 2; do
        rc=0
        ANSIBLE_HOST_KEY_CHECKING=False ANSIBLE_NOCOLOR=1 ANSIBLE_RETRY_FILES_ENABLED=False \
        ansible-playbook -i 127.0.0.1, -u "$SSH_USER" --private-key "$SSH_KEY" \
            -e "ansible_port=$PORT ansible_python_interpreter=/usr/bin/python3" \
            --ssh-common-args "-o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null" \
            "$PLAYBOOK" < /dev/null > "$W/playbook-$run.log" 2>&1 || rc=$?
        recap=$(grep -A1 '^PLAY RECAP' "$W/playbook-$run.log" | tail -1 | sed 's/^127\.0\.0\.1 *: *//')
        if [ "$rc" != 0 ]; then
            echo "FAIL: playbook run $run exited with $rc ($recap)"
            echo "---- last lines of $W/playbook-$run.log ----"
            grep -v '^[[:space:]]*$' "$W/playbook-$run.log" | tail -15
            echo "work dir: $W"
            exit 4
        fi
        echo "playbook run $run ok: $recap"
    done
    if ! grep -A1 '^PLAY RECAP' "$W/playbook-2.log" | grep -q ' changed=0 '; then
        echo "FAIL: playbook not idempotent: the second run changed something. Tasks reported changed:"
        grep -B1 '^changed:' "$W/playbook-2.log" | grep '^TASK' | sed 's/^TASK \[\(.*\)\] \**$/  \1/'
        echo "work dir: $W"
        exit 4
    fi
fi
kill $QPID 2>/dev/null || true
wait $QPID 2>/dev/null || true
trap - EXIT
[ "$KEEP" = 1 ] || rm -f "$W"/disk*.qcow2
tpm_clean
echo "PASS  (work dir: $W)"

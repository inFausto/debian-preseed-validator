#!/bin/bash
# =============================================================================
# test-install.sh — prove a preseed by running the real installer in a VM.
#
#   tools/test-install.sh --preseed FILE [opts]   any preseed.cfg: Debian netboot installer,
#                                                 FILE injected into its initrd (/preseed.cfg)
#   tools/test-install.sh --iso FILE [opts]       an ISO with the preseed inside (make iso-amd64):
#                                                 its own installer kernel/initrd + the ISO as cdrom
# opts:
#   --dist NAME        netboot release (default trixie)
#   --timeout MIN      install timeout (default 40; x4 without KVM)
#   --disk GB          virtual disk size (default 20)
#   --boot-args "..."  extra installer boot options (e.g. "auto=true priority=critical")
#   --keep             keep the disk image after a pass
#
# The installer boots exactly as from a USB stick (same boot options, normal screen console):
# a serial console or a lower debconf priority would change which questions are asked
# (on a serial console d-i only offers English). Only logging is added: the installer's
# syslog is sent to the harness (log_host/log_port), with every debconf question (DEBCONF_DEBUG=5).
#
# PASS = the install ends by itself (power off or reboot) AND the installed disk answers with
#        an SSH banner (or a login prompt, if the installed system has a serial console).
# FAIL = timeout/crash: the pending debconf question and the end of the installer log.
# Exit: 0 pass, 1 install failed, 2 installed system did not boot, 3 usage/missing tools.
# Work dir: out/test/<timestamp>/ (serial logs, disk), printed at the end.
# Needs: qemu-system-x86_64 qemu-img curl cpio gzip sha256sum (bsdtar for --iso); /dev/kvm recommended.
# =============================================================================
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"

PRESEED= ISO= DIST=trixie TIMEOUT=40 DISK=20 KEEP=0 USER_ARGS=
while [ $# -gt 0 ]; do
    case "$1" in
        --preseed) PRESEED=$(realpath "$2"); shift ;;
        --iso) ISO=$(realpath "$2"); shift ;;
        --dist) DIST=$2; shift ;;
        --timeout) TIMEOUT=$2; shift ;;
        --disk) DISK=$2; shift ;;
        --boot-args) USER_ARGS=$2; shift ;;
        --keep) KEEP=1 ;;
        *) sed -n '2,/^# ====/p' "$0" | sed 's/^# \{0,1\}//'; exit 3 ;;
    esac
    shift
done
if [ -n "$PRESEED" ] && [ -n "$ISO" ] || [ -z "$PRESEED$ISO" ]; then
    echo "ERROR: give exactly one of --preseed FILE or --iso FILE"; exit 3
fi
[ -f "$PRESEED$ISO" ] || { echo "ERROR: $PRESEED$ISO not found"; exit 3; }
[[ "$TIMEOUT" =~ ^[0-9]+$ && "$DISK" =~ ^[0-9]+$ && "$DIST" =~ ^[a-z]+$ ]] || { echo "ERROR: bad --timeout/--disk/--dist"; exit 3; }
need="qemu-system-x86_64 qemu-img curl cpio gzip sha256sum"
[ -n "$ISO" ] && need="$need bsdtar"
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
if [ -n "$PRESEED" ]; then
    # syntax first: cheap, catches malformed lines (format only, not the questions)
    if command -v debconf-set-selections >/dev/null; then
        debconf-set-selections -c "$PRESEED" || { echo "FAIL: debconf-set-selections -c"; exit 1; }
    fi
    C="${XDG_CACHE_HOME:-$HOME/.cache}/debian-preseed-validator/netboot-$DIST"
    U="https://deb.debian.org/debian/dists/$DIST/main/installer-amd64/current/images"
    mkdir -p "$C"
    # shortcut: SHA256SUMS fetched over https, not checked against the signed Release file;
    # upgrade to a gpgv check of Release -> SHA256SUMS before running this in CI for others
    curl -fsSL "$U/SHA256SUMS" -o "$C/SHA256SUMS.new"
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
    # initrd preseeding: d-i loads /preseed.cfg from the initrd by itself. The kernel
    # unpacks concatenated cpio archives, so appending one is enough
    cp "$C/initrd.gz" "$W/initrd.gz"
    mkdir -p "$W/inject" && cp "$PRESEED" "$W/inject/preseed.cfg"
    (cd "$W/inject" && echo preseed.cfg | cpio -H newc -o --quiet | gzip) >> "$W/initrd.gz"
    INITRD="$W/initrd.gz"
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
    EXTRA=(-cdrom "$ISO")
fi

# -----------------------------------------------------------------------------
# 2. Unattended install
# -----------------------------------------------------------------------------
qemu-img create -q -f qcow2 "$W/disk.qcow2" "${DISK}G"
VM=(qemu-system-x86_64 "${ACCEL[@]}" -m 2048 -smp 2 -display none -monitor none -no-reboot
    -drive "file=$W/disk.qcow2,if=virtio,format=qcow2")
echo "install: $( [ -n "$PRESEED" ] && echo "netboot $DIST + $PRESEED" || echo "$ISO" ) (timeout ${TIMEOUT} min)"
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
trap 'kill $LPID 2>/dev/null || true' EXIT
start=$(date +%s)
rc=0
timeout "${TIMEOUT}m" "${VM[@]}" "${EXTRA[@]}" -nic user,model=virtio-net-pci \
    -serial "file:$W/serial-install.log" -kernel "$KERNEL" -initrd "$INITRD" -append "$APPEND" \
    2>"$W/qemu-install.err" || rc=$?
mins=$(( ($(date +%s) - start + 59) / 60 ))
if [ "$rc" != 0 ]; then
    if [ "$rc" = 124 ]; then echo "FAIL: install did not finish in ${TIMEOUT} min"
    else echo "FAIL: qemu exited with $rc"; cat "$W/qemu-install.err"; fi
    # debconf protocol in the syslog: "<-- INPUT high localechooser/languagelist" then "<-- GO"
    q=$(grep -ao 'INPUT [a-z]* [^ ]*' "$W/installer.log" | tail -1 | awk '{print $3 " (priority " $2 ")"}')
    echo "pending question: ${q:-none seen (no installer log: did the network come up?)}"
    echo "---- last lines of the installer log ----"
    grep -av 'debconf (developer)' "$W/installer.log" | tail -12
    echo "work dir: $W"
    exit 1
fi
kill $LPID 2>/dev/null || true
trap - EXIT
echo "install ok: ended by itself after ~${mins} min"

# -----------------------------------------------------------------------------
# 3. First boot of the installed disk: login prompt on the serial console, or SSH banner
# -----------------------------------------------------------------------------
PORT=$(( 20000 + RANDOM % 20000 ))
"${VM[@]}" -nic "user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:$PORT-:22" \
    -serial "file:$W/serial-boot.log" 2>/dev/null &
QPID=$!
trap 'kill $QPID 2>/dev/null || true' EXIT
how=
for _ in $(seq 1 100); do                      # ~5 min
    sleep 3
    kill -0 $QPID 2>/dev/null || break
    if grep -aq 'login:' "$W/serial-boot.log" 2>/dev/null; then how="login prompt on the serial console"; break; fi
    banner=$(timeout 3 bash -c "exec 3<>/dev/tcp/127.0.0.1/$PORT && head -c 7 <&3" 2>/dev/null || true)
    if [ "$banner" = "SSH-2.0" ]; then how="SSH banner on port 22"; break; fi
done
kill $QPID 2>/dev/null || true
wait $QPID 2>/dev/null || true
trap - EXIT
if [ -z "$how" ]; then
    echo "FAIL: no SSH banner (or serial login prompt) in ~5 min: did the system boot, is openssh-server installed?"
    echo "---- last lines of the boot serial console ----"
    tr -d '\r' < "$W/serial-boot.log" | grep -av '^[[:space:]]*$' | tail -15
    echo "work dir: $W"
    exit 2
fi
echo "boot ok: $how"
[ "$KEEP" = 1 ] || rm -f "$W/disk.qcow2"
echo "PASS  (work dir: $W)"

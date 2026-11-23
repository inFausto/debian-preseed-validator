#!/bin/bash
# =============================================================================
# build-iso.sh — unattended Debian 13 (trixie) installer ISO, amd64.
# Produces debian-preseed-<version>-amd64.iso (live-build iso-hybrid, d-i in "live" mode:
#   the installer copies the live squashfs to the disk, then applies the preseed).
#
# Inputs, all from the repo tree (or a tree staged by the generator):
#   build/amd64/live-build/   live-build config: preseed, package list, hooks
#   rootfs/                   files added to the installed system
#   VERSION
#
# USAGE (host) — `make iso-amd64` does exactly this under out/amd64:
#   mkdir -p ~/iso-amd64 && cd ~/iso-amd64       # empty work directory
#   sudo podman run -it --rm --privileged --network=host \
#     -v "$PWD:/build:Z" -v /path/to/repo:/src:ro -w /build debian:trixie bash
#   # inside the container:
#   apt-get update && apt-get install -y live-build
#   bash /src/build/amd64/build-iso.sh 2>&1 | tee /build/build.log
#
# RESULTING FLOW:
#   USB -> unattended d-i install -> poweroff (remove USB)
#   1st boot -> ssh-hostkeys.service -> systemd-networkd (DHCP) -> login
#
# NB rebuild: run `lb clean` in the same directory first.
# =============================================================================
set -e
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
VERSION="$(cat "$REPO/VERSION")"
LB="$REPO/build/amd64/live-build"
ISO="debian-preseed-${VERSION}-amd64.iso"
OVL=config/includes.chroot     # live-build: copied as-is into the squashfs

# The build writes into the current directory (live-build config/chroot/binary ...): never into the repo itself.
case "$PWD/" in
    "$REPO"/out/*) ;;
    "$REPO"/*) echo "ERROR: run the build from an empty directory outside the repo (or under out/), not $PWD"; exit 1 ;;
esac
command -v lb >/dev/null || { echo "ERROR: lb missing (apt-get install -y live-build)"; exit 1; }
echo "debian-preseed $VERSION amd64 - build $(date -u +%Y-%m-%dT%H:%M:%SZ)"

# -----------------------------------------------------------------------------
# 1. lb config — Debian 13 (trixie)
# -----------------------------------------------------------------------------
lb config \
    --distribution trixie \
    --architecture amd64 \
    --debian-installer live \
    --debian-installer-distribution trixie \
    --debian-installer-gui false \
    --archive-areas "main contrib non-free non-free-firmware" \
    --firmware-chroot true \
    --firmware-binary true \
    --binary-images iso-hybrid \
    --iso-volume "DEBIAN_PRESEED" \
    --mode debian

# -----------------------------------------------------------------------------
# 2. live-build config from build/amd64/live-build/:
#   includes.installer/preseed.cfg         unattended preseed
#   package-lists/base.list.chroot         live squashfs packages = installed system
#   hooks/normal/0400-cleanup.hook.chroot  no ifupdown, no SSH host keys in the squashfs.
#                                          NEVER apt-get install there: packages added by a hook are
#                                          not in chroot.packages.install, so live-build lists them in
#                                          filesystem.packages-remove and d-i uninstalls them (sec. 4)
#   hooks/normal/0500-bootloader-default.hook.binary
#                                          default to the installer + 5s timeout, BIOS and UEFI;
#                                          every assumption checked, mismatch => build fails
# rootfs/ -> the installed system
# -----------------------------------------------------------------------------
rm -rf "$OVL"                  # only our files in there: no leftovers from an older build
cp -R --preserve=mode "$LB/." config/
mkdir -p "$OVL"
cp -R --preserve=mode "$REPO/rootfs/." "$OVL/"
echo "2 ok: config + rootfs overlay"

# -----------------------------------------------------------------------------
# 2b. Boot loaders (+ dependencies) in the ISO pool: grub-installer installs them into the target,
#     from the network or, offline, from the ISO. apt-get download, not a *.list.binary: grub-pc
#     and grub-efi-amd64 conflict, and live-build resolves a binary list as one install.
# -----------------------------------------------------------------------------
BOOTLOADERS="grub-pc grub-efi-amd64 grub-efi-amd64-signed shim-signed efibootmgr mokutil os-prober"
mkdir -p config/packages.binary
( cd config/packages.binary && rm -f ./*.deb && apt-get update -qq && \
  apt-get download -qq $(apt-cache depends --recurse --no-recommends --no-suggests --no-conflicts \
      --no-breaks --no-replaces --no-enhances $BOOTLOADERS | grep '^[a-z0-9]' | sort -u) )
echo "2b ok: $(ls config/packages.binary | wc -l) packages for offline boot loader installs"

# -----------------------------------------------------------------------------
# 3. Build
# -----------------------------------------------------------------------------
lb build

# -----------------------------------------------------------------------------
# 4. Checks (on the live chroot = installed system) + anti-purge:
#    filesystem.packages-remove is created AFTER the hooks and lists what d-i
#    removes at the end of the install.
# -----------------------------------------------------------------------------
ROOT=chroot
CRIT=$(grep -v '^[[:space:]]*\(#\|$\)' "$LB/package-lists/base.list.chroot")
for p in $CRIT; do
    chroot "$ROOT" dpkg-query -W -f='${Status}\n' "$p" 2>/dev/null | grep -q 'install ok installed' \
        || { echo "ERROR 4: $p not installed"; exit 1; }
done
for p in network-manager modemmanager wpasupplicant ppp ifupdown dhcpcd-base; do
    if chroot "$ROOT" dpkg-query -W -f='${Status}\n' "$p" 2>/dev/null | grep -q 'install ok installed'; then
        echo "ERROR 4: $p installed: only systemd-networkd may manage the network"; exit 1
    fi
done
if ls "$ROOT"/etc/ssh/ssh_host_* >/dev/null 2>&1; then
    echo "ERROR 4: SSH host keys present in the squashfs"; exit 1
fi
[ -s "$ROOT/etc/systemd/system/ssh-hostkeys.service" ] || { echo "ERROR 4: ssh-hostkeys.service missing"; exit 1; }
# without it the installed system has no Debian mirror and no security updates
grep -q '^URIs: http://security.debian.org/debian-security$' "$ROOT/etc/apt/sources.list.d/debian.sources" 2>/dev/null \
    || { echo "ERROR 4: /etc/apt/sources.list.d/debian.sources missing or without security"; exit 1; }
[ -s "$ROOT/usr/share/keyrings/debian-archive-keyring.gpg" ] || { echo "ERROR 4: debian-archive-keyring missing"; exit 1; }
PR=binary/live/filesystem.packages-remove
if [ -f "$PR" ]; then
    for p in $CRIT; do
        if grep -qx "$p" "$PR"; then
            echo "ERROR 4: $p in $PR — it would be uninstalled at the end of the install"; exit 1
        fi
    done
    echo "Packages d-i removes at the end of the install:"; tr '\n' ' ' < "$PR"; echo
fi
# boot loaders in the ISO's pool: an install without network cannot download them
for p in grub-pc grub-efi-amd64-signed shim-signed; do
    ls binary/pool/main/*/*/"${p}"_*.deb >/dev/null 2>&1 || { echo "ERROR 4: $p not in the ISO pool (offline installs)"; exit 1; }
done
echo "4 ok: listed packages present, no network conflict"

mv -f live-image-amd64.hybrid.iso "$ISO"
echo
echo "Done: $ISO"
echo "On the host: sudo chown \$USER:\$USER $ISO"

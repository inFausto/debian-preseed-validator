#!/bin/bash
# =============================================================================
# build-profile-iso.sh — profile -> generated tree -> ISO, in a throwaway privileged container.
#
#   tools/build-profile-iso.sh PROFILE.json OUT_DIR
#
# OUT_DIR/tree (generator output), OUT_DIR/build.log, OUT_DIR/iso/debian-preseed-<version>-amd64.iso.
# ENGINE: docker (default when present, user in the docker group) or "sudo podman".
# =============================================================================
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
[ $# = 2 ] && [ -f "$1" ] || { sed -n '2,/^# ====/p' "$0" | sed 's/^# \{0,1\}//'; exit 3; }
PROFILE=$(realpath "$1")
OUT=$(realpath -m "$2")
ENGINE=${ENGINE:-$(command -v docker >/dev/null && echo docker || echo "sudo podman")}

[ ! -e "$OUT/tree" ] || { echo "ERROR: $OUT/tree exists: use an empty OUT_DIR"; exit 3; }
mkdir -p "$OUT/iso"
python3 "$REPO/validator/generator.py" "$PROFILE" "$OUT/tree"
echo "building the ISO ($ENGINE, ~10-15 min, log: $OUT/build.log)"
# shellcheck disable=SC2086  # ENGINE may be "sudo podman"
$ENGINE run --rm --privileged --network=host -v "$OUT/tree:/src:ro" -v "$OUT/iso:/out" \
    docker.io/library/debian:trixie bash -c "
set -e; export DEBIAN_FRONTEND=noninteractive
apt-get update -qq && apt-get install -y -qq live-build >/dev/null
mkdir -p /build && cd /build
rc=0; bash /src/build/amd64/build-iso.sh || rc=\$?
cp debian-preseed-*-amd64.iso /out/ 2>/dev/null || true
chown $(id -u):$(id -g) /out/*.iso 2>/dev/null || true
exit \$rc" > "$OUT/build.log" 2>&1 || { echo "FAIL: ISO build, end of $OUT/build.log:"; tail -20 "$OUT/build.log"; exit 1; }
grep -E '^[0-9]+ ok:|^0500 ' "$OUT/build.log"
ls "$OUT"/iso/*.iso

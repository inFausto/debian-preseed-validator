#!/bin/bash
# =============================================================================
# build-profile-iso.sh — profile -> generated tree -> ISO, in a throwaway privileged container.
#
#   tools/build-profile-iso.sh PROFILE.json OUT_DIR     generate OUT_DIR/tree, then build it
#   tools/build-profile-iso.sh --tree TREE OUT_DIR      build a tree generated earlier (the web app)
#
# OUT_DIR/build.log (appended), OUT_DIR/iso/debian-preseed-<version>-amd64.iso.
# ENGINE: docker (default when present, user in the docker group) or "sudo podman".
# NAME: container name (default preseed-validator-<pid>), to stop a build: $ENGINE kill NAME.
# Under sudo the ISO goes to the user who ran sudo.
# =============================================================================
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
usage() { sed -n '2,/^# ====/p' "$0" | sed 's/^# \{0,1\}//'; exit 3; }
if [ "${1:-}" = --tree ]; then
    [ $# = 3 ] && [ -d "$2" ] || usage
    TREE=$(realpath "$2") OUT=$(realpath -m "$3")
else
    [ $# = 2 ] && [ -f "$1" ] || usage
    OUT=$(realpath -m "$2") TREE=$(realpath -m "$2")/tree
    [ ! -e "$TREE" ] || { echo "ERROR: $TREE exists: use an empty OUT_DIR"; exit 3; }
    python3 "$REPO/validator/generator.py" "$(realpath "$1")" "$TREE"
fi
ENGINE=${ENGINE:-$(command -v docker >/dev/null && echo docker || echo "sudo podman")}
mkdir -p "$OUT/iso"
echo "building the ISO ($ENGINE, ~10-15 min, log: $OUT/build.log)"
# shellcheck disable=SC2086  # ENGINE may be "sudo podman"
$ENGINE run --rm --privileged --network=host --name "${NAME:-preseed-validator-$$}" \
    -v "$TREE:/src:ro,Z" -v "$OUT/iso:/out:Z" docker.io/library/debian:trixie bash -c "
set -e; export DEBIAN_FRONTEND=noninteractive
echo '== builder: installing live-build'
apt-get update -qq && apt-get install -y -qq live-build >/dev/null
mkdir -p /build && cd /build
rc=0; bash /src/build/amd64/build-iso.sh || rc=\$?
cp debian-preseed-*-amd64.iso /out/ 2>/dev/null || true
chown ${SUDO_UID:-$(id -u)}:${SUDO_GID:-$(id -g)} /out/*.iso 2>/dev/null || true
exit \$rc" >> "$OUT/build.log" 2>&1 || { echo "FAIL: ISO build, end of $OUT/build.log:"; tail -20 "$OUT/build.log"; exit 1; }
grep -E '^[0-9]+ ok:|^0500 ' "$OUT/build.log"
ls "$OUT"/iso/*.iso

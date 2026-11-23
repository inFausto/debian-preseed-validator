#!/bin/bash
# =============================================================================
# ci-matrix.sh — the full proof, as CI runs it: base ISO from tests/base-profile.json, then every
# case of tests/matrix.tsv with tests/playbooks/example.yml. Writes tests/matrix-results.md.
#
#   tools/ci-matrix.sh [-j N]          (default 2; ~1 h with KVM)
#
# Work dir: out/ci/ (throwaway SSH key, ISO, logs). Exit 0 only if every case passes.
# =============================================================================
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
JOBS=2
[ "${1:-}" = -j ] && JOBS=$2
C="$REPO/out/ci"
rm -rf "$C" && mkdir -p "$C"

# throwaway key: the base profile is Ansible-ready, so it needs one
ssh-keygen -q -t ed25519 -N '' -C ci-matrix -f "$C/key"
python3 - "$REPO/tests/base-profile.json" "$C/key.pub" > "$C/profile.json" <<'PY'
import json, sys
p = json.load(open(sys.argv[1]))
p["services"]["ssh_keys"] = open(sys.argv[2]).read()
print(json.dumps(p, indent=2))
PY
"$REPO/tools/build-profile-iso.sh" "$C/profile.json" "$C/base"
ISO=$(ls "$C"/base/iso/*.iso)

rc=0
"$REPO/tools/test-matrix.sh" --iso "$ISO" --profile "$C/profile.json" --ssh tester --key "$C/key" \
    --playbook "$REPO/tests/playbooks/example.yml" -j "$JOBS" || rc=$?
R=$(ls -d "$REPO"/out/matrix/*/ | tail -1)
{
    echo "# Test matrix results"
    echo
    echo "Run $(date -u +%Y-%m-%d) by \`tools/ci-matrix.sh\` on $(uname -n), Debian 13 trixie installer"
    echo "\`$(cat "$REPO/tests/installer.id" 2>/dev/null || echo unknown)\` (sha256 of its SHA256SUMS)."
    echo "Base ISO from \`tests/base-profile.json\` (Ansible-ready, user \`tester\`, key login); each case of"
    echo "\`tests/matrix.tsv\` = generated preseed injected into the ISO's installer, ISO attached as a USB stick"
    echo "unless \`--media cdrom\`, then \`tests/playbooks/example.yml\` run twice (the second with changed=0)."
    echo
    cat "$R/results.md"
} > "$REPO/tests/matrix-results.md"
exit $rc

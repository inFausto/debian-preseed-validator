#!/bin/bash
# =============================================================================
# ci-matrix.sh — the full proof, as CI runs it. Two base ISOs, each with its own cases:
#   tests/base-profile.json       + tests/matrix.tsv        Ansible-ready (user, key-only SSH, python3, sudo);
#                                                           every case also runs tests/playbooks/example.yml
#   tests/base-profile-plain.json + tests/matrix-plain.tsv  default profile (root only, no Ansible,
#                                                           automatic updates), every other language
# Writes tests/matrix-results.md (for people) and tests/matrix-results.json (the generator's
# coverage check: only option values that passed here count as tested).
#
#   tools/ci-matrix.sh [-j N]          (default 2; ~1.5 h with KVM on a 4-core runner)
#
# Work dir: out/ci/ (throwaway SSH key, ISOs, logs). Exit 0 only if every case passes.
# =============================================================================
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
JOBS=2
[ "${1:-}" = -j ] && JOBS=$2
C="$REPO/out/ci"
rm -rf "$C" && mkdir -p "$C"

# throwaway key: the Ansible-ready base needs one
ssh-keygen -q -t ed25519 -N '' -C ci-matrix -f "$C/key"
python3 - "$REPO/tests/base-profile.json" "$C/key.pub" > "$C/profile.json" <<'PY'
import json, sys
p = json.load(open(sys.argv[1]))
p["services"]["ssh_keys"] = open(sys.argv[2]).read()
print(json.dumps(p, indent=2))
PY
cp "$REPO/tests/base-profile-plain.json" "$C/profile-plain.json"

rc=0 runs=()
run() {   # label profile cases [test-matrix options...]
    local label=$1 profile=$2 cases=$3; shift 3
    "$REPO/tools/build-profile-iso.sh" "$profile" "$C/$label" || { rc=1; return; }
    "$REPO/tools/test-matrix.sh" --iso "$(ls "$C/$label"/iso/*.iso)" --profile "$profile" --cases "$cases" \
        -j "$JOBS" "$@" || rc=$?
    runs+=("$label:$(ls -d "$REPO"/out/matrix/*/ | tail -1)")
}
run ansible "$C/profile.json" "$REPO/tests/matrix.tsv" \
    --ssh tester --key "$C/key" --playbook "$REPO/tests/playbooks/example.yml"
run plain "$C/profile-plain.json" "$REPO/tests/matrix-plain.tsv"

installer=$(cat "$REPO/tests/installer.id" 2>/dev/null || echo unknown)
{
    echo "# Test matrix results"
    echo
    echo "Run $(date -u +%Y-%m-%d) by \`tools/ci-matrix.sh\` on $(uname -n), Debian 13 trixie installer"
    echo "\`$installer\` (sha256 of its SHA256SUMS). Each case = generated preseed injected into the base ISO's"
    echo "installer, ISO attached as a USB stick unless \`--media cdrom\`. Machine-readable: \`matrix-results.json\`."
    for r in "${runs[@]}"; do
        label=${r%%:*} dir=${r#*:}
        echo
        case $label in
            ansible) echo "## Ansible-ready base (\`tests/base-profile.json\`, \`tests/matrix.tsv\`)"
                     echo
                     echo "User \`tester\`, SSH with keys only; \`tests/playbooks/example.yml\` run twice, the second with changed=0." ;;
            plain)   echo "## Plain base (\`tests/base-profile-plain.json\`, \`tests/matrix-plain.tsv\`)"
                     echo
                     echo "Default profile: root only, no Ansible, automatic updates. Checked by the SSH banner." ;;
        esac
        echo
        cat "$dir/results.md"
    done
} > "$REPO/tests/matrix-results.md"
python3 - "$REPO/tests/matrix-results.json" "$installer" "$(date -u +%Y-%m-%d)" "$(uname -n)" "${runs[@]}" <<'PY'
import json, sys
out, installer, date, host, runs = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], sys.argv[5:]
cases = []
for r in runs:
    label, d = r.split(":", 1)
    for c in json.load(open(d + "results.json"))["cases"]:
        cases.append(dict(c, base=label))
json.dump({"date": date, "installer": installer, "runner": host, "cases": cases}, open(out, "w"), indent=1)
PY
exit $rc

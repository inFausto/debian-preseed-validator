#!/bin/bash
# =============================================================================
# test-matrix.sh — run every case of tests/matrix.tsv as a real install in a VM.
#
#   tools/test-matrix.sh --iso BASE.iso --profile BASE.json [--cases FILE] [-j N] [--only NAME]
#                        [--ssh USER --key FILE [--playbook FILE]]   (passed to every case)
#
# Each case = base profile + JSON overrides -> preseed (generator --preseed) -> installed with
# the ISO's own installer (tools/test-install.sh --iso BASE.iso --preseed case.cfg OPTIONS).
# Only preseed-level options vary: packages and rootfs files come from the base ISO, so the
# overrides must not change the user name, packages or services that write files.
# A case with the option --no-ansible does not get --ssh/--key/--playbook (e.g. SSH turned off).
# Results: out/matrix/<timestamp>/results.md, results.json (for the generator's coverage check:
# each case's profile + the base profile actually installed) and one log per case. Exit 0 only if all pass.
# =============================================================================
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"

ISO= PROFILE= CASES="$REPO/tests/matrix.tsv" JOBS=3 ONLY= SSH=()
while [ $# -gt 0 ]; do
    case "$1" in
        --iso) ISO=$(realpath "$2"); shift ;;
        --profile) PROFILE=$(realpath "$2"); shift ;;
        --cases) CASES=$(realpath "$2"); shift ;;
        -j) JOBS=$2; shift ;;
        --only) ONLY=$2; shift ;;
        --ssh) SSH+=(--ssh "$2"); shift ;;
        --key) SSH+=(--key "$(realpath "$2")"); shift ;;
        --playbook) SSH+=(--playbook "$(realpath "$2")"); shift ;;
        *) sed -n '2,/^# ====/p' "$0" | sed 's/^# \{0,1\}//'; exit 3 ;;
    esac
    shift
done
[ -f "$ISO" ] && [ -f "$PROFILE" ] && [ -f "$CASES" ] || { echo "ERROR: --iso and --profile files needed"; exit 3; }
[[ "$JOBS" =~ ^[1-9]$ ]] || { echo "ERROR: -j 1-9"; exit 3; }

M="$REPO/out/matrix/$(date +%Y%m%d-%H%M%S)"
mkdir -p "$M"
echo "matrix: $ISO, $JOBS at a time -> $M"

run_case() {   # name overrides options
    local name=$1 over=$2 opts=$3
    python3 - "$PROFILE" "$over" > "$M/$name.json" <<'PY'
import json, sys
base, over = json.load(open(sys.argv[1])), json.loads(sys.argv[2])
def merge(a, b):
    for k, v in b.items():
        a[k] = merge(a.get(k, {}), v) if isinstance(v, dict) else v
    return a
print(json.dumps(merge(base, over)))
PY
    if ! python3 "$REPO/validator/generator.py" --preseed "$M/$name.json" > "$M/$name.cfg" 2> "$M/$name.log"; then
        echo "FAIL: invalid profile: $(cat "$M/$name.log")" >> "$M/$name.log"
        return
    fi
    local ssh=("${SSH[@]}")
    case " $opts " in *" --no-ansible "*) ssh=(); opts=${opts//--no-ansible/} ;; esac
    # shellcheck disable=SC2086  # options are words from the cases file
    "$REPO/tools/test-install.sh" --iso "$ISO" --preseed "$M/$name.cfg" --timeout 30 "${ssh[@]}" $opts >> "$M/$name.log" 2>&1 || true
}

names=()
while IFS=$'\t' read -r name over opts; do
    [[ -z "$name" || "$name" == \#* ]] && continue
    [ -n "$ONLY" ] && [ "$name" != "$ONLY" ] && continue
    [[ "$name" =~ ^[a-z0-9-]+$ ]] || { echo "ERROR: bad case name: $name"; exit 3; }
    names+=("$name")
    printf '%s\t%s\n' "$name" "${opts:-}" >> "$M/cases"
    while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do wait -n || true; done
    echo "  start $name ${opts:-}"
    run_case "$name" "$over" "${opts:-}" < /dev/null &    # nothing in a case may read the cases file
    sleep 2                                    # distinct work dirs / ports per case
done < "$CASES"
wait || true

fails=0
{
    echo "| case | options | result | install | detail |"
    echo "|---|---|---|---|---|"
    while IFS=$'\t' read -r name opts; do
        log="$M/$name.log"
        mins=$(grep -o 'after ~[0-9]* min' "$log" | grep -o '[0-9]*' || true)
        if grep -q '^PASS' "$log"; then
            res=PASS detail=$( (grep -o -e 'boot ok: .*' -e 'ansible ok: .*' -e 'playbook run 2 ok: .*' "$log" || true) | sed -e 's/^[a-z0-9 ]* ok: //' -e 's/  */ /g' -e 's/ *$//' | paste -sd ';' | sed 's/;/; /g')
        else
            res=FAIL fails=$((fails + 1))
            detail=$( (grep -h -m1 -e '^FAIL' "$log" || tail -1 "$log") | sed 's/|/\\|/g')
            q=$(grep -o 'pending question: .*' "$log" | sed 's/pending question: //' || true)
            [ -n "$q" ] && detail="$detail — question: $q"
            s=$(grep -o 'screenshot of the installer: .*' "$log" | sed 's/.*: //' || true)
            [ -n "$s" ] && detail="$detail — screenshot: $s"
        fi
        printf '%s\t%s\n' "$name" "$res" >> "$M/status"
        echo "| $name | ${opts:-—} | $res | ${mins:+~$mins min} | $detail |"
    done < "$M/cases"
} > "$M/results.md"
python3 - "$M" "$PROFILE" <<'PY'
import json, sys
m, base = sys.argv[1], json.load(open(sys.argv[2]))
def clean(p):          # test data only, but no keys or passwords in a file that gets committed
    p["services"]["ssh_keys"] = "<key>" if p["services"].get("ssh_keys") else ""
    for k in ("root_password", "password"):
        p["accounts"][k] = "***" if p["accounts"].get(k) else ""
    if p.get("install", {}).get("passphrase"):
        p["install"]["passphrase"] = "***"
    return p
status = dict(l.rstrip("\n").split("\t") for l in open(m + "/status"))
cases = []
for line in open(m + "/cases"):
    name, opts = (line.rstrip("\n").split("\t") + [""])[:2]
    prof = json.load(open(f"{m}/{name}.json"))
    cases.append({"name": name, "options": opts, "result": status[name],
                  "profile": clean(prof), "base_profile": clean(json.loads(json.dumps(base)))})
json.dump({"cases": cases}, open(m + "/results.json", "w"), indent=1)
PY
cat "$M/results.md"
echo "results: $M/results.md"
[ "$fails" = 0 ]

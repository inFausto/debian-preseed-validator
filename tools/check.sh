#!/bin/bash
# make check: syntax of every shell/Python file of the build.
set -e
cd "$(dirname "$0")/.."

fail=0
while IFS= read -r f; do
    case "$(head -1 "$f")" in
        '#!/bin/bash'*|'#!/bin/sh'*|'#!/usr/bin/env bash'*)
            bash -n "$f" || { echo "FAIL $f"; fail=1; } ;;
        '#!/usr/bin/env python3'*|'#!/usr/bin/python3'*)
            python3 -c 'import ast,sys; ast.parse(open(sys.argv[1]).read(), sys.argv[1])' "$f" \
                || { echo "FAIL $f"; fail=1; } ;;
    esac
done < <(find bin build rootfs tools -type f | sort)
[ "$fail" = 0 ] && echo "ok: syntax"
exit "$fail"

#!/bin/bash
# release_check.sh COMMON_DIR DEVICE_DIR...   (run by the maintainer BEFORE the public push; it is not part of a build and build.sh does not call it)
# FAILS (rc 1, one line per problem) unless the trees are in release state:
#   - every device.conf has COMMON_COMMIT = 40 hex (not the release-time placeholder), and it equals `git rev-parse HEAD` of COMMON_DIR when that is a git repo,
#   - COMMON_DIR/source-pins-all.txt exists, has at least 500 "<path> <40-hex>" lines and carries no DRAFT marker line,
#   - every device MANIFEST says `#! STATUS FINAL`, with no GENERATED / synthetic header,
#   - no placeholder word (PLACEHOLDER, TBD) is left in a device.conf, and no __pycache__ / *.pyc exists in a tree.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
[ "$#" -ge 2 ] || { echo "usage: bash release_check.sh <common dir> <device dir>..." >&2; exit 2; }
COMMON=$1; shift; BAD=0
bad() { echo "RELEASE CHECK FAIL: $*" >&2; BAD=1; }
[ -f "$COMMON/source-pins.txt" ] || bad "$COMMON is not the common tree (no source-pins.txt)"
ALL=$COMMON/source-pins-all.txt
if [ ! -f "$ALL" ]; then bad "source-pins-all.txt is missing in $COMMON"
else
    grep -q '^# DRAFT' "$ALL" && bad "source-pins-all.txt is still marked DRAFT (not signed off): remove the DRAFT lines only after the sign-off"
    n=$(grep -cE '^[A-Za-z0-9_./-]+ [0-9a-f]{40}$' "$ALL" || true); [ "$n" -ge 500 ] || bad "source-pins-all.txt has only $n project lines (at least 500 expected)"
fi
CH=$(git -C "$COMMON" rev-parse HEAD 2>/dev/null || true)
for d in "$@"; do
    c=$d/device.conf; [ -f "$c" ] || { bad "$d has no device.conf"; continue; }
    cc=$(awk 'index($0, "COMMON_COMMIT=") == 1 {print substr($0, 15)}' "$c")
    if [[ "$cc" == PLACEHOLDER* ]] || [ -z "$cc" ]; then bad "$d: COMMON_COMMIT is still the placeholder (${cc:-empty}): fill it with the sha of the common commit"
    elif ! [[ "$cc" =~ ^[0-9a-f]{40}$ ]]; then bad "$d: COMMON_COMMIT is not 40 hex"
    elif [ -n "$CH" ] && [ "$cc" != "$CH" ]; then bad "$d: COMMON_COMMIT $cc is not the HEAD of $COMMON ($CH)"; fi
    grep -vE '^[[:space:]]*#' "$c" | grep -qE 'PLACEHOLDER|TBD' && bad "$d: device.conf still holds a placeholder / TBD value"
    m=$d/MANIFEST
    if [ ! -f "$m" ]; then bad "$d has no MANIFEST"
    else
        [ "$(awk '$1 == "#!" && $2 == "STATUS" {print $3; exit}' "$m")" = FINAL ] || bad "$d: MANIFEST is not FINAL"
        grep -qE '^#! (GENERATED|[A-Z0-9_-]+ .*synthetic)' "$m" && bad "$d: MANIFEST carries a GENERATED / synthetic header"
    fi
done
for t in "$COMMON" "$@"; do [ -z "$(find "$t" \( -name __pycache__ -o -name '*.pyc' \) -print -quit 2>/dev/null)" ] || bad "$t holds Python bytecode"; done
[ "$BAD" = 0 ] && echo "RELEASE CHECK PASS: placeholders filled, pins file signed off, manifests FINAL" || { echo "RELEASE CHECK FAILED: not releasable" >&2; exit 1; }

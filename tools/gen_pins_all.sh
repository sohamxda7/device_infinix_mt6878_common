#!/bin/bash
# gen_pins_all.sh: write common/source-pins-all.txt, the full `repo manifest -r` pin list of the reference source tree (run ONCE, from the source root, on the build host
# after the four pin checkouts of the README). It REFUSES unless the tree really is the pinned reference:
#   (i)   every manifest pin line of source-pins.txt appears verbatim in the generated list; vendor/recovery and external/se_omapi (sync-script clones, not repo projects) equal their own git HEAD,
#   (ii)  the list has at least $GEN_PINS_MIN (default 500) projects and no duplicate path,
#   (iii) no project other than the dirty-baseline projects of source-pins.txt (the sync-patched ones) is dirty,
#   (iv)  .repo/manifests is at manifest-repo-commit of source-pins.txt.
# It never overwrites an existing source-pins-all.txt. It prints the line count and sha256: the reviewer reads them (and `git diff --stat`) and signs the file off in the
# commit message of the common commit. The file is trust-on-first-use for the projects that source-pins.txt does not list one by one.
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd); COMMON=$(cd "$HERE/.." && pwd)
. "$HERE/lib.sh"
PINS=$COMMON/source-pins.txt; OUTF=$COMMON/source-pins-all.txt; MIN=${GEN_PINS_MIN:-500}
PINRE='^[A-Za-z0-9_./-]+ [0-9a-f]{40}$'
[ -f "$PINS" ] || die "missing $PINS"
[ ! -e "$OUTF" ] || die "$OUTF exists: it is never overwritten here (delete it by hand only if you mean to regenerate the reference)"
[ -d .repo ] && [ -f build/envsetup.sh ] || die "run this from the root of the source tree (.repo and build/envsetup.sh not found here)"
NEW=$OUTF.new; rm -f "$NEW"
trap 'rm -f "$NEW"' EXIT
repo_pins > "$NEW" || die "REFUSED: repo manifest -r could not be read"
N=$(grep -cE "$PINRE" "$NEW" || true)
[ "$N" -ge "$MIN" ] || die "REFUSED (ii): only $N projects in the manifest (at least $MIN expected): this is not a full OrangeFox source tree"
[ "$(grep -cE "$PINRE" "$NEW")" = "$(wc -l < "$NEW")" ] || die "REFUSED (ii): a malformed line in the generated list"
[ -z "$(cut -d' ' -f1 "$NEW" | sort | uniq -d)" ] || die "REFUSED (ii): a project path is listed twice"
BAD=0
# P1 (round 6): vendor/recovery and external/se_omapi are plain git clones made by the OrangeFox sync script, NOT repo projects: they are never in `repo manifest -r`.
# Check (i) applies to the manifest pins only; those two are checked against their own HEAD (and are NOT written to the list: build.sh compares the list with the repo list).
NONREPO_PINS="vendor/recovery external/se_omapi"
while IFS= read -r line; do
    pp=${line%% *}; ps=${line#* }
    case " $NONREPO_PINS " in
        *" $pp "*) [ "$(git -C "$pp" rev-parse HEAD 2>/dev/null || true)" = "$ps" ] || { echo "REFUSED (i): the sync-script clone $pp is not at the pinned $ps" >&2; BAD=1; } ;;
        *) grep -qxF -- "$line" "$NEW" || { echo "REFUSED (i): pin '$line' of source-pins.txt is not in the generated list" >&2; BAD=1; } ;;
    esac
done < <(grep -E "$PINRE" "$PINS")
[ "$BAD" = 0 ] || die "REFUSED (i): the tree is not at the pinned reference (README steps 1-2)"
DIRTY=$(repo forall -c 'if [ -n "$(git status --porcelain 2>/dev/null)" ]; then echo "$REPO_PATH"; fi' 2>/dev/null) || die "REFUSED (iii): repo forall failed, cleanliness cannot be checked"
for dp in $DIRTY; do
    awk -v p="$dp" '$1 == "dirty-baseline" && $2 == p {f=1} END {exit !f}' "$PINS" || { echo "REFUSED (iii): project $dp is dirty and is not a dirty-baseline project" >&2; BAD=1; }
done
[ "$BAD" = 0 ] || die "REFUSED (iii): local changes outside the sync-patched projects"
MC=$(awk -F= '$1 == "manifest-repo-commit" {print $2}' "$PINS")
[ -n "$MC" ] && [ "$(git -C .repo/manifests rev-parse HEAD 2>/dev/null || true)" = "$MC" ] || die "REFUSED (iv): .repo/manifests is not at manifest-repo-commit ${MC:-<missing>}"
mv "$NEW" "$OUTF"; trap - EXIT
echo "wrote $OUTF: $(wc -l < "$OUTF") projects, sha256 $(sha256sum "$OUTF" | cut -d' ' -f1)"
echo "REVIEWER: read this count and sha256, then commit the file BEFORE the common commit and sign it off in that commit message. Do not edit it."

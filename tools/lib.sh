#!/bin/bash
# lib.sh: shared helpers of build.sh and make_image.sh (multi-device OrangeFox tree). Sourced, not run.
# A device is described by two plain-text files that bash and python read in the same way (no `source`, no evaluation):
#   <common repo>/stock_bases.txt        the stock vendor_boot hash table (one row per device+firmware)
#   <device repo>/device.conf            KEY=value lines (see any device repo)
die() { echo "$*" >&2; exit 1; }

# conf_get FILE KEY  -> the single value (error if missing or defined twice). Lines: blank, '#...', or KEY=value (KEY = [A-Z0-9_]+).
conf_get() {
    local f=$1 k=$2 n v
    n=$(awk -F= -v k="$k" '$1 == k {c++} END {print c+0}' "$f")
    [ "$n" = 1 ] || die "$f: $k is defined $n times (want exactly 1)"
    awk -v k="$k" 'index($0, k "=") == 1 {print substr($0, length(k) + 2)}' "$f"
}
# conf_all FILE KEY  -> every value of a repeatable key (PATCH), in file order
conf_all() { awk -v k="$2" 'index($0, k "=") == 1 {print substr($0, length(k) + 2)}' "$1"; }
conf_check_syntax() {   # refuse anything that is not blank, a comment, or KEY=value: a typo must not be silently ignored
    local bad; bad=$(grep -nvE '^([[:space:]]*#.*|[[:space:]]*|[A-Z][A-Z0-9_]*=.*)$' "$1" || true)
    [ -z "$bad" ] || die "$1: lines that are not KEY=value or comments: $bad"
}
# stock_row COMMON DEVICE FW -> "sha256 relpath"; refuses a missing row, a duplicate row, or a hash that another device also uses
stock_row() {
    local t=$1/stock_bases.txt dev=$2 fw=$3 rows sha rel
    [ -f "$t" ] || die "missing $t"
    rows=$(awk -v d="$dev" -v f="$fw" '$1 !~ /^#/ && NF >= 4 && $1 == d && $2 == f {print $3 " " $4}' "$t")
    [ "$(printf '%s\n' "$rows" | grep -c .)" = 1 ] || die "$t: need exactly one row for device '$dev' firmware '$fw' (a device without a row cannot be built)"
    sha=${rows%% *}; rel=${rows#* }
    [[ "$sha" =~ ^[0-9a-f]{64}$ ]] || die "$t: bad sha256 for $dev"
    [ "$(awk -v s="$sha" '$1 !~ /^#/ && $1 != "NOT_BASE" && $1 != "FORBIDDEN_BASE" && $3 == s {print $1}' "$t" | sort -u | grep -c .)" = 1 ] \
        || die "$t: the hash $sha is listed for more than one device (a stock base is per phone model)"
    ! awk -v s="$sha" '$1 == "FORBIDDEN_BASE" && $2 == s {f=1} END {exit !f}' "$t" || die "$t: $sha is a FORBIDDEN base (file ban): never use it"
    ! awk -v d="$dev" -v s="$sha" '$1 == "NOT_BASE" && $2 == d && $3 == s {f=1} END {exit !f}' "$t" || die "$t: the row of $dev names a sha256 that the same file lists as NOT_BASE for $dev"
    echo "$sha $rel"
}
# not_base_check COMMON DEVICE FILE: refuse a stock base FILE whose sha256 is a NOT_BASE entry of DEVICE (the other phone's vendor_boot, an older firmware or the banned 16.2 file); the message names what it is
not_base_check() {
    local h what; h=$(sha256sum "$3" | cut -d' ' -f1)
    what=$(awk -v d="$2" -v s="$h" '$1 == "NOT_BASE" && $2 == d && $3 == s {sub(/^[^ ]+[ ]+[^ ]+[ ]+[^ ]+[ ]+/, ""); print; exit}' "$1/stock_bases.txt")
    [ -z "$what" ] || die "REFUSED: $3 (sha256 $h) is a vendor_boot of: $what. It must never be the base of $2. Never flash or build another phone's image."
}
# forbidden_base_check COMMON FILE: refuse a stock base FILE whose sha256 is listed as FORBIDDEN_BASE (checked on the file itself, whatever its row)
forbidden_base_check() {
    local h; h=$(sha256sum "$2" | cut -d' ' -f1)
    ! awk -v s="$h" '$1 == "FORBIDDEN_BASE" && $2 == s {f=1} END {exit !f}' "$1/stock_bases.txt" || die "$2 has the FORBIDDEN base sha256 $h (stock_bases.txt): refused"
}
zstd_check() {   # zstd_check ALLOW(0|1): 1.5.5 required (byte-exact image) unless allowed
    local zv; zv=$(zstd --version 2>&1 | head -1)
    case "$zv" in
        *"v1.5.5,"*) ;;
        *) if [ "${1:-0}" = 1 ]; then echo "WARNING: zstd is not 1.5.5; the image will differ from the reference build (ramdisk content is the same)." >&2
           else die "zstd is not 1.5.5 ($zv). Install 1.5.5, or pass --allow-other-zstd (the image will then differ from the reference build)."; fi;;
    esac
    echo "zstd: $zv"
}

# conf_get_default FILE KEY DEFAULT -> the value, or DEFAULT when the key is absent
conf_get_default() {
    local n; n=$(awk -F= -v k="$2" '$1 == k {c++} END {print c+0}' "$1")
    if [ "$n" = 0 ]; then printf '%s\n' "$3"; else conf_get "$1" "$2"; fi
}
# touch_fw_check CONF DEVICE: the Note 50x touch controller (omnivision TD4160) is a zero-flash chip that needs firmware files at every power-on. Until the
# files are known and shipped, the 50x image must not be built: device.conf carries TOUCH_FW_RESOLVED (default 0, set to 1 only when settled).
touch_fw_check() {
    [ "$2" = x6857b_h782 ] || return 0
    [ "$(conf_get_default "$1" TOUCH_FW_RESOLVED 0)" = 1 ] \
        || die "$1: TOUCH_FW_RESOLVED is not 1. The Note 50x touch screen needs firmware files that this recovery cannot load yet (open item in the device README); the 50x image is not built until it is settled."
}
# manifest_status FILE -> SEED or FINAL (the '#! STATUS' header line); anything else is an error
manifest_status() {
    local s; s=$(awk '$1 == "#!" && $2 == "STATUS" {print $3; exit}' "$1")
    case "$s" in SEED|FINAL) printf '%s\n' "$s";; *) die "$1: no '#! STATUS SEED|FINAL' header line";; esac
}
# manifest_banner STATUS REQUIRE_FINAL [end]: loud warning while the manifest is a SEED; refusal with --require-final-manifest
manifest_banner() {
    [ "$1" = SEED ] || return 0
    if [ "$2" = 1 ] && [ "${3:-}" != end ]; then die "the manifest is a SEED (generated from a release-1 ramdisk, not from a build of this tree): refused by --require-final-manifest"; fi
    {
        echo "################################################################################"
        echo "# MANIFEST STATUS: SEED.  This image is NOT a verified reference build.        #"
        echo "# The exact manifest was not generated from a real build of this tree.         #"
        echo "# After the first real build: tools/gen_manifest.py phase 1 (review file),     #"
        echo "# explain every difference, phase 2 writes FINAL; then build again with        #"
        echo "# --require-final-manifest. The image of a SEED build is named *_SEEDGATE_*.   #"
        echo "################################################################################"
    } >&2
}
# pyc_check DIR...: refuse stray bytecode. A __pycache__ is gitignored, so `git status` cannot see it, and a pyc in the tree is code nobody reviewed.
pyc_check() {
    local f; f=$(find "$@" \( -name __pycache__ -o -name '*.pyc' \) 2>/dev/null | head -5)
    [ -z "$f" ] || die "bytecode in the tree (it is gitignored, so git status cannot see it): $(echo $f). Delete it (find <tree> -name __pycache__ -exec rm -rf {} +) and run python with -B."
}
# rec_get FILE KEY -> the last value of KEY in a build record (empty if absent)
rec_get() { awk -F= -v k="$2" '$1 == k {v = substr($0, length(k) + 2)} END {print v}' "$1"; }
# notref_reasons RECORD -> one line per reason why a build is not the reference build; no output = a clean reference record. No record or a missing field is a reason too.
notref_reasons() {
    local rec=$1 k want v
    [ -n "$rec" ] && [ -f "$rec" ] || { echo "no build record: the state of the pins and the repos is unknown"; return 0; }
    for kv in IGNORE_PINS=0 PINS_CRITICAL_BAD=0 COMMON_CLEAN=1 DEVICE_CLEAN=1 UNCOVERED_DIRS=0; do
        k=${kv%%=*}; want=${kv#*=}; v=$(rec_get "$rec" "$k")
        [ "$v" = "$want" ] || echo "$k=${v:-<absent>} (reference build needs $want)"
    done
}
# uncovered_dirs ROOT ALLPINS COMMON [device.conf...]: print every directory device/*/*, vendor/*, product/* (relative to ROOT) that is neither inside (or the parent of) a project path
# of ALLPINS (source-pins-all.txt: "<path> <sha>") nor the common tree nor the directory of one of the given device.conf files. A missing ALLPINS covers nothing.
uncovered_dirs() {
    local root=$1 all=$2 common=$3 c d known; shift 3
    known=$(cd "$common" && pwd)
    # P2 (round 6): the directories pinned one by one in source-pins.txt that are not repo projects (the sync-script clones vendor/recovery, external/se_omapi) are covered;
    # a directory without any file (the empty device/xiaomi of the OrangeFox sync) holds no source and is not listed.
    local pinned; pinned=$(awk '$2 ~ /^[0-9a-f]{40}$/ {print $1}' "$common/source-pins.txt" 2>/dev/null || true)
    for c in "$@"; do [ -f "$c" ] && known="$known"$'\n'"$(cd "$(dirname "$c")" && pwd)"; done
    while IFS= read -r d; do
        printf '%s\n' "$known" | grep -qxF "$(cd "$root/$d" && pwd)" && continue
        printf '%s\n' "$pinned" | grep -qxF "$d" && continue
        [ -z "$(find "$root/$d" \( -type f -o -type l \) -print -quit 2>/dev/null)" ] && continue
        [ -f "$all" ] && awk -v d="$d" '$2 ~ /^[0-9a-f]{40}$/ {p=$1; if (p == d || index(d, p "/") == 1 || index(p, d "/") == 1) f=1} END {exit !f}' "$all" && continue
        printf '%s\n' "$d"
    done < <(cd "$root" && for x in device/*/* vendor/* product/*; do [ -d "$x" ] && printf '%s\n' "$x"; done)
}
# repo_pins: the normalised `repo manifest -r` of the source root (cwd): "<path> <40-hex>" per project, sorted. FAILS CLOSED: no repo, a failing repo,
# an empty list or a project without a 40-hex revision is an error (prints why to stderr, returns 1).
repo_pins() {
    command -v repo >/dev/null 2>&1 || { echo "the 'repo' tool is not installed or not in PATH: the full source pin compare cannot run" >&2; return 1; }
    local x; x=$(repo manifest -r --suppress-upstream-revision 2>/dev/null) || { echo "'repo manifest -r' failed (is this a repo checkout? run from the source root)" >&2; return 1; }
    printf '%s\n' "$x" | python3 -I -B "$HERE/repo_pins.py" || { echo "repo_pins.py refused the manifest" >&2; return 1; }
}

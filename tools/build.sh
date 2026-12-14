#!/bin/bash
# build.sh: build the OrangeFox recovery for ONE device and repack it into that device's flashable vendor_boot image (multi-device tree).
#
# usage (from the OrangeFox source root):
#   bash device/infinix/mt6878-common/tools/build.sh <device> [out dir] [--allow-other-zstd] [--ignore-pins] [--clean-out] [--require-final-manifest]
#   <device>   x6870_h781 or x6857b_h782 (another codename only once its repo has a device.conf without TBD values and a row in stock_bases.txt)
#   out dir    default ./out/ofox_images/<device> (must be empty or absent). Result: <out dir>/<IMAGE_NAME of device.conf>
#              (vendor_boot_ofox_<device>_<fw>.img) + SHA256SUMS. Build record: out/ofox_build_flags_<device>.txt.
#   --ignore-pins  build although a critical source pin, the COMMON_COMMIT pin or a sync-patch baseline differs (the image will NOT match the
#                  reference build and is untested).
#   --clean-out    see "One build at a time / shared out/" below. It keeps out/ofox_images and out/ofox_build_flags_*.txt (finished images and build records).
#   --require-final-manifest  refuse a manifest that is still marked SEED (see below). Use it for every reference build once the manifest is FINAL.
#
# One build at a time: the lock out/.ofox_build.lock is per source tree and covers ALL devices (patches are applied to the shared
# projects and OrangeFox's host-global /tmp/<2nd field of TARGET_PRODUCT>/fox_env.sh is shared).
# Shared out/: out/.ofox_last_device holds the device of the last build that passed the preflight checks. Building another device on top of it is refused: the
# reference images are clean-out builds, and "incremental after another device == clean" is UNPROVEN. Use --clean-out (deletes out/ after
# the lock is taken, a full rebuild) or a separate source root. --clean-out never deletes out/ofox_images (the finished images of every device)
# nor the build records out/ofox_build_flags_<device>.txt; it lists what it keeps. Still, copy a finished image out of the tree before building another device.
#
# The exact manifest (<device repo>/MANIFEST + common MANIFEST.variable) is the gate on the built ramdisk (see tools/check_frag1.py). While a manifest is
# marked SEED (generated from a release-1 ramdisk plus the reviewed release-2 changes, not from a build of this tree) this script and make_image.sh say
# so loudly, the image is named *_SEEDGATE_NOT_FOR_RELEASE.img (plus a marker file) and is NOT a verified reference build. After the first real build run
# tools/gen_manifest.py in two phases (phase 1 writes a review file, phase 2 writes FINAL only after every difference is explained), commit it, and build again with
# --require-final-manifest. The build record out/ofox_build_flags_<device>.txt carries IGNORE_PINS, PINS_CRITICAL_BAD, COMMON_CLEAN, DEVICE_CLEAN and (written by
# make_image.sh) RAMDISK_SHA256; gen_manifest.py refuses a record that is not clean or not bound to the ramdisk it is given.
# Source pins: every project of `repo manifest -r` must equal common/source-pins-all.txt; without the repo tool or that file the build stops (fail closed).
#
# Checks before the long build (all fail-closed): python3 zstd(1.5.5) patch sha256sum git awk; the tree layout (device repo next to the
# common repo, at the paths device.conf names; the 2nd field of every device's product is unique); no TBD in the conf; the COMMON_COMMIT of the
# conf equals the HEAD of a clean common checkout; stock base = the row in stock_bases.txt AND the hash of the file; patch 0003 is in the conf's
# PATCH list; no patch applied yet; projects clean / sync-patch baselines / source pins incl. the dmsetup file pin; bootable/recovery on branch
# fox_14.1; OUT, OUT_DIR, ANDROID_QUIET_BUILD, NOT_ORANGEFOX unset; the write-enabling knobs (OF_ENABLE_LAB, OF_USE_DMCTL, ...) unset. Every
# other FOX_*, OF_*, TW_* and OFOX_* variable of the caller's environment is unset (and listed) before envsetup: the build sees only what the
# vendorsetup.sh files export. FOX_BUILD_DEVICE is exported by this script (the device's guarded vendorsetup.sh reads it).
# After lunch (layer 4 of the safety design) the script asserts the environment, OrangeFox's own freshly written fox_env.sh (the stale file
# is removed BEFORE lunch) and get_build_var results; fox_env.sh must be unchanged after the build.
[ -n "${BASH_VERSION:-}" ] || exec bash "$0" "$@"
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
COMMON=$(cd "$HERE/.." && pwd)
# shellcheck source=lib.sh
. "$HERE/lib.sh"

USAGE="usage: bash <common dir>/tools/build.sh <device> [out dir] [--allow-other-zstd] [--ignore-pins] [--clean-out] [--require-final-manifest]"
ALLOW_ZSTD=0; IGNORE_PINS=0; CLEAN_OUT=0; REQ_FINAL=0; ARGS=()
for a in "$@"; do
    case "$a" in --allow-other-zstd) ALLOW_ZSTD=1;; --ignore-pins) IGNORE_PINS=1;; --clean-out) CLEAN_OUT=1;; --require-final-manifest) REQ_FINAL=1;; -*) die "unknown option $a. $USAGE";; *) ARGS+=("$a");; esac
done
set -- "${ARGS[@]+"${ARGS[@]}"}"
[ "$#" -ge 1 ] && [ "$#" -le 2 ] || die "$USAGE"
DEVICE=$1
[[ "$DEVICE" =~ ^[a-z0-9_]+$ ]] || die "bad device name '$DEVICE'"
ROOT=$(pwd)

# ---- layout: separate repos, the device dir is a sibling of the common dir.
# the device repo is a sibling of the common repo: device/infinix/<codename> next to device/infinix/mt6878-common
[ -f "$COMMON/../$DEVICE/device.conf" ] || die "device '$DEVICE': $COMMON/../$DEVICE/device.conf not found (clone the device repo next to the common repo)"
DTREE=$(cd "$COMMON/../$DEVICE" && pwd); CONF=$DTREE/device.conf
conf_check_syntax "$CONF"
[ "$(conf_get "$CONF" DEVICE)" = "$DEVICE" ] || die "$CONF: DEVICE does not equal '$DEVICE'"
if grep -qE '^[A-Z0-9_]+=.*\bTBD' "$CONF"; then die "$CONF still has TBD values: this device is a scaffold, not buildable"; fi
touch_fw_check "$CONF" "$DEVICE"
[ -f "$DTREE/MANIFEST" ] && [ -f "$COMMON/MANIFEST.variable" ] || die "missing $DTREE/MANIFEST or $COMMON/MANIFEST.variable: the exact manifest gate cannot run"
MSTATUS=$(manifest_status "$DTREE/MANIFEST"); manifest_banner "$MSTATUS" "$REQ_FINAL"
pyc_check "$COMMON" "$DTREE"
DEVICE_REL=$(conf_get "$CONF" DEVICE_REL); COMMON_REL=$(conf_get "$CONF" COMMON_REL)
[ "$DTREE" = "$ROOT/$DEVICE_REL" ] || die "the device tree must be at $DEVICE_REL inside the source root (found $DTREE)"
[ "$COMMON" = "$ROOT/$COMMON_REL" ] || die "the common tree must be at $COMMON_REL inside the source root (found $COMMON)"
LUNCH=$(conf_get "$CONF" LUNCH); PRODUCT=$(conf_get "$CONF" PRODUCT_OUT_NAME); FW=$(conf_get "$CONF" FW)
COMMON_COMMIT=$(conf_get "$CONF" COMMON_COMMIT)
# the values below reach `rm -rf` and paths: refuse anything but plain names / plain relative paths before any of that runs
[[ "$PRODUCT" =~ ^[a-z0-9_]+$ ]] || die "$CONF: PRODUCT_OUT_NAME '$PRODUCT' is not [a-z0-9_]+"
[[ "$FW" =~ ^[0-9A-Za-z._-]+$ ]] || die "$CONF: FW '$FW' is not [0-9A-Za-z._-]+"
for rel in "$DEVICE_REL" "$COMMON_REL"; do
    [[ "$rel" =~ ^[A-Za-z0-9_][A-Za-z0-9_./-]*$ ]] && [[ "/$rel/" != */../* ]] && [[ "/$rel/" != *//* ]] && [[ "/$rel/" != */./* ]] || die "$CONF: '$rel' is not a plain relative path (no '..', no leading '/')"
done
# OrangeFox_vendor.sh:40,46 reads /tmp/<2nd "_" field of TARGET_PRODUCT>/fox_env.sh. The 2nd field of the lunch product is the same for the
# twrp_<codename> product and the fox_<2nd field> TARGET_PRODUCT (x6870 / x6857b); it must be UNIQUE per device or two devices share (and cross-contaminate) the file.
FOXDIR=$(printf '%s' "${LUNCH%%-*}" | cut -d_ -f2); [ -n "$FOXDIR" ] || die "cannot derive the fox_env.sh directory from LUNCH=$LUNCH"
for oc in "$COMMON"/../*/device.conf; do
    [ -f "$oc" ] || continue
    [ "$(cd "$(dirname "$oc")" && pwd)" = "$DTREE" ] && continue
    ol=$(awk -F= '$1 == "LUNCH" {print substr($0, 7)}' "$oc" | head -1)
    [ "$(printf '%s' "${ol%%-*}" | cut -d_ -f2)" != "$FOXDIR" ] || die "$oc has the same fox_env.sh directory /tmp/$FOXDIR as $DEVICE (2nd field of the product must be unique per device)"
done
IMGNAME=$(conf_get "$CONF" IMAGE_NAME)
ROW=$(stock_row "$COMMON" "$DEVICE" "$FW"); STOCK_SHA=${ROW%% *}; STOCK_REL=${ROW#* }
STOCK_VB=$DTREE/$STOCK_REL
IMG_DIR=${2:-$ROOT/out/ofox_images/$DEVICE}
case "$IMG_DIR" in /*) ;; *) IMG_DIR=$ROOT/$IMG_DIR;; esac

[ -f "$ROOT/build/envsetup.sh" ] && [ -d "$ROOT/bootable/recovery" ] && [ -d "$ROOT/system/core" ] \
    || die "run this from the root of the OrangeFox fox_14.1 source tree (build/envsetup.sh not found here)"
if [ -e "$IMG_DIR" ] && [ -n "$(ls -A "$IMG_DIR")" ]; then
    echo "out dir is not empty: $IMG_DIR" >&2
    if [ -e "$IMG_DIR/SEEDGATE_NOT_FOR_RELEASE.txt" ] || [ -e "$IMG_DIR/NOTREFERENCE.txt" ]; then
        echo "this directory holds a SEEDGATE / NOTREFERENCE image (not a release): remove it with  rm -r '$IMG_DIR'  and run again. It is NOT a failed repack." >&2
    else
        echo "If an earlier run built the image but failed in the repack step, do not rebuild (hours). The raw output is" >&2
        echo "  $ROOT/out/target/product/$PRODUCT/vendor_boot.img   (NOT flashable; only if no later build replaced it)" >&2
        echo "repack alone:  rm -r '$IMG_DIR'  and  bash '$HERE/make_image.sh' $DEVICE --record '$ROOT/out/ofox_build_flags_$DEVICE.txt' --require-final-manifest '$ROOT/out/target/product/$PRODUCT/vendor_boot.img' '$IMG_DIR'" >&2
        echo "(drop --require-final-manifest while the manifest is still a SEED)" >&2
    fi
    exit 1
fi
# environment guards: the build must not inherit a write-enabling knob, and a caller cannot select another device (layer 4)
for v in OUT_DIR OUT ANDROID_QUIET_BUILD NOT_ORANGEFOX; do
    [ -z "${!v:-}" ] || die "$v is set in the environment (${!v}); unset it (see build.sh header / README)"
done
FORBIDDEN=(OF_ENABLE_LAB OF_ENABLE_FRP_ADDON OF_ENABLE_LPTOOLS OF_ENABLE_ALL_PARTITION_TOOLS OF_SUPPORT_VBMETA_AVB2_PATCHING FOX_PATCH_VBMETA_FLAG
           OF_PATCH_AVB20 OF_RECOVERY_AB_FULL_REFLASH_RAMDISK OF_AB_DEVICE_WITH_RECOVERY_PARTITION FOX_USE_DMCTL OF_USE_DMCTL FOX_USE_DATA_RECOVERY_FOR_SETTINGS
           FOX_SETTINGS_ROOT_DIRECTORY FOX_MISCELLANEOUS_ROOT_DIRECTORY OF_SUPPORT_ALL_BLOCK_OTA_UPDATES)
for v in "${FORBIDDEN[@]}"; do
    [ -z "${!v:-}" ] || die "$v is set in the environment: it would enable a write (or break the dmsetup design) this recovery must not do; unset it"
done
# a caller's FOX_BUILD_DEVICE of another device is refused; the others (FOX_*, OF_*, TW_*, OFOX_*) are removed from this process now
# (the forbidden ones were refused above). vendorsetup.sh re-exports what the build needs.
[ -z "${FOX_BUILD_DEVICE:-}" ] || [ "$FOX_BUILD_DEVICE" = "$DEVICE" ] || die "FOX_BUILD_DEVICE is '$FOX_BUILD_DEVICE' but you are building '$DEVICE'"
DROPPED=$(compgen -e | grep -E '^(FOX_|OF_|TW_|OFOX_)' | grep -vx FOX_BUILD_DEVICE || true)
for v in $DROPPED; do unset "$v"; done
[ -z "$DROPPED" ] || echo "unset from the environment before envsetup: $(echo $DROPPED)"
export FOX_BUILD_DEVICE=$DEVICE
for c in python3 zstd patch sha256sum git awk; do command -v "$c" >/dev/null || die "$c is required"; done
zstd_check "$ALLOW_ZSTD"
[ ! -f "$STOCK_VB" ] || { forbidden_base_check "$COMMON" "$STOCK_VB"; not_base_check "$COMMON" "$DEVICE" "$STOCK_VB"; }
[ -f "$STOCK_VB" ] && [ "$(sha256sum "$STOCK_VB" | cut -d' ' -f1)" = "$STOCK_SHA" ] \
    || die "$STOCK_REL (device $DEVICE, fw $FW) is missing or does not match sha256 $STOCK_SHA (common/stock_bases.txt)"

# ---- the common repo must be exactly the commit this device was built and tested with (separate repos: the README checks out both shas)
if [[ "$COMMON_COMMIT" =~ ^[0-9a-f]{40}$ ]] && [ "$(git -C "$COMMON" rev-parse HEAD 2>/dev/null || true)" = "$COMMON_COMMIT" ] \
   && [ -z "$(git -C "$COMMON" status --porcelain 2>&1)" ]; then
    echo "common repo: $COMMON_COMMIT (clean)"; COMMON_CLEAN=1
elif [ "$IGNORE_PINS" = 1 ]; then
    echo "WARNING: --ignore-pins: the common repo is not the COMMON_COMMIT of device.conf ($COMMON_COMMIT) or is not clean; the image is NOT the reference build." >&2
    COMMON_CLEAN=0
elif [[ "$COMMON_COMMIT" == PLACEHOLDER* ]]; then
    die "COMMON_COMMIT in device.conf is still the placeholder. Order: commit the common repo first (a clean tree), write the sha that git -C $COMMON rev-parse HEAD prints into device.conf, commit the device repo, then build. No push is needed: only the local HEAD and a clean tree are checked."
else
    die "COMMON_COMMIT=$COMMON_COMMIT (device.conf) is not the HEAD of a clean checkout of $COMMON (git -C $COMMON checkout <that sha>); --ignore-pins for a test build that is not the reference"
fi
DEVICE_HEAD=$(git -C "$DTREE" rev-parse HEAD 2>/dev/null || echo unknown)
DEVICE_DESCRIBE=$(git -C "$DTREE" describe --tags --always 2>/dev/null || echo unknown)
echo "device repo: $DEVICE_HEAD ($DEVICE_DESCRIBE)"
if [ "$DEVICE_HEAD" != unknown ] && [ -z "$(git -C "$DTREE" status --porcelain 2>/dev/null || true)" ]; then DEVICE_CLEAN=1
else DEVICE_CLEAN=0; echo "WARNING: the device repo has uncommitted changes or is not a git repo (recorded as not clean)." >&2; fi
PINS_CRITICAL_BAD=0

# ---- patches (from the conf, in order). 0003 is mandatory for every device: without it the image keeps live reflash and flash-to-both-slots paths.
REQUIRED_PATCHES=(0003-recovery-no-other-slot-writes.patch)
PATCH_DIRS=(); PATCH_FILES=()
while IFS= read -r line; do
    pd=${line%% *}; pf=${line#* }
    case "$pf" in common:*) pf=$COMMON/${pf#common:};; device:*) pf=$DTREE/${pf#device:};; *) die "bad PATCH line '$line' (want <dir> common:<path> | device:<path>)";; esac
    [ -f "$pf" ] || die "missing patch: $pf"
    PATCH_DIRS+=("$pd"); PATCH_FILES+=("$pf")
done < <(conf_all "$CONF" PATCH)
for rp in "${REQUIRED_PATCHES[@]}"; do
    printf '%s\n' "${PATCH_FILES[@]}" | grep -q "/$rp\$" || die "$CONF: required patch $rp is not in the PATCH list (the image would have live reflash / flash-both paths)"
done

APPLIED=0
LOCK="$ROOT/out/.ofox_build.lock"; LOCKED=0
revert_patches() {
    local rc=0 i; cd "$ROOT"
    for ((i = APPLIED - 1; i >= 0; i--)); do
        if patch -R -p1 --no-backup-if-mismatch -d "${PATCH_DIRS[$i]}" < "${PATCH_FILES[$i]}" > /dev/null; then echo "reverted: ${PATCH_FILES[$i]##*/}"
        else echo "ERROR: could not revert ${PATCH_FILES[$i]##*/} in ${PATCH_DIRS[$i]}" >&2; rc=1; fi
    done
    for ((i = 0; i < APPLIED; i++)); do
        patch -p1 --no-backup-if-mismatch --dry-run -d "${PATCH_DIRS[$i]}" < "${PATCH_FILES[$i]}" > /dev/null \
            || { echo "ERROR: ${PATCH_FILES[$i]##*/} is still applied or the tree changed after the revert" >&2; rc=1; }
    done
    local pdir
    if [ "$APPLIED" -gt 0 ]; then for pdir in $(printf '%s\n' "${PATCH_DIRS[@]}" | sort -u); do
        # a patch dir is the project itself (bootable/recovery) or the parent of it (`system` for system/core/...): check the git tree the patch touched
        gdir=$pdir; git -C "$pdir" rev-parse --git-dir >/dev/null 2>&1 || gdir=$pdir/core
        # a sync-patched project (system/core) is never clean: after the revert it must equal its pinned dirty-baseline (canonical diff sha) and have no
        # untracked files; every other patch dir must be fully clean
        local rbase; rbase=$(awk -v p="$gdir" '$1 == "dirty-baseline" && $2 == p {print $3}' "$PINS" 2>/dev/null || true)
        if [ -n "$rbase" ]; then
            [ -z "$(git -C "$gdir" status --porcelain 2>&1 | grep '^??' || true)" ] \
                && [ "$(git -C "$gdir" "${BASEDIFF[@]}" HEAD 2>&1 | sha256sum | cut -d' ' -f1)" = "$rbase" ] \
                || { echo "ERROR: $gdir is not clean after the revert: it differs from its sync-patch baseline or has untracked files (README 'If a build was killed')" >&2; rc=1; }
        else
            [ -z "$(git -C "$gdir" status --porcelain 2>&1)" ] || { echo "ERROR: $gdir is not clean after the revert (README 'If a build was killed')" >&2; rc=1; }
        fi
        # ignored, untracked files are invisible to `git status`; the preflight refuses them, so the revert check does too
        [ -z "$(git -C "$gdir" ls-files -o -i --exclude-standard 2>&1 || true)" ] || { echo "ERROR: $gdir has ignored untracked files after the revert (README 'If a build was killed')" >&2; rc=1; }
    done; fi
    APPLIED=0; return $rc
}
CH=""
# the build runs as a child in its own process group; on any exit (also SIGTERM/SIGINT/SIGHUP) it is stopped BEFORE the patches are reverted and the lock is
# released, so a second build can never take the lock while the first still writes out/ (TERM to the group, up to 10 s, then KILL).
stop_child() {
    [ -n "$CH" ] || return 0
    if kill -0 "$CH" 2>/dev/null; then
        kill -TERM -- "-$CH" 2>/dev/null || kill -TERM "$CH" 2>/dev/null || true
        for _i in 1 2 3 4 5 6 7 8 9 10; do kill -0 "$CH" 2>/dev/null || break; sleep 1; done
        kill -KILL -- "-$CH" 2>/dev/null || kill -KILL "$CH" 2>/dev/null || true
    fi
    wait "$CH" 2>/dev/null || true; CH=""
}
on_exit() { trap - EXIT TERM INT HUP; stop_child; cd "$ROOT" 2>/dev/null || true; revert_patches || true; if [ "$LOCKED" = 1 ]; then rmdir "$LOCK" 2>/dev/null || true; LOCKED=0; fi; }
trap on_exit EXIT
trap 'echo "build.sh: signal received, stopping the build and reverting the patches" >&2; exit 143' TERM INT HUP

mkdir -p "$ROOT/out"
if ! mkdir "$LOCK" 2>/dev/null; then
    echo "another build.sh is running in this source tree (lock $LOCK exists; the lock covers every device). Wait for it; do NOT touch the patches meanwhile." >&2
    echo "Only if you are sure none runs (kill -9, power loss): rmdir '$LOCK' and see README 'If a build was killed'." >&2; exit 1
fi
LOCKED=1
# shared out/: refuse a device change on a used out/ unless --clean-out
# --clean-out deletes everything in out/ EXCEPT the lock, the finished images (ofox_images), the build records (ofox_build_flags_*) and the kept ramdisks of a gate failure (ofox_gate_fail_*)
clean_out() {
    find "$ROOT/out" -mindepth 1 -maxdepth 1 ! -name .ofox_build.lock ! -name ofox_images ! -name 'ofox_build_flags_*' ! -name 'ofox_gate_fail_*' -exec rm -rf {} +
    echo "--clean-out: kept: $(cd "$ROOT/out" && ls -d ofox_images 'ofox_build_flags_'* 'ofox_gate_fail_'* 2>/dev/null | tr '\n' ' ')"
}
LAST=$(cat "$ROOT/out/.ofox_last_device" 2>/dev/null || true)
if [ -n "$LAST" ] && [ "$LAST" != "$DEVICE" ]; then
    if [ "$CLEAN_OUT" = 1 ]; then
        echo "--clean-out: out/ was last used for '$LAST'; deleting its build output (full rebuild for $DEVICE)"
        clean_out
    else
        die "out/ was last used for device '$LAST'. A clean-out build is the proven recipe: rerun with --clean-out (full rebuild), or use a separate source root."
    fi
elif [ "$CLEAN_OUT" = 1 ]; then clean_out; fi

# ---- Preflight a) local edits (bootable/recovery, vendor/recovery, update_engine, se_omapi clean; sync-patched projects at their baseline)
for pd in bootable/recovery vendor/recovery system/update_engine external/se_omapi; do
    git -C "$pd" rev-parse --git-dir >/dev/null 2>&1 || die "$pd is not a git tree: is this the OrangeFox source root?"
    [ -z "$(git -C "$pd" status --porcelain 2>&1)" ] || die "$pd is not clean; local edits would be built into the image (README 'If a build was killed')"
done
if [ "$(git -C bootable/recovery branch --show-current 2>/dev/null)" != fox_14.1 ]; then
    [ "$IGNORE_PINS" = 1 ] && { PINS_CRITICAL_BAD=1; echo "WARNING: bootable/recovery is not on branch fox_14.1; the branch name built into the recovery will differ." >&2; } \
        || die "bootable/recovery is not on branch fox_14.1 (detached HEAD?). README step 2: git -C bootable/recovery checkout -B fox_14.1 <pinned commit>"
fi
PINS=$COMMON/source-pins.txt    # shared by all devices: the OrangeFox source is one
BASEDIFF=(diff --full-index --no-color --no-ext-diff --no-textconv --no-renames -U3 --diff-algorithm=myers --src-prefix=a/ --dst-prefix=b/)
for pd in system/core build/make system/vold vendor/twrp; do
    base=$(awk -v p="$pd" '$1 == "dirty-baseline" && $2 == p {print $3}' "$PINS" 2>/dev/null || true)
    [ -z "$(git -C "$pd" status --porcelain 2>&1 | grep '^??' || true)" ] || die "$pd has untracked files (local additions would be built into the image)"
    # files hidden from `git status` on purpose (assume-unchanged, skip-worktree, .git/info/exclude, ignored files) are reported by these two commands
    [ -z "$(git -C "$pd" ls-files -v 2>&1 | grep -v '^H' || true)" ] || die "$pd has assume-unchanged / skip-worktree files (git ls-files -v shows them): local edits could be hidden"
    [ -z "$(git -C "$pd" ls-files -o -i --exclude-standard 2>&1 || true)" ] || die "$pd has ignored files that are not tracked (git ls-files -o -i --exclude-standard): they could be built into the image"
    cur=$(git -C "$pd" "${BASEDIFF[@]}" HEAD 2>&1 | sha256sum | cut -d' ' -f1)       # git diff HEAD: a STAGED edit changes the sha too
    if [ -z "$base" ]; then echo "WARNING: no dirty-baseline for $pd in source-pins.txt; local edits there are not checked." >&2
    elif [ "$cur" != "$base" ]; then
        echo "$pd differs from the sync-patch baseline (canonical diff sha256 $cur, expected $base)." >&2
        [ "$IGNORE_PINS" = 1 ] && { PINS_CRITICAL_BAD=1; echo "WARNING: --ignore-pins: continuing; the image will NOT match the reference build." >&2; } || exit 1
    fi
done
# b) no patch applied yet
for ((i = 0; i < ${#PATCH_FILES[@]}; i++)); do
    ! patch -R -p1 --no-backup-if-mismatch --dry-run -d "${PATCH_DIRS[$i]}" < "${PATCH_FILES[$i]}" > /dev/null 2>&1 \
        || die "${PATCH_FILES[$i]##*/} is already applied in ${PATCH_DIRS[$i]} (a killed earlier build?). README 'If a build was killed'."
done
# c) source pins. EVERY project of the reference tree is critical (the full `repo manifest -r` list is compared with source-pins-all.txt), not only a few.
# Fail closed: no `repo` tool, no source-pins-all.txt or a repo error stops the build (--ignore-pins: the build goes on, the record says PINS_CRITICAL_BAD=1).
ALLPINS=$COMMON/source-pins-all.txt; REPO_MANIFEST_R_SHA256=none
PINRE='^[A-Za-z0-9_./-]+ [0-9a-f]{40}$'
if [ -f "$PINS" ]; then
    NPIN=0; NCRIT=0
    while read -r pp ps; do
        NPIN=$((NPIN + 1)); ph=$(git -C "$pp" rev-parse HEAD 2>/dev/null || true)
        [ "$ph" = "$ps" ] || { NCRIT=$((NCRIT + 1)); echo "PIN MISMATCH (critical): $pp at '${ph:-not a git tree}', pins say $ps" >&2; }
    done < <(grep -E "$PINRE" "$PINS")
    # file pin: the prebuilt dmsetup that FOX_USE_DMSETUP ships. Line: "file-pin <path> <sha256>"
    while read -r _ fp fs; do
        [ "$(sha256sum "$fp" 2>/dev/null | cut -d' ' -f1)" = "$fs" ] || { NCRIT=$((NCRIT + 1)); echo "FILE PIN MISMATCH (critical): $fp" >&2; }
    done < <(grep -E '^file-pin [A-Za-z0-9_./-]+ [0-9a-f]{64}$' "$PINS")
    # the manifest repository commit
    MC=$(awk -F= '$1 == "manifest-repo-commit" {print $2}' "$PINS")
    { [ -n "$MC" ] && [ "$(git -C .repo/manifests rev-parse HEAD 2>/dev/null || true)" = "$MC" ]; } || { NCRIT=$((NCRIT + 1)); echo "MANIFEST COMMIT MISMATCH (critical): .repo/manifests is not at manifest-repo-commit ${MC:-<missing>}" >&2; }
    # the full list: every project of `repo manifest -r` against source-pins-all.txt
    if CUR=$(repo_pins); then
        REPO_MANIFEST_R_SHA256=$(printf '%s\n' "$CUR" | sha256sum | cut -d' ' -f1)
        if [ ! -f "$ALLPINS" ] || ! grep -qE "$PINRE" "$ALLPINS"; then
            NCRIT=$((NCRIT + 1)); echo "SOURCE PINS NOT GENERATED (critical): $ALLPINS is missing or empty. Generate it with: bash $HERE/gen_pins_all.sh  (refuses unless the tree is the pinned reference; the reviewer reads the printed count/sha256 and commits it BEFORE the common commit)" >&2
        else
            if grep -q '^# DRAFT' "$ALLPINS"; then NCRIT=$((NCRIT + 1)); echo "SOURCE PINS FILE IS A DRAFT (critical): $ALLPINS carries a '# DRAFT' line: the maintainer has not signed it off (README, MAINTAINER)" >&2; fi
            DIFFP=$(diff <(grep -E "$PINRE" "$ALLPINS" | LC_ALL=C sort) <(printf '%s\n' "$CUR" | LC_ALL=C sort) || true)
            if [ -n "$DIFFP" ]; then NCRIT=$((NCRIT + 1)); echo "REPO MANIFEST -r DIFFERS from source-pins-all.txt (critical), first lines:" >&2; printf '%s\n' "$DIFFP" | head -20 >&2; fi
        fi
        # local edits: only the four sync-patched projects may be dirty (their canonical diff sha is pinned above)
        if DIRTY=$(repo forall -c 'if [ -n "$(git status --porcelain 2>/dev/null)" ]; then echo "$REPO_PATH"; fi' 2>/dev/null); then
            for dp in $DIRTY; do
                awk -v p="$dp" '$1 == "dirty-baseline" && $2 == p {f=1} END {exit !f}' "$PINS" || { NCRIT=$((NCRIT + 1)); echo "DIRTY PROJECT (critical): $dp has local changes that are not a pinned sync-patch baseline" >&2; }
            done
        else NCRIT=$((NCRIT + 1)); echo "repo forall failed (critical): project cleanliness cannot be checked" >&2; fi
    else NCRIT=$((NCRIT + 1)); echo "FULL SOURCE PIN COMPARE NOT POSSIBLE (critical): see the message above. Install the repo tool (https://gerrit.googlesource.com/git-repo) and run from the source root." >&2; fi
    if [ "$NCRIT" -eq 0 ]; then echo "source pins: all $NPIN listed match; repo manifest -r equal to source-pins-all.txt ($(grep -cE "$PINRE" "$ALLPINS") projects)"; else echo "WARNING: $NCRIT source pin problem(s), all critical." >&2; fi
    if [ "$NCRIT" -gt 0 ]; then
        if [ "$IGNORE_PINS" = 1 ]; then PINS_CRITICAL_BAD=1; echo "WARNING: --ignore-pins: building with $NCRIT critical mismatch(es); NOT the reference build." >&2
        else die "Refusing to build: the source is not the pinned reference (README 'Source pins')."; fi
    fi
elif [ "$IGNORE_PINS" != 1 ]; then die "source-pins.txt is missing ($PINS); pass --ignore-pins to build anyway"
else PINS_CRITICAL_BAD=1; fi

# d) directories under device/*/*, vendor/*, product/* that are neither inside a repo project of source-pins-all.txt nor one of the device/common trees are not
# covered by any pin. Warn and record UNCOVERED_DIRS=<n> (the image is then named NOTREFERENCE); not a refusal: the host may hold unrelated directories.
UNCOVERED=$(uncovered_dirs "$ROOT" "$ALLPINS" "$COMMON" "$COMMON/.."/*/device.conf)
UNCOVERED_DIRS=$(printf '%s' "$UNCOVERED" | grep -c . || true)
if [ "$UNCOVERED_DIRS" -gt 0 ]; then echo "WARNING: $UNCOVERED_DIRS directories are not covered by any source pin (the image will be named NOTREFERENCE):" >&2; printf '%s\n' "$UNCOVERED" | sed 's/^/    /' >&2; fi

# ---- the preflight passed: out/ now counts as used by this device (a build that died at a check above leaves no mark)
echo "$DEVICE" > "$ROOT/out/.ofox_last_device"
# ---- 1. patches
for ((i = 0; i < ${#PATCH_FILES[@]}; i++)); do
    patch -p1 --no-backup-if-mismatch --dry-run -d "${PATCH_DIRS[$i]}" < "${PATCH_FILES[$i]}" > /dev/null || die "patch does not apply: ${PATCH_FILES[$i]##*/}"
    APPLIED=$((i + 1))
    patch -p1 --no-backup-if-mismatch -d "${PATCH_DIRS[$i]}" < "${PATCH_FILES[$i]}" > /dev/null || die "patch failed: ${PATCH_FILES[$i]##*/}"
    echo "applied: ${PATCH_FILES[$i]##*/}"
done

# ---- 2. build (only this device's product dir is removed)
rm -rf "out/target/product/$PRODUCT"
# OrangeFox's lunch writes /tmp/<2nd field of TARGET_PRODUCT>/fox_env.sh and OrangeFox_vendor.sh sources it over the process environment during
# the build (OrangeFox_vendor.sh:46-47). A stale file from an earlier lunch would win: remove it BEFORE lunch and require a fresh one after.
FOXENV=/tmp/$FOXDIR/fox_env.sh
rm -f "$FOXENV"; [ ! -e "$FOXENV" ] || die "cannot remove the stale $FOXENV (another user's file in /tmp/$FOXDIR?)"
STAMP=$ROOT/out/.ofox_lunch_stamp; : > "$STAMP"; sleep 1
# envsetup/vendorsetup scripts are not errexit/nounset/pipefail clean (SIGPIPE in `x | grep -q` pipes): switch all three off for envsetup, lunch and
# the build, as the proven reference builds ran. Everything in this region therefore needs an explicit `|| exit 1`.
set +euo pipefail
# FOX_BUILD_DEVICE must already be exported when envsetup runs: the device vendorsetup.sh is guarded by it, and without it BoardConfig.mk stops with "FOX_DEVICE_ENV is ''"
# (seen when it was exported after envsetup)
[ "${FOX_BUILD_DEVICE:-}" = "$DEVICE" ] || { echo "FOX_BUILD_DEVICE is '${FOX_BUILD_DEVICE:-}' before envsetup, expected $DEVICE: it must be exported BEFORE 'source build/envsetup.sh'" >&2; exit 1; }
source build/envsetup.sh; type lunch >/dev/null 2>&1 || { echo "envsetup did not define lunch" >&2; exit 1; }
export ALLOW_MISSING_DEPENDENCIES=true
lunch "$LUNCH" || { echo "lunch failed" >&2; exit 1; }
[ -n "$TARGET_PRODUCT" ] || { echo "no TARGET_PRODUCT after lunch" >&2; exit 1; }
[ "$(printf '%s' "$TARGET_PRODUCT" | cut -d_ -f2)" = "$FOXDIR" ] || { echo "TARGET_PRODUCT '$TARGET_PRODUCT' has another 2nd field than the expected '$FOXDIR'" >&2; exit 1; }
# --- layer 4a: the environment lunch is about to build with
[ "$FOX_COMMON_ENV" = 1 ] || { echo "FOX_COMMON_ENV is not 1 after envsetup: the common vendorsetup.sh did not run" >&2; exit 1; }
[ "$FOX_OPTIONS_ENV" = 1 ] || { echo "FOX_OPTIONS_ENV is not 1 after envsetup: the device vendorsetup.sh guard skipped" >&2; exit 1; }
[ "$FOX_DEVICE_ENV" = "$DEVICE" ] || { echo "FOX_DEVICE_ENV is '$FOX_DEVICE_ENV', expected $DEVICE" >&2; exit 1; }
[ "$OF_NO_REFLASH_CURRENT_ORANGEFOX" = 1 ] || { echo "OF_NO_REFLASH_CURRENT_ORANGEFOX is not 1" >&2; exit 1; }
[ "$FOX_USE_DMSETUP" = 1 ] || { echo "FOX_USE_DMSETUP is not 1" >&2; exit 1; }
[ "$FOX_DISABLE_UPDATEZIP" = 1 ] || { echo "FOX_DISABLE_UPDATEZIP is not 1 (an installer zip would write both slots)" >&2; exit 1; }
for v in "${FORBIDDEN[@]}"; do [ -z "${!v}" ] || { echo "$v is set after envsetup (${!v}): refusing, it would enable a write" >&2; exit 1; }; done
# --- layer 4b: OrangeFox's own record of that environment (the file the build reads back)
[ -f "$FOXENV" ] && [ "$FOXENV" -nt "$STAMP" ] || { echo "$FOXENV was not written by this lunch (missing or older than the start of this build)" >&2; exit 1; }
grep -qxF "declare -x ANDROID_BUILD_TOP=\"$(pwd -P)\"" "$FOXENV" \
    || { echo "$FOXENV does not name this source tree (another lunch on this host? a source path with \$ \" \` or \\ in it?)" >&2; exit 1; }
for kv in "FOX_COMMON_ENV=1" "FOX_OPTIONS_ENV=1" "FOX_DEVICE_ENV=$DEVICE" "OF_NO_REFLASH_CURRENT_ORANGEFOX=1" "FOX_USE_DMSETUP=1"; do
    grep -qxF "declare -x ${kv%%=*}=\"${kv#*=}\"" "$FOXENV" || { echo "$FOXENV lacks '${kv%%=*}=${kv#*=}'" >&2; exit 1; }
done
for v in "${FORBIDDEN[@]}"; do
    ! grep -qE "^declare -x $v=\"[^\"]" "$FOXENV" || { echo "$FOXENV sets $v to a value: refusing" >&2; exit 1; }
done
# --- layer 4c: BoardConfig results as make sees them (get_build_var on arbitrary BoardConfig variables: UNPROVEN until a real run; fails closed)
# get_build_var prints "This device does not have Treble enabled. This is unsafe." (a make `warning`) on STDOUT, twice per call, before the value (seen in a real build):
# only the LAST line is the value, and make warnings are dropped first. A call that fails (or prints nothing) fails the pipeline: callers fail closed.
gbv() { get_build_var "$1" 2>/dev/null | grep -v '^[^ ]*: warning: ' | tail -n1; }
GV=$(gbv BOARD_USES_RECOVERY_AS_BOOT) || GV=__failed__
[ "$GV" = false ] || { echo "get_build_var BOARD_USES_RECOVERY_AS_BOOT is '$GV', expected false (or get_build_var failed)" >&2; exit 1; }
GV=$(gbv TARGET_RECOVERY_DEVICE_DIRS) || GV=__failed__
[ "$GV" = "$COMMON_REL $DEVICE_REL" ] || { echo "get_build_var TARGET_RECOVERY_DEVICE_DIRS is '$GV', expected '$COMMON_REL $DEVICE_REL'" >&2; exit 1; }
GV=$(gbv OFOX_SPL) || GV=__failed__
[ "$GV" = "$(conf_get "$CONF" SPL)" ] || { echo "get_build_var OFOX_SPL is '$GV', device.conf SPL is '$(conf_get "$CONF" SPL)'" >&2; exit 1; }
GV=$(gbv OFOX_ANDROID_RELEASE) || GV=__failed__
[ "$GV" = "$(conf_get "$CONF" ANDROID_RELEASE)" ] || { echo "get_build_var OFOX_ANDROID_RELEASE is '$GV', device.conf ANDROID_RELEASE is '$(conf_get "$CONF" ANDROID_RELEASE)'" >&2; exit 1; }
GV=$(gbv TW_LOAD_VENDOR_MODULES) || GV=__failed__
GV=${GV//\"/}
[ "$GV" = "$(conf_get "$CONF" LOAD_MODULES)" ] || { echo "get_build_var TW_LOAD_VENDOR_MODULES is '$GV', device.conf LOAD_MODULES is '$(conf_get "$CONF" LOAD_MODULES)'" >&2; exit 1; }
# make-level forbidden variables, one soong_ui call (fails closed: the count of returned variables must match; UNPROVEN until a real run)
FV=$(build/soong/soong_ui.bash --dumpvars-mode --vars="${FORBIDDEN[*]}" 2>/dev/null) || { echo "dumpvars-mode failed" >&2; exit 1; }
[ "$(printf '%s\n' "$FV" | grep -c "^[A-Z0-9_]*='")" = "${#FORBIDDEN[@]}" ] || { echo "dumpvars-mode did not return all ${#FORBIDDEN[@]} variables" >&2; exit 1; }
! printf '%s\n' "$FV" | grep -q "^[A-Z0-9_]*='[^']" || { echo "forbidden variable set at make level: $(printf '%s\n' "$FV" | grep "='[^']")" >&2; exit 1; }
# --- layer 4d: the Android.mk marker, checked in minutes instead of after the full build. kati runs with --gen_all_targets, so `nothing` writes every recipe into the
# ninja file; the PREPARE recipe must show the parsed marker, no empty marker, and the passed `test -z` guards (all NFV per rule instance). (That the common Android.mk is
# parsed in this run is UNPROVEN until tried; if the counts are wrong the build stops here, fail closed.)
NFV=$(gbv OFOX_FORBIDDEN_VARS | wc -w)
[ "$NFV" -ge 1 ] || { echo "get_build_var OFOX_FORBIDDEN_VARS is empty: BoardConfigCommon.mk was not included" >&2; exit 1; }
build/soong/soong_ui.bash --make-mode nothing > "$ROOT/out/ofox_early_parse.log" 2>&1 || { echo "early parse (make nothing) failed, see $ROOT/out/ofox_early_parse.log" >&2; exit 1; }
NINJAS=$(ls "$ROOT"/out/build-"${TARGET_PRODUCT}"*.ninja 2>/dev/null); [ -n "$NINJAS" ] || { echo "no out/build-${TARGET_PRODUCT}*.ninja after the early parse" >&2; exit 1; }
# kati writes the recipe into build-*.ninja as `command = /bin/bash -c "<escaped>"` and escapes " $ \ and ` (kati strutil.cc EscapeShell): a marker with double quotes could never
# match. The marker is therefore written without any such character: `test 1x = 1x &&` (empty: `test x = 1x &&`). (Recipes over 100000 bytes go raw into an rspfile: the same text matches.)
# Every rule instance of the recipe carries all NFV guards, so the guard count must be a positive multiple of NFV.
N_OK=$(cat $NINJAS | grep -o 'test 1x = 1x &&' | wc -l); N_EMPTY=$(cat $NINJAS | grep -o 'test x = 1x &&' | wc -l); N_GUARD=$(cat $NINJAS | grep -o "test -z '' &&" | wc -l)
{ [ "$N_OK" -ge 1 ] && [ "$N_EMPTY" -eq 0 ] && [ "$N_GUARD" -ge "$NFV" ] && [ $((N_GUARD % NFV)) -eq 0 ]; } \
    || { echo "OFOX_MK_PARSED marker check FAILED in the ninja files (marker present $N_OK, marker empty $N_EMPTY, forbidden-variable guards $N_GUARD, wanted a positive multiple of $NFV): the common Android.mk was not parsed or a forbidden variable is set. Not building." >&2; exit 1; }
echo "early parse: PREPARE marker present ($N_OK), $N_GUARD forbidden-variable guards passed"
FOXENV_SHA=$(sha256sum < "$FOXENV")
RECORD=$ROOT/out/ofox_build_flags_$DEVICE.txt
[ ! -e "$RECORD" ] || mv -f "$RECORD" "$RECORD.prev"      # keep the previous record (RT11): a new record never silently replaces it
{ printf 'DEVICE=%s\nFW=%s\nCOMMON_COMMIT=%s\nDEVICE_HEAD=%s\n' "$DEVICE" "$FW" "$COMMON_COMMIT" "$DEVICE_HEAD"
  printf 'IGNORE_PINS=%s\nPINS_CRITICAL_BAD=%s\nCOMMON_CLEAN=%s\nDEVICE_CLEAN=%s\nREPO_MANIFEST_R_SHA256=%s\nZSTD=%s\nBUILD_USER=%s\n' "$IGNORE_PINS" "$PINS_CRITICAL_BAD" "$COMMON_CLEAN" "$DEVICE_CLEAN" "$REPO_MANIFEST_R_SHA256" "$(zstd --version 2>&1 | head -1)" "$(id -un)"
  printf 'UNCOVERED_DIRS=%s\nPINS_LISTED=%s\nPINS_ALL_COUNT=%s\nN_GUARD=%s\n' "$UNCOVERED_DIRS" "${NPIN:-0}" "$(grep -cE "$PINRE" "$ALLPINS" 2>/dev/null || echo 0)" "$N_GUARD"
  printf 'MANIFEST_STATUS=%s\n' "$MSTATUS"
  for v in $(conf_get "$CONF" RECORD_ENV); do printf '%s=%s\n' "$v" "${!v}"; done
  for v in $(conf_get "$CONF" RECORD_VARS); do printf '%s=%s\n' "$v" "$(gbv "$v")"; done
  for ((i = 0; i < ${#PATCH_FILES[@]}; i++)); do printf 'PATCH=%s %s\n' "${PATCH_FILES[$i]##*/}" "$(sha256sum < "${PATCH_FILES[$i]}" | cut -d' ' -f1)"; done
} > "$RECORD" || { echo "cannot write $RECORD" >&2; exit 1; }
JOBS=$(nproc 2>/dev/null || echo 8); [ "$JOBS" -le 32 ] || JOBS=32
# job control gives the child its own process group, so on_exit can stop make/ninja too (not only the subshell)
set -m
mka -j"$JOBS" adbd vendorbootimage < /dev/null & CH=$!
wait "$CH"; MKA_RC=$?; CH=""
set +m
[ "$MKA_RC" = 0 ] || { echo "build failed" >&2; exit 1; }
[ "$(sha256sum < "$FOXENV")" = "$FOXENV_SHA" ] || { echo "$FOXENV changed during the build (another lunch on this host): the image is not trustworthy, rebuild" >&2; exit 1; }
set -euo pipefail
BUILT=$ROOT/out/target/product/$PRODUCT/vendor_boot.img
[ -f "$BUILT" ] || die "build produced no $BUILT"

# ---- 3./4. patches off, repack with THIS device's stock base
revert_patches
MI_ARGS=(--record "$RECORD"); [ "$ALLOW_ZSTD" = 1 ] && MI_ARGS+=(--allow-other-zstd); [ "$REQ_FINAL" = 1 ] && MI_ARGS+=(--require-final-manifest)
if ! bash "$HERE/make_image.sh" "$DEVICE" "${MI_ARGS[@]+"${MI_ARGS[@]}"}" "$BUILT" "$IMG_DIR"; then
    echo "repack failed. Do not rebuild (hours). If the message above is a manifest-gate failure, the ramdisk was kept in $ROOT/out/ofox_gate_fail_$DEVICE and make_image.sh printed the phase-1 command." >&2
    echo "Retry the repack alone with the SAME options:  bash '$HERE/make_image.sh' $DEVICE ${MI_ARGS[*]} '$BUILT' '$IMG_DIR'" >&2; exit 1
fi
echo "raw build output, NOT flashable: $BUILT"
manifest_banner "$MSTATUS" "$REQ_FINAL" end
if [ "$MSTATUS" = SEED ]; then echo "done: SEEDGATE image (NOT for release, do not flash): $IMG_DIR/${IMGNAME%.img}_SEEDGATE_NOT_FOR_RELEASE.img"
elif [ -e "$IMG_DIR/NOTREFERENCE.txt" ]; then echo "done: NOTREFERENCE image (not the reference build, reasons in $IMG_DIR/NOTREFERENCE.txt): $IMG_DIR/${IMGNAME%.img}_NOTREFERENCE.img"
else echo "done, flashable image for $DEVICE only: $IMG_DIR/$IMGNAME"; fi

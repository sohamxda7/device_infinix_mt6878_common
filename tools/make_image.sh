#!/bin/bash
# make_image.sh: repack a built OrangeFox vendor_boot.img into the flashable image of ONE device, and refuse a ramdisk that is not safe.
#
# usage: make_image.sh <device> [--allow-other-zstd] [--require-final-manifest] [--record <build record>] <built vendor_boot.img> <out dir>
#   --record  the build record written by build.sh: this script appends RAMDISK_SHA256 (the sha256 of the checked ramdisk) and copies the record next to the image
#             (build_record.txt). gen_manifest.py refuses a record whose RAMDISK_SHA256 is not the ramdisk it is given.
#   A SEED manifest gives an image named *_SEEDGATE_NOT_FOR_RELEASE.img plus a marker file; the unsuffixed name is only ever written from a FINAL manifest.
#
# The build's own vendor_boot.img must NOT be flashed: it lacks the stock platform ramdisk fragment. This script takes only the recovery
# ramdisk (fragment 1) out of the built image and puts it into the device's stock vendor_boot (the row of stock_bases.txt): the stock
# platform fragment, DTB, header fields and bootconfig are copied byte-exact, the recovery fragment is recompressed with zstd -19 (after a
# 4-byte zero pad), and an AVB hash footer (algorithm NONE, fixed salt) pads the image to the partition size. The repack is run twice and
# the two results must be identical.
#
# Per-device parts (from <device repo>/device.conf and the common stock_bases.txt): the stock base file + its expected sha256, AVB salt,
# partition size, output names. Common parts: vendor_boot layout check, zstd 1.5.5, two-run determinism, size, AVB footer.
#
# LAST LINE OF DEFENCE (layer 5 of the safety design): tools/check_frag1.py runs on the built ramdisk BEFORE anything is repacked: slot-neutral
# twrp.flags (slotselect on /boot /init_boot /vendor_boot, unsuffixed, labels), no suffixed by-name string, no protected partition in the
# fstab files, device identity (prop.default), both layout tokens (NO_SLOT_SWITCH, NO_BOTH_SLOTS), the four protected-partition FFiles zips absent, the
# refusing update_engine_sideload stub, the patch 0003 markers in the recovery binary, and the common safety-file sha list
# (SAFETY_FILES.sha256), and the EXACT MANIFEST of the device (<device repo>/MANIFEST + common MANIFEST.variable): every ramdisk entry must equal its
# pinned line. While the manifest is marked SEED (generated from a release-1 ramdisk plus the reviewed release-2 changes, not from a build of this
# tree) this script says so loudly at the start and at the end, and the image is NOT a verified reference build; --require-final-manifest refuses a
# SEED manifest. After the repack the final image is compared with the stock base (tools/cmp_base.py): platform fragment, DTB, bootconfig and every
# header field must be byte-identical; only the recovery fragment may differ. A ramdisk built for another device cannot be repacked onto this device's stock base, and the image name
# carries the device and firmware, so it cannot be flashed by mistake.
#
# needs: python3, zstd 1.5.5, sha256sum. Another zstd version is refused unless --allow-other-zstd is given.
set -euo pipefail
export PYTHONDONTWRITEBYTECODE=1
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
COMMON=$(cd "$HERE/.." && pwd)
. "$HERE/lib.sh"
ALLOW_ZSTD=0; REQ_FINAL=0; RECORD_IN=""; ARGS=(); PREV=""
for a in "$@"; do if [ "$PREV" = --record ]; then RECORD_IN=$a; PREV=""; continue; fi; case "$a" in --allow-other-zstd) ALLOW_ZSTD=1;; --require-final-manifest) REQ_FINAL=1;; --record) PREV=--record;; *) ARGS+=("$a");; esac; done
[ -z "$PREV" ] || die "--record needs a file"
set -- "${ARGS[@]+"${ARGS[@]}"}"
[ "$#" = 3 ] || die "usage: $0 <device> [--allow-other-zstd] [--require-final-manifest] [--record <build record>] <built vendor_boot.img> <out dir>"
DEVICE=$1; BUILT=$2; OUT=$3
[[ "$DEVICE" =~ ^[a-z0-9_]+$ ]] || die "bad device name '$DEVICE'"
ROOT=$(cd "$COMMON/../../.." && pwd)    # the source root (device/infinix/<common> is three levels below it)
# the device repo is a sibling of the common repo (device/infinix/<codename> next to device/infinix/mt6878-common)
[ -f "$COMMON/../$DEVICE/device.conf" ] || die "device '$DEVICE': $COMMON/../$DEVICE/device.conf not found (clone the device repo next to the common repo)"
DTREE=$(cd "$COMMON/../$DEVICE" && pwd); CONF=$DTREE/device.conf; conf_check_syntax "$CONF"
pyc_check "$COMMON" "$DTREE"
[ "$(conf_get "$CONF" DEVICE)" = "$DEVICE" ] || die "$CONF: DEVICE != $DEVICE"
grep -qE '^[A-Z0-9_]+=.*\bTBD' "$CONF" && die "$CONF has TBD values: scaffold, not buildable"
touch_fw_check "$CONF" "$DEVICE"
FW=$(conf_get "$CONF" FW); NAME=$(conf_get "$CONF" IMAGE_NAME); STKNAME=$(conf_get "$CONF" STOCK_NAME)
SALT=$(conf_get "$CONF" AVB_SALT); PART_SIZE=$(conf_get "$CONF" PART_SIZE); PRODUCT=$(conf_get "$CONF" PRODUCT_OUT_NAME)
[[ "$PRODUCT" =~ ^[a-z0-9_]+$ ]] || die "$CONF: PRODUCT_OUT_NAME '$PRODUCT' is not [a-z0-9_]+"
[[ "$FW" =~ ^[0-9A-Za-z._-]+$ ]] || die "$CONF: FW '$FW' is not [0-9A-Za-z._-]+"
ROW=$(stock_row "$COMMON" "$DEVICE" "$FW"); STOCK_SHA=${ROW%% *}; STOCK_VB=$DTREE/${ROW#* }
[ ! -f "$STOCK_VB" ] || not_base_check "$COMMON" "$DEVICE" "$STOCK_VB"      # first: the other phone's / an older / the banned vendor_boot is named before anything else is looked at
# sanity: name carries device and firmware (the anti-mixup property)
case "$NAME" in "vendor_boot_ofox_${DEVICE}_${FW}.img") ;; *) die "$CONF: IMAGE_NAME must be vendor_boot_ofox_${DEVICE}_${FW}.img (got $NAME)";; esac

[ -f "$BUILT" ] || die "no built image: $BUILT"
BSZ=$(stat -c %s "$BUILT")
{ [ "$BSZ" -ge 4096 ] && [ "$(head -c 8 "$BUILT")" = "VNDRBOOT" ]; } || die "not a vendor_boot image (size $BSZ B, no VNDRBOOT magic): $BUILT"
case "$BUILT" in */out/target/product/*) [ "$(basename "$(dirname "$BUILT")")" = "$PRODUCT" ] || die "built image is from product dir '$(basename "$(dirname "$BUILT")")', not '$PRODUCT'";; esac
[ -f "$STOCK_VB" ] || die "missing $STOCK_VB"
MANIFEST=$DTREE/MANIFEST; VARIABLE=$COMMON/MANIFEST.variable
[ -f "$MANIFEST" ] && [ -f "$VARIABLE" ] || die "missing $MANIFEST or $VARIABLE: the exact manifest gate cannot run"
MSTATUS=$(manifest_status "$MANIFEST"); manifest_banner "$MSTATUS" "$REQ_FINAL"
[ -z "$RECORD_IN" ] || [ -f "$RECORD_IN" ] || die "no build record: $RECORD_IN"
# a SEED image can never carry the release name: the flash commands of the README name the unsuffixed file
if [ "$MSTATUS" = SEED ]; then NAME=${NAME%.img}_SEEDGATE_NOT_FOR_RELEASE.img; fi
# the BUILD RECORD decides whether the image is the reference build. Any of IGNORE_PINS=1, PINS_CRITICAL_BAD=1, COMMON_CLEAN=0, DEVICE_CLEAN=0, UNCOVERED_DIRS!=0, or no record at
# all, gives *_NOTREFERENCE.img + NOTREFERENCE.txt; with --require-final-manifest it is refused instead.
NOTREF=$(notref_reasons "$RECORD_IN")
if [ -n "$NOTREF" ]; then
    echo "NOT A REFERENCE BUILD:" >&2; printf '%s\n' "$NOTREF" | sed 's/^/    /' >&2
    [ "$REQ_FINAL" != 1 ] || die "refused by --require-final-manifest: this is not a reference build (reasons above)"
    [ "$MSTATUS" = SEED ] || NAME=${NAME%.img}_NOTREFERENCE.img
fi
if [ -e "$OUT/SEEDGATE_NOT_FOR_RELEASE.txt" ] || [ -e "$OUT/NOTREFERENCE.txt" ]; then die "$OUT holds a SEEDGATE / NOTREFERENCE image (not a release): remove it with  rm -r '$OUT'  and run again"; fi
[ -z "$(ls -A "$OUT" 2>/dev/null)" ] || die "out dir is not empty: $OUT"
for c in python3 zstd sha256sum; do command -v "$c" >/dev/null || die "$c is required"; done
zstd_check "$ALLOW_ZSTD"
forbidden_base_check "$COMMON" "$STOCK_VB"
not_base_check "$COMMON" "$DEVICE" "$STOCK_VB"
[ "$(sha256sum "$STOCK_VB" | cut -d' ' -f1)" = "$STOCK_SHA" ] || die "HASH MISMATCH: $STOCK_VB (expected $STOCK_SHA for $DEVICE $FW)"
echo "device $DEVICE, stock base: $STOCK_SHA"

OUT_EXISTED=0; [ -d "$OUT" ] && OUT_EXISTED=1
GATE_FAILED=0; GATE_KEEP=$ROOT/out/ofox_gate_fail_$DEVICE
cleanup_out() {
    local rc=$?
    if [ "$rc" -ne 0 ] && [ "$GATE_FAILED" = 1 ]; then      # keep what a failed gate looked at (the next step is gen_manifest.py phase 1 on THIS cpio; a rebuild takes hours)
        rm -rf "$GATE_KEEP"; mkdir -p "$GATE_KEEP"
        cp "$OUT"/frags/frag1_2_*.cpio "$OUT"/stock_frags/frag0_*.cpio "$OUT/built_vb.json" "$OUT/check.out" "$GATE_KEEP"/ 2>/dev/null || true
        echo "the ramdisk and the check output were kept in $GATE_KEEP" >&2
    fi
    if [ "$rc" -ne 0 ]; then
        if [ "$OUT_EXISTED" = 1 ]; then rm -rf "$OUT/frags" "$OUT/frags_final" "$OUT/stock_frags" "$OUT"/*.img "$OUT"/*.json "$OUT"/*.log "$OUT/SHA256SUMS" "$OUT"/*.txt 2>/dev/null; else rm -rf "$OUT"; fi
        echo "make_image.sh failed; partial out dir removed. Fix the cause, repeat only the repack." >&2
    fi
}
trap cleanup_out EXIT
mkdir -p "$OUT/frags"
python3 -I -B "$COMMON/tools/vb.py" vb "$BUILT" "$OUT/frags" > "$OUT/built_vb.json" 2> "$OUT/vb.err" || die "not a usable vendor_boot image: $BUILT"
rm -f "$OUT/vb.err"
python3 -I -B - "$OUT/built_vb.json" <<'PYEOF' || die "BUILT IMAGE LAYOUT UNEXPECTED"
import json, sys
j = json.load(open(sys.argv[1])); f = j["fragments"]
sys.exit(0 if (j["version"] == 4 and j["dtb_size"] == 0 and j.get("table_entries") == 2 and len(f) == 2
               and f[0]["type"] == 1 and f[0]["decompressed"] == 0 and f[1]["type"] == 2 and f[1]["name"] == "recovery") else 1)
PYEOF
n=$(ls "$OUT"/frags/frag1_2_*.cpio 2>/dev/null | wc -l || true); [ "$n" = 1 ] || die "expected exactly one recovery fragment, found $n"
FRAG1=$(ls "$OUT"/frags/frag1_2_*.cpio)
[ "$(head -c 6 "$FRAG1")" = "070701" ] || die "the recovery fragment is not a newc cpio"
RAMDISK_SHA=$(sha256sum "$FRAG1" | cut -d' ' -f1)
if [ -n "$RECORD_IN" ]; then   # bind the build record to THIS ramdisk now, even if the gate below refuses it (gen_manifest.py needs the record after a seed-error stop); a retry replaces the line
    { grep -v '^RAMDISK_SHA256=' "$RECORD_IN" || true; echo "RAMDISK_SHA256=$RAMDISK_SHA"; } > "$RECORD_IN.new" && mv "$RECORD_IN.new" "$RECORD_IN"
fi
# layer 5: every check of check_frag1.py must PASS on the built ramdisk (it prints one PASS/FAIL line per check)
# the device's SPL / release / touch-module list / persist pins come from device.conf; the base's fragment-0 modules.dep from the stock vendor_boot
SPL=$(conf_get "$CONF" SPL); REL=$(conf_get "$CONF" ANDROID_RELEASE); LMODS=$(conf_get "$CONF" LOAD_MODULES)
CHK_ARGS=(--spl "$SPL" --release "$REL" --load-modules "$LMODS" --manifest "$MANIFEST" --variable "$VARIABLE")
[ "$REQ_FINAL" = 1 ] && CHK_ARGS+=(--require-final)
GM_ARGS=(--spl "$SPL" --release "$REL" --load-modules "$LMODS")
while IFS= read -r pin; do if [ -n "$pin" ]; then CHK_ARGS+=(--persist-pin "$pin"); GM_ARGS+=(--persist-pin "$pin"); fi; done < <(conf_all "$CONF" PERSIST_PIN)
mkdir -p "$OUT/stock_frags"
python3 -I -B "$COMMON/tools/vb.py" vb "$STOCK_VB" "$OUT/stock_frags" > "$OUT/stock_vb.json" 2>/dev/null || die "the stock base is not a usable vendor_boot"
BASE0=$(ls "$OUT"/stock_frags/frag0_*.cpio 2>/dev/null | head -1); [ -n "$BASE0" ] || die "no fragment 0 in the stock base"
CHK_ARGS+=(--base-frag0 "$BASE0")
if ! python3 -I -B "$COMMON/tools/check_frag1.py" "$FRAG1" "$PRODUCT" "$COMMON" "${CHK_ARGS[@]}" 2>&1 | tee "$OUT/check.out"; then
    GATE_FAILED=1
    KF=$GATE_KEEP/$(basename "$FRAG1"); KB=$GATE_KEEP/$(basename "$BASE0")
    if [ "$MSTATUS" = SEED ]; then
      { echo "================================================================================"
        echo "The gate refused this ramdisk. If the ONLY failures are MANIFEST lines (the build differs from the SEED) this is the expected first-build stop: do not rebuild. Phase 1:"
        printf '  python3 -I -B %q %q --common %q --seed %q --record %q --review-out %q -- %q' "$COMMON/tools/gen_manifest.py" "$KF" "$COMMON" "$MANIFEST" "${RECORD_IN:-<build record: run via build.sh>}" "$GATE_KEEP/review_$DEVICE.txt" "$PRODUCT"
        printf ' %q' "${GM_ARGS[@]}" --base-frag0 "$KB"; echo
        echo "then read the review file and its printed summary (reviewer), replace every '?' class, and run phase 2: the same command with  --reviewed <file> --out $MANIFEST  instead of --review-out."
        echo "================================================================================"; } >&2
    else   # R4 (round 6): a FINAL that fails is NOT a first-build stop; phase 1 would be refused by gen_manifest.py (a FINAL is never regenerated)
        { echo "================================================================================"
          echo "The gate refused this ramdisk against a $MSTATUS manifest. This is NOT the expected first-build stop: do not run gen_manifest.py (it refuses a FINAL)."
          echo "Read the FAIL lines above: the build differs from the reviewed ramdisk (or the manifest was changed). Find out why before anything else."
          echo "================================================================================"; } >&2
    fi
    die "built ramdisk FAILED the safety checks above: not repacked"
fi
# list (do not fail) every path a device overrides from the common recovery/root (cp -rf: the device dir is copied last and wins)
for f in $(cd "$COMMON/recovery/root" 2>/dev/null && find . \( -type f -o -type l \) | sort); do
    [ -e "$DTREE/recovery/root/$f" ] || [ -L "$DTREE/recovery/root/$f" ] && echo "NOTE: device $DEVICE overrides the common file ${f#./}"
done
echo "built ramdisk is slot-neutral, carries the safety changes, and was built for $PRODUCT"
echo "recovery ramdisk: $RAMDISK_SHA ($(stat -c %s "$FRAG1") B)"
for run in 1 2; do
    python3 -I -B "$COMMON/tools/repack_vendor_boot.py" --stock-vb "$STOCK_VB" --recovery-cpio "$FRAG1" --avbtool "$COMMON/tools/avbtool.py" \
        --avb-salt "$SALT" --seam-pad 4 --out "$OUT/$NAME.run$run" > "$OUT/repack.run$run.log" 2>&1 || die "REPACK FAILED (run $run), see $OUT/repack.run$run.log"
done
cmp -s "$OUT/$NAME.run1" "$OUT/$NAME.run2" || die "REPACK NOT DETERMINISTIC"
mv "$OUT/$NAME.run1" "$OUT/$NAME"; rm "$OUT/$NAME.run2"
[ "$(stat -c %s "$OUT/$NAME")" = "$PART_SIZE" ] || die "the image is not $PART_SIZE bytes"
# re-extract the repacked image: the recovery ramdisk must equal the checked one, the gate runs once more on it, and everything outside the recovery
# fragment (platform fragment, DTB, bootconfig, header fields) must equal the stock base
mkdir -p "$OUT/frags_final"
python3 -I -B "$COMMON/tools/vb.py" vb "$OUT/$NAME" "$OUT/frags_final" > "$OUT/final_vb.json" 2>/dev/null || die "the final image does not parse"
FF=$(ls "$OUT"/frags_final/frag1_2_*.cpio 2>/dev/null | head -1); [ -n "$FF" ] || die "no recovery fragment in the final image"
cmp -s "$FF" "$FRAG1" || die "the recovery ramdisk in the final image differs from the checked one"
python3 -I -B "$COMMON/tools/check_frag1.py" "$FF" "$PRODUCT" "$COMMON" "${CHK_ARGS[@]}" > /dev/null || die "the final image FAILED the safety checks"
python3 -I -B "$COMMON/tools/cmp_base.py" "$STOCK_VB" "$OUT/$NAME" "$OUT/stock_vb.json" "$OUT/final_vb.json" || die "the final image differs from the stock base outside the recovery fragment"
rm -rf "$OUT/frags_final" "$OUT/stock_frags" "$OUT/stock_vb.json" "$OUT/final_vb.json" "$OUT/check.out"
[ -z "$RECORD_IN" ] || cp "$RECORD_IN" "$OUT/build_record.txt"
if [ "$MSTATUS" = SEED ]; then
    { echo "SEEDGATE: this image was built under a SEED manifest. The manifest gate compared the ramdisk with a seed that was NOT generated from a build of this tree,"
      echo "so the image is not a verified reference build. Do NOT flash it. Generate the FINAL manifest (tools/gen_manifest.py, two phases), then build again with --require-final-manifest."; } > "$OUT/SEEDGATE_NOT_FOR_RELEASE.txt"
fi
if [ -n "$NOTREF" ]; then
    { echo "NOTREFERENCE: this image is NOT the reference build. Reasons:"; printf '%s\n' "$NOTREF"; echo "Do not release it. Build again from clean, pinned trees (README) for a release."; } > "$OUT/NOTREFERENCE.txt"
fi
(cd "$OUT" && sha256sum "$NAME" > SHA256SUMS)
echo "image: $(sha256sum "$OUT/$NAME" | cut -d' ' -f1) ($PART_SIZE B, two identical runs)"
manifest_banner "$MSTATUS" "$REQ_FINAL" end
# a phone test of THIS recovery binary is recorded in <device repo>/ATTESTATION (one line per test run: recovery-sha256=<sha> image-sha256=<sha> date=<date> tests=S0-S6 result=PASS).
# It is not a gate precondition; the line below says whether this binary was tested. Only an attested binary is a tested release.
RSHA=$(python3 -I -B "$COMMON/tools/check_frag1.py" --entry-sha "$FRAG1" system/bin/recovery 2>/dev/null || true)
ATT=""; [ -f "$DTREE/ATTESTATION" ] && [ -n "$RSHA" ] && ATT=$(awk -v s="$RSHA" '{ok = 0; d = ""; for (i = 1; i <= NF; i++) { if ($i == "recovery-sha256=" s) ok++; if ($i == "tests=S0-S6") ok++; if ($i == "result=PASS") ok++; if ($i ~ /^date=/) d = substr($i, 6) } if (ok == 3) last = d} END {print last}' "$DTREE/ATTESTATION")
if [ -n "$ATT" ]; then echo "ATTESTED $ATT (recovery binary $RSHA: phone test S0-S6 PASS recorded in ATTESTATION)"
else echo "ATTESTATION: none for this recovery binary (${RSHA:-sha unknown}): the image is built to the reviewed manifest but this binary is not phone-tested"; fi
if [ "$MSTATUS" = SEED ]; then echo "written: $OUT/$NAME  (SEEDGATE image of a SEED manifest: NOT FOR RELEASE, do not flash)"
elif [ -n "$NOTREF" ]; then echo "written: $OUT/$NAME  (NOTREFERENCE image: not the reference build, reasons in NOTREFERENCE.txt; do not release)"
else echo "written: $OUT/$NAME  (device $DEVICE, firmware $FW ONLY: flash to the ACTIVE slot with the explicit suffix, see README)"; fi

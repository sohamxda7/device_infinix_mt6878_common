#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
repack_vendor_boot.py — brick-safe vendor_boot (header v4) repack for the MT6878 phones.

Preserves the stock PLATFORM fragment[0] and the stock DTB BYTE-EXACT, and
replaces ONLY the type-2 "recovery" fragment[1] with a new recovery ramdisk,
recompressed zstd-19 (the kernel has CONFIG_RD_ZSTD=y; zstd keeps 14.4 MB of headroom
under LK's mb_ramdisk assert, lz4 only ~3.2 MB) and PREFIXED BY 4 ZERO BYTES
(--seam-pad): LK lays frag0 and frag1 back to back, lz4-legacy has no end
marker, and without the zero word the kernel's unlz4 reads the zstd magic as a
chunk length and never unpacks TWRP or /init. The header's vendor_ramdisk_size and the fragment table's
recovery entry are recomputed; everything else is copied verbatim. Optionally
appends an AVB hash footer (--algorithm NONE) padded to the partition size,
mirroring the one verified same-device tree (hiddenruins).

This is the ONLY supported way to produce the image to flash. `mka vendorbootimage`
reassembles vendor_boot anew and drops the stock PLATFORM fragment -> brick.

Usage:
  python3 -I tools/repack_vendor_boot.py \
      --stock-vb  prebuilt/vendor_boot.img \
      --recovery-cpio out/.../ramdisk-recovery.cpio \
      --out       out/vendor_boot_twrp.img \
      [--avbtool /path/to/avbtool] [--zstd-level 19] [--part-size 67108864]

The recovery input is a RAW cpio (newc). If you have a compressed ramdisk,
decompress it first (tools/vb.py handles lz4-legacy/gzip/zstd).
"""
import sys; sys.dont_write_bytecode = True  # no stray __pycache__ (it is gitignored, so git status would not show it)
import sys, os, struct, subprocess, argparse, hashlib, tempfile

# vb.py (our own trusted tool, same dir) provides a robust lz4-legacy/gzip/zstd
# decompressor. Add the script's own dir explicitly (safe under python3 -I).
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from vb import decompress as _vb_decompress

PART_SIZE = 67108864
PLATFORM_TYPE, RECOVERY_TYPE = 1, 2
CPIO_MAGIC = b"070701"

def align(x, p): return (x + p - 1) // p * p
def sha(b): return hashlib.sha256(b).hexdigest()

def _to_raw_cpio(buf):
    """Return a RAW newc cpio, auto-decompressing lz4-legacy/gzip/zstd. FAIL-CLOSED:
    the build emits frag1 as lz4; feeding that straight in would double-compress into
    an UNBOOTABLE fragment (the old code only WARNed). If we cannot produce a cpio,
    we raise instead of silently shipping a brick."""
    if buf[:6] == CPIO_MAGIC:
        return "raw-cpio", buf
    kind, dec = _vb_decompress(buf)
    if dec[:6] == CPIO_MAGIC:
        return kind, dec
    raise SystemExit(
        f"repack: recovery input is '{kind}' and did NOT yield a newc cpio "
        f"(got magic {dec[:6]!r}). Refusing to double-compress into an unbootable "
        f"fragment. Decompress the build's frag1 to a raw cpio first.")

# --- minimal newc cpio parse/rebuild: surgical, preserves every other entry byte-exact ---
def _parse_newc(data):
    entries, i = [], 0
    while i + 110 <= len(data):
        if data[i:i+6] != CPIO_MAGIC:
            raise SystemExit(f"cpio: bad magic at {i}: {data[i:i+6]!r}")
        f = [int(data[i+6+k*8 : i+6+(k+1)*8], 16) for k in range(13)]
        filesize, namesize = f[6], f[11]
        hdr_end = i + 110
        name = data[hdr_end : hdr_end+namesize]
        name_pad = align(110+namesize, 4) - (110+namesize)
        dstart = hdr_end + namesize + name_pad
        fdata = data[dstart : dstart+filesize]
        nxt = dstart + filesize + (align(filesize, 4) - filesize)
        nm = name.rstrip(b"\0")
        entries.append(dict(fields=f, name=nm, data=fdata))
        i = nxt
        if nm == b"TRAILER!!!":
            break
    trailing = data[i:]          # bytes after the trailer (block padding), preserved
    return entries, trailing

def _rebuild_newc(entries, trailing=b""):
    out = bytearray()
    for e in entries:
        f = list(e["fields"])
        f[6] = len(e["data"])          # c_filesize
        f[11] = len(e["name"]) + 1     # c_namesize (incl trailing NUL)
        out += CPIO_MAGIC
        for k in range(13):
            out += b"%08x" % (f[k] & 0xffffffff)
        name = e["name"] + b"\0"
        out += name
        out += b"\0" * (align(110+len(name), 4) - (110+len(name)))
        out += e["data"]
        out += b"\0" * (align(len(e["data"]), 4) - len(e["data"]))
    return bytes(out) + trailing

def _patch_sepolicy_permissive(cpio, magiskpolicy, domains):
    """FALLBACK permissive lever: run magiskpolicy `permissive <domain>` on the /sepolicy
    entry inside the raw recovery cpio and rebuild. Primary lever is the build-time
    permissive.te (BOARD_SEPOLICY_DIRS). Only used if --magiskpolicy is supplied (that
    binary is NOT in-tree; source it externally). Round-trip of the parser is validated
    in __main__ --selftest before this is trusted."""
    entries, trailing = _parse_newc(cpio)
    # Hardening: refuse to patch unless the parser reproduces THIS cpio byte-exact,
    # so a layout the parser mishandles can never corrupt the ramdisk.
    if _rebuild_newc(entries, trailing) != cpio:
        raise SystemExit("repack: cpio round-trip identity failed on this recovery image; "
                         "refusing to patch /sepolicy (parser does not reproduce it byte-exact)")
    idx = next((k for k, e in enumerate(entries) if e["name"] in (b"sepolicy", b"./sepolicy")), None)
    if idx is None:
        raise SystemExit("repack: no /sepolicy entry in recovery cpio; cannot apply magiskpolicy")
    if entries[idx]["data"][:4] != b"\x8c\xff\x7c\xf9":   # SELinux monolithic policydb magic
        raise SystemExit("repack: /sepolicy is not a monolithic policydb (magic mismatch); refusing")
    with tempfile.TemporaryDirectory() as td:
        tin, tout = os.path.join(td, "sepolicy.in"), os.path.join(td, "sepolicy.out")
        open(tin, "wb").write(entries[idx]["data"])
        cmd = [magiskpolicy, "--load", tin, "--save", tout] + [f"permissive {d}" for d in domains]
        r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        if r.returncode != 0 or not os.path.exists(tout):
            raise SystemExit(f"repack: magiskpolicy failed: {r.stdout.decode(errors='replace')}")
        entries[idx]["data"] = open(tout, "rb").read()
    print(f"[repack] magiskpolicy permissive applied to /sepolicy for {len(domains)} domains "
          f"({len(cpio)} -> rebuilt)")
    return _rebuild_newc(entries, trailing)

LZ4_LEGACY_MAGIC = b"\x02\x21\x4c\x18"

def _lz4_legacy_walk_exact(buf, label):
    """Walk lz4-legacy framing exactly as the kernel's unlz4 does (magic words are
    skipped, a zero length ends the stream). FAIL-CLOSED unless the walk ends exactly at
    the end of buf. Returns 'terminated' or 'unterminated' (= last chunk ends at EOF)."""
    i = 0
    while i + 4 <= len(buf):
        (n,) = struct.unpack_from("<I", buf, i)
        if n == 0x184C2102:
            i += 4
            continue
        if n == 0:
            if any(buf[i:]):
                raise SystemExit(f"{label}: data after lz4-legacy zero terminator")
            return "terminated"
        if i + 4 + n > len(buf):
            raise SystemExit(f"{label}: lz4-legacy chunk at {i} runs past end ({n} B)")
        i += 4 + n
    if i != len(buf):
        raise SystemExit(f"{label}: {len(buf) - i} stray tail bytes after last lz4 chunk")
    return "unterminated"

def repack(stock_path, recovery_cpio, out_path, zstd_level=19, avbtool=None, part_size=PART_SIZE,
           magiskpolicy=None, permissive_domains=None, avb_salt=None, seam_pad=4):
    d = open(stock_path, "rb").read()
    if d[:8] != b"VNDRBOOT":
        raise SystemExit("not a vendor_boot image (no VNDRBOOT magic)")

    # --- parse header v4 (same field layout as tools/vb.py) ---
    ver, page, kaddr, raddr, vrsz = struct.unpack_from("<5I", d, 8)
    if ver != 4:
        raise SystemExit(f"expected header v4, got v{ver}")
    o = 28 + 2048                      # skip cmdline[2048]
    (tags,) = struct.unpack_from("<I", d, o); o += 4
    o += 16                            # skip name[16]
    hsz, dtbsz = struct.unpack_from("<II", d, o); o += 8
    (dtbaddr,) = struct.unpack_from("<Q", d, o); o += 8
    tsz, tnum, tesz, bcsz = struct.unpack_from("<4I", d, o)

    ro = align(hsz, page)
    do = ro + align(vrsz, page)
    to = do + align(dtbsz, page)
    bo = to + align(tsz, page)

    if tnum != 2:
        raise SystemExit(f"expected 2 fragments, got {tnum}")
    e0 = struct.unpack_from("<3I", d, to + 0 * tesz)   # (size, offset, type)
    e1 = struct.unpack_from("<3I", d, to + 1 * tesz)
    if e0[2] != PLATFORM_TYPE or e1[2] != RECOVERY_TYPE:
        raise SystemExit(f"unexpected fragment types {e0[2]},{e1[2]} (want 1,2)")

    frag0_raw = d[ro + e0[1]: ro + e0[1] + e0[0]]      # byte-exact PLATFORM fragment
    if len(frag0_raw) != e0[0]:
        raise SystemExit("truncated frag0")

    # --- obtain the RAW recovery cpio (auto-decompress the build's lz4 frag1; FAIL-CLOSED) ---
    raw_in = open(recovery_cpio, "rb").read()
    in_kind, cpio = _to_raw_cpio(raw_in)
    if in_kind != "raw-cpio":
        print(f"[repack] recovery input was {in_kind}; decompressed to raw cpio ({len(cpio)} B)")
    # --- optional FALLBACK permissive lever: magiskpolicy on frag1 /sepolicy (primary = build-time .te) ---
    if magiskpolicy and permissive_domains:
        cpio = _patch_sepolicy_permissive(cpio, magiskpolicy, permissive_domains)
    # --- compress the new recovery ramdisk zstd-19 ---
    p = subprocess.run(["zstd", f"-{zstd_level}", "-T1", "-q", "-c"],
                       input=cpio, stdout=subprocess.PIPE)
    frag1_new = p.stdout
    if p.returncode != 0 or frag1_new[:4] != b"\x28\xb5\x2f\xfd":
        raise SystemExit("zstd compression failed / bad magic")

    # --- Seam fix: lz4-legacy has no end marker. The bootloader copies [frag0][frag1][generic]
    # back to back with no padding, and the kernel's unlz4
    # (lib/decompress_unlz4.c:120-171, android14-6.1) treats the next 4 bytes after frag0's
    # last chunk as another chunk length. A zstd magic there = "Decoding failed" and the
    # TWRP frag + generic ramdisk (/init) are never unpacked. A 32-bit zero there is the
    # clean end-of-stream (decompress_unlz4.c:131-133) and init/initramfs.c unpack_to_rootfs
    # skips NUL bytes before probing the next magic. The zeros live INSIDE frag1, so frag0,
    # the DTB and the normal-boot layout stay byte-exact stock.
    if seam_pad:
        if frag0_raw[:4] != LZ4_LEGACY_MAGIC:
            raise SystemExit("seam pad requested but frag0 is not lz4-legacy")
        _lz4_legacy_walk_exact(frag0_raw, "frag0")
        frag1_new = b"\x00" * seam_pad + frag1_new
    # --- reassemble, recomputing only vendor_ramdisk_size + recovery table entry ---
    new_vrsz = len(frag0_raw) + len(frag1_new)
    header_region = bytearray(d[0:ro])
    struct.pack_into("<I", header_region, 24, new_vrsz)        # vendor_ramdisk_size

    ramdisk = frag0_raw + frag1_new
    ramdisk_pad = ramdisk + b"\x00" * (align(new_vrsz, page) - new_vrsz)
    dtb_region = d[do: do + dtbsz]
    dtb_pad = dtb_region + b"\x00" * (align(dtbsz, page) - dtbsz)
    table_region = bytearray(d[to: to + tsz])
    struct.pack_into("<I", table_region, 1 * tesz + 0, len(frag1_new))   # recovery size
    struct.pack_into("<I", table_region, 1 * tesz + 4, len(frag0_raw))   # recovery offset (= frag0 size)
    table_pad = table_region + b"\x00" * (align(tsz, page) - tsz)
    bc_region = d[bo: bo + bcsz]
    bc_pad = bc_region + b"\x00" * (align(bcsz, page) - bcsz)

    out = bytes(header_region) + ramdisk_pad + dtb_pad + table_pad + bc_pad
    if len(out) > part_size:
        raise SystemExit(f"ERROR: repacked image {len(out)} > partition {part_size} "
                         f"({len(out)-part_size} over). Recovery fragment too big.")
    open(out_path, "wb").write(out)

    if avbtool:
        cmd = [avbtool, "add_hash_footer", "--image", out_path,
               "--partition_name", "vendor_boot",
               "--partition_size", str(part_size),
               "--algorithm", "NONE"]
        # Optional fixed salt -> bit-for-bit reproducible footer. Without it avbtool
        # draws a random 32-B salt, so only salt+digest (64 B) differ run to run; the
        # image body is identical either way. Salt is not a secret (algorithm NONE).
        if avb_salt:
            bytes.fromhex(avb_salt)            # fail-closed on a malformed hex salt
            cmd += ["--salt", avb_salt]
        subprocess.run(cmd, check=True)

    final = os.path.getsize(out_path)
    print(f"[repack] frag0 preserved sha256 {sha(frag0_raw)[:16]} ({len(frag0_raw)} B)")
    print(f"[repack] recovery frag zstd-{zstd_level}: {len(cpio)} -> {len(frag1_new)} B "
          f"(incl. {seam_pad} B lz4-seam zero pad)")
    print(f"[repack] vendor_ramdisk_size {vrsz} -> {new_vrsz}")
    print(f"[repack] image body {len(out)} B; final (with footer={'yes' if avbtool else 'no'}) {final} B "
          f"/ {part_size} ({'OK' if final <= part_size else 'OVER'})")
    print(f"[repack] wrote {out_path}")
    return dict(frag0_sha=sha(frag0_raw), frag1_size=len(frag1_new), body=len(out), final=final)

def _selftest(cpio_path):
    """Prove the newc parser/rebuilder is byte-exact identity on a real recovery cpio
    before any magiskpolicy patch is trusted. Also decompresses first if needed."""
    raw = open(cpio_path, "rb").read()
    kind, cpio = _to_raw_cpio(raw)
    entries, trailing = _parse_newc(cpio)
    rebuilt = _rebuild_newc(entries, trailing)
    ok = (rebuilt == cpio)
    has_sepol = any(e["name"] in (b"sepolicy", b"./sepolicy") for e in entries)
    print(f"[selftest] input={kind} entries={len(entries)} trailing={len(trailing)}B "
          f"sepolicy={'yes' if has_sepol else 'NO'} round-trip={'IDENTICAL' if ok else 'DIFFERS'}")
    if not ok:
        # locate first diff for debugging
        n = min(len(rebuilt), len(cpio))
        d = next((k for k in range(n) if rebuilt[k] != cpio[k]), n)
        raise SystemExit(f"[selftest] FAIL: round-trip differs at byte {d} "
                         f"(lens {len(cpio)} vs {len(rebuilt)})")
    return ok

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--stock-vb")
    ap.add_argument("--recovery-cpio")
    ap.add_argument("--out")
    ap.add_argument("--zstd-level", type=int, default=19)
    ap.add_argument("--avbtool", default=None)
    ap.add_argument("--part-size", type=int, default=PART_SIZE)
    ap.add_argument("--avb-salt", default=None,
                    help="hex salt for add_hash_footer (reproducible footer); default: avbtool random")
    ap.add_argument("--seam-pad", type=int, default=4,
                    help="zero bytes prepended to frag1 so the kernel's unlz4 stops cleanly after "
                         "the lz4-legacy frag0. 0 reproduces an older layout that does not boot.")
    ap.add_argument("--magiskpolicy", default=None,
                    help="path to magiskpolicy binary (FALLBACK permissive lever; not in-tree)")
    ap.add_argument("--permissive-domain", action="append", default=[], dest="permissive_domains",
                    help="SELinux domain to make permissive via magiskpolicy (repeatable)")
    ap.add_argument("--selftest", default=None,
                    help="validate the newc cpio parser round-trip on this recovery cpio, then exit")
    a = ap.parse_args()
    if a.selftest:
        _selftest(a.selftest); return
    if not (a.stock_vb and a.recovery_cpio and a.out):
        ap.error("--stock-vb, --recovery-cpio and --out are required (unless --selftest)")
    repack(a.stock_vb, a.recovery_cpio, a.out, a.zstd_level, a.avbtool, a.part_size,
           a.magiskpolicy, a.permissive_domains, a.avb_salt, a.seam_pad)

if __name__ == "__main__":
    main()

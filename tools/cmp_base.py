#!/usr/bin/env python3
# cmp_base.py: the repack check of tools/make_image.sh. A final image may differ from its STOCK base only in the recovery ramdisk fragment (and the header
# fields that describe that fragment's size). Compares, byte for byte: the platform ramdisk fragment (raw, still compressed), the DTB, the bootconfig, every
# header field except the sizes of the recovery fragment, and every fragment-table field of the platform fragment.
# usage: python3 -I -B cmp_base.py <stock vendor_boot.img> <final vendor_boot.img> <stock vb.json> <final vb.json>   (the json files: `vb.py vb <img> <dir>` stdout)
# exit 0 = identical outside the recovery fragment; 1 = a difference (printed).
import sys; sys.dont_write_bytecode = True  # no stray __pycache__ (it is gitignored, so git status would not show it)
import json
import os
import sys

def align(x, p): return (x + p - 1) // p * p

def parts(img, j):
    d = open(img, "rb").read()
    page, hsz, vrsz, dtbsz = j["page"], j["header_size"], j["vendor_ramdisk_size"], j["dtb_size"]
    ro = align(hsz, page)
    do = ro + align(vrsz, page)
    to = do + align(dtbsz, page)
    bo = to + align(j.get("table_size", 0), page)
    frags = {f["idx"]: d[ro + f["offset"]: ro + f["offset"] + f["size"]] for f in j["fragments"]}
    return d[:hsz], frags, d[do:do + dtbsz], d[bo:bo + j.get("bootconfig_size", 0)]

def main(a):
    if len(a) != 5:
        print(__doc__, file=sys.stderr)
        return 2
    js, jf = json.load(open(a[3])), json.load(open(a[4]))
    bad = []
    skip = {"vendor_ramdisk_size", "fragments", "table_size", "bootconfig"}   # sizes of the recovery fragment and its table; bootconfig text is compared as bytes
    for k in sorted((set(js) | set(jf)) - skip):
        if js.get(k) != jf.get(k):
            bad.append("header field %s: stock %r, final %r" % (k, js.get(k), jf.get(k)))
    if js.get("bootconfig") != jf.get("bootconfig"):
        bad.append("bootconfig text differs")
    hs, fs, ds, bs = parts(a[1], js)
    hf, ff, df, bf = parts(a[2], jf)
    if len(js["fragments"]) != len(jf["fragments"]) or len(js["fragments"]) < 2:
        bad.append("fragment count differs")
    else:
        for k in ("type", "name", "comp", "decompressed", "size", "offset", "board_id_nonzero"):
            if js["fragments"][0].get(k) != jf["fragments"][0].get(k):
                bad.append("platform fragment %s: stock %r, final %r" % (k, js["fragments"][0].get(k), jf["fragments"][0].get(k)))
        if fs.get(0) != ff.get(0):
            bad.append("platform fragment (frag0) bytes differ from the stock base")
        if js["fragments"][1]["type"] != jf["fragments"][1]["type"] or js["fragments"][1]["name"] != jf["fragments"][1]["name"]:
            bad.append("recovery fragment type / name differs")
        f1s, f1f = js["fragments"][1], jf["fragments"][1]    # the recovery fragment's table fields that the bootloader reads (its size / offset legitimately differ)
        if f1f.get("comp") != "nul4+zstd":                 # the repack recompresses it with zstd after a 4-byte zero pad (repack_vendor_boot.py)
            bad.append("recovery fragment comp is %r, the repack writes 'nul4+zstd'" % f1f.get("comp"))
        if f1s.get("board_id_nonzero") != f1f.get("board_id_nonzero"):
            bad.append("recovery fragment board_id_nonzero: stock %r, final %r" % (f1s.get("board_id_nonzero"), f1f.get("board_id_nonzero")))
        fl = f1f.get("file")
        if fl and os.path.exists(fl) and f1f.get("decompressed") != os.path.getsize(fl):
            bad.append("recovery fragment decompressed length %r is not the size of its ramdisk (%d)" % (f1f.get("decompressed"), os.path.getsize(fl)))
    if ds != df:
        bad.append("DTB bytes differ from the stock base (%d vs %d B)" % (len(ds), len(df)))
    if bs != bf:
        bad.append("bootconfig bytes differ from the stock base")
    for b in bad:
        print("DIFF " + b)
    if not bad:
        print("final image equals the stock base outside the recovery fragment: frag0 %d B, DTB %d B, bootconfig %d B, %d header fields" % (len(fs.get(0, b"")), len(ds), len(bs), len(set(js) - skip)))
    return 1 if bad else 0

if __name__ == "__main__":
    sys.exit(main(sys.argv))

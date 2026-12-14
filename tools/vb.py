#!/usr/bin/env python3
"""Parse boot/vendor_boot/init_boot (v4) and dump ramdisk fragments, decompressing LZ4-legacy / gzip."""
import sys; sys.dont_write_bytecode = True  # no stray __pycache__ (it is gitignored, so git status would not show it)
import struct, sys, os, gzip, json

def lz4_block(src, out_max):
    dst = bytearray(); i = 0; n = len(src)
    while i < n:
        tok = src[i]; i += 1
        ll = tok >> 4
        if ll == 15:
            while True:
                b = src[i]; i += 1; ll += b
                if b != 255: break
        dst += src[i:i+ll]; i += ll
        if i >= n: break
        off = src[i] | (src[i+1] << 8); i += 2
        ml = tok & 15
        if ml == 15:
            while True:
                b = src[i]; i += 1; ml += b
                if b != 255: break
        ml += 4
        start = len(dst) - off
        if off >= ml:
            dst += dst[start:start+ml]
        else:
            for k in range(ml): dst.append(dst[start+k])
    return bytes(dst)

def decompress(buf):
    # The kernel's unpack_to_rootfs (init/initramfs.c) skips NUL bytes before probing
    # a compression magic; our recovery fragment starts with a 4-byte zero "lz4 seam" pad.
    nul = len(buf) - len(buf.lstrip(b'\0'))
    if 0 < nul < len(buf):
        kind, out = decompress(buf[nul:])
        return f'nul{nul}+{kind}', out
    if buf[:4] == b'\x02\x21\x4c\x18':
        out = bytearray(); i = 0; chunks = 0
        while i + 4 <= len(buf):
            if buf[i:i+4] == b'\x02\x21\x4c\x18':
                i += 4; continue
            sz = struct.unpack_from('<I', buf, i)[0]; i += 4
            if sz == 0 or i + sz > len(buf): break
            out += lz4_block(buf[i:i+sz], 8 << 20); i += sz; chunks += 1
        return 'lz4-legacy', bytes(out)
    if buf[:2] == b'\x1f\x8b':
        return 'gzip', gzip.decompress(buf)
    if buf[:4] == b'\x28\xb5\x2f\xfd':  # zstd frame magic — our repacked recovery fragment
        import subprocess
        p = subprocess.run(['zstd', '-d', '-c'], input=buf,
                           stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        return ('zstd', p.stdout) if (p.returncode == 0 and p.stdout) else ('zstd-ERROR', b'')
    return 'raw', buf

def align(x, p): return (x + p - 1) // p * p

def parse_vendor_boot(path, outdir):
    d = open(path, 'rb').read()
    assert d[:8] == b'VNDRBOOT', d[:8]
    (ver, page, kaddr, raddr, vrsz) = struct.unpack_from('<5I', d, 8)
    cmdline = d[28:28+2048].split(b'\0')[0].decode()
    o = 28 + 2048
    (tags, ) = struct.unpack_from('<I', d, o); o += 4
    name = d[o:o+16].split(b'\0')[0]; o += 16
    (hsz, dtbsz) = struct.unpack_from('<II', d, o); o += 8
    (dtbaddr,) = struct.unpack_from('<Q', d, o); o += 8
    info = dict(version=ver, page=page, kernel_addr=hex(kaddr), ramdisk_addr=hex(raddr),
                vendor_ramdisk_size=vrsz, cmdline=cmdline, tags=hex(tags), name=name.decode(),
                header_size=hsz, dtb_size=dtbsz, dtb_addr=hex(dtbaddr))
    if ver >= 4:
        (tsz, tnum, tesz, bcsz) = struct.unpack_from('<4I', d, o); o += 16
        info.update(table_size=tsz, table_entries=tnum, entry_size=tesz, bootconfig_size=bcsz)
    ro = align(hsz, page)
    do = ro + align(vrsz, page)
    to = do + align(dtbsz, page)
    bo = to + align(info.get('table_size', 0), page)
    frags = []
    os.makedirs(outdir, exist_ok=True)
    for k in range(info.get('table_entries', 0)):
        e = to + k * info['entry_size']
        (sz, off, typ) = struct.unpack_from('<3I', d, e)
        nm = d[e+12:e+12+32].split(b'\0')[0].decode()
        boardid = struct.unpack_from('<16I', d, e+44)
        raw = d[ro+off: ro+off+sz]
        kind, dec = decompress(raw)
        fn = os.path.join(outdir, f'frag{k}_{typ}_{nm or "noname"}.cpio')
        open(fn, 'wb').write(dec)
        frags.append(dict(idx=k, size=sz, offset=off, type=typ, name=nm, comp=kind,
                          decompressed=len(dec), tail_after_raw=None, file=fn,
                          board_id_nonzero=any(boardid)))
    info['fragments'] = frags
    if info.get('bootconfig_size'):
        info['bootconfig'] = d[bo:bo+info['bootconfig_size']].decode(errors='replace')
    open(os.path.join(outdir, 'dtb.bin'), 'wb').write(d[do:do+dtbsz])
    return info

def parse_boot(path, outdir):
    d = open(path, 'rb').read()
    assert d[:8] == b'ANDROID!'
    (ksz, rsz, osver, hsz) = struct.unpack_from('<4I', d, 8)
    rsv = struct.unpack_from('<4I', d, 24)
    (ver,) = struct.unpack_from('<I', d, 40)
    cmdline = d[44:44+1536].split(b'\0')[0].decode()
    sigsz = struct.unpack_from('<I', d, 44+1536)[0] if ver >= 4 else None
    page = 4096
    ro = page + align(ksz, page)
    info = dict(version=ver, kernel_size=ksz, ramdisk_size=rsz, os_version=hex(osver), header_size=hsz,
                cmdline=cmdline, signature_size=sigsz)
    if rsz:
        kind, dec = decompress(d[ro:ro+rsz])
        os.makedirs(outdir, exist_ok=True)
        fn = os.path.join(outdir, 'ramdisk.cpio'); open(fn, 'wb').write(dec)
        info.update(ramdisk_comp=kind, ramdisk_decompressed=len(dec), file=fn)
    # look for AVB footer
    if d[-64:-60] == b'AVBf':
        info['avb_footer'] = True
    return info

if __name__ == '__main__':
    kind, path, outdir = sys.argv[1:4]
    r = parse_vendor_boot(path, outdir) if kind == 'vb' else parse_boot(path, outdir)
    print(json.dumps(r, indent=1))

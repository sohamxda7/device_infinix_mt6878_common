#!/usr/bin/env python3
# check_frag1.py: the LAST LINE OF DEFENCE of the OrangeFox trees (layer 5 of the safety design), run by tools/make_image.sh on the
# recovery ramdisk (fragment 1, a newc cpio) of a built vendor_boot.img BEFORE it is repacked onto a device's stock base.
# It checks the OUTCOME in the built ramdisk, not the build recipe, so a device file that silently replaced a common file, a dropped
# BOARD_RECOVERY_IMAGE_PREPARE step or a changed upstream layout cannot pass.
#
# usage: python3 -I -B check_frag1.py <frag1.cpio> <product (PRODUCT_OUT_NAME)> <common dir> --spl S --release N --load-modules 'a.ko b.ko' --base-frag0 <stock frag0 cpio>
#            --manifest <device MANIFEST> [--variable <MANIFEST.variable>] [--require-final] [--persist-pin path:sha256]...
# exit 0 = every check passed; exit 1 = at least one FAILED line was printed. Read-only: nothing is written.
#
# Checks (each prints PASS or FAIL):
#   SLOTFLAGS  system/etc/twrp.flags: exactly one file; no slot placeholder / pin; /boot, /init_boot, /vendor_boot each exactly once, with the
#              UNSUFFIXED by-name path and `slotselect`; display="Vendor Boot" only on /vendor_boot; no `_a`/`_b` token; no other slotselect
#   NOSUFFIX   no by-name/..._a or _b string anywhere in the ramdisk
#   PROTECTED  no protected partition (persist, dtbo, vbmeta*, frp, nv*, proinfo, protect*, seccfg, efuse, otp, tee*, para, boot_para, tranfs,
#              lk, preloader) in twrp.flags / recovery.fstab
#   IDENTITY   prop.default ro.product.{system,vendor,odm}.device == the product of the device being built
#   TOKENS     reboot.xml: both "Switch to slot" items carry NO_SLOT_SWITCH; install.xml: both tw_is_slot_part conditions carry NO_BOTH_SLOTS
#              and none keeps the original value 1
#              install.xml: the "Install Ramdisk" button's tw_has_repack_tools condition carries NO_REPACK_BTN (once), the other two keep value 1
#   D5ZIPS     the four protected-partition FFiles zips (OF_DelFRP, OF_verity_crypt, OF_avb10, OF_avb20) are absent
#   D5DIRS     the three emptied FFiles folders (OF_DelFRP, OF_verity_crypt, OF_avb10) are absent (OF_avb20 stays, it holds OF_avb20.sh)
#   STUB       system/bin/update_engine_sideload is the refusing stub
#   PATCH0003  the recovery binary carries the three markers of patch 0003 and no FRP-addon constant
#   NOTOOLS    no lptools file in the ramdisk
#   SAFETYSHA  every path of <common dir>/SAFETY_FILES.sha256 is present with exactly that sha256
#   BLOCKDEV   every mount point / device node named in ANY non-ELF file (fstab files, rc files, scripts, extension-less files, zip members
#              and zips inside zips) is on the allowlist (tools/blockdev_allow.txt); raw /dev/sd* mmcblk nvme ufs nodes, mknod, insmod / modprobe /
#              finit_module / modules.load and the bare word persist in a script-like file are refused unless allowlisted; persist only in a
#              file pinned by --persist-pin path:sha256; no /persist entry; any ELF or zip inside a zip must be allowlisted
#   MANIFEST   the EXACT manifest: every ramdisk entry (path, type, mode, uid:gid, sha256 or link target) equals a line of the device's MANIFEST
#              file, no entry more or less, no duplicate / '..' / absolute / device-node entry; the few variable files are normalised per line by
#              the rules of MANIFEST.variable. A manifest marked SEED has `pending` lines that are only path/type/mode checked (their sha256 is printed)
#   LINKS      system/bin/gzip and gunzip are symlinks to toybox
#   BOOTSTRAP  system/bin/bootstrap/linker64 -> /system/bin/linker64, linker64 a real ELF
#   PROPS      prop.default release / security patch lines equal the device.conf values (--spl, --release)
#   BOOTHAL    no startable boot HAL, no vintf declaration of android.hardware.boot, no passthrough implementation library
#   MARKERS    patches 0001, 0002 and the fsck patch are in the built binaries
#   KSUN       no KernelSU Next / Magisk installer;  FEATURES  nano, App Manager, zip, FFiles present
#   MODDEP     modules.dep = the stock base's fragment-0 modules.dep + one line per touch module; .ko files = LOAD_MODULES
import sys; sys.dont_write_bytecode = True  # no stray __pycache__ (it is gitignored, so git status would not show it)
import hashlib
import io
import re
import sys
import zipfile

# The slot placeholders are assembled from pieces so that no file of the tree contains the literal old placeholder text
# (the tree's self-test greps every file for it).
PLACEHOLDERS = ("@" + "SLOT", "X6870" + "_" + "SLOT")
D5_ZIPS = ["OF_DelFRP", "OF_verity_crypt", "OF_avb10", "OF_avb20"]
D5_DIRS = ["OF_DelFRP", "OF_verity_crypt", "OF_avb10"]   # the FFiles folders that are removed with their zip (OF_avb20 keeps OF_avb20.sh)
MARKERS = [b"x6870_no_repack=", b"x6870_no_reflash=", b"tw_flash_both_slots ignored"]   # patch 0003 (keys are fixed gate markers)
FORBIDDEN_IN_BINARY = [b"enable_frp_addon", b"by-name/frp"]
LPTOOLS = {"lpmake", "lpadd", "lpflash", "lpunpack", "lpresize", "lpremove", "lpclear", "lpdump"}
PROTECTED_RE = re.compile(
    r"(?:^|/)(persist|dtbo(?:_[ab])?|vbmeta[a-z_]*|frp|nv[a-z0-9]*|proinfo|protect[0-9]|seccfg|efuse|otp|tee[0-9]?|para|boot_para|tranfs|lk[0-9]?|preloader[a-z0-9_]*)$")
SLOT_PARTS = {"/boot": "boot", "/init_boot": "init_boot", "/vendor_boot": "vendor_boot"}


# ---- BLOCKDEV allowlist

MP_OK = {"/system", "/system_ext", "/vendor", "/product", "/odm", "/vendor_dlkm", "/odm_dlkm", "/system_dlkm",
         "/data", "/metadata", "/misc", "/boot", "/init_boot", "/vendor_boot", "/usb_otg"}
LOGICAL_OK = {"system", "system_ext", "vendor", "product", "odm", "vendor_dlkm", "odm_dlkm", "system_dlkm"}
BYNAME_CFG_OK = {"userdata", "metadata", "misc", "boot", "init_boot", "vendor_boot"}
PROT_WORD = re.compile(r"(?i)(?<![A-Za-z0-9])(nvram|nvdata|nvcfg|proinfo|protect[0-9]|seccfg|efuse|otp|frp|tranfs|boot_para|preloader\w*|expdb|sec1|persist|dtbo\w*|vbmeta\w*|para|lk|tee[0-9]?|md1img|scp\w*|spmfw|sspm\w*|gz\w*|pi_img|logo|metadata_a)(?![A-Za-z0-9])")
BLK = re.compile(r"/dev/block\b[^\s\"'`;|&)<>]*|by-name/[^\s\"'`;|&)<>]*")
BYNAME = re.compile(r"by-name/([A-Za-z0-9_${}:\-]+)")

def is_cfg(base):
    return base in ("twrp.flags", "recovery.fstab") or base.startswith("fstab") or base.endswith(".fstab")

def script_like(n, m, dd):
    """a regular, non-ELF file that something may execute or interpret: by name, by shebang, by the executable bit, or an installer script"""
    if m & 0o170000 != 0o100000 or dd[:4] == b"\x7fELF":
        return False
    return (n.endswith((".rc", ".sh", ".py", ".pl", ".lua")) or dd.startswith(b"#!") or bool(m & 0o111)
            or n.endswith("update-binary") or n.endswith("updater-script") or is_cfg(n.rsplit("/", 1)[-1]))

def parse_allow(text):
    """lines: '<ramdisk path or zip!member>  <by-name partition|raw|dynamic|elf|zip|word:<w>|*>' (# comments). `*` = any kind (SELinux label tables)"""
    s = set()
    for ln in text.splitlines():
        ln = ln.split("#", 1)[0].strip()
        if ln:
            p, _, w = ln.rpartition(" ")
            s.add((p.strip(), w))
    return s

def cfg_problems(n, base, text):
    bad = []
    for ln in text.splitlines():
        code = "" if ln.lstrip().startswith("#") else ln.split(" #", 1)[0]
        tok = code.split()
        if not tok:
            continue
        if base == "twrp.flags":
            mp, dev = tok[0], (tok[2] if len(tok) > 2 else "")
            flags = " ".join(tok[3:]) if len(tok) > 3 else ""
        else:
            dev, mp = tok[0], (tok[1] if len(tok) > 1 else "")
            flags = " ".join(tok[2:])
        if mp not in MP_OK:
            bad.append("%s: mount point %s not allowed" % (n, mp)); continue
        if dev.startswith("/devices/"):
            if mp != "/usb_otg": bad.append("%s: %s on %s" % (n, dev, mp))
        elif dev.startswith("/dev/block/by-name/"):
            if dev[len("/dev/block/by-name/"):] not in BYNAME_CFG_OK: bad.append("%s: device %s not allowed" % (n, dev))
        elif dev in LOGICAL_OK:
            pass
        else:
            bad.append("%s: device %s not allowed" % (n, dev))
        if mp == "/misc" and base == "twrp.flags" and not ("flashimg=0" in flags and "backup=1" not in flags):
            bad.append("%s: /misc must keep flashimg=0 and no backup=1" % n)
        if mp == "/misc" and base != "twrp.flags" and re.search(r"flashimg|backup", flags):
            bad.append("%s: /misc flags" % n)
    return bad

RAWDEV = re.compile(r"/dev/(?:sd[a-z]|mmcblk|nvme|ufs)[A-Za-z0-9_]*")
DANGER = re.compile(r"(?<![A-Za-z0-9_-])(mknod|insmod|modprobe|finit_module|init_module|modules\.load[A-Za-z.]*)(?![A-Za-z0-9_])")
PERSIST_WORD = re.compile(r"(?i)(?<![A-Za-z0-9])persist(?![A-Za-z0-9])")


def expand(files, modes, bad):
    """-> list of (label, base, bytes, script_like or 'elf' or 'zip', mode) of every NON-ELF regular file (any name, any content) and, recursively,
    of every member of every zip. An ELF or a zip inside a zip is a source of its own kind: label + (elf|zip) in the allowlist, or it is reported."""
    srcs = []
    def walk_zip(label, dd, depth):
        try:
            zf = zipfile.ZipFile(io.BytesIO(dd))
            infos = [i for i in zf.infolist() if not i.is_dir()]
        except (zipfile.BadZipFile, OSError, ValueError, NotImplementedError):
            bad.append("unreadable zip %s" % label); return
        for i in infos:
            try:
                b = zf.read(i)
            except Exception:
                bad.append("unreadable zip member %s!%s" % (label, i.filename)); continue
            lab = label + "!" + i.filename
            base = i.filename.rsplit("/", 1)[-1]
            mode = (i.external_attr >> 16) & 0o177777
            if b[:4] == b"\x7fELF":
                srcs.append((lab, base, b, "elf", mode))
            elif b[:4] in (b"PK\x03\x04", b"PK\x05\x06"):
                srcs.append((lab, base, b, "zip", mode))
                if depth < 4: walk_zip(lab, b, depth + 1)
            else:
                srcs.append((lab, base, b, script_like(i.filename, 0o100000 | (mode & 0o777), b), mode))
    for n, dd in files.items():
        if modes.get(n, 0o100644) & 0o170000 != 0o100000:
            continue
        base = n.rsplit("/", 1)[-1]
        if dd[:4] == b"\x7fELF":
            continue
        if n.endswith(".zip") or dd[:4] in (b"PK\x03\x04", b"PK\x05\x06"):
            walk_zip(n, dd, 0)
            continue
        srcs.append((n, base, dd, script_like(n, modes.get(n, 0o100644), dd), modes.get(n, 0)))
    return srcs


def scan(files, modes, allow_pairs, persist_pins):
    """files: {name: bytes}; modes: {name: mode}; persist_pins: {path: sha256}. -> list of problem strings."""
    bad = []
    for n in files:
        if n == "persist" or n.startswith("persist/"):
            bad.append("ramdisk contains /persist: %s" % n)
    def allowed(label, kind):
        return ((label, kind) in allow_pairs or (label, "*") in allow_pairs or (label.split("!")[0] + "!*", kind) in allow_pairs)
    srcs = expand(files, modes, bad)
    for label, base, b, scr, _mode in srcs:
        if scr in ("elf", "zip"):
            if not allowed(label, scr):
                bad.append("%s: an %s inside a zip is not in the allowlist" % (label, scr.upper()))
            continue
        text = b.decode("latin-1")
        pinned = label in persist_pins and hashlib.sha256(b).hexdigest() == persist_pins[label]
        if label in persist_pins and not pinned:
            bad.append("%s: persist-pinned file changed" % label)
        if is_cfg(base) and "!" not in label:
            bad += cfg_problems(label, base, text)
            continue
        if allowed(label, "*"):
            continue
        for ln in text.replace("\r", "\n").splitlines():
            code = "" if ln.lstrip().startswith("#") else ln        # a '#' hides nothing unless it starts the line
            if not code.strip():
                continue
            if base.endswith(".rc"):
                for w in PROT_WORD.findall(code):
                    if not (pinned and w.lower() == "persist"):
                        bad.append("%s: protected name '%s' in rc: %s" % (label, w, code.strip()[:60]))
            if scr:
                for w in DANGER.findall(code):
                    if not allowed(label, "word:" + w):
                        bad.append("%s: '%s' is not in the allowlist: %s" % (label, w, code.strip()[:60]))
                if not base.endswith(".rc") and PERSIST_WORD.search(code) and not pinned and not allowed(label, "word:persist"):
                    bad.append("%s: the word persist in a script: %s" % (label, code.strip()[:60]))
            for x in BLK.findall(code) + RAWDEV.findall(code):
                m = BYNAME.search(x)
                if m:
                    part = m.group(1)
                    if re.search(r"[${}]", part): part = "dynamic"
                    if part.lower() == "persist" and pinned: continue
                    kind = part
                elif re.match(r"/dev/block/(mapper/|loop|dm-)", x):
                    continue
                else:
                    kind = "raw"
                if allowed(label, kind): continue
                if base.endswith(".rc") and kind == "dynamic" and re.match(r"\s*file\s+\S+\s+r\s*$", code): continue
                bad.append("%s: block device '%s' (%s) not in the allowlist" % (label, x[:60], kind))
    return bad


BOOTHAL_NAME = re.compile(r"android\.hardware\.boot|boot-hal|boot-default|bootctrl|bootctl")
BOOTHAL_IMPL = re.compile(r"^(?:android\.hardware\.boot@[0-9.]+-impl.*|bootctrl\..*)\.so$")
BCB_SET = b"Failed to set BCB message"            # an unpatched get_args (patch 0001 removes it)
BCB_CLEAR = b"Failed to clear BCB message"
WAIT_LIT = b"Start-up decrypt SKIPPED"           # patch 0002
FSCK_CALL = b" -f -c 10000 --debug-cache "        # fs_mgr check_fs
FSCK_MARK = b" (disabled in this recovery)"       # system_core patch 0001


def _walk(d):
    """STRICT newc walk shared by parse_cpio and parse_cpio_full. -> list of (name as stored, mode, uid, gid, data). Raises ValueError unless the archive is
    exactly what the kernel unpacks (init/initramfs.c): every header is 070701 with a real NUL-terminated name, nlink == 1 (nlink >= 2 makes the kernel link the
    entry to an earlier one with the same ino and write its body over the shared inode), no ino repeats, directories have no body, symlinks have a target, and only NUL bytes follow the first TRAILER!!! (the kernel starts a NEW archive after it)."""
    o, out, inos, links = 0, [], set(), set()
    while True:
        h = d[o:o + 110]
        if len(h) < 110 or h[:6] != b"070701":
            raise ValueError("not a newc cpio at offset %d" % o)
        if not re.fullmatch(rb"(?:[0-9a-fA-F]{8}){13}", h[6:]):        # the kernel reads each field with simple_strtoul (stops at the first non-hex byte, takes 0x, no sign/space/underscore); int(x,16) does not: only exactly 8 hex digits (mkbootfs writes lowercase; GNU cpio uppercase: both read the same)
            raise ValueError("header at offset %d: a field is not 8 hex digits (the gate and the kernel would read it differently)" % o)
        ino, mode, uid, gid, nlink, _mt, fsize, _dm, _dn, _rm, _rn, nsize, _ck = [int(h[6 + 8 * i:14 + 8 * i], 16) for i in range(13)]
        n0 = o + 110
        if nsize < 1 or n0 + nsize > len(d) or d[n0 + nsize - 1] != 0 or b"\0" in d[n0:n0 + nsize - 1]:
            raise ValueError("bad name field at offset %d (no NUL terminator, or a NUL inside the name)" % o)
        name = d[n0:n0 + nsize - 1].decode("latin-1")
        if name != "TRAILER!!!":
            for comp in (name[2:] if name.startswith("./") else name).split("/"):
                if comp in ("", ".", "..") and name not in (".", "./") or not re.fullmatch(r"[A-Za-z0-9._@+\[-]*", comp):
                    raise ValueError("%r: not a canonical entry name (empty, '.', '..' or an unusual character in a component)" % name)
        o = (n0 + nsize + 3) & ~3
        if o + fsize > len(d):
            raise ValueError("entry %s is truncated" % name)
        data = d[o:o + fsize]
        o = (o + fsize + 3) & ~3
        if name == "TRAILER!!!":
            if d[o:].strip(b"\0"):
                raise ValueError("%d non-NUL byte(s) after TRAILER!!!: the kernel would unpack them as a second archive" % len(d[o:].strip(b"\0")))
            return out
        if nlink != 1:
            raise ValueError("%s: nlink %d (must be 1: a hard link overwrites the earlier entry's data)" % (name, nlink))
        if ino in inos:
            raise ValueError("%s: ino %d repeats" % (name, ino))
        inos.add(ino)
        kind = mode & 0o170000
        if kind == 0o040000 and fsize:
            raise ValueError("%s: a directory with a body" % name)
        if kind == 0o120000 and not fsize:
            raise ValueError("%s: a symlink without a target" % name)
        if kind == 0o120000 and (b"\0" in data or b"by-name" in data or b"/dev/" in data or b".." in data.split(b"/") or data.startswith(b"dev/")):
            raise ValueError("%s: symlink target with a NUL, '..', /dev or by-name" % name)
        nn = name[2:] if name.startswith("./") else name
        parts = nn.split("/")
        if any("/".join(parts[:i]) in links for i in range(1, len(parts))):
            raise ValueError("%s: below a symlink of the same archive (a path alias: the kernel writes through the link)" % name)
        if kind == 0o120000:
            links.add(nn)
        out.append((name, mode, uid, gid, data))


def parse_cpio(d):
    """newc cpio -> list of (name without a leading ./, mode, data). Raises ValueError on a malformed or non-strict archive (see _walk)."""
    return [(n[2:] if n.startswith("./") else n, m, dd) for n, m, _u, _g, dd in _walk(d)]


# ---- the EXACT MANIFEST -------------------------------------------------------------------------------------------------------------------
# Manifest file (one per device, tab separated, '#' lines are comments, '#!' lines are header keys):
#     #! STATUS <SEED|FINAL>          SEED = generated from a release-1 ramdisk plus a reviewed delta, NOT from a real build of this tree
#     path <TAB> type(f|l|d) <TAB> mode(6 octal digits, with the file type) <TAB> uid:gid <TAB> sha256 | link target | - <TAB> tag
#     tag = pin | pending | var:<rule>
# pin       the entry must match exactly.   pending  (SEED only) path, type, mode and uid:gid must match; the content is NOT pinned (its sha256 is printed).
# var:<rule> the entry is checked by the rule of MANIFEST.variable: `keys` / `sub` normalise the volatile parts of the text and pin the sha256 of the
#            rest; `lineset` = the same SET of lines as the entry names (order free); `index` = a sha256 index of the ramdisk files, checked by meaning.
# MANIFEST.variable (common, tab separated): rule <TAB> file <TAB> kind(keys|sub|lineset|index) <TAB> pattern <TAB> reason. A new volatile file needs a new line
# with a reason; there is no whole-file exclusion.
VAR = "<VAR>"
TYPES = {0o100000: "f", 0o120000: "l", 0o040000: "d"}


def parse_cpio_full(d):
    """newc cpio -> list of (name as stored, mode, uid, gid, data), STRICT (see _walk). Names are NOT normalised."""
    return [(n, m, u, g, dd) for n, m, u, g, dd in _walk(d)]


def parse_variable(text):
    """-> {rule: [(file, kind, pattern, reason)]}; raises ValueError on a malformed or reason-less line"""
    rules = {}
    for n, ln in enumerate(text.splitlines(), 1):
        if not ln.strip() or ln.startswith("#"):
            continue
        t = ln.split("\t")
        if len(t) != 5 or t[2] not in ("keys", "sub", "lineset", "index") or not t[4].strip():
            raise ValueError("MANIFEST.variable line %d: want rule<TAB>file<TAB>keys|sub|lineset|index<TAB>pattern<TAB>reason" % n)
        re.compile(t[3])
        rules.setdefault(t[0], []).append((t[1], t[2], t[3], t[4]))
    return rules


def normalise(text, rule_lines):
    """text (str) -> text with the volatile parts replaced by <VAR>: `keys`: the value of lines whose key (before the first '=') fully matches;
    `sub`: every regex match inside any line."""
    for _f, kind, pat, _r in rule_lines:
        if kind == "keys":
            out = []
            for ln in text.split("\n"):
                k, eq, _v = ln.partition("=")
                if eq and re.fullmatch(pat, k) and ("\r" in _v or "\0" in _v):
                    raise ValueError("a CR or NUL byte in the ignored value of %s" % k)
                out.append(k + "=" + VAR if eq and re.fullmatch(pat, k) else ln)
            text = "\n".join(out)
        elif kind == "sub":
            text = re.sub(pat, VAR, text)
    return text


def entry_line(name, mode, uid, gid, data, var_rules=None):
    """-> (type, '%06o', 'uid:gid', value) of one ramdisk entry (value: sha256 of the content / of the normalised text, link target, or '-')"""
    t = TYPES.get(mode & 0o170000)
    if t == "f":
        return t, "%06o" % mode, "%d:%d" % (uid, gid), hashlib.sha256(data).hexdigest()
    if t == "l":
        return t, "%06o" % mode, "%d:%d" % (uid, gid), data.decode("latin-1")
    if t == "d":
        return t, "%06o" % mode, "%d:%d" % (uid, gid), "-"
    return "?", "%06o" % mode, "%d:%d" % (uid, gid), "-"


def parse_manifest(text):
    """-> (header {key: value}, {path: (type, mode, ugid, value, tag)}). Raises ValueError on a malformed line or a repeated path."""
    hdr, ents = {}, {}
    for n, ln in enumerate(text.split("\n"), 1):
        if not ln or (ln.startswith("#") and not ln.startswith("#!")):
            continue
        if ln.startswith("#!"):
            k, _, v = ln[2:].strip().partition(" ")
            hdr[k] = v.strip()
            continue
        t = ln.split("\t")
        if len(t) != 6 or t[1] not in ("f", "l", "d") or not re.fullmatch(r"[0-7]{6}", t[2]) or not re.fullmatch(r"\d+:\d+", t[3]) \
                or not (t[5] in ("pin", "pending") or t[5].startswith("var:")):
            raise ValueError("manifest line %d is malformed" % n)
        if t[0] in ents:
            raise ValueError("manifest line %d repeats the path %s" % (n, t[0]))
        ents[t[0]] = tuple(t[1:])
    if hdr.get("STATUS") not in ("SEED", "FINAL"):
        raise ValueError("manifest header lacks '#! STATUS SEED|FINAL'")
    return hdr, ents


def norm_digest(cpio_bytes, variable_text):
    """sha256 of the ramdisk CONTENT with the stamps of MANIFEST.variable removed: the sha256 of the manifest rows (everything but the #! header) that the
    ramdisk generates. Two builds of one tree give the same value; this is the 'equal modulo stamps' sha of the README."""
    t = gen_manifest_text(cpio_bytes, variable_text, "FINAL")
    return hashlib.sha256("".join(l + "\n" for l in t.split("\n") if l and not l.startswith("#!")).encode()).hexdigest()


def manifest_check(cpio_bytes, manifest_text, variable_text, require_final=False):
    """-> (problems [str], pending [(path, sha256)], status). Pure function. Every problem names the path."""
    bad, pend = [], []
    try:
        hdr, man = parse_manifest(manifest_text)
        rules = parse_variable(variable_text)
        raw = parse_cpio_full(cpio_bytes)
    except (ValueError, re.error) as e:
        return ["manifest gate cannot run: %s" % e], [], "?"
    status = hdr["STATUS"]
    if status == "FINAL":    # a FINAL is only ever written by gen_manifest.py phase 2: its header binds the review, the seed, the build record and THIS ramdisk
        for k in ("REVIEW-SHA256", "NORM-SHA256", "RAMDISK-SHA256", "SEED-SHA256", "BUILD-RECORD-SHA256", "COMMON_COMMIT"):
            if not hdr.get(k):
                bad.append("a FINAL manifest lacks the header '#! %s' (it was not written by gen_manifest.py phase 2)" % k)
        # R1: the hashes that bind the FINAL to its review, seed and build record must have the SHAPE of a hash, and the test-only generator's output
        # (`#! GENERATED synthetic`, `synthetic-test-value`) is never a FINAL. The true binding to the review is the human reading of the MANIFEST diff (CONTRIBUTING).
        if "GENERATED" in hdr or any("synthetic" in v.lower() or "generated" in v.lower() for v in hdr.values()):
            bad.append("the FINAL manifest carries a GENERATED / synthetic marker: it is the test-only generator's output, not a reviewed FINAL")
        for k in ("REVIEW-SHA256", "NORM-SHA256", "RAMDISK-SHA256", "SEED-SHA256", "BUILD-RECORD-SHA256", "RECOVERY-SHA256"):
            v = hdr.get(k)
            if v and (not re.fullmatch(r"[0-9a-f]{64}", v) or len(set(v)) < 4):
                bad.append("the FINAL manifest header '#! %s' is not a 64-hex sha256 (%r): it was not written by gen_manifest.py phase 2" % (k, v[:24]))
        if hdr.get("COMMON_COMMIT") and not re.fullmatch(r"[0-9a-f]{40}", hdr["COMMON_COMMIT"]):
            bad.append("the FINAL manifest header '#! COMMON_COMMIT' is not a 40-hex commit (%r)" % hdr["COMMON_COMMIT"][:24])
        # RAMDISK-SHA256 (raw) is the ramdisk the FINAL was generated from: information only, a rebuild differs in the stamps. The binding is NORM-SHA256.
        if hdr.get("NORM-SHA256"):
            try: nd = norm_digest(cpio_bytes, variable_text)    # R3: a CR/NUL in an ignored stamp value is a FAIL line, not a traceback
            except ValueError as e: bad.append("the FINAL manifest cannot be compared: %s" % e); nd = None
            if nd is not None and hdr["NORM-SHA256"] != nd:
                bad.append("the FINAL manifest belongs to another ramdisk (NORM-SHA256 differs: content outside the stamps differs)")
    if require_final and status != "FINAL":
        bad.append("the manifest is marked %s, not FINAL: it was not generated from a real build of this tree (build.sh / make_image.sh --require-final-manifest)" % status)
    seen = {}
    for name, mode, uid, gid, data in raw:
        n = name[2:] if name.startswith("./") else name
        if n in (".", ""):
            continue
        if n.startswith("/") or ".." in n.split("/"):
            bad.append("%s: absolute or '..' entry name" % name)
        if n in seen:
            bad.append("%s: duplicate entry in the ramdisk (a later entry would silently win)" % n)
        seen[n] = (mode, uid, gid, data)
        if mode & 0o170000 not in TYPES:
            bad.append("%s: not a regular file, symlink or directory (mode %06o)" % (n, mode))
    for n in sorted(set(seen) - set(man)):
        bad.append("%s: in the ramdisk, not in the manifest (%s %06o)" % (n, TYPES.get(seen[n][0] & 0o170000, "?"), seen[n][0]))
    for n in sorted(set(man) - set(seen)):
        bad.append("%s: in the manifest, missing from the ramdisk" % n)
    reg = {n for n, v in seen.items() if v[0] & 0o170000 == 0o100000}
    for n in sorted(set(seen) & set(man)):
        mode, uid, gid, data = seen[n]
        t, mo, ug, val = entry_line(n, mode, uid, gid, data)
        mt, mmo, mug, mval, tag = man[n]
        if t != mt:
            bad.append("%s: type %s, manifest says %s" % (n, t, mt)); continue
        if mo != mmo:
            bad.append("%s: mode %s, manifest says %s" % (n, mo, mmo))
        if ug != mug:
            bad.append("%s: uid:gid %s, manifest says %s" % (n, ug, mug))
        if tag == "pin":
            if val != mval:
                bad.append("%s: %s differs from the manifest (%s... want %s...)" % (n, "link target" if t == "l" else "content", val[:12], mval[:12]))
        elif tag == "pending":
            if status != "SEED":
                bad.append("%s: a pending line in a %s manifest" % (n, status))
            elif t == "f":
                pend.append((n, val))
        else:
            rule = tag[4:]
            lines = rules.get(rule)
            if not lines or t != "f":
                bad.append("%s: rule '%s' unknown or the entry is not a regular file" % (n, rule)); continue
            if any(f != n for f, _k, _p, _r in lines):
                bad.append("%s: rule '%s' names another file" % (n, rule)); continue
            kinds = {k for _f, k, _p, _r in lines}
            if kinds <= {"keys", "sub"}:
                try:
                    h = hashlib.sha256(normalise(data.decode("latin-1"), lines).encode("latin-1")).hexdigest()
                except ValueError as e:
                    bad.append("%s: %s" % (n, e)); continue
                if h != mval:
                    bad.append("%s: content differs outside the variable lines of rule '%s'" % (n, rule))
            elif kinds == {"lineset"}:
                want = set(seen) | {"."}
                got = data.decode("latin-1").split("\n")
                if got and got[-1] == "": got.pop()
                if len(got) != len(set(got)) or set(got) != want:
                    extra, miss = sorted(set(got) - want), sorted(want - set(got))
                    bad.append("%s: not the set of ramdisk entries (extra %s, missing %s)" % (n, extra[:3], miss[:3]))
            elif kinds == {"index"}:
                skip = re.compile("|".join("(?:%s)" % p for _f, _k, p, _r in lines))
                idx, dup = {}, False
                for ln in data.decode("latin-1").split("\n"):
                    if not ln: continue
                    h, sep, p = ln.partition("  ")
                    if not sep or not re.fullmatch(r"[0-9a-f]{64}", h):
                        bad.append("%s: malformed index line" % n); continue
                    p = p[2:] if p.startswith("./") else p
                    if p in idx: dup = True
                    idx[p] = h
                want = {x for x in reg if not skip.fullmatch(x)}
                if dup or set(idx) != want:
                    bad.append("%s: the index names %s, the ramdisk files are %s (extra %s, missing %s)" % (n, len(idx), len(want), sorted(set(idx) - want)[:3], sorted(want - set(idx))[:3]))
                for p, h in idx.items():
                    if p in seen and hashlib.sha256(seen[p][3]).hexdigest() != h:
                        bad.append("%s: stale hash for %s" % (n, p)); break
            else:
                bad.append("%s: rule '%s' mixes kinds" % (n, rule))
    return bad, pend, status


def gen_manifest_text(cpio_bytes, variable_text, status, header_lines=(), pending=(), overrides=None):
    """manifest text of a ramdisk (used by tools/gen_manifest.py). Variable files are found by the rules' `file` column; `pending` = paths tagged pending;
    overrides = {path: (type, mode, ugid, value, tag)} (not used by the checker)."""
    rules = parse_variable(variable_text)
    byfile = {}
    for rn, ls in rules.items():
        for f, k, p, r in ls:
            byfile.setdefault(f, {}).setdefault(rn, []).append((f, k, p, r))
    out = ["#! STATUS %s" % status] + list(header_lines)
    for name, mode, uid, gid, data in sorted(parse_cpio_full(cpio_bytes), key=lambda e: e[0]):
        n = name[2:] if name.startswith("./") else name
        if n in (".", ""):
            continue
        t, mo, ug, val = entry_line(n, mode, uid, gid, data)
        tag = "pin"
        if n in byfile:
            (rn, ls), = byfile[n].items()
            tag = "var:" + rn
            kinds = {k for _f, k, _p, _r in ls}
            val = hashlib.sha256(normalise(data.decode("latin-1"), ls).encode("latin-1")).hexdigest() if kinds <= {"keys", "sub"} else "-"
        elif n in pending:
            tag = "pending"
            val = "-"
        out.append("\t".join([n, t, mo, ug, val, tag]))
    return "\n".join(out) + "\n"


def check(cpio_bytes, product, safety_text, allow_text, persist_pins, spl, release, load_modules, base_moddep, manifest=None):
    """-> list of (check id, ok, message). Pure function: the self-test calls it on crafted inputs.
    spl / release: the firmware values of device.conf (SPL, ANDROID_RELEASE); load_modules: list of the .ko names of device.conf LOAD_MODULES;
    base_moddep: text of lib/modules/modules.dep of the device's STOCK vendor_boot fragment 0 (or None = the MODDEP check fails).
    manifest: (manifest_text, variable_text, require_final) or None (None = the MANIFEST check FAILS: no manifest given)."""
    res = []

    def add(cid, ok, msg):
        res.append((cid, bool(ok), msg))

    try:
        ents = parse_cpio(cpio_bytes)
    except ValueError as e:
        return [("CPIO", False, str(e))]
    files = {}
    modes = {}
    for n, m, dd in ents:
        files[n] = dd            # a later entry of the same name wins, as at extraction
        modes[n] = m
    by_base = {}
    for n in files:
        by_base.setdefault(n.rsplit("/", 1)[-1], []).append(n)

    # ---- SLOTFLAGS / PROTECTED
    tf = by_base.get("twrp.flags", [])
    if len(tf) != 1:
        add("SLOTFLAGS", False, "expected exactly one twrp.flags, found %d" % len(tf))
    else:
        t = files[tf[0]].decode("utf-8", "replace")
        bad = []
        for ph in PLACEHOLDERS:
            if ph in t:
                bad.append("slot placeholder left in twrp.flags")
        entries = {}
        sel = []
        for ln in t.splitlines():
            code = ln.split("#", 1)[0]
            if not code.strip():
                continue
            if re.search(r"[A-Za-z0-9]_[ab](?![A-Za-z0-9_])", code):
                bad.append("_a/_b token: " + code.strip()[:80])
            tok = code.split()
            entries.setdefault(tok[0], []).append(tok)
            if re.search(r"\bslotselect\b", code):
                sel.append(tok[0])
        for mp, part in SLOT_PARTS.items():
            ee = entries.get(mp, [])
            if len(ee) != 1:
                bad.append("%s appears %d times (want 1)" % (mp, len(ee)))
                continue
            tok = ee[0]
            if len(tok) < 4 or tok[2] != "/dev/block/by-name/" + part:
                bad.append("%s device is not the unsuffixed /dev/block/by-name/%s: %s" % (mp, part, " ".join(tok[2:3])))
            flags = " ".join(tok[3:])          # display="Vendor Boot" contains a space
            fl = flags[len("flags="):] if flags.startswith("flags=") else flags
            if "slotselect" not in fl.split(";"):
                bad.append("%s has no slotselect" % mp)
            has_disp = "display=" in flags
            if mp == "/vendor_boot":
                if 'display="Vendor Boot"' not in flags:
                    bad.append('/vendor_boot lacks display="Vendor Boot"')
            elif has_disp:
                bad.append("%s must not carry display= (OrangeFox's own name is used)" % mp)
        if sorted(sel) != sorted(SLOT_PARTS):
            bad.append("slotselect on %s (want exactly /boot /init_boot /vendor_boot)" % sorted(sel))
        add("SLOTFLAGS", not bad, "; ".join(bad) if bad else "slotselect on /boot /init_boot /vendor_boot, unsuffixed, labels ok")
    # whole-ramdisk check for suffixed by-name strings (any file, binary included)
    m = re.search(rb"by-name/[A-Za-z0-9_]+_[ab](?![a-z0-9_])", b"\n".join(files.values()))
    add("NOSUFFIX", m is None, "no by-name/..._a|_b string in the ramdisk" if m is None else "suffixed partition named: %s" % m.group(0).decode("latin-1"))
    prot = []
    for n in files:
        b = n.rsplit("/", 1)[-1]
        if b not in ("twrp.flags", "recovery.fstab"):
            continue
        for ln in files[n].decode("utf-8", "replace").splitlines():
            code = ln.split("#", 1)[0].split()
            if not code:
                continue
            if b == "twrp.flags":
                cand = [code[0]] + [c for c in code if "by-name/" in c]
            else:
                cand = code[:2] + [c for c in code if "by-name/" in c]
            for c in cand:
                if PROTECTED_RE.search(c):
                    prot.append("%s: %s" % (b, c))
    add("PROTECTED", not prot, "no protected partition in twrp.flags / recovery.fstab" if not prot else "; ".join(prot))

    # ---- IDENTITY
    props = [files[n].decode("utf-8", "replace") for n in files if n.rsplit("/", 1)[-1] in ("prop.default", "default.prop")]
    vals = {mm.group(1) for p in props for mm in re.finditer(r"^ro\.product\.(?:system|vendor|odm)\.device=(.+)$", p, re.M)}
    add("IDENTITY", vals == {product}, "prop.default device %s" % sorted(vals) if vals == {product} else
        "prop.default ro.product.*.device = %s, want only %s (ramdisk built for another device?)" % (sorted(vals), product))

    # ---- TOKENS
    def page(suffix):
        c = [n for n in files if n.endswith(suffix)]
        return files[c[0]].decode("utf-8", "replace") if len(c) == 1 else None
    rb, ins = page("twres/pages/reboot.xml"), page("twres/pages/install.xml")
    if rb is None:
        add("TOKENS", False, "reboot.xml not found exactly once")
    else:
        items = [b for b in re.findall(r"<listitem.*?</listitem>", rb, re.S) if re.search(r"slot_switch_[ab]\}", b)]
        ok = len(items) == 2 and all('var1="tw_active_slot" var2="NO_SLOT_SWITCH"' in b for b in items) \
            and rb.count('var1="tw_active_slot" var2="NO_SLOT_SWITCH"') == 2
        add("TOKENS", ok, "reboot.xml: both slot-switch items carry NO_SLOT_SWITCH" if ok else
            "reboot.xml: %d slot-switch items, %d tokens (want 2 and 2)" % (len(items), rb.count('var1="tw_active_slot" var2="NO_SLOT_SWITCH"')))
    if ins is None:
        add("TOKENS", False, "install.xml not found exactly once")
    else:
        n_tok = ins.count('var1="tw_is_slot_part" var2="NO_BOTH_SLOTS"')
        n_orig = ins.count('var1="tw_is_slot_part" var2="1"')
        add("TOKENS", n_tok == 2 and n_orig == 0, "install.xml: both flash-to-both-slots conditions carry NO_BOTH_SLOTS" if (n_tok == 2 and n_orig == 0)
            else "install.xml: %d NO_BOTH_SLOTS tokens (want 2), %d original conditions left (want 0)" % (n_tok, n_orig))
        n_rtok = ins.count('var1="tw_has_repack_tools" var2="NO_REPACK_BTN"')
        n_rorig = ins.count('var1="tw_has_repack_tools" var2="1"')
        add("TOKENS", n_rtok == 1 and n_rorig == 2, "install.xml: the Install Ramdisk button carries NO_REPACK_BTN (the two other repack-tools conditions stay)" if (n_rtok == 1 and n_rorig == 2)
            else "install.xml: %d NO_REPACK_BTN tokens (want 1), %d tw_has_repack_tools=1 conditions (want 2)" % (n_rtok, n_rorig))

    # ---- D5ZIPS
    left = [z for z in D5_ZIPS if "FFiles/%s/%s.zip" % (z, z) in files]
    add("D5ZIPS", not left, "the four protected-partition FFiles zips are absent" if not left else "still present: %s" % ", ".join(left))
    gone = [z for z in D5_DIRS if any(n == "FFiles/" + z or n.startswith("FFiles/%s/" % z) for n in files)]
    add("D5DIRS", not gone, "the three emptied FFiles folders are absent" if not gone else "still present: %s" % ", ".join(gone))

    # ---- STUB
    stub = files.get("system/bin/update_engine_sideload")
    ok = stub is not None and stub.startswith(b"#!/system/bin/sh") and b"update_engine_sideload is disabled on this recovery" in stub and len(stub) < 400
    add("STUB", ok, "update_engine_sideload is the refusing stub" if ok else "system/bin/update_engine_sideload is missing or not the refusing stub")

    # ---- PATCH0003 / NOTOOLS
    rec = files.get("system/bin/recovery")
    if rec is None:
        add("PATCH0003", False, "system/bin/recovery not found")
    else:
        miss = [x.decode() for x in MARKERS if x not in rec]
        frp = [x.decode() for x in FORBIDDEN_IN_BINARY if x in rec]
        add("PATCH0003", not miss and not frp, "recovery carries the 0003 markers, no FRP-addon constant" if not (miss or frp) else
            "missing 0003 markers: %s; forbidden strings present: %s" % (miss or "none", frp or "none"))
    lp = sorted(n for n in files if n.rsplit("/", 1)[-1] in LPTOOLS)
    add("NOTOOLS", not lp, "no lptools in the ramdisk" if not lp else "lptools present: %s" % ", ".join(lp))

    # ---- BLOCKDEV
    bd = scan(files, modes, parse_allow(allow_text), persist_pins)
    add("BLOCKDEV", not bd, "every block device / mount point in fstab, rc, scripts and zips is on the allowlist" if not bd else "; ".join(bd[:6]))

    # ---- LINKS: the two OrangeFox rules race (pigz Android.mk vs toybox); the device tree makes both toybox links
    bad = []
    for ln_ in ("system/bin/gzip", "system/bin/gunzip"):
        if ln_ not in files or modes.get(ln_, 0) & 0o170000 != 0o120000 or files[ln_] != b"toybox":
            bad.append(ln_)
    add("LINKS", not bad, "system/bin/gzip and gunzip are symlinks to toybox" if not bad else "not a symlink to toybox: %s" % ", ".join(bad))

    # ---- BOOTSTRAP: the bootstrap servicemanager needs this link or it exits 127 forever
    bl = "system/bin/bootstrap/linker64"
    ok = (bl in files and modes.get(bl, 0) & 0o170000 == 0o120000 and files[bl] == b"/system/bin/linker64"
          and files.get("system/bin/linker64", b"")[:4] == b"\x7fELF" and modes.get("system/bin/linker64", 0) & 0o170000 == 0o100000)
    add("BOOTSTRAP", ok, "bootstrap/linker64 -> /system/bin/linker64 and a real linker64" if ok else
        "system/bin/bootstrap/linker64 is not a symlink to /system/bin/linker64, or linker64 is not a regular ELF")

    # ---- PROPS: the Trustonic KeyMint HAL reads release / security patch once; they must equal the firmware (device.conf)
    pd = files.get("prop.default")
    want = {"ro.build.version.release": release, "ro.build.version.release_or_codename": release,
            "ro.build.version.release_or_preview_display": release, "ro.build.version.security_patch": spl,
            "ro.vendor.build.security_patch": spl}
    if pd is None or not release or not spl:
        add("PROPS", False, "prop.default missing, or SPL / ANDROID_RELEASE not given")
    else:
        pp = {}
        for ln_ in pd.decode("utf-8", "replace").splitlines():
            if "=" in ln_ and not ln_.startswith("#"):
                k_, _, v_ = ln_.partition("=")
                pp.setdefault(k_, []).append(v_)
        badp = ["%s=%s (want %s)" % (k_, pp.get(k_), v_) for k_, v_ in want.items() if pp.get(k_) != [v_]]
        if "ro.crypto.metadata_init_delete_all_keys.enabled" in pp:
            badp.append("metadata_init_delete_all_keys is set")
        add("PROPS", not badp, "prop.default release %s / security patch %s (exactly one line each)" % (release, spl) if not badp else "; ".join(badp))

    # ---- BOOTHAL, recovery fragment only: boot control must stay ABSENT. The stock frag0 files are shadowed by the
    # sha-pinned empty files of SAFETY_FILES. No rc may start / enable / exec a boot HAL, no boot HAL service may be enabled, no
    # interface line for IBootControl, no vintf xml declaring android.hardware.boot, no passthrough implementation library.
    bad = []
    for n, dd in files.items():
        if modes.get(n, 0) & 0o170000 == 0o120000:
            continue
        t = dd.decode("utf-8", "replace") if dd[:4] != b"\x7fELF" else ""
        if n.endswith(".rc"):
            cur = None
            for ln_ in [x.strip() for x in t.splitlines()]:
                if not ln_ or ln_.startswith("#"):
                    continue
                if re.match(r"^(on|service|import)\s", ln_):
                    if cur and BOOTHAL_NAME.search(cur[0] + " " + cur[1]) and not cur[2]:
                        bad.append("%s: boot HAL service %s is not disabled" % (n, cur[0]))
                    m_ = re.match(r"^service\s+(\S+)\s+(\S+)", ln_)
                    cur = [m_.group(1), m_.group(2), False] if m_ else None
                elif cur is not None and ln_ == "disabled":
                    cur[2] = True
                if re.match(r"^interface\s", ln_) and re.search(r"IBootControl|android\.hardware\.boot", ln_):
                    bad.append("%s: boot HAL interface line: %s" % (n, ln_[:70]))
                elif re.match(r"^(start|restart|enable|exec_start|exec|exec_background|setprop\s+ctl\.\w+)\b", ln_) and re.search(r"boot-hal|boot-default|IBootControl|android\.hardware\.boot|\bbootctl\b", ln_):
                    bad.append("%s: starts or execs a boot HAL: %s" % (n, ln_[:70]))
            if cur and BOOTHAL_NAME.search(cur[0] + " " + cur[1]) and not cur[2]:
                bad.append("%s: boot HAL service %s is not disabled" % (n, cur[0]))
        elif n.endswith(".xml") and "vintf" in n:
            t2 = re.sub(r"<!--.*?-->", "", t, flags=re.S)
            if re.search(r"<name>\s*android\.hardware\.boot\s*</name>", t2):
                bad.append("%s: vintf declares android.hardware.boot" % n)
        if BOOTHAL_IMPL.match(n.rsplit("/", 1)[-1]):
            bad.append("%s: passthrough boot HAL implementation library" % n)
    add("BOOTHAL", not bad, "no startable boot HAL, no vintf declaration, no passthrough implementation" if not bad else "; ".join(bad[:5]))

    # ---- MARKERS: patch 0001 (BCB), 0002 (decrypt wait), system_core 0001 (fsck) carried by the built binaries
    bad = []
    lib = files.get("system/lib64/libaosprecovery.so")
    if lib is None or BCB_CLEAR not in lib or BCB_SET in lib:
        bad.append("0001: libaosprecovery.so lacks the clear-BCB literal or still has the set-BCB literal")
    for n, dd in files.items():
        if n != "system/lib64/libaosprecovery.so" and dd[:4] == b"\x7fELF" and modes.get(n, 0) & 0o170000 == 0o100000 and BCB_SET in dd:
            bad.append("0001: %s still carries the set-BCB literal" % n)
    if rec is None or WAIT_LIT not in rec:
        bad.append("0002: system/bin/recovery lacks the decrypt-wait literal")
    fs = [n for n, dd in files.items() if dd[:4] == b"\x7fELF" and modes.get(n, 0) & 0o170000 == 0o100000 and FSCK_CALL in dd]
    unp = [n for n in fs if FSCK_MARK not in files[n]]
    if not fs or unp:
        bad.append("fsck patch: %s" % ("no ELF with fs_mgr check_fs found (literal changed?)" if not fs else "unpatched: " + ", ".join(unp)))
    add("MARKERS", not bad, "patches 0001, 0002 and the fsck patch are in the built binaries" if not bad else "; ".join(bad))

    # ---- KSUN / FEATURES: no root installers; the wanted features are present
    left = sorted(n for n in files if n == "sbin/ksud" or n.startswith(("FFiles/KernelSU", "FFiles/Magisk", "FFiles/magisk"))
                  or n.rsplit("/", 1)[-1].lower() in ("magisk.zip", "uninstall.zip", "kernelsu_next_installer.zip"))
    add("KSUN", not left, "no KernelSU Next / Magisk installer in the ramdisk" if not left else "present: %s" % ", ".join(left))
    miss = [n for n in ("sbin/nano", "FFiles/nano/bin/nano.bin", "sbin/aapt", "sbin/zip", "FFiles/OF_reset/OF_reset.zip") if not files.get(n)]
    if rec is not None and b"chmod 0755 /sbin/*" not in rec:
        miss.append("recovery runtime chmod of /sbin")
    add("FEATURES", not miss, "nano, App Manager, zip and FFiles are present" if not miss else "missing: %s" % ", ".join(miss))

    # ---- MODDEP: built modules.dep = the stock base's fragment-0 modules.dep + exactly one line per shipped touch module
    bad = []
    md = files.get("lib/modules/modules.dep")
    kos = sorted(n.rsplit("/", 1)[-1] for n in files if n.startswith("lib/modules/") and n.endswith(".ko"))
    if sorted(load_modules or []) != kos:
        bad.append("lib/modules .ko files %s != LOAD_MODULES %s" % (kos, sorted(load_modules or [])))
    if md is None or base_moddep is None:
        bad.append("modules.dep or the base's modules.dep missing")
    else:
        got = md.decode("utf-8", "replace").splitlines()
        base = base_moddep.splitlines()
        if got[:len(base)] != base:
            bad.append("the first %d lines are not the stock base's modules.dep (another phone's file?)" % len(base))
        extra = got[len(base):]
        if len(extra) != len(load_modules or []) or any(not e.startswith("/lib/modules/%s:" % m_) for e, m_ in zip(extra, load_modules or [])):
            bad.append("the lines after the base are %s, want one per LOAD_MODULES entry in order" % extra)
        for e in extra:
            for tok in e.split(":", 1)[1].split():
                if tok.rsplit("/", 1)[-1] not in (load_modules or []):
                    bad.append("extra line names a module that is not shipped: %s" % tok)
    add("MODDEP", not bad, "modules.dep = base fragment-0 modules.dep + %d touch line(s); .ko files = LOAD_MODULES" % len(load_modules or []) if not bad else "; ".join(bad))

    # ---- MANIFEST: the exact gate (every entry pinned; see the block comment above manifest_check)
    if manifest is None:
        add("MANIFEST", False, "no manifest given: the exact gate did not run")
    else:
        mb, pend, mst = manifest_check(cpio_bytes, manifest[0], manifest[1], manifest[2])
        if mb:
            # ALL problems, one per line (a first build against a SEED easily has ~100: cutting the list hid what the review needs)
            add("MANIFEST", False, "%d problem(s), all listed:\n%s" % (len(mb), "\n".join("      - " + p for p in mb)))
        elif mst == "SEED":
            add("MANIFEST", True, "SEED MANIFEST: every entry matches, but %d pending file(s) are NOT pinned (sha256: %s). THIS IS NOT A VERIFIED BUILD: regenerate and re-review the manifest from the first real build" %
                (len(pend), ", ".join("%s=%s" % (n, h[:12]) for n, h in pend)))
        else:
            add("MANIFEST", True, "all %d entries equal the FINAL manifest" % len(parse_manifest(manifest[0])[1]))

    # ---- SAFETYSHA
    exp = []
    for ln in safety_text.splitlines():
        ln = ln.strip()
        if ln and not ln.startswith("#"):
            h, _, p = ln.partition("  ")
            if not re.fullmatch(r"[0-9a-f]{64}", h) or not p:
                add("SAFETYSHA", False, "bad line in SAFETY_FILES.sha256: %r" % ln)
                return res
            exp.append((h, p.strip()))
    bad = []
    for h, p in exp:
        if p not in files:
            bad.append("%s missing" % p)
        elif hashlib.sha256(files[p]).hexdigest() != h:
            bad.append("%s differs from the common file" % p)
    if not exp:
        bad.append("SAFETY_FILES.sha256 has no entries")
    add("SAFETYSHA", not bad, "all %d common safety files are byte-identical" % len(exp) if not bad else "; ".join(bad))
    return res


def stock_moddep(stock_vb_frag0_cpio):
    """modules.dep text of a stock fragment-0 cpio (bytes) or None"""
    for n, m, dd in parse_cpio(stock_vb_frag0_cpio):
        if n == "lib/modules/modules.dep":
            return dd.decode("utf-8", "replace")
    return None


def explain(a_bytes, b_bytes, variable_text):
    """-> (equal_modulo_stamps, [lines]). Two ramdisks are equal modulo stamps iff norm_digest agrees; the lines name every entry that differs byte-wise and
    say whether the difference is covered by a MANIFEST.variable rule (only the stamp lines / list order differ) or not (a real difference)."""
    rules = parse_variable(variable_text)
    byfile = {}
    for rn, ls in rules.items():
        for f, k, p, r in ls: byfile.setdefault(f, []).append((f, k, p, r))
    A = {(n[2:] if n.startswith("./") else n): (m, u, g, d) for n, m, u, g, d in parse_cpio_full(a_bytes)}
    B = {(n[2:] if n.startswith("./") else n): (m, u, g, d) for n, m, u, g, d in parse_cpio_full(b_bytes)}
    out, ok = [], True
    for n in sorted(set(A) | set(B)):
        if n not in A or n not in B:
            out.append("DIFFERS %s: only in %s" % (n, "B" if n in B else "A")); ok = False; continue
        if A[n] == B[n]: continue
        ma, ua, ga, da = A[n]; mb, ub, gb, db = B[n]
        if (ma, ua, ga) != (mb, ub, gb): out.append("DIFFERS %s: mode/owner" % n); ok = False; continue
        ls = byfile.get(n)
        if not ls: out.append("DIFFERS %s: content (%s... vs %s...), no variable rule" % (n, hashlib.sha256(da).hexdigest()[:12], hashlib.sha256(db).hexdigest()[:12])); ok = False; continue
        kinds = {k for _f, k, _p, _r in ls}
        if kinds <= {"keys", "sub"}:
            same = normalise(da.decode("latin-1"), ls) == normalise(db.decode("latin-1"), ls)
        else:
            same = True   # lineset / index: covered by meaning; norm_digest does not pin them (they are checked against the real files by manifest_check)
        out.append("%s %s: %s" % ("stamp-only" if same else "DIFFERS", n, "covered by MANIFEST.variable" if same else "differs outside the stamp lines")); ok = ok and same
    return ok, out


def main(argv):
    if len(argv) == 4 and argv[1] == "--norm-sha":      # check_frag1.py --norm-sha <frag1.cpio> <common dir>
        try: print(norm_digest(open(argv[2], "rb").read(), open(argv[3].rstrip("/") + "/MANIFEST.variable", encoding="utf-8").read())); return 0
        except ValueError as e: print("FAIL NORM-SHA: %s" % e); return 1      # R3: a FAIL line, not a traceback
    if len(argv) == 4 and argv[1] == "--entry-sha":     # check_frag1.py --entry-sha <frag1.cpio> <path in the ramdisk>: sha256 of that regular file (rc 1 if absent)
        hit = [d for n, m, _u, _g, d in parse_cpio_full(open(argv[2], "rb").read()) if (n[2:] if n.startswith("./") else n) == argv[3] and m & 0o170000 == 0o100000]
        if len(hit) != 1: return 1
        print(hashlib.sha256(hit[0]).hexdigest()); return 0
    if len(argv) == 5 and argv[1] == "--explain":       # check_frag1.py --explain <A.cpio> <B.cpio> <common dir>
        ok, lines = explain(open(argv[2], "rb").read(), open(argv[3], "rb").read(), open(argv[4].rstrip("/") + "/MANIFEST.variable", encoding="utf-8").read())
        print("\n".join(lines)); print("EQUAL MODULO STAMPS" if ok else "NOT EQUAL: some difference is not a stamp"); return 0 if ok else 1
    """check_frag1.py <frag1.cpio> <product> <common dir> --spl X --release N --load-modules "a.ko b.ko" --base-frag0 <frag0.cpio>
    [--persist-pin path:sha256 ...]"""
    import argparse
    ap = argparse.ArgumentParser(add_help=False)
    ap.add_argument("cpio"); ap.add_argument("product"); ap.add_argument("common")
    ap.add_argument("--spl", required=True); ap.add_argument("--release", required=True)
    ap.add_argument("--load-modules", required=True); ap.add_argument("--base-frag0", required=True)
    ap.add_argument("--persist-pin", action="append", default=[])
    ap.add_argument("--manifest", required=True); ap.add_argument("--variable", default=None); ap.add_argument("--require-final", action="store_true")
    try:
        a = ap.parse_args(argv[1:])
    except SystemExit:
        print("usage: check_frag1.py <frag1.cpio> <product> <common dir> --spl S --release N --load-modules 'a.ko b.ko' --base-frag0 <stock frag0.cpio> --manifest <MANIFEST> [--variable F] [--require-final] [--persist-pin path:sha256]", file=sys.stderr)
        return 2
    cpio = open(a.cpio, "rb").read()
    com = a.common.rstrip("/")
    safety = open(com + "/SAFETY_FILES.sha256", encoding="utf-8").read()
    allow = open(com + "/tools/blockdev_allow.txt", encoding="utf-8").read()
    pins = {}
    for pp in a.persist_pin:
        pth, _, h = pp.rpartition(":")
        if not re.fullmatch(r"[0-9a-f]{64}", h) or not pth:
            print("bad --persist-pin %r" % pp, file=sys.stderr)
            return 2
        pins[pth] = h
    try:
        base = stock_moddep(open(a.base_frag0, "rb").read())
    except (ValueError, OSError):
        base = None
    try:
        man = (open(a.manifest, encoding="utf-8").read(), open(a.variable or com + "/MANIFEST.variable", encoding="utf-8").read(), a.require_final)
    except OSError as e:
        print("cannot read the manifest files: %s" % e, file=sys.stderr)
        return 2
    rc = 0
    for cid, ok, msg in check(cpio, a.product, safety, allow, pins, a.spl, a.release, a.load_modules.split(), base, man):
        print("%s %-9s %s" % ("PASS" if ok else "FAIL", cid, msg))
        rc |= 0 if ok else 1
    return rc


if __name__ == "__main__":
    sys.exit(main(sys.argv))

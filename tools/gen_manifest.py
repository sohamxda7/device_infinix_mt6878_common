#!/usr/bin/env python3
# gen_manifest.py v2. Two phases; FINAL is only ever written by phase 2.
#   phase 1: gen_manifest.py CPIO --common DIR --seed SEED --record BUILD_RECORD --review-out FILE -- <check_frag1 args: product --spl .. --release .. --load-modules .. --base-frag0 .. [--persist-pin ..]>
#            refuses unless: (1) the cpio is a STRICT newc archive, (2) the build record is clean and bound to THIS cpio, (3) the whole gate and lint (every check
#            except the manifest comparison) PASS on the cpio, (4) the SEED is SEED. Writes the COMPLETE difference to the SEED as a review file and exits 3.
#   phase 2: ... --reviewed FILE --out FINAL: FILE is the review file with every entry explained (it must carry its `cpio-sha256` line); the set of entries must equal
#            the recomputed difference exactly. Writes FINAL with the review/record/cpio hashes in its header. --out is a new path, or the path of the SEED itself (the committed
#            SEED is then replaced atomically); a path whose content is a FINAL is never overwritten.
# --seed must be byte-equal to `git show HEAD:<that file>` of a CLEAN device repo (both phases). The class of the recovery binary line is forced to recovery-binary.
# The FIRST FINAL pins the recovery binary after the reviewer read the phase-1 summary; whether a phone test passed is recorded separately in the device repo's ATTESTATION file.
# There is no --ignore-pins and no way to write FINAL in one step.
# Reseed (the step BEFORE a build that changes the ramdisk of a device that already has a FINAL; this is the only way a FINAL feeds a regeneration):
#   gen_manifest.py --reseed-from-final MANIFEST --out NEWSEED [--pending path]...
#            MANIFEST must be a FINAL, byte-equal to `git show HEAD:<file>` of a CLEAN device repo (the committed, reviewed FINAL). Writes NEWSEED = the same rows with
#            `#! STATUS SEED` and `#! RESEEDED-FROM-FINAL <sha256 of that FINAL>`; each --pending path (a pinned regular file) loses its sha256 and becomes `pending`.
#            --out must be a new path: nothing is ever overwritten, and a FINAL is never changed in place (the operator replaces MANIFEST by hand, so git shows FINAL -> SEED).
#            Phase 1 and 2 above then run unchanged (a SEED, a record with MANIFEST_STATUS=SEED); every row that differs from the reviewed FINAL is still listed and explained.
#            Without this flag a FINAL is refused as before.
# Test-only mode (the self-tests): gen_manifest.py CPIO --seed-from-synthetic --variable V --out M [--status SEED|FINAL] [--header 'k v']... [--pending path]...
#   [--reference OLD]. It writes `#! GENERATED synthetic`; a FINAL written this way carries placeholder review headers and must never be committed.
import hashlib, importlib.util, os, re, subprocess, sys, tempfile
sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
CLASSES = ("layout-token", "prop-environment", "index-file", "recovery-binary", "seed-error", "device-tree-file", "flag-effect", "stock-base")  # "other" is not accepted: stop, ask the maintainer
REQ_RECORD = {"IGNORE_PINS": "0", "PINS_CRITICAL_BAD": "0", "COMMON_CLEAN": "1", "DEVICE_CLEAN": "1", "UNCOVERED_DIRS": "0"}   # R5 (round 6): a FINAL is never generated from a record with an uncovered directory


def die(m, rc=1):
    print("gen_manifest: REFUSED: " + m, file=sys.stderr); sys.exit(rc)


def load_checker():
    spec = importlib.util.spec_from_file_location("check_frag1", os.path.join(HERE, "check_frag1.py"))
    m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m); return m


def parse_record(path):
    r = {}
    for ln in open(path, encoding="utf-8").read().splitlines():
        k, s, v = ln.partition("=")
        if s: r.setdefault(k, []).append(v)
    return r


def diff(cf, seed_text, new_text):
    """-> {key: description}; key = '<KIND> <path>'. Covers every field of every entry, SEED pending lines included."""
    sh, so = cf.parse_manifest(seed_text); nh, no = cf.parse_manifest(new_text)
    d = {}
    for p in sorted(set(no) - set(so)): d["ADDED " + p] = "%s %s %s" % (no[p][0], no[p][1], no[p][4])
    for p in sorted(set(so) - set(no)): d["REMOVED " + p] = "%s %s %s" % (so[p][0], so[p][1], so[p][4])
    for p in sorted(set(so) & set(no)):
        a, b = so[p], no[p]
        if a[4] == "pending":           # a pending SEED line pinned nothing: the real content is new information, always listed
            d["PINNED " + p] = "content not pinned in the SEED; now %s" % b[3][:16]
            if a[:3] != b[:3]: d["CHANGED " + p] = "%s -> %s" % (" ".join(a[:3]), " ".join(b[:3]))
        elif a != b:
            d["CHANGED " + p] = "; ".join("%s %s->%s" % (f, x[:16], y[:16]) for f, x, y in zip(("type", "mode", "ugid", "value", "tag"), a, b) if x != y)
    return d


def seed_bind(seed_path, seed_text):
    """--seed must be byte-equal to `git show HEAD:<file>` of the device repo that holds it, and that repo must be clean."""
    sd = os.path.dirname(os.path.abspath(seed_path))
    top = subprocess.run(["git", "-C", sd, "rev-parse", "--show-toplevel"], capture_output=True, text=True)
    if top.returncode: die("--seed %s is not inside a git repo: it must be the committed MANIFEST of the device repo" % seed_path)
    top = os.path.realpath(top.stdout.strip()); rel = os.path.relpath(os.path.realpath(seed_path), top)
    if subprocess.run(["git", "-C", top, "status", "--porcelain"], capture_output=True, text=True).stdout.strip(): die("the device repo %s is not clean" % top)
    sh = subprocess.run(["git", "-C", top, "show", "HEAD:" + rel], capture_output=True)
    if sh.returncode or sh.stdout != seed_text.encode(): die("--seed is not byte-equal to HEAD:%s of its repo" % rel)


def summary(cf, rec, dd, ents, base_names, base_ents):
    """what the reviewer reads before signing a first FINAL : the record, the pins and, for every ADDED / CHANGED / PINNED entry, size, sha256, kind, strings, stock counterpart"""
    print("== RECORD SUMMARY (the reviewer reads this before phase 2) ==")
    for k in ("DEVICE", "DEVICE_HEAD", "COMMON_COMMIT", "REPO_MANIFEST_R_SHA256", "PINS_LISTED", "PINS_ALL_COUNT", "UNCOVERED_DIRS", "ZSTD", "BUILD_USER", "N_GUARD"):
        print("%s=%s" % (k, (rec.get(k) or ["<absent>"])[0]))
    for p in rec.get("PATCH", []): print("PATCH=" + p)
    bypath = {(e[0][2:] if e[0].startswith("./") else e[0]): e for e in ents}
    for key in dd:
        kind, _s, path = key.partition(" ")
        e = bypath.get(path)
        if kind == "REMOVED" or e is None: print("%s: (not in this ramdisk)" % key); continue
        d = e[4]; mode = e[1] & 0o170000
        k = "symlink" if mode == 0o120000 else "ELF" if d[:4] == b"\x7fELF" else "zip" if d[:2] == b"PK" else "script" if d[:2] == b"#!" else "text" if d and all(c in b"\t\n\r" or 32 <= c < 127 for c in d[:4096]) else "data"
        strs = []
        for m in re.finditer(rb"[ -~]{6,120}", d[:4 * 1024 * 1024]):
            s = m.group().decode()
            if ("/" in s or "." in s) and s not in strs: strs.append(s)
            if len(strs) >= 10: break
        st = ""
        if path in base_names: st = "; stock frag0 has this path: %s" % ("same bytes" if base_ents[path] == d else "different bytes")
        print("%s: %d B, sha256 %s, kind %s%s" % (key, len(d), hashlib.sha256(d).hexdigest(), k, st))
        for s in strs: print("      string: " + s)


def reseed(argv):
    cf = load_checker()
    a = argv[1:]
    src, out, pend = None, None, []
    while a:
        k = a.pop(0)
        if k == "--reseed-from-final" and a and src is None: src = a.pop(0)
        elif k == "--out" and a and out is None: out = a.pop(0)
        elif k == "--pending" and a: pend.append(a.pop(0))
        else: die("bad argument %s" % k, 2)
    if not src or not out: die("usage: --reseed-from-final MANIFEST --out NEWSEED [--pending path]...", 2)
    text = open(src, encoding="utf-8").read()
    try: hdr, ents = cf.parse_manifest(text)
    except ValueError as e: die("%s: %s" % (src, e))
    if hdr["STATUS"] != "FINAL": die("%s is not a FINAL: only a FINAL is reseeded (a SEED is already the input of phase 1)" % src)
    if "GENERATED" in hdr: die("%s carries a GENERATED header: the test-only generator's output is never reseeded" % src)
    seed_bind(src, text)                                               # the FINAL is the committed one of a clean device repo, not an arbitrary file
    for p in pend:
        if p not in ents or ents[p][0] != "f" or ents[p][4] != "pin": die("--pending %s: not a pinned regular file of the manifest" % p)
    if os.path.exists(out) or os.path.islink(out): die("%s exists: a manifest is never overwritten (write NEWSEED to a new path, then replace MANIFEST by hand)" % out)
    fsha = hashlib.sha256(text.encode()).hexdigest()
    rows = ["#! STATUS SEED", "#! RESEEDED-FROM-FINAL %s" % fsha]
    for ln in text.split("\n"):
        if not ln or ln.startswith("#"): continue
        t = ln.split("\t")
        if t[0] in pend: t[4], t[5] = "-", "pending"
        rows.append("\t".join(t))
    with open(out, "x", encoding="utf-8") as f: f.write("\n".join(rows) + "\n")
    print("wrote SEED %s: %d entries, %d pending, reseeded from the FINAL %s" % (out, len(ents), len(pend), fsha[:16]))
    return 0


def synthetic(argv):
    cf = load_checker()
    a = argv[1:]
    cpio = a.pop(0)
    opt = {"--variable": None, "--out": None, "--status": "SEED", "--reference": None}
    hdr, pend = ["#! GENERATED synthetic"], []
    while a:
        k = a.pop(0)
        if k == "--seed-from-synthetic": continue
        if k in opt and a: opt[k] = a.pop(0)
        elif k == "--header" and a: hdr.append("#! " + a.pop(0))
        elif k == "--pending" and a: pend.append(a.pop(0))
        else: die("bad argument %s" % k, 2)
    if not opt["--variable"] or not opt["--out"] or opt["--status"] not in ("FINAL", "SEED"): die("usage: see the header of this file", 2)
    if pend and opt["--status"] != "SEED": die("--pending only with --status SEED", 2)
    raw = open(cpio, "rb").read()
    if opt["--status"] == "FINAL":
        hdr += ["#! NORM-SHA256 %s" % cf.norm_digest(raw, open(opt["--variable"], encoding="utf-8").read()), "#! RAMDISK-SHA256 %s" % hashlib.sha256(raw).hexdigest()] + ["#! %s synthetic-test-value" % k for k in ("REVIEW-SHA256", "SEED-SHA256", "BUILD-RECORD-SHA256", "COMMON_COMMIT")]
    text = cf.gen_manifest_text(raw, open(opt["--variable"], encoding="utf-8").read(), opt["--status"], hdr, pend)
    if os.path.exists(opt["--out"]): die("%s exists: a manifest is never overwritten" % opt["--out"])
    with open(opt["--out"], "x", encoding="utf-8") as f: f.write(text)
    print("wrote %s: %d entries, status %s, %d pending (synthetic, test only)" % (opt["--out"], len(cf.parse_manifest(text)[1]), opt["--status"], len(pend)))
    if opt["--reference"]:
        d = diff(cf, open(opt["--reference"], encoding="utf-8").read(), text)
        for k in d: print("%s %s" % (k, d[k]))
    return 0


def main(argv):
    if "--seed-from-synthetic" in argv: return synthetic(argv)
    if "--reseed-from-final" in argv: return reseed(argv)
    a = argv[1:]
    if "--" not in a or not a or a[0].startswith("-"):
        print(__doc__, file=sys.stderr); return 2
    chk = a[a.index("--") + 1:]; a = a[:a.index("--")]
    cpio_path = a.pop(0)
    o = {"--common": None, "--seed": None, "--record": None, "--review-out": None, "--reviewed": None, "--out": None}
    while a:
        k = a.pop(0)
        if k not in o or not a: die("bad argument %s" % k, 2)
        o[k] = a.pop(0)
    if not (o["--common"] and o["--seed"] and o["--record"]) or bool(o["--review-out"]) == bool(o["--reviewed"]) or bool(o["--reviewed"]) != bool(o["--out"]):
        die("phase 1 needs --review-out; phase 2 needs --reviewed and --out (exactly one phase)", 2)
    cf = load_checker()
    raw = open(cpio_path, "rb").read()
    try: ents = cf.parse_cpio_full(raw)                                # (1) strict parser: second archive / hard links / NUL names refused here
    except ValueError as e: die("the ramdisk is not a strict newc archive: %s" % e)
    sha = hashlib.sha256(raw).hexdigest()
    rec = parse_record(o["--record"])                                   # (2) build record
    for k, v in REQ_RECORD.items():
        if rec.get(k) != [v]: die("build record: %s=%s, required %s (no --ignore-pins, clean common and device repos, every pin matched, no uncovered directory)" % (k, (rec.get(k) or ["<absent>"])[0], v))
    if rec.get("RAMDISK_SHA256") != [sha]: die("build record RAMDISK_SHA256 does not match this cpio (the record belongs to another build)")
    cc = (rec.get("COMMON_COMMIT") or [""])[0]
    if not re.fullmatch(r"[0-9a-f]{40}", cc) or subprocess.run(["git", "-C", o["--common"], "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip() != cc:
        die("build record COMMON_COMMIT is not 40 hex or not the HEAD of %s" % o["--common"])
    if subprocess.run(["git", "-C", o["--common"], "status", "--porcelain"], capture_output=True, text=True).stdout.strip(): die("the common repo is not clean now")
    seed_text = open(o["--seed"], encoding="utf-8").read(); var_text = open(o["--common"] + "/MANIFEST.variable", encoding="utf-8").read()
    if cf.parse_manifest(seed_text)[0]["STATUS"] != "SEED" or rec.get("MANIFEST_STATUS") != ["SEED"]: die("regeneration starts from a SEED (record and --seed): a FINAL is never regenerated by this tool")
    seed_bind(o["--seed"], seed_text)                                  # RT3: --seed is the committed MANIFEST of a clean device repo, not an arbitrary file
    try: nd = cf.norm_digest(raw, var_text)
    except ValueError as e: die("the ramdisk cannot be normalised: %s" % e)           # R3: a CR/NUL in a stamp value is a refusal, not a traceback
    hdr = ["#! NORM-SHA256 %s" % nd, "#! RAMDISK-SHA256 %s" % sha, "#! SEED-SHA256 %s" % hashlib.sha256(seed_text.encode()).hexdigest(), "#! BUILD-RECORD-SHA256 %s" % hashlib.sha256(open(o["--record"], "rb").read()).hexdigest(), "#! COMMON_COMMIT %s" % cc]
    PEND = hashlib.sha256(b"review-pending").hexdigest()               # a hash-shaped placeholder (the gate now refuses a non-hex header); replaced by the sha256 of the review file in phase 2
    hdr.append("#! REVIEW-SHA256 " + PEND)
    cand = cf.gen_manifest_text(raw, var_text, "FINAL", hdr, ())
    with tempfile.TemporaryDirectory() as td:                          # (3) whole gate + lint on the cpio, against the candidate (the manifest comparison is then a round trip)
        mp = td + "/cand"; open(mp, "w", encoding="utf-8").write(cand)
        r = subprocess.run([sys.executable, "-I", "-B", HERE + "/check_frag1.py", cpio_path, chk[0], o["--common"]] + chk[1:] + ["--manifest", mp, "--variable", o["--common"] + "/MANIFEST.variable", "--require-final"],
                           capture_output=True, text=True)
    if r.returncode != 0: die("the gate/lint FAILED on this ramdisk (a FINAL is not written for a ramdisk that fails a check):\n" + "\n".join(l for l in r.stdout.splitlines() if l.startswith("FAIL")))
    dd = diff(cf, seed_text, cand)
    if "--base-frag0" in chk and o["--review-out"]:                     # the reviewer must see every ramdisk file that replaces a stock frag0 file
        bf = chk[chk.index("--base-frag0") + 1]
        try: base_ents = {n: d for n, _m, _u, _g, d in cf.parse_cpio_full(open(bf, "rb").read())}; base_names = {n for n, _m, _d in cf.parse_cpio(open(bf, "rb").read())}
        except (OSError, ValueError) as e: die("the stock frag0 %s is not readable: %s" % (bf, e))
        summary(cf, rec, dd, ents, base_names, base_ents)
        ov = sorted(e[0] for e in ents if e[0] in base_names and e[1] & 0o170000 == 0o100000)
        print("OVERRIDES stock frag0: %d file(s) of this ramdisk replace a file of the same path in the stock platform ramdisk" % len(ov))
        for n in ov[:400]: print("OVERRIDES stock frag0: " + n)
    if o["--review-out"]:
        with open(o["--review-out"], "x", encoding="utf-8") as f:
            f.write("# review of the difference SEED -> real build. cpio-sha256 %s\n# Replace every '?' class by one of: %s, and fill the reason. 'other' is refused.\n" % (sha, ", ".join(CLASSES)))
            for k, v in dd.items(): f.write("%s\t%s\t\t# %s\n" % (k, "recovery-binary" if k.endswith(" system/bin/recovery") else "?", v))   # the class of the recovery line is forced
        print("%d differences written to %s; nothing else written. exit 3 = review needed" % (len(dd), o["--review-out"])); return 3
    got, seen, bound = {}, set(), False
    for ln in open(o["--reviewed"], encoding="utf-8").read().splitlines():
        if ln.startswith("# review of") or not ln.strip() or ln.startswith("#"):
            if "cpio-sha256 " in ln:
                if ln.rsplit("cpio-sha256 ", 1)[1].strip() != sha: die("the review file belongs to another cpio")
                bound = True
            continue
        t = ln.split("\t")
        if len(t) < 3 or t[0] in seen: die("malformed or duplicate review line: %r" % ln[:60])
        seen.add(t[0])
        if t[1] not in CLASSES: die("%s: class %r is not one of %s" % (t[0], t[1], CLASSES))
        if len(t[2].strip()) < 8: die("%s: the reason is empty or too short" % t[0])
        got[t[0]] = t[1]
    if not bound: die("the review file has no 'cpio-sha256 <sha>' line: it is not bound to this ramdisk")
    for k, c in got.items():
        if k.endswith(" system/bin/recovery") and c != "recovery-binary": die("%s: the class of the recovery binary is forced to recovery-binary (got %s)" % (k, c))
    if set(got) != set(dd): die("the review does not cover the difference exactly: unexplained %s, not in the difference %s" % (sorted(set(dd) - set(got))[:5], sorted(set(got) - set(dd))[:5]))
    rbs = [e for e in ents if (e[0][2:] if e[0].startswith("./") else e[0]) == "system/bin/recovery" and e[1] & 0o170000 == 0o100000]
    if len(rbs) != 1: die("the ramdisk has no single regular system/bin/recovery")
    rsha = hashlib.sha256(rbs[0][4]).hexdigest()      # the FIRST FINAL pins this binary after the reviewer read the phase-1 summary; ATTESTATION (a separate file) records a phone test
    out = cand.replace("#! REVIEW-SHA256 %s\n" % PEND, "#! REVIEW-SHA256 %s\n#! RECOVERY-SHA256 %s\n#! ATTESTATION none\n" % (hashlib.sha256(open(o["--reviewed"], "rb").read()).hexdigest(), rsha), 1)
    assert PEND not in out
    same_as_seed = os.path.exists(o["--out"]) and os.path.realpath(o["--out"]) == os.path.realpath(o["--seed"])
    if os.path.exists(o["--out"]):
        if not same_as_seed: die("%s exists: FINAL is never overwritten" % o["--out"])
        tmp = o["--out"] + ".new"                      # the committed SEED is replaced atomically (git then shows the FINAL as one diff)
        with open(tmp, "x", encoding="utf-8") as f: f.write(out)
        os.replace(tmp, o["--out"])
    else:
        with open(o["--out"], "x", encoding="utf-8") as f: f.write(out)
    print("wrote FINAL %s (%d differences reviewed)" % (o["--out"], len(dd))); return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))

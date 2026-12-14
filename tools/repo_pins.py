#!/usr/bin/env python3
# repo_pins.py: read the XML of `repo manifest -r --suppress-upstream-revision` on stdin, print "<path> <40-hex revision>" per project, sorted.
# Fails (exit 1) on an empty manifest, a project without a 40-hex revision or a repeated path. Used by tools/build.sh (the full source pin compare);
# run by hand on the reference tree to produce source-pins-all.txt:  repo manifest -r --suppress-upstream-revision | python3 -I -B repo_pins.py
import sys; sys.dont_write_bytecode = True
import re
import xml.etree.ElementTree as ET


def main():
    try:
        root = ET.fromstring(sys.stdin.read())
    except ET.ParseError as e:
        print("not a manifest: %s" % e, file=sys.stderr); return 1
    out, seen = [], set()
    for p in root.iter("project"):
        path, rev = p.get("path") or p.get("name"), p.get("revision") or ""
        if not path or not re.fullmatch(r"[0-9a-f]{40}", rev):
            print("project %r has no 40-hex revision (%r): not a `repo manifest -r` output" % (path, rev[:12]), file=sys.stderr); return 1
        if not re.fullmatch(r"[A-Za-z0-9_./-]+", path):          # fail closed: a path build.sh's pin regex would drop silently must not be dropped here
            print("project path %r has a character outside [A-Za-z0-9_./-]: refused (it would be missing from the pin list)" % path[:80], file=sys.stderr); return 1
        if path in seen:
            print("project path %s is listed twice" % path, file=sys.stderr); return 1
        seen.add(path); out.append("%s %s" % (path, rev))
    if not out:
        print("no project in the manifest", file=sys.stderr); return 1
    print("\n".join(sorted(out)))
    return 0


if __name__ == "__main__":
    sys.exit(main())

# Contributing

This tree is a safety-sensitive recovery build: a wrong ramdisk can brick a phone. Read the README first.

## A MANIFEST diff is a security review item

* Each device repo has a `MANIFEST` that pins every entry of the recovery ramdisk (`STATUS FINAL` after the first reviewed build). Together with `tools/` and
  `MANIFEST.variable` it is the **trust base** of the gate: the gate (`tools/check_frag1.py`) compares a build with the MANIFEST, so whoever can edit the MANIFEST can
  pin any ramdisk.
* The gate checks only the SHAPE of the FINAL headers (64-hex sha256 values, a 40-hex `COMMON_COMMIT`, no `GENERATED` / synthetic marker). It cannot know that a review
  took place. The binding is **you**: a pull request that touches `MANIFEST`, `MANIFEST.variable`, `tools/`, `SAFETY_FILES.sha256`, `stock_bases.txt` or `blockdev_allow.txt` must be
  read line by line by a second person. For a `MANIFEST` read the diff of every changed row, not only its summary, and regenerate it yourself with `tools/gen_manifest.py`
  (two phases) from your own build.
* Never commit a manifest produced by the test-only synthetic mode of `gen_manifest.py` as FINAL.
* A common change needs a new `COMMON_COMMIT` in each device's `device.conf` and a rebuild. Run `tools/release_check.sh` before every push.

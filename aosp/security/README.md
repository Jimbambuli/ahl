# Security fixes of AOSP

AHL is built on `android16-qpr2-release`, which Google has not updated since December 2025. The fixes of the Android Security
Bulletins since then are patches here, a folder per bulletin month with its `series`. Every build applies them before our own
patches (`components/aosp.sh all_series`).

- `YYYY-MM/`: one fix per patch. Its head names the CVE, AOSP's commit and the security release it is from. A CVE that was fixed,
  reverted and fixed again is one patch. Fixes of the same release that have no CVE are here too.
- `libraries/`: fixes of libraries that no bulletin names, but whose code reads data from outside in AHL. Applied after the months.
- `without-a-patch.txt`: the CVEs of the bulletins that no patch names, and why: the code already has the fix (`contained`), the
  bulletin names no commit but everything Google published is here (`covered`), or something is missing (`OPEN`).
- `STATE`: the newest `android-security` tags and the last bulletin looked at.

## Where a patch comes from

1. AOSP's commit of `android-security-16.0.0`, if it applies to QPR2.
2. AOSP's commit of the same change in `android-security-17.0.0`. Some fixes of QPR2 are only there.
3. LineageOS' backport of the AOSP change to QPR2 (`lineage-23.2`), only in projects under a permissive licence. The head names both commits.
4. The AOSP commit adapted by hand; the head says so.

Tests, `OWNERS` and `METADATA` files of the commits are left out, except tests a changed `Android.bp` names. sqlite is updated from 3.50.4 to 3.50.6 in its folder instead of
taking the 3.44 sources AOSP 16 got.

## Libraries beyond the bulletins

`libraries/` has what an app or a server can reach with its data. Looked at in December 2026 (osv.dev) and left as they are:

- giflib: the open fault is in `GifMakeSavedImage`, which only its command line tools call, not `android.graphics.Movie`.
- libaom: in the encoder's layers (SVC), which the codec service does not set.
- libjxl CVE-2026-1837: needs LCMS2, Android builds it with skcms.
- sqlite 3.50.6: the open ones are in extensions Android leaves out (FTS5, R-Tree, session, zipfile), in the shell, or let an app
  that opens a crafted database end itself.
- libxml2, libexif: they read AHL's own files only. zlib, FLAC, ICU: in functions or tools nothing here calls.
- Mesa: one fault, in WebGPU, which it does not serve here.

## The patch level

`ro.build.version.security_patch` is the last month without an `OPEN` CVE, never later (`aosp/patches`, `build/release
security-patch-level`). For a CVE whose bulletin entry names no commit
the measure is what Google published: all security changes to the project up to the newest `android-security` tags are here or in
QPR2 already. The tags themselves state no newer level (`android-security-16.0.0_r11`: 2025-08-05). The level ends in `-01`: `-05` is about kernels and vendors' drivers, which AHL does not have.

## Each month

```
python3 -I tools/security.py check             # new tags, a new bulletin, the WebView's version
python3 -I tools/security.py fetch /tmp/fixes  # the new commits as patches, with their CVEs
python3 -I tools/security.py list              # each CVE and its patch; the last complete month
python3 -I tools/security.py current           # what a release lacks today, the WebView (docs/webview.md) too: make-ahl package asks it
```

Bulletins get their commits a few days after they appear: look in the middle of the month. Then: a folder for the month, the patches
that apply (`tests/aosp-same.sh` shows that all do), the rest from the sources above, `without-a-patch.txt` and `STATE`, a build with all
tests, and the patch level last. A fix that breaks something stays out and is `OPEN`, the others go ahead.

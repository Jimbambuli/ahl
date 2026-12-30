# Tools

Programs of the build and of a release. Each says at its top how it is used; people call `make-ahl`, which calls most of them.

| File | For |
| --- | --- |
| `abis.py` | every build: all code is 64-bit and of the right processor |
| `device-files.py`, `service-list.py`, `standin-list.py` | every build: each file, system service and stand-in method of AOSP is there or named with a reason in `data/` |
| `licenses.py`, `sources.py` | the licence texts of what is delivered, the source archives beside a release |
| `apex.sh` | takes the disk image out of the APEX packages ([signing.md](../docs/signing.md)) |
| `ndk-symbols.py` | the NDK's public names, for the test app `ndktest` |
| `signing-keys.sh`, `signatures.py` | makes and checks the keys; whose keys a tree is signed with |
| `security.py` | newer security bulletins or a newer WebView? ([aosp/security](../aosp/security/README.md)) |
| `buildpaths.py` | a release has no paths and names of the build machine in it |
| `github-pages.yml`, `pages/` | the workflow of the update site and the project's web page ([updates.md](../docs/updates.md)) |
| `sysroot-aarch64.sh` | the libraries for building the Linux side for arm64 |
| `rmtree` | removes directories without touching what is mounted below them |
| `buildqueue.sh`, `slotq.sh` | `build`: several builds on one machine at the same time |
| `smoke.sh`, `wd.sh`, `appscope.sh` | `build`: the run of the smoke parts, the watchdog that ends what hangs, a test in a systemd scope of its own |
| `smoke-checks.sh` | the smoke checks at a revision, sorted: the same before and after joining parts |
| `logo-text.py` | `build`: the picture of AHL's name and version below the logo at the start |
| `test-pcscd.sh` | builds the card reader daemon of the smoke part `nfc` |

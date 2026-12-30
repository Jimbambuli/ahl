# The WebView

Apps show web pages with the WebView: Chromium, as the package `com.android.webview`. AOSP's prebuilt one is old and, as Chromium's documentation
says, not meant for users. AHL therefore delivers a WebView of its own build: Chromium's sources at a stable release tag with the patches of
`components/webview/patches`, 64-bit alone. There is one: Android 17 can start WebView's renderers without a Java runtime, and only Google's builds of the
WebView ask it whether it does.

It is built by hand, about once a month, and hangs as a file at a release `webview-NAME` of this repository. NAME is the version, and `-2` and so on
for a later build of the same version (`WV_BUILD` in `components/webview.sh`: one more when a patch or `args.gn` changes, 1 with a new version). AHL's build takes that file and
checks it against the checksum in `components/webview.sh`; it needs no Chromium sources. Who wants to build this part as well runs `make-ahl webview`
("Your own build" below). The AOSP build signs the APK like every other app
(docs/signing.md), so Chromium's public test key, which it has when it comes out of Chromium's build, is not in AHL.

## Which version

Chromium keeps every fourth milestone for eight weeks (extended stable) with weekly security fixes, which are for Android as well, though Google
delivers them for Windows and macOS only. AHL stays on such a branch: 160 is the branch 8195, the next one is 164. Between two of them the monthly
step is small. Take the newest version of the branch that Chrome for Android has got (https://chromereleases.googleblog.com, "Chrome for Android Update").

The WebView and Android's patch level go up together, once a month and before every release: first the fixes of the newest bulletin
(`aosp/security/README.md`), then the newest stable WebView; commit, test, then build. No build changes a version on its own. The version and the day it
came out are in `data/webview-sources.txt` and nowhere else.

The newest is the highest stable version for the WebView; `make-ahl package` ends if ours is lower. A new milestone starts with a small share of users
("early stable"), while the one before it still gets the security fixes first. If such an older one came out after ours, `make-ahl package` warns and goes on.
Then compare: the bug numbers of the newest "Stable Channel Update for Desktop", whose fixes Android's version has as well, in the log of our branch. If
nothing is missing, or only what is not in the WebView (`gn path out/ARCH //android_webview:system_webview_64_apk TARGET`), add that version at the end of the line `version` in `data/webview-sources.txt`; else take the next version of our branch soon.

## Your own build

```
runtime/make-ahl webview              # fetch and build Chromium's WebView, and take it from now on
runtime/make-ahl build
runtime/make-ahl webview --finished   # back to the finished APK
```

On the machine of the times in [building.md](building.md) it takes a bit more than an hour. Ended at any time, the same command goes on where it stopped. When AHL raises the
WebView's version, run it again; until then the build ends and says so.

`make-ahl webview` runs the steps below (`fetch`, `gen`, `compile`, `pack`) for the version in `data/webview-sources.txt` and copies the APK to
`work/src/webview/own-x86_64.apk`, with its version and the checksum `pack` wrote beside it in `own-x86_64`. As long as these two files are there, every
build takes this APK, says so in its first line, and checks it against that checksum; the checksum is part of the key of the component `device`, so
a change between the two WebViews builds it again. `make-ahl webview --finished` removes both files, and the build takes the finished APK again.

- Chromium's tree is `AHL_BASE/chromium`, or `AHL_WEBVIEW_DIR`. It stays for the next version; only `make-ahl clean --sources` removes it, and only from `AHL_BASE`.
- Before it starts, `components/webview/build.sh check` looks at the commands, the space (75 GB, 10 GB if the tree is there) and the free memory: 24 GB for
  the build and 16 GB for the rest of the machine. `AHL_WEBVIEW_MEM_GB` and `AHL_WEBVIEW_KEEP_GB` change these; less than 24 GB for the build has not been tried.
- An own build of another version than AHL's ends the build, and so does one whose checksum is not that of the finished APK in a release (`AHL_RELEASE=1`).
- `tests/webview-choice.sh` checks all this without Chromium.

## A new version

The tree stays where it is and only what changed is built again, so never empty `src/out` and leave `components/webview/args.gn` as it is.

```
export AHL_WEBVIEW_DIR=/path/to/chromium   # about 70 GB
B=components/webview/build.sh
$B fetch 160.0.8195.60
$B gen
$B compile          # exit 75: not finished within its time, start it again
$B pack
```

`gen`, `compile` and `pack` take the architecture, `x86_64` (the default) or `arm64`: the same sources, the outputs in `src/out/ARCH`.

arm64 takes about two and a half times the steps of x86_64 (160.0.8195.60: 3 h 45 min against 1 h). Chromium compiles its engine three times there: for the
WebView with the profile of its own, for the list of the resources it needs, and for the build machine, for V8's snapshots. The build of arm64 has been
checked as a file and has not run yet: before a release for arm64 the tests below on an arm64 machine.

1. `fetch`, `gen`, `compile`, `pack` as above. The build has a memory limit and ends by itself when the machine needs the memory, to go on later.
2. Copy the APK from `release/` to `work/src/webview/` below `AHL_BASE`. Put the lines `pack` prints into `components/webview.sh` and
   `data/webview-sources.txt`.
3. If Soong's check of the `uses-library` list ends the AOSP build, bring `optional_uses_libs` in
   `aosp/vendor/ahl/webview/Android.bp` up to date.
4. `./build --parts web,webmedia,webview,print`, then `CtsWebkitTestCases` (tests/cts), then `tests/probes/webview/net.sh TREE OUTDIR`: the WebView
   has to ask for nothing on its own.
5. Look in the credits for new parts under the LGPL or MPL (`data/webview-sources.txt` says which are left out and why).
6. With the release of AHL: publish the files of `release/` at a release `webview-NAME`, a pre-release on GitHub (packaging.md, "A release").

## What it does not do

- Field trials: Chromium fetches a list of them from Google and has no build argument against it. The service that does it is switched off with
  AOSP's `component-override` (`aosp/vendor/ahl/webview`).
- Metrics, crash reports and Safe Browsing go through Google Play services in Google's builds. The open build has none of it: Android's Safe Browsing
  switch has no effect, and nothing is sent.

## Full and incremental builds

Siso compares the contents of all inputs, so a step is built again if one of them changed. The exception is the linker's ThinLTO cache
(`out/ARCH/thinlto-cache`), of which Chromium says that it can lead to different results (crbug.com/1486045). For a build without it remove that
one directory and `out/ARCH/lib.unstripped/libwebviewchromium.so` before `compile`: the library is then generated and linked as a whole.

## A crash

A crash in the WebView names only addresses of `libwebviewchromium.so`, with the stack through it and the library's BuildId. `pack` keeps the library with the
names of its functions for every version, about 80 MB each, in `symbols/BUILDID.so.xz` (`symbols/index.txt`: which APK). Keep those of all delivered versions.

```
xz -dc $AHL_WEBVIEW_DIR/symbols/BUILDID.so.xz > /tmp/lib.so
$AHL_WEBVIEW_DIR/src/third_party/llvm-build/Release+Asserts/bin/llvm-symbolizer -e /tmp/lib.so 0x61a8245   # the numbers after "pc"
```

There are functions, no lines. A sandbox lets no `crash_dump` trace the process, so it writes its tombstone itself, as AOSP does with `no_new_privs`:
the crashed thread alone, in `/data/tombstones`.

# Building from source

AHL has two halves: the programs of the Linux side, small and quickly built, and the Android side, which is AOSP and large. For the first
one you need nothing of the second but the finished archives of a release.

## The Linux side alone

About 2 minutes, 3 GB of disk space and no root rights but for the packages it needs. `runtime/make-ahl linux check`
names them for your distribution.

```
git clone -b v2027.01.02 https://github.com/Jimbambuli/ahl
cd ahl
export AHL_RELEASE=1
runtime/make-ahl linux
for p in core-2027.01.02 system-17.2026.12.01 webview-160.0.8195.60.2 fonts-17.1; do
  wget https://github.com/Jimbambuli/ahl/releases/download/v2027.01.02/ahl-$p-x86_64.tar.zst{,.sha256}
done
PREFIX=$HOME/.local runtime/make-ahl install ahl-core-2027.01.02-x86_64.tar.zst
```

The packages of all distributions are one command: [packaging.md](packaging.md#the-packages).

## Everything, with Android

Three commands build the AppImage from this repository: the Android world from AOSP 17 with our patches (Soong), our
programs of the Linux side (Rust), AHL Settings (`settings/`, Gradle), and the package (`appimage/build.sh`). Run them from the top of a clone
of the whole repository (the folders `runtime/` and `settings/`):

```
git clone https://github.com/Jimbambuli/ahl
cd ahl
runtime/make-ahl setup      # check the machine, fetch the pinned sources, apply our AOSP patches, make AHL Settings' key
runtime/make-ahl webview    # optional: build the WebView from Chromium's sources too (webview.md)
runtime/make-ahl build      # build every component and AHL Settings
runtime/make-ahl package    # out/ahl-x86_64.AppImage
runtime/make-ahl sources    # optional: the source archives that go beside a release
runtime/make-ahl pages      # optional: the update site of a release, for GitHub Pages
runtime/make-ahl clean      # optional, later: remove the build results (see "Cleaning up")
~/ahl-build/out/ahl-x86_64.AppImage
```

`runtime/make-ahl check` only checks the machine. Every command can be run again: it goes on where it stopped, and what is
already there and current is kept (a build after a change rebuilds only what the change touches).

## Requirements

- An x86_64 Linux machine, for the arm64 runtime too (below). Tested on Fedora 45; the Debian/Ubuntu package names are given for reference.
- Space: about 210 GB for a first build (measured: the AOSP tree 191 GB of it, its `out/` 69 GB, the sources with
  repo's data 122 GB; the store 2.6 GB, AOSP's ccache 5 GB, tools 1.3 GB), plus 2.7 GB for org.freedesktop.Sdk in
  your user installation; 250 GB free recommended
- Memory: measured with 62 GB (AOSP's build took 18 jobs; the free memory went down to 13 GB with other work on the
  machine). With less memory the build takes fewer jobs (about 3 GB each, at least 2); below 32 GB AOSP's build is not
  expected to work (not tested)
- Time, measured on 12 cores / 24 threads (AMD 7900X, NVMe SSD, a fast internet connection): `setup` 21 min, `build` 82 min (AOSP's
  framework 10 min, the device world 69 min, the rest 3 min), `package` 12 min (10 of them for the bundle's compression);
  about 2 hours in all. After `make-ahl clean`, `build` took 4 min and `package` 12 min
- Network: about 35 GB to download the first time (AOSP 30 GB with depth 1, org.freedesktop.Sdk, Gradle, the
  Android SDK, AHL Settings' libraries); later `setup` runs only check
- Packages (`make-ahl check` names the missing ones with the command that installs them, from `data/packages.txt`):
  - Fedora: `git curl python3 python3-mako python3-pyyaml rsync unzip zip xz gcc cargo clang binutils meson ninja-build pkgconf-pkg-config
    util-linux vulkan-loader-devel libcap-devel flatpak squashfs-tools patch zstd`, recommended `ccache`; optional `libva-devel libavcodec-free-devel`
    (without them the video codecs' program is only built for the package)
  - Debian/Ubuntu: `git curl python3 python3-mako python3-yaml rsync unzip zip xz-utils gcc cargo clang binutils meson ninja-build pkgconf
    util-linux libvulkan-dev libcap-dev flatpak
    squashfs-tools patch zstd ccache`, optional `libva-dev libavcodec-dev libavutil-dev`
- Rust 1.87 or newer (`rust-version` in `rust/Cargo.toml`). Where the system's `cargo` is older the build takes a newer one that is
  installed beside it, as Ubuntu 24.04 has with `cargo-1.89`, or the one named by `AHL_CARGO`. Debian 13 has a newer one as `cargo-web`, in the place of `cargo`
- No root rights: nothing is installed outside `AHL_BASE` and your user's Flatpak installation (`flatpak` fetches the SDK the desktop side is built in; AHL itself does not need it).

## What is fetched, and where it is pinned

| Source | Pinned in | Version |
| --- | --- | --- |
| AOSP 17 (1079 projects) | `aosp/manifest.xml` (a repo manifest) | tag android-17.0.0_r2 (branch android17-qpr2-release), BUILD_ID CP4A.261205.010, every project at its commit |
| JDK 21 (javac, d8, Gradle, keytool) | AOSP's `prebuilts/jdk/jdk21` | through `aosp/manifest.xml` |
| virglrenderer (the Venus render server) | `components/venus.sh` | tag 1.3.0, commit ca50e008, plus `components/venus/*.diff` |
| the crates of our Rust programs | `rust/Cargo.lock` | their archives from crates.io, checked by the SHA-256 there; cargo itself loads nothing from the network |
| bubblewrap | `appimage/sources.sh` | 0.13.1, checked by SHA-256, plus `appimage/bubblewrap-allow-new-privs.diff` |
| Rust for the AppImage | `appimage/sources.sh` (`AI_RUST`) | 1.101.0 from rust-lang.org, checked by SHA-256: this machine's compiler with the libraries of the architecture the package is for, musl's too, with which `ahl` itself is linked statically |
| WebView (Chromium) | the version in `data/webview-sources.txt`, the checksum in `components/webview.sh` | 160.0.8195.60, the finished APK from this repository's release `webview-160.0.8195.60`, checked by SHA-256; with `make-ahl webview` Chromium's sources at the tag of that version, with Chromium's depot_tools (their current state) |
| repo | `make-ahl` | v2.74.1, launcher checked by SHA-256 |
| Gradle | `make-ahl` | 8.13, checked by SHA-256 |
| Android SDK command line tools | `make-ahl` | 24.0, checked by SHA-256; they install `platforms;android-36` and `build-tools;35.0.0` (Google's current revision of each) |
| AHL Settings' libraries (AndroidX, Material) | `settings/build.gradle`, `settings/app/build.gradle` | the versions named there, from Google's Maven and Maven Central |
| org.freedesktop.Sdk | `appimage/sources.sh` (`AI_SDK`) | 26.08 from Flathub (the branch's current commit), only as a build tool: it has the libraries of the desktop side with an old glibc, for both architectures |

AOSP's security fixes since the pinned state are patches too, by month (`aosp/security`, its README.md says where they come from
and what the security patch level states). Our changes to AOSP are the patches of `aosp/patches/series`, applied after them
(by `make-ahl setup` and again by every build, so that the tree always is "pinned commit + both series + quirks"), and our modules in `aosp/vendor/ahl`. The arm64 translation is built from
its pinned source with the rest of the Android world (no prebuilt part).

What is ours and works inside an AOSP library stays outside of its patch where it can: `frameworks/native rpc-hooks` has the calls,
`aosp/vendor/ahl/rpc/binder` the code, which libbinder compiles into itself (under the licence of libbinder, Apache 2.0).
So do `bootimage` (ART), `selinux` (libselinux), `wifi` (the Wi-Fi service), `pidnamespaces` (the system's services) and `gralloc` (minigbm).

Each patch has one purpose and says in its head what AOSP does, why that does not fit here and what stays as it was; the ones
marked as a fault of AOSP's own do not depend on AHL. The third column of `series` is the patch's group: what several patches,
in one project or in more, are there for together (no kernel binder, a pid namespace for each app, the desktop's windows, ...). Comments name a patch by its project and its name without the number
(`frameworks/native rpc-hooks`), since the numbers change with the series. `tests/aosp-same.sh` shows
whether two series give the same tree.

AHL changes nothing for the faults of others, a driver's or a desktop's. Where it would otherwise not work for many, the workaround is a file of its own in
[`quirks/`](../quirks/README.md), a patch or a source file, and goes by deleting it. `make-ahl quirks` lists them.

## One part alone

`make-ahl build --only NAME,...` builds the components named and those they need, without the assembled tree and without AHL Settings:

| Component | What it is | From |
| --- | --- | --- |
| `aosp` | the class files our Java code is compiled against | the AOSP tree |
| `device` | the Android world: `/system`, `/vendor`, `/apex`, with our modules and the WebView | the AOSP tree, `aosp/vendor/ahl`, `data/` |
| `venus` | the render server | virglrenderer, `components/venus/` |
| `native` | our programs of the Linux side and bubblewrap | `rust/`, `appimage/` |
| `broker` | the broker, the scripts and apps of the tests | `broker/`, `tests/` |

Each has its recipe in `components/NAME.sh`. A component is built again when an input its recipe names has changed (sources, patches, tool versions), otherwise it
comes from the store. The recipe's own text, comments too, and those of `components/linux.sh`, `components/webview.sh` and `appimage/sources.sh` are such inputs.
So after a change in `broker/src/` or `rust/` a plain `make-ahl build` does not touch AOSP; a change in `aosp/vendor/ahl` or `aosp/patches`
runs Soong, which builds what depends on it. `make-ahl linux` builds the Linux side alone, without AOSP ([packaging.md](packaging.md)).

`make-ahl programs` builds the Linux side's programs for any desktop with glibc 2.39 or later, without AOSP and the tree (`components/programs.sh`; with `--arch` for the other
architecture): AHL's own, bubblewrap, the D-Bus filter and AppImageUpdate's tool, with their licences, in `work/programs-ARCH/out`. `package` does the same and takes them from there. What others wrote
and AHL's own programs are built apart: after a change in `rust/` only AHL's own are. The render server is `make-ahl build --only venus`.

## For arm64

`--arch aarch64` makes the runtime for arm64 on the same x86_64 machine. It is prepared, not yet a tested product. Everything of it is beside the x86_64
one, so changing between the two builds nothing again: `work/tree-aarch64`, the store's `COMPONENT-aarch64`, AOSP's `out-arm64/` (as large as `out/`).

```
runtime/make-ahl setup --arch aarch64      # also the SDK of aarch64, whose libraries the desktop side's programs are linked with
runtime/make-ahl build --arch aarch64
runtime/make-ahl package --arch aarch64    # out/ahl-aarch64.AppImage
```

What it takes beside the packages above; `runtime/make-ahl check --arch aarch64` names what is missing:

- `lld` and `llvm-strip` (Fedora: `lld llvm`, Debian: `lld llvm`): clang compiles and links AHL's own programs and the render server on the
  x86_64 machine, against the libraries of aarch64's org.freedesktop.Sdk, which `setup` fetches
- qemu-user in binfmt_misc (Fedora: `qemu-user-static`, Debian: `qemu-user-binfmt`), installed once as root: the programs of others in the package (FFmpeg, bubblewrap,
  the D-Bus filter, AppImageUpdate's tool, ...) are built with the compiler of aarch64's SDK. That takes about half an hour, once: it is done again only when their
  sources, `appimage/sdk.sh`, `appimage/updatetool.sh` or the SDK change

On an arm64 machine the Linux side is built with that machine's own compiler, without clang, lld and qemu-user (not tested; AOSP itself is built on x86_64 only).

The programs in Rust need Rust's standard library for `aarch64-unknown-linux-gnu` (Fedora: `rust-std-static-aarch64-unknown-linux-gnu`, or `rustup target add`);
`AHL_CARGO` names the cargo of a Rust that has it.

`make-ahl build --only native,venus` works for either architecture. The names of the architectures
are in `components/arch.sh`, the products in `aosp/vendor/ahl/product`: `ahl.mk` has what they share. arm64 has no translation of foreign code.

## Where the build writes

Everything goes below `AHL_BASE` (default `~/ahl-build`; set it to a disk with enough space before `setup`):

- `work/aosp17`: the AOSP tree (sources and Soong's `out/`)
- `work/store`: the components (`aosp device venus native broker`), each under a key of its inputs (recipe,
  sources, patches, tool versions): a component whose key is there is reused instead of built
- `work/programs-x86_64`: the programs of the package, those of others and AHL's own
- `work/tree-x86_64`: the assembled tree (links into the store), `work/log/build`: the logs, one per component and key
- `chromium/`: Chromium's sources and build, only with `make-ahl webview` (`AHL_WEBVIEW_DIR` puts it elsewhere); the APK it makes is copied to `work/src/webview`
- `tools/`, `gradle-home/`: Gradle, the Android SDK, Gradle's cache; `work/bin/repo`, `bin/rmtree`
- `keys/`: AHL Settings' signing key ([signing.md](signing.md), "AHL Settings and its key")
- `out/`: the results (`sources/`: [packaging.md](packaging.md), "Licences"): `ahl-x86_64.AppImage`, `ahl-settings.apk`; with
  `AHL_UPDATE_URL` also `ahl-x86_64.AppImage.zsync`, with `--keys` the signature `ahl-x86_64.AppImage.asc`

Environment: `AHL_BASE`; `AHL_BUILD_VARIANT` (Android's build type: `user`, as devices ship, or `userdebug` for work on
Android itself; default user); `AHL_SYNC_JOBS` (parallel downloads of repo sync, default 4);
`AHL_ACCEPT_ANDROID_SDK_LICENSES=1` (accept the Android SDK's licenses without a question, e.g. in a
script). AOSP's build runs one job per CPU, but no more than the free memory bears (about 3 GB a job and 10 GB for ninja; `AHL_KEEP_GB` leaves more to the rest of the machine).

## Cleaning up

`make-ahl clean` removes what the build made, in three levels. Each level first lists its paths with their sizes, and it
removes only below `AHL_BASE` (plus AHL Settings' Gradle outputs `settings/app/build`, `settings/splitdemo/build`,
`settings/.gradle`); mounts below a path are unmounted first, and nothing is removed across a file system boundary.

| Command | Removes | Next step |
| --- | --- | --- |
| `make-ahl clean` | AHL's results: `work/store`, `work/tree-x86_64`, cargo's and Meson's build dirs `work/build`, the logs, the AppImage's build and `out/`, AHL Settings' Gradle outputs, our modules' outputs in AOSP's `out/` (`out/soong/.intermediates/vendor/ahl`) | `make-ahl build` builds every component again; AOSP's own parts incrementally |
| `make-ahl clean --all` | the same, plus AOSP's `out/` and the compiler caches (`work/ccache`, `work/ccache-aosp`) | `make-ahl build` is a first build again; the sources stay, nothing is downloaded |
| `make-ahl clean --sources` | everything above, plus the fetched sources and tools (the AOSP tree, virglrenderer, repo, Gradle, the Android SDK, Gradle's cache, Chromium in `chromium/` and your own WebView) | `make-ahl setup` downloads everything again (about 35 GB) |

`--sources` warns and removes only after you type `yes` (in a script: `AHL_CLEAN_YES=1`). No level removes `keys/` (AHL
Settings' key) or org.freedesktop.Sdk in your user installation (`flatpak --user uninstall` for those).

## Troubleshooting

- `repo` prints "project .repo/manifests: unparseable HEAD" and "repo is not tracking a remote branch": expected with a
  standalone manifest and a pinned repo version; nothing is wrong.
- `repo sync` failed or was interrupted (network): run `make-ahl setup` again; it goes on.
- A component fails: `build` names its log, `work/log/build/<component>-<key>.log`; AOSP's output of a component is in
  the same name with `.m`. After a fix `make-ahl build` again builds only what is missing.
- The machine runs out of memory during AOSP's build: close other programs; the build takes as many jobs as the free
  memory at its start bears. Less than 32 GB is not enough.
- `make-ahl setup` stops at the Android SDK's licenses when not run in a terminal: read them with
  `$AHL_BASE/tools/android-sdk/cmdline-tools/latest/bin/sdkmanager --licenses`, or set `AHL_ACCEPT_ANDROID_SDK_LICENSES=1`.

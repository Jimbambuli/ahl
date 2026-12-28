# AHL

Android apps on the Linux desktop. AHL is built on AOSP: its own Android framework with a list of patches, each app in its own
sandbox and its own window. An AppImage, app id `io.github.Jimbambuli.AHL`.

## Building from source

Three commands build the AppImage from this repository: the Android world from AOSP 17 with our patches (Soong), our host
programs (Meson), AHL Settings (`settings/`, Gradle), and the package (`appimage/build.sh`). Run them from the top of a clone
of the whole repository (the folders `runtime/` and `settings/`):

```
git clone https://github.com/Jimbambuli/ahl
cd ahl
runtime/make-ahl setup      # check the machine, fetch the pinned sources, apply our AOSP patches, make AHL Settings' key
runtime/make-ahl webview    # optional: build the WebView from Chromium's sources too (see "The WebView")
runtime/make-ahl build      # build every component and AHL Settings
runtime/make-ahl package    # out/ahl-x86_64.AppImage
runtime/make-ahl sources    # optional: the source archives that go beside a release
runtime/make-ahl pages      # optional: the update repository of a release, for GitHub Pages
runtime/make-ahl clean      # optional, later: remove the build results (see "Cleaning up")
~/ahl-build/out/ahl-x86_64.AppImage
```

`runtime/make-ahl check` only checks the machine. Every command can be run again: it goes on where it stopped, and what is
already there and current is kept (a build after a change rebuilds only what the change touches).

### Requirements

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
  - Fedora: `git curl python3 python3-mako rsync unzip zip xz gcc clang binutils meson ninja-build pkgconf-pkg-config
    util-linux wayland-devel wayland-protocols-devel vulkan-loader-devel libdrm-devel libepoxy-devel mesa-libgbm-devel
    glib2-devel flatpak squashfs-tools patch zstd`, recommended `ccache`; optional `libva-devel libavcodec-free-devel
    libjpeg-turbo-devel pipewire-devel pulseaudio-libs-devel` (without them the native helpers that need them are only built for the package,
    and PipeWire's and PulseAudio's headers come from org.freedesktop.Sdk)
  - Debian/Ubuntu: `git curl python3 python3-mako rsync unzip zip xz-utils gcc clang binutils meson ninja-build pkgconf
    util-linux libwayland-dev wayland-protocols libvulkan-dev libdrm-dev libepoxy-dev libgbm-dev libglib2.0-dev flatpak
    squashfs-tools patch zstd ccache`, optional `libva-dev libavcodec-dev libavutil-dev libjpeg-dev libpipewire-0.3-dev libpulse-dev`
- No root rights: nothing is installed outside `AHL_BASE` and your user's Flatpak installation (`flatpak` fetches the SDK the desktop side is built in; AHL itself does not need it).

### What is fetched, and where it is pinned

| Source | Pinned in | Version |
| --- | --- | --- |
| AOSP 17 (1079 projects) | `aosp/manifest.xml` (a repo manifest) | tag android-17.0.0_r2 (branch android17-qpr2-release), BUILD_ID CP4A.261205.010, every project at its commit |
| JDK 21 (javac, d8, Gradle, keytool) | AOSP's `prebuilts/jdk/jdk21` | through `aosp/manifest.xml` |
| virglrenderer (the Venus render server) | `components/venus.sh` | tag 1.3.0, commit ca50e008, plus `components/venus/*.diff` |
| WebView (Chromium) | the version in `data/webview-sources.txt`, the checksum in `components/webview.sh` | 160.0.8195.60, the finished APK from this repository's release `webview-160.0.8195.60`, checked by SHA-256; with `make-ahl webview` Chromium's sources at the tag of that version, with Chromium's depot_tools (their current state) |
| repo | `make-ahl` | v2.74.1, launcher checked by SHA-256 |
| Gradle | `make-ahl` | 8.13, checked by SHA-256 |
| Android SDK command line tools | `make-ahl` | 24.0, checked by SHA-256; they install `platforms;android-36` and `build-tools;35.0.0` (Google's current revision of each) |
| AHL Settings' libraries (AndroidX, Material) | `settings/build.gradle`, `settings/app/build.gradle` | the versions named there, from Google's Maven and Maven Central |
| org.freedesktop.Sdk | `appimage/sources.sh` (`AI_SDK`) | 26.08 from Flathub (the branch's current commit), only as a build tool: it has the libraries of the desktop side with an old glibc, for both architectures |

AOSP's security fixes since the pinned state are patches too, by month (`aosp/security`, its README.md says where they come from
and what the security patch level states). Our changes to AOSP are the patches of `aosp/patches/series`, applied after them
(by `make-ahl setup` and again by every build, so that the tree always is "pinned commit + both series"), and our modules in `aosp/vendor/ahl`. The arm64 translation is built from
its pinned source with the rest of the Android world (no prebuilt part).

Each patch has one purpose and says in its head what AOSP does, why that does not fit here and what stays as it was; the ones
marked as a fault of AOSP's own do not depend on AHL. The third column of `series` is the patch's group: what several patches,
in one project or in more, are there for together (no kernel binder, a pid namespace for each app, the desktop's windows, ...). Comments name a patch by its project and its name without the number
(`frameworks/native rpc-parcels-as-kernel-parcels`), since the numbers change with the series. `tests/aosp-same.sh` shows
whether two series give the same tree.

### For arm64

`--arch aarch64` makes the runtime for arm64 on the same x86_64 machine. It is prepared, not yet a tested product. Everything of it is beside the x86_64
one, so changing between the two builds nothing again: `work/tree-aarch64`, the store's `COMPONENT-aarch64`, AOSP's `out-arm64/` (as large as `out/`).

```
runtime/make-ahl setup --arch aarch64      # also the SDK of aarch64, whose libraries the desktop side's programs are linked with
runtime/make-ahl build --arch aarch64
runtime/make-ahl package --arch aarch64    # out/ahl-aarch64.AppImage; needs qemu-user in binfmt_misc (Fedora: qemu-user-static), installed once as root
```

`make-ahl build --only native,venus` builds these components alone, and those they need, for either architecture. The names of the architectures
are in `components/arch.sh`, the products in `aosp/vendor/ahl/product`: `ahl.mk` has what they share. arm64 has no translation of foreign code.

### The WebView

AHL's WebView is Chromium's, unchanged. The build takes a finished APK of it, so that nobody has to build Chromium. To build it yourself as well:

```
runtime/make-ahl webview              # fetch and build Chromium's WebView, and take it from now on
runtime/make-ahl build
runtime/make-ahl webview --finished   # back to the finished APK
```

It needs about 75 GB more space, 40 GB of free memory and, on the machine of the times above, a bit more than an hour. Ended at any time, the same
command goes on where it stopped. Your APK may differ from the finished one, so its own checksum is noted when it is packed and checked by every build;
`make-ahl build` says which of the two it takes. A release (`AHL_RELEASE=1`) takes the finished one only. When AHL raises the WebView's version, run
`make-ahl webview` again; until then the build ends and says so. More: [docs/webview.md](docs/webview.md).

### Where the build writes

Everything goes below `AHL_BASE` (default `~/ahl-build`; set it to a disk with enough space before `setup`):

- `work/aosp17`: the AOSP tree (sources and Soong's `out/`)
- `work/store`: the components (`aosp device venus native broker`), each under a key of its inputs (recipe,
  sources, patches, tool versions): a component whose key is there is reused instead of built
- `work/tree-x86_64`: the assembled tree (links into the store), `work/log/build`: the logs, one per component and key
- `chromium/`: Chromium's sources and build, only with `make-ahl webview` (`AHL_WEBVIEW_DIR` puts it elsewhere); the APK it makes is copied to `work/src/webview`
- `tools/`, `gradle-home/`: Gradle, the Android SDK, Gradle's cache; `work/bin/repo`, `bin/rmtree`
- `keys/`: AHL Settings' signing key (see below)
- `out/`: the results (`sources/`: see "Licences"): `ahl-x86_64.AppImage`, `ahl-settings.apk`; with
  `AHL_UPDATE_URL` also `ahl-x86_64.AppImage.zsync`, with `AHL_UPDATE_KEY` the signature `ahl-x86_64.AppImage.asc`

Environment: `AHL_BASE`; `AHL_BUILD_VARIANT` (Android's build type: `user`, as devices ship, or `userdebug` for work on
Android itself; default user); `AHL_SYNC_JOBS` (parallel downloads of repo sync, default 4);
`AHL_ACCEPT_ANDROID_SDK_LICENSES=1` (accept the Android SDK's licenses without a question, e.g. in a
script); the key variables below. AOSP's build runs one job per CPU, but no more than the free memory bears (about 3 GB a job and 8 GB for ninja; `AHL_KEEP_GB` leaves more to the rest of the machine).

### Cleaning up

`make-ahl clean` removes what the build made, in three levels. Each level first lists its paths with their sizes, and it
removes only below `AHL_BASE` (plus AHL Settings' Gradle outputs `settings/app/build`, `settings/splitdemo/build`,
`settings/.gradle`); mounts below a path are unmounted first, and nothing is removed across a file system boundary.

| Command | Removes | Next step |
| --- | --- | --- |
| `make-ahl clean` | AHL's results: `work/store`, `work/tree-x86_64`, Meson's build dirs `work/build`, the logs, the AppImage's build and `out/`, AHL Settings' Gradle outputs, our modules' outputs in AOSP's `out/` (`out/soong/.intermediates/vendor/ahl`) | `make-ahl build` builds every component again; AOSP's own parts incrementally |
| `make-ahl clean --all` | the same, plus AOSP's `out/` and the compiler caches (`work/ccache`, `work/ccache-aosp`) | `make-ahl build` is a first build again; the sources stay, nothing is downloaded |
| `make-ahl clean --sources` | everything above, plus the fetched sources and tools (the AOSP tree, virglrenderer, repo, Gradle, the Android SDK, Gradle's cache, Chromium in `chromium/` and your own WebView) | `make-ahl setup` downloads everything again (about 35 GB) |

`--sources` warns and removes only after you type `yes` (in a script: `AHL_CLEAN_YES=1`). No level removes `keys/` (AHL
Settings' key) or org.freedesktop.Sdk in your user installation (`flatpak --user uninstall` for those).

### AHL Settings and its key

The keys of the Android world itself (platform, APEX modules and so on) are described in [docs/signing.md](docs/signing.md).

AHL Settings is the world's privileged app in `/product`, built as a release (`assembleRelease`: not debuggable, without R8); it
is signed with a key of whoever builds it. `make-ahl setup`
makes one, once: `keys/ahl-settings.p12` (PKCS12, alias `ahl-settings`, the password in `keys/ahl-settings.pass`, both only
readable for you). Keep it for later builds. To use a key of your own instead:

```
keytool -genkeypair -keystore my-key.p12 -storetype PKCS12 -alias ahl-settings -keyalg RSA -keysize 4096 -validity 10000 -dname "CN=AHL Settings"
# keytool asks for a password: the same password into a file only you can read, e.g. my-key.pass (chmod 600)
export AHL_SETTINGS_KEYSTORE=$PWD/my-key.p12 AHL_SETTINGS_KEY_ALIAS=ahl-settings AHL_SETTINGS_KEY_PASSWORD_FILE=$PWD/my-key.pass
```

What another key means:

- The privileged permissions of AHL Settings come from its privapp-permissions file (`broker/etc/permissions`), which names
  the package, not a certificate: a build signed with any key gets them. It is not signed with the platform's key and needs
  none of its permissions.
- The key is the app's certificate in the world. A world that was set up with AHL Settings of another key (e.g. the release
  of the project, then your own build on the same data, or the other way round) takes the new one as a system update: the
  PackageManager logs "System package io.github.jimbambuli.ahl.settings signature changed; retaining data", the app's data
  and settings stay.
- An update of AHL Settings installed into a world as an APK (not with the AppImage) has to be signed with the key of the
  AHL Settings that world has, as every update on Android (another key: INSTALL_FAILED_UPDATE_INCOMPATIBLE).
- No other app or part of AHL checks AHL Settings' certificate.
- Your AppImage uses the same data as the project's (`~/.local/share/ahl`). It is signed only with a key of yours
  (`AHL_UPDATE_KEY`, [docs/signing.md](docs/signing.md), "The key of the updates").

### Troubleshooting

- `repo` prints "project .repo/manifests: unparseable HEAD" and "repo is not tracking a remote branch": expected with a
  standalone manifest and a pinned repo version; nothing is wrong.
- `repo sync` failed or was interrupted (network): run `make-ahl setup` again; it goes on.
- A component fails: `build` names its log, `work/log/build/<component>-<key>.log`; AOSP's output of a component is in
  the same name with `.m`. After a fix `make-ahl build` again builds only what is missing.
- The machine runs out of memory during AOSP's build: close other programs; the build takes as many jobs as the free
  memory at its start bears. Less than 32 GB is not enough.
- `make-ahl setup` stops at the Android SDK's licenses when not run in a terminal: read them with
  `$AHL_BASE/tools/android-sdk/cmdline-tools/latest/bin/sdkmanager --licenses`, or set `AHL_ACCEPT_ANDROID_SDK_LICENSES=1`.

For development: `build` (this folder) is the build system `make-ahl build` runs; `build --parts NAME,...` runs smoke parts
(`tests/smoke/parts`), which need a desktop session's programs (a Wayland compositor such as kwin_wayland) and, for some
parts, more test data.
[tests/cts/README.md](tests/cts/README.md) describes running AOSP's Compatibility Test Suite.

## What AHL sees of the desktop

The Android world runs in a sandbox (`broker/host.sh`), and in it every app in one of its own (`broker/box.sh`). Of the desktop the world has:

- AHL's data in `~/.local/share/ahl`, and the folders Download, Documents, Pictures, Music and Videos, each with a switch in AHL Settings: only the system's
  packages see them, apps through them with Android's permissions. No other file of the home
- the directories of the menu entries and of the autostart
- the sockets of Wayland, PipeWire (or PulseAudio), `pcscd` (NFC readers) and SensorFW
- the GPU for the render servers of the processes that draw, the game controllers in `/dev/input` (other input devices stay the desktop's), the network
- on D-Bus, through a filter, the services in `data/dbus-names.txt`, which says what each is for, and the desktop portals: documents, files, links, e-mail,
  the Secret for the screen lock's key, location, screen cast, printing and USB devices, each opened after the desktop's dialog

No app reaches the desktop's buses or sockets itself; apps without INTERNET have no network.

Connections AHL makes by itself, without an app of yours:

- `microg.org`, only if you switch it on (AHL Settings, Google services) and microG is installed: at most once in 24 hours, when AHL Settings opens, whether there is a newer version.

- the update site (GitHub), only when you press "Look now" or choose how often in AHL Settings, Updates: whether there is a newer AHL.

## The AppImage

`make-ahl package` makes `ahl-x86_64.AppImage`, with its `.zsync` if `AHL_UPDATE_URL` is set. It needs a desktop with glibc 2.39 or
newer (Ubuntu 24.04, Debian 13, Fedora 40 on), a GPU with a hardware Vulkan driver, PipeWire (or PulseAudio with its client library: sound, but no cameras and MIDI devices), D-Bus, `unzip`, `gdbus`, `setpriv` (util-linux) and FUSE 3 (`fusermount3`; without it `--appimage-extract`
unpacks it, `squashfs-root/AppRun` starts it).

- Starting the file is the installation. Every start sets the link `~/.local/share/ahl.AppImage` to the file and writes AHL's menu entry (also for opening APK
  files); this and the apps' entries call the link. After moving or renaming the file, start it once by itself.
- What the system lacks (programs, a Vulkan driver, user namespaces, glibc) is said in a window with what to do. Without FUSE 3 not even that: the file system is
  mounted before anything of AHL runs, so there is only the message of the AppImage runtime at a terminal.
- On Ubuntu two things keep a window from showing: the system lets only programs with an AppArmor profile make sandboxes, and it leaves `/dev/udmabuf`, where
  Android's graphics buffers come from, open only to root (systemd opens it to the user at the screen since some version after 255; Ubuntu 24.04, 255, does not). At
  the first start AHL offers, in one window with the desktop's password dialog, to set up both: an AppArmor profile for its file and the udev rule
  `KERNEL=="udmabuf", TAG+="uaccess"` in `/etc/udev/rules.d/70-ahl.rules`. Both take effect at once, without a restart. After moving the file, run it once so the profile
  matches the new path. At a terminal: `ahl-x86_64.AppImage --setup-sandbox`.
- Removing: AHL Settings, Storage, "Remove AHL", or `ahl-x86_64.AppImage --uninstall`: the menu entries, the autostart, the link, the AppArmor profile, the udev rule
  and polkit's action go, and the old AppImage an update has left beside the file; the apps and their data only if you say so (`--purge`). The file itself is yours to delete.
- Updates: AHL Settings, Updates. AppImageUpdate's `appimageupdatetool`, part of the AppImage, loads only what differs and takes a file only with a signature of the
  same key; AHL refuses one with an older AHL in it, signed or not. GnuPG's `gpg` has to be installed. The new file takes the old one's place and runs from AHL's next start on; the old one stays beside it as
  `ahl-ARCH-old.AppImage`: to go back, start it. Only an AppImage built with `AHL_UPDATE_KEY` and `AHL_UPDATE_URL` has updates. `AppImageUpdate` on the file does the same. Its address is the fixed one of the update site (`ahl-ARCH.AppImage.zsync`), which names
  the file of the newest AHL release; built without `AHL_UPDATE_URL` it has none and there is no `.zsync`.

## Packages

AHL has two halves. The Android half (the world with its WebView, the broker, AHL Settings) is the same on every distribution: `make-ahl android` makes one
archive of it. The Linux half (the helpers in `native/` and `broker/jni/`, bubblewrap and Venus' render server with our patches) is built against the
distribution's own libraries, glibc or musl, in about a minute. No AOSP, no root rights:

```
runtime/make-ahl linux check                                      # what is missing, with the command that installs it
runtime/make-ahl linux                                            # CC, CFLAGS and LDFLAGS as usual, -jN
DESTDIR=$pkg PREFIX=/usr runtime/make-ahl install ahl-android-VERSION-ARCH.tar.zst
```

- The archive and its `.sha256` lie side by side; a release's `.asc` is its signature (`gpg --verify`, the key in `data/release-keys.txt`).
- Without the network: the two source archives named in `appimage/sources.sh` (`LINUX_SOURCES`) in a directory, `AHL_LINUX_SOURCES=DIR`. `AHL_BASE=DIR` is where it builds.
- `AHL_RELEASE=1` for a released version. Both halves have to be of the same version: `install` checks it, and AHL at each start. From an archive of the sources
  without git, `AHL_RUNTIME_COMMIT` names the commit of a version in development.
- It installs `PREFIX/lib/ahl`, `PREFIX/bin/ahl`, the menu entry with its icons and metainfo. `APPARMOR=1` adds AppArmor's profile in `/etc/apparmor.d` (Ubuntu),
  `UDEV=1` a udev rule that opens `/dev/udmabuf` to the session where systemd's own does not (Ubuntu 24.04) or there is no systemd (Alpine). `PREFIX=~/.local`
  installs it for you alone (without either; `ahl --setup-sandbox` sets up what is missing).
- `android` or `linux` as the last word installs that half alone, for a package of its own: `lib/ahl/broker`, `data`, `device`, `starter` and `share/licenses` are the
  Android half, the rest the Linux half, which needs the Android half in exactly its version.
- What the package depends on: the lines `run` of `data/packages.txt` and the libraries its programs link; the lines `wants` it recommends, a Vulkan driver first of all.
- `PREFIX/bin/ahl` alone says where AHL is and that the system updates it: AHL Settings then offers no updates of its own.
- An update while AHL runs replaces the files below it. AHL sees it once the package manager is done: with no app open it starts anew by itself; else
  the open apps go on, and the next start asks to restart AHL (its open apps are closed). In a terminal: `ahl stop`.

The recipes for Debian and Ubuntu, Fedora, Alpine and Arch are in `packaging/`. On the distribution itself, with its packaging tools (`build-essential debhelper dh-apparmor`,
`rpm-build`, `alpine-sdk`, `base-devel`), in about a minute and without the network once the archives of `LINUX_SOURCES` are there:

```
runtime/make-ahl packages check                                   # what is missing
runtime/make-ahl packages ahl-android-VERSION-ARCH.tar.zst        # out/packages: ahl, for this distribution, and ahl-android, with the same files on each
```

- `ahl` is another one for each release of a distribution (its libraries), `ahl-android` is the same: publish one of each kind.
- `AHL_LEVEL=3` compresses less, for a quick try. The filled-in recipes are in `work/packages` (`arch/PKGBUILD` for the AUR); their addresses are the files of the release.
- Removing the package leaves the apps and their data. `ahl --uninstall` before it takes AHL's entries out of your home, with `--purge` the data too.
- An AppImage and the package beside each other have the same apps and data; one runs at a time, the menu starts the AppImage. AHL says so and how to keep one.
- Fedora, Debian and Ubuntu install what is recommended with it. On Alpine and Arch add a Vulkan driver (`mesa-vulkan-ati`, `vulkan-radeon`, ...) and PipeWire yourself.
- Alpine: the package has the kernel's FUSE loaded at each start of the system. Alpine's own kernels for x86_64 are built without `CONFIG_UDMABUF` and `CONFIG_USERFAULTFD`: with
  them no window shows, and ART runs without its compiled boot image. AHL needs a kernel that has both.
- `abuild` needs a key (`abuild-keygen -a -i`), as for any package.
- `tests/packages/run.sh` builds and tries them in a VM of each distribution: installed by the package manager alone, started, updated, removed.

## A release

From a clone of the released state, without uncommitted changes, `VERSION` (`1.0.0-beta.1`, `1.0.0-rc.1`, `1.0.0`) and the metainfo's `<release>` (date; type `development` for a beta or rc, else `stable`) set, tag `vVERSION` (another one: `AHL_TAG`). The keys and what each
variable means: [docs/signing.md](docs/signing.md).

1. `export AHL_RELEASE=1 AHL_SIGN_KEYS=DIR AHL_UPDATE_KEY=FILE AHL_UPDATE_URL=https://jimbambuli.github.io/ahl` and AHL Settings' key
   (`AHL_SETTINGS_KEYSTORE`, `AHL_SETTINGS_KEY_ALIAS`, `AHL_SETTINGS_KEY_PASSWORD_FILE`)
2. `runtime/make-ahl build`, and again with `--arch aarch64`
3. `runtime/make-ahl package` and `runtime/make-ahl android`, both again with `--arch aarch64`: each ends if the tree or AHL Settings is not of this version and commit, or if a key is not one of
   `data/release-keys.txt` (with the first release: enter the lines it prints, commit them and build again, since the tree has to be of that commit); asks AOSP's and Chromium's servers whether there are newer security fixes or a newer WebView (`tools/security.py current`)
   and ends if so, or if they do not answer (to make an old release once more: `AHL_RELEASE_PINNED=1`); checks the signatures, looks for code that is not 64-bit (`tools/abis.py`, as every build does) and for paths and
   names of the build machine (`tools/buildpaths.py`); a finding ends it
4. `runtime/make-ahl sources`
5. `runtime/make-ahl pages`: the one update site of both architectures. It ends if a part of the other architecture is missing (its installations would
   lose their updates)
6. start `out/ahl-x86_64.AppImage` (and `ahl-aarch64.AppImage` on an ARM machine)
7. a release on GitHub with the state's tag and, from `out/`: for each architecture the AppImage with its `.asc`, `ahl-android-VERSION-ARCH.tar.zst` with its `.sha256` and `.asc`, the packages (`out/packages`, made on each distribution), everything in `sources/`, `ahl-VERSION-pages.tar` and
   `ahl-VERSION-pages.tar.sha256`
8. start the workflow "Publish updates" with the tag: from then on `AppImageUpdate` gets the release. It ends if something published now is missing in the new site. Only now, so that nobody gets an update whose
   sources are not there yet

Once, before the first release: `tools/github-pages.yml` as `.github/workflows/pages.yml` in the repository on GitHub, and there Settings, Pages,
Source: GitHub Actions. The first installation is the file from the release, the updates are found by Pages. An installation knows the
address; it has to stay the same.

The project's page is `tools/pages/`: `make-ahl pages` puts the version, the site's address and the links to the release's files into its `index.html` and leaves out the
lines marked `pending`, apps whose picture is still missing. It loads nothing from elsewhere; its pictures together stay below 6 MB (`tests/release.sh`).

## Licences

AHL is under the GNU General Public License, version 3 or later (`aosp/vendor/ahl/LICENSE`). The AppImage has the licence texts of
everything in it in `share/licenses/io.github.Jimbambuli.AHL` (its `README` says what is where, and where the source code
is); in AHL they are in Android's Settings and in AHL Settings, About AHL.

The texts are collected by the build, `tools/licenses.py`, and it ends if a delivered file has no licence:

- the Android world (`components/device.sh`): from AOSP's own licence metadata, the database `compliance-metadata.db` that Soong
  makes of every module (its licence, what is linked into it, what it installs), and those of each APEX;
- AHL Settings: Gradle takes each library's licence from its POM (`settings/app/build.gradle`) into the APK;
- the rest, when the AppImage's directory is finished: every file.

The fonts of the project's page (`tools/pages/fonts/`: National Park, Red Hat Text, Red Hat Mono) are not part of AHL; they are under the SIL Open Font License 1.1, whose
texts lie beside them and are published with them.

`make-ahl sources` makes the archives that go beside a release, into `out/sources`: `ahl-VERSION-source-android.tar.xz` (the
directories of AOSP in the world's `sources.tsv`, at their pinned commits with our patches applied), `...-virglrenderer.tar.xz`,
`...-webview.tar.xz` (Blink, FFmpeg, NSPR, Eigen and Symphonia of the WebView's Chromium, `data/webview-sources.txt`: downloaded once from
chromium.googlesource.com, checked against their git trees), `...-ahl.tar.xz` (this repository), `SOURCES.txt` (what is in which) and `SHA256SUMS`. The same state gives the same files (with the
same version of xz). Upload all of them with every release, and keep them as long as the release is offered.

`data/licenses.txt` has what the metadata lack: the files the recipe adds, the texts AOSP does not name, and the licences AOSP
marks as by exception only, each with the reason why AHL may hand it on. A new one ends the build until it is read and named there.

## Icon

The icon is in `data/desktop/io.github.Jimbambuli.AHL.svg` (symbolic: `data/desktop/io.github.Jimbambuli.AHL-symbolic.svg`): a penguin with antennas.
Android is a trademark of Google LLC.

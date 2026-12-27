# AHL

Android apps on the Linux desktop. AHL is built on AOSP: its own Android framework with a list of small patches, each app in its own
sandbox and its own window. Flatpak app id `io.github.Jimbambuli.AHL`, command line `ahl`.

## Building from source

Three commands build the Flatpak from this repository: the Android world from AOSP 16 with our patches (Soong), our host
programs (Meson), AHL Settings (`settings/`, Gradle), and the package (flatpak-builder). Run them from the top of a clone
of the whole repository (the folders `runtime/` and `settings/`):

```
git clone https://github.com/Jimbambuli/ahl
cd ahl
runtime/make-ahl setup      # check the machine, fetch the pinned sources, apply our AOSP patches, make AHL Settings' key
runtime/make-ahl webview    # optional: build the WebView from Chromium's sources too (see "The WebView")
runtime/make-ahl build      # build every component and AHL Settings
runtime/make-ahl package    # the Flatpak: a bundle and an OSTree repository
runtime/make-ahl package --format appimage   # optional: an AppImage as well (see "The AppImage")
runtime/make-ahl sources    # optional: the source archives that go beside a release
runtime/make-ahl pages      # optional: the update repository of a release, for GitHub Pages
runtime/make-ahl install    # optional: the bundle into your user installation (flatpak --user)
runtime/make-ahl clean      # optional, later: remove the build results (see "Cleaning up")
flatpak run io.github.Jimbambuli.AHL
```

`runtime/make-ahl check` only checks the machine. Every command can be run again: it goes on where it stopped, and what is
already there and current is kept (a build after a change rebuilds only what the change touches).

### Requirements

- An x86_64 Linux machine, for the arm64 runtime too (below). Tested on Fedora 45; the Debian/Ubuntu package names are given for reference.
- Space: about 210 GB for a first build (measured: the AOSP tree 191 GB of it, its `out/` 69 GB, the sources with
  repo's data 122 GB; the store 2.6 GB, AOSP's ccache 5 GB, tools 1.3 GB), plus 2.7 GB for the Flatpak runtime and SDK in
  your user installation; 250 GB free recommended
- Memory: measured with 62 GB (AOSP's build took 18 jobs; the free memory went down to 13 GB with other work on the
  machine). With less memory the build takes fewer jobs (about 3 GB each, at least 2); below 32 GB AOSP's build is not
  expected to work (not tested)
- Time, measured on 12 cores / 24 threads (AMD 7900X, NVMe SSD, a fast internet connection): `setup` 21 min, `build` 82 min (AOSP's
  framework 10 min, the device world 69 min, the rest 3 min), `package` 12 min (10 of them for the bundle's compression);
  about 2 hours in all. After `make-ahl clean`, `build` took 4 min and `package` 12 min
- Network: about 35 GB to download the first time (AOSP 30 GB with depth 1, the Flatpak runtime and SDK, Gradle, the
  Android SDK, AHL Settings' libraries); later `setup` runs only check
- Packages (`make-ahl check` names the missing ones with the command that installs them):
  - Fedora: `git curl python3 python3-mako rsync unzip zip xz gcc clang binutils meson ninja-build pkgconf-pkg-config
    util-linux wayland-devel wayland-protocols-devel vulkan-loader-devel libdrm-devel libepoxy-devel mesa-libgbm-devel
    glib2-devel flatpak flatpak-builder`, recommended `ccache`; optional `libva-devel libavcodec-free-devel
    libjpeg-turbo-devel pipewire-devel pulseaudio-libs-devel` (without them the native helpers that need them are only built inside the Flatpak,
    and PipeWire's and PulseAudio's headers come from the Flatpak SDK)
  - Debian/Ubuntu: `git curl python3 python3-mako rsync unzip zip xz-utils gcc clang binutils meson ninja-build pkgconf
    util-linux libwayland-dev wayland-protocols libvulkan-dev libdrm-dev libepoxy-dev libgbm-dev libglib2.0-dev flatpak
    flatpak-builder ccache`, optional `libva-dev libavcodec-dev libavutil-dev libjpeg-dev libpipewire-0.3-dev libpulse-dev`
- No root rights: nothing is installed outside `AHL_BASE` and your user's Flatpak installation.

### What is fetched, and where it is pinned

| Source | Pinned in | Version |
| --- | --- | --- |
| AOSP 16 (1011 projects) | `aosp/manifest.xml` (a repo manifest) | android16-qpr2-release, BUILD_ID BP4A.251205.006, every project at its commit |
| Arm64 translation for apps' arm64 code (Berberis with an arm64 guest, DigitalisX64) | `aosp/local_manifests/ahl.xml` | commit a9749e0a of the branch android16 |
| JDK 21 (javac, d8, Gradle, keytool) | AOSP's `prebuilts/jdk/jdk21` | through `aosp/manifest.xml` |
| virglrenderer (the Venus render server) | `components/venus.sh` | tag 1.3.0, commit ca50e008, plus `components/venus/*.diff` |
| WebView (Chromium) | the version in `data/webview-sources.txt`, the checksum in `components/webview.sh` | 160.0.8195.60, the finished APK from this repository's release `webview-160.0.8195.60`, checked by SHA-256; with `make-ahl webview` Chromium's sources at the tag of that version, with Chromium's depot_tools (their current state) |
| repo | `make-ahl` | v2.74.1, launcher checked by SHA-256 |
| Gradle | `make-ahl` | 8.13, checked by SHA-256 |
| Android SDK command line tools | `make-ahl` | 24.0, checked by SHA-256; they install `platforms;android-36` and `build-tools;35.0.0` (Google's current revision of each) |
| AHL Settings' libraries (AndroidX, Material) | `settings/build.gradle`, `settings/app/build.gradle` | the versions named there, from Google's Maven and Maven Central |
| Flatpak runtime and SDK | `flatpak/io.github.Jimbambuli.AHL.yml` | org.freedesktop.Platform and .Sdk 26.08 from Flathub (the branch's current commit) |

AOSP's security fixes since the pinned state are patches too, by month (`aosp/security`, its README.md says where they come from
and what the security patch level states). Our changes to AOSP are the patches of `aosp/patches/series`, applied after them
(by `make-ahl setup` and again by every build, so that the tree always is "pinned commit + both series"), and our modules in `aosp/vendor/ahl`. The arm64 translation is built from
its pinned source with the rest of the Android world (no prebuilt part).

Each patch has one purpose and says in its head what AOSP does, why that does not fit here and what stays as it was; the ones
marked as a fault of AOSP's own do not depend on AHL. Comments name a patch by its project and its name without the number
(`frameworks/native rpc-parcels-as-kernel-parcels`), since the numbers change with the series. `tests/aosp-same.sh` shows
whether two series give the same tree.

### For arm64

`--arch aarch64` makes the runtime for arm64 on the same x86_64 machine. It is prepared, not yet a tested product. Everything of it is beside the x86_64
one, so changing between the two builds nothing again: `work/tree-aarch64`, the store's `COMPONENT-aarch64`, AOSP's `out-arm64/` (as large as `out/`).

```
runtime/make-ahl setup --arch aarch64      # also the Flatpak SDK of aarch64, whose libraries the desktop side's programs are linked with
runtime/make-ahl build --arch aarch64
runtime/make-ahl package --arch aarch64    # out/ahl-aarch64.flatpak (--format appimage: out/ahl-aarch64.AppImage too); needs qemu-user in binfmt_misc (Fedora: qemu-user-static), installed once as root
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

- `work/aosp64`: the AOSP tree (sources and Soong's `out/`)
- `work/store`: the components (`aosp device venus native broker`), each under a key of its inputs (recipe,
  sources, patches, tool versions): a component whose key is there is reused instead of built
- `work/tree-x86_64`: the assembled tree (links into the store), `work/log/build`: the logs, one per component and key
- `chromium/`: Chromium's sources and build, only with `make-ahl webview` (`AHL_WEBVIEW_DIR` puts it elsewhere); the APK it makes is copied to `work/src/webview`
- `tools/`, `gradle-home/`: Gradle, the Android SDK, Gradle's cache; `work/bin/repo`, `bin/rmtree`
- `keys/`: AHL Settings' signing key (see below)
- `out/`: the results (`sources/`: see "Licences"): `ahl-x86_64.flatpak` (the bundle), `repo/` (an OSTree repository with the branch `master`, or
  `stable` for a release; for `flatpak remote-add --no-gpg-verify`), `ahl-settings.apk`; with `AHL_REPO_KEY` the repository is signed, and `ahl.flatpakrepo`,
  `ahl.flatpakref` and `ahl-repo.gpg` (its public key) are there too

Environment: `AHL_BASE`; `AHL_BUILD_VARIANT` (Android's build type: `user`, as devices ship, or `userdebug` for work on
Android itself; default user); `AHL_SYNC_JOBS` (parallel downloads of repo sync, default 4); `AHL_BRANCH` (the Flatpak's branch,
default `stable` with `AHL_RELEASE=1`, else `master`: an update stays on its branch); `AHL_ACCEPT_ANDROID_SDK_LICENSES=1` (accept the Android SDK's licenses without a question, e.g. in a
script); the key variables below. AOSP's build runs one job per CPU, but no more than the free memory bears (about 3 GB a job and 8 GB for ninja; `AHL_KEEP_GB` leaves more to the rest of the machine).

### Cleaning up

`make-ahl clean` removes what the build made, in three levels. Each level first lists its paths with their sizes, and it
removes only below `AHL_BASE` (plus AHL Settings' Gradle outputs `settings/app/build`, `settings/splitdemo/build`,
`settings/.gradle`); mounts below a path are unmounted first, and nothing is removed across a file system boundary.

| Command | Removes | Next step |
| --- | --- | --- |
| `make-ahl clean` | AHL's results: `work/store`, `work/tree-x86_64`, Meson's build dirs `work/build`, the logs, the Flatpak's build and `out/`, AHL Settings' Gradle outputs, our modules' outputs in AOSP's `out/` (`out/soong/.intermediates/vendor/ahl`) | `make-ahl build` builds every component again; AOSP's own parts incrementally |
| `make-ahl clean --all` | the same, plus AOSP's `out/` and the compiler caches (`work/ccache`, `work/ccache-aosp`) | `make-ahl build` is a first build again; the sources stay, nothing is downloaded |
| `make-ahl clean --sources` | everything above, plus the fetched sources and tools (the AOSP tree, virglrenderer, repo, Gradle, the Android SDK, Gradle's cache, Chromium in `chromium/` and your own WebView) | `make-ahl setup` downloads everything again (about 35 GB) |

`--sources` warns and removes only after you type `yes` (in a script: `AHL_CLEAN_YES=1`). No level removes `keys/` (AHL
Settings' key) or the Flatpak runtime and SDK in your user installation (`flatpak --user uninstall` for those).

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
  and settings stay (the Flatpak case `update` of `flatpak/devcase.sh` tests exactly this).
- An update of AHL Settings installed into a world as an APK (not with the Flatpak) has to be signed with the key of the
  AHL Settings that world has, as every update on Android (another key: INSTALL_FAILED_UPDATE_INCOMPATIBLE).
- No other app or part of AHL checks AHL Settings' certificate.
- Your Flatpak has the same app id as the project's: installed in the same installation, one replaces the other (or use
  another branch, `AHL_BRANCH`). Your bundle and repository are GPG signed only with a key of yours
  (`AHL_REPO_KEY`, [docs/signing.md](docs/signing.md), "The Flatpak repository").

### Troubleshooting

- `repo` prints "project .repo/manifests: unparseable HEAD" and "repo is not tracking a remote branch": expected with a
  standalone manifest and a pinned repo version; nothing is wrong.
- `repo sync` failed or was interrupted (network): run `make-ahl setup` again; it goes on.
- A component fails: `build` names its log, `work/log/build/<component>-<key>.log`; AOSP's output of a component is in
  the same name with `.m`. After a fix `make-ahl build` again builds only what is missing.
- The machine runs out of memory during AOSP's build: close other programs; the build takes as many jobs as the free
  memory at its start bears. Less than 32 GB is not enough.
- `make-ahl package` runs flatpak-builder with `--disable-rofiles-fuse` (rofiles-fuse is a FUSE mount, which containers
  and user namespaces do not allow); `FB_OPTS` adds options of your own.
- `make-ahl setup` stops at the Android SDK's licenses when not run in a terminal: read them with
  `$AHL_BASE/tools/android-sdk/cmdline-tools/latest/bin/sdkmanager --licenses`, or set `AHL_ACCEPT_ANDROID_SDK_LICENSES=1`.

For development: `build` (this folder) is the build system `make-ahl build` runs; `build --parts NAME,...` runs smoke parts
(`tests/smoke/parts`), which need a desktop session's programs (a Wayland compositor such as kwin_wayland) and, for some
parts, more test data.
[tests/cts/README.md](tests/cts/README.md) describes running AOSP's Compatibility Test Suite.

## The Flatpak's rights

What `flatpak/io.github.Jimbambuli.AHL.yml` asks for (its comments say more), and what the Android world does with it:

| Right | For |
|---|---|
| `--socket=wayland` | the apps' windows on the desktop |
| `--device=dri` | the GPU: the render servers of the processes that draw (Venus) |
| `--device=input` | game controllers (AOSP's EventHub); other input devices stay the desktop's |
| `--share=network` | the network of the broker and of apps holding INTERNET (others get none) |
| `--filesystem=xdg-run/pipewire-0` | sound: the audio HAL's PipeWire streams; the MIDI devices and, with the portal's consent, the cameras |
| `--socket=pulseaudio` | sound where the desktop has PulseAudio and no PipeWire |
| `--filesystem=xdg-download`, `--filesystem=xdg-documents`, `--filesystem=xdg-pictures`, `--filesystem=xdg-music`, `--filesystem=xdg-videos` | the desktop's Download, Documents, Pictures, Music and Videos as Android's Download, Documents, Pictures, Music and Movies (each switched in AHL Settings) |
| `--system-talk-name=org.freedesktop.NetworkManager` | the desktop's networks |
| `--system-talk-name=org.freedesktop.UPower`, `org.freedesktop.timedate1` | battery and charger, the time zone |
| `--system-talk-name=net.hadess.SensorProxy`, `com.nokia.SensorService`, `--filesystem=/run/sensord.sock` | light, proximity, orientation and magnetic sensors |
| `--system-talk-name=org.freedesktop.ModemManager1` | the desktop's modem: SIM, network, signal, SMS |
| `--system-talk-name=net.reactivated.Fprint` | the desktop's fingerprint reader (fprintd) |
| `--system-talk-name=org.bluez` | the desktop's Bluetooth adapter and devices |
| `--usb=all` | USB devices through the USB portal, each opened after the desktop's dialog |
| `--system-talk-name=org.freedesktop.login1`, `--talk-name=org.freedesktop.ScreenSaver` | the session's idle and lock state, which Android's display and screen lock follow |
| `--talk-name=org.kde.StatusNotifierWatcher` | AHL's icon in the desktop's system tray while it runs (a switch in AHL Settings) |
| `--system-talk-name=org.freedesktop.PolicyKit1` | the desktop user's password confirms a key bound to Android's screen lock where there is no fingerprint reader (polkit's agent asks; needs `ahl --setup-auth` once, see `aosp/vendor/ahl/hal/README.md`, The screen lock) |

The desktop portals (documents, files, links, e-mail, notifications, Secret for the screen lock's key, background, launcher,
location, camera, screen cast, USB) need no right of their own.

Connections AHL makes by itself, without an app of yours:

- `www.gstatic.com`: Android's list of certificate logs (Certificate Transparency), for an additional check of the certificates of apps that ask for it; about 45 s after each start and
  then once a day. Switch: AHL Settings, Privacy. It is on at first, so the first start asks unless you switch it off before. Connections work without the list. At present
  (December 2026) Android does not take it: Google signs it with a newer key than those this Android version knows.
- `microg.org`, only if you switch it on (AHL Settings, Google services) and microG is installed: at most once in 24 hours, when AHL Settings opens, whether there is a newer version.

## The AppImage

`make-ahl package --format appimage` makes `ahl-x86_64.AppImage` of the Flatpak's files, with its `.zsync` if `AHL_REPO_URL` is set. It needs a desktop with glibc 2.39 or
newer (Ubuntu 24.04, Debian 13, Fedora 40 on), a GPU with a hardware Vulkan driver, PipeWire (or PulseAudio with its client library: sound, but no cameras and MIDI devices), D-Bus, `unzip`, `gdbus` and FUSE 3 (`fusermount3`; without it `--appimage-extract`
unpacks it, `squashfs-root/AppRun` starts it).

- The world gets a sandbox as the Flatpak's (`broker/host.sh`): AHL's data in `~/.local/share/ahl`, the desktop's folders switched on in AHL Settings, the
  directories of menu entries and of the autostart, the desktop's sockets it uses, and D-Bus through `xdg-dbus-proxy` with the names above. A tree
  started without packaging has the same.
- Ubuntu lets only programs with an AppArmor profile make sandboxes: `ahl-x86_64.AppImage --setup-sandbox` once, with sudo, and again after moving the file.
- Menu entries call the link `~/.local/share/ahl.AppImage`, which every start sets to the file.
- Updates: `AppImageUpdate` or `appimageupdatetool` on the file. Its address is the fixed one of the update site (`ahl-ARCH.AppImage.zsync` beside the Flatpak repository), which names
  the file of the newest AHL release; built without `AHL_REPO_URL` it has none and there is no `.zsync`.

## A release

From a clone of the released state, without uncommitted changes, `VERSION` (`1.0.0-beta.1`, `1.0.0-rc.1`, `1.0.0`) and the metainfo's `<release>` (date; type `development` for a beta or rc, else `stable`) set, tag `vVERSION` (another one: `AHL_TAG`). The keys and what each
variable means: [docs/signing.md](docs/signing.md).

1. `export AHL_RELEASE=1 AHL_SIGN_KEYS=DIR AHL_REPO_KEY=FILE AHL_REPO_URL=https://jimbambuli.github.io/ahl/repo` and AHL Settings' key
   (`AHL_SETTINGS_KEYSTORE`, `AHL_SETTINGS_KEY_ALIAS`, `AHL_SETTINGS_KEY_PASSWORD_FILE`)
2. `runtime/make-ahl build`, and again with `--arch aarch64`
3. `runtime/make-ahl package --format all`, and again with `--arch aarch64`: ends if the tree or AHL Settings is not of this version and commit, or if a key is not one of
   `data/release-keys.txt` (with the first release: enter the lines it prints, commit them and build again, since the tree has to be of that commit); asks AOSP's and Chromium's servers whether there are newer security fixes or a newer WebView (`tools/security.py current`)
   and ends if so, or if they do not answer (to make an old release once more: `AHL_RELEASE_PINNED=1`); checks the signatures, looks for code that is not 64-bit (`tools/abis.py`, as every build does) and for paths and
   names of the build machine (`tools/buildpaths.py`); a finding ends it
4. `runtime/make-ahl sources`
5. `runtime/make-ahl pages`: the one update site of both architectures and of both formats. It ends if a part of the other architecture is missing (its installations would
   lose their updates), or if the site is larger than 1 GB, the limit of GitHub Pages (both architectures together: 980 MB in December 2026)
6. install `out/ahl-x86_64.flatpak` (and `ahl-aarch64.flatpak` on an ARM machine) and start it
7. a release on GitHub with the state's tag and, from `out/`: for each architecture `ahl-ARCH.flatpak` and the AppImage with its `.asc`, everything in `sources/`, `ahl-VERSION-pages.tar` and
   `ahl-VERSION-pages.tar.sha256`
8. start the workflow "Publish updates" with the tag: from then on `flatpak update` and `AppImageUpdate` get the release. It ends if something published now is missing in the new site. Only now, so that nobody gets an update whose
   sources are not there yet

Once, before the first release: `tools/github-pages.yml` as `.github/workflows/pages.yml` in the repository on GitHub, and there Settings, Pages,
Source: GitHub Actions. The first installation is the bundle from the release, the updates come from Pages. An installation of the bundle knows the
address and the key; both have to stay the same.

The project's page is `tools/pages/`: `make-ahl pages` puts the version, the site's address and the links to the release's files into its `index.html` and leaves out the
lines marked `pending`, apps whose picture is still missing. It loads nothing from elsewhere; its pictures together stay below 6 MB (`tests/release.sh`).

## Licences

AHL is under the GNU General Public License, version 3 or later (`aosp/vendor/ahl/LICENSE`). The Flatpak has the licence texts of
everything in it in `/app/share/licenses/io.github.Jimbambuli.AHL` (its `README` says what is where, and where the source code
is); in AHL they are in Android's Settings and in AHL Settings, About AHL.

The texts are collected by the build, `tools/licenses.py`, and it ends if a delivered file has no licence:

- the Android world (`components/device.sh`): from AOSP's own licence metadata, the database `compliance-metadata.db` that Soong
  makes of every module (its licence, what is linked into it, what it installs), and those of each APEX;
- AHL Settings: Gradle takes each library's licence from its POM (`settings/app/build.gradle`) into the APK;
- the rest of `/app`, when the Flatpak is finished: every file.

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

The icon is in `flatpak/io.github.Jimbambuli.AHL.svg` (symbolic: `flatpak/io.github.Jimbambuli.AHL-symbolic.svg`): a penguin with antennas.
Android is a trademark of Google LLC.

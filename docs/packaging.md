# Packages and releases

## The AppImage

`make-ahl package` makes `ahl-x86_64.AppImage`, with its `.zsync` if `AHL_UPDATE_URL` is set. It needs a desktop with glibc 2.39 or
newer (Ubuntu 24.04, Debian 13, Fedora 40 on), a GPU with a hardware Vulkan driver, PipeWire (or PulseAudio with its client library: sound, but no cameras and MIDI devices), D-Bus and FUSE 3 (`fusermount3`; without it `--appimage-extract`
unpacks it, `squashfs-root/AppRun` starts it).

- Starting the file is the installation. Every start sets the link `~/.local/share/ahl.AppImage` to the file and writes AHL's menu entry (also for opening APK
  files); this and the apps' entries call the link. After moving or renaming the file, start it once by itself.
- What the system lacks (programs, a Vulkan driver, user namespaces, glibc) is said in a window with what to do. For this `ahl` itself needs no library of the system: it is linked statically. Without FUSE 3 not even that: the file system is
  mounted before anything of AHL runs, so there is only the message of the AppImage runtime at a terminal.
- Ubuntu lets only programs with an AppArmor profile make sandboxes. At the first start AHL offers, in a window with the desktop's password dialog, to set one up for its
  file; it takes effect at once, without a restart. The profile holds for all that AHL starts: like any bubblewrap the system allows, AHL's lets every program of yours make
  user namespaces, which Ubuntu otherwise restricts. After moving the file, run it once so the profile matches the new path. At a terminal: `ahl-x86_64.AppImage --setup-sandbox`.
- Removing: AHL Settings, Storage, "Remove AHL", or `ahl-x86_64.AppImage --uninstall`: the menu entries, the autostart, the link, the AppArmor profile
  and polkit's action go, and the old AppImage an update has left beside the file; the apps and their data only if you say so (`--purge`). The file itself is yours to delete.
- Updates: [updates.md](updates.md).

## Packages of a distribution

AHL has two halves. The Android half (the world with its WebView, the broker, AHL Settings) is the same on every distribution: `make-ahl android` makes one
archive of it. The Linux half (AHL's own programs in `rust/`, bubblewrap and Venus' render server with our patches) is built against the
distribution's own libraries, glibc or musl, in about a minute. No AOSP, no root rights:

```
runtime/make-ahl linux check                                      # what is missing, with the command that installs it
runtime/make-ahl linux                                            # CC, CFLAGS and LDFLAGS as usual, -jN
DESTDIR=$pkg PREFIX=/usr runtime/make-ahl install ahl-android-VERSION-ARCH.tar.zst
```

- The archive and its `.sha256` lie side by side; a release's `.asc` is its signature (`gpg --verify`, the key in `data/release-keys.txt`).
- It takes Rust 1.85 or newer (`AHL_CARGO` names another cargo than the system's); Ubuntu 24.04 has it as `cargo-1.89`, which `make-ahl` finds by itself.
- Without the network: the source archives named in `appimage/sources.sh` (`LINUX_SOURCES`: bubblewrap, virglrenderer and the crates of `rust/Cargo.lock`) in a directory, `AHL_LINUX_SOURCES=DIR`. `AHL_BASE=DIR` is where it builds.
- `AHL_RELEASE=1` for a released version. Both halves have to be of the same version: `install` checks it, and AHL at each start. From an archive of the sources
  without git, `AHL_RUNTIME_COMMIT` names the commit of a version in development.
- It installs `PREFIX/lib/ahl`, `PREFIX/bin/ahl`, the menu entry with its icons and metainfo. `APPARMOR=1` adds AppArmor's profile in `/etc/apparmor.d` (Ubuntu).
  `PREFIX=~/.local` installs it for you alone (without it; `ahl --setup-sandbox` sets up what is missing).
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
- Alpine: the package has the kernel's FUSE loaded at each start of the system. Alpine's own kernels for x86_64 are built without `CONFIG_USERFAULTFD`: with
  them the first start, and the first one after an update, compiles Android's own code once for the kernel (about 55 MB).
- `abuild` needs a key (`abuild-keygen -a -i`), as for any package.
- `tests/packages/run.sh` builds and tries them in a VM of each distribution: installed by the package manager alone, started, updated, removed.

## A release

From a clone of the released state, without uncommitted changes, `VERSION` (`1.0.0-beta.1`, `1.0.0-rc.1`, `1.0.0`) and the metainfo's `<release>` (date; type `development` for a beta or rc, else `stable`) set, tag `vVERSION` (another one: `AHL_TAG`). The keys and what each
variable means: [signing.md](signing.md).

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

## Does the computer suit AHL

`ahl check` (`ahl-x86_64.AppImage check`) says it point by point, also before the first start and without a desktop session; the same is in AHL Settings, Troubleshooting. The text holds no
personal data. The points and their limits: `rust/checks`.

### Several graphics cards

AHL draws with the card the desktop draws with, which the compositor names (`linux-dmabuf`, version 4; without that the one the firmware began with). An app may have another one: AHL Settings, Performance, the app,
Graphics card. The row is there only where more than one card has a Vulkan driver. The app's render server then sees that card's device files alone, and the buffers of its windows lie in main memory, in rows, where
both cards reach them. A chosen card that is not there (an external one) counts as not chosen until it is back. Videos are decoded by the desktop's card for every app, since Android has one list of codecs.
Of the installed Vulkan drivers a render server loads those of the machine's cards only (`VULKAN` in `rust/sandbox/src/gpu.rs`), and those AHL does not know.

### A graphics driver whose devices AHL does not know

The process that draws for an app sees, of `/dev`, only the files of the graphics drivers in `rust/sandbox/src/gpu.rs`. With another driver `ahl check` says "The driver finds your graphics card, but not
in AHL's sandbox", names the file where it can, and AHL's start says the same. The way out until AHL knows the driver: `~/.config/ahl/gpu-devices` (below `$XDG_CONFIG_HOME` where that is set), a path a line.

```
# comments begin with #
/dev/vendor0
/dev/vendor-ctl/*
```

- As many lines as needed. A pattern stands for all it matches, and each match is looked at by itself.
- Only character devices below `/dev`. Never input devices, cameras (`video*`), sound cards, `hidraw*`, `uinput`, `media*`, `sg*`, terminals, USB, KVM, `/dev/shm`, `/dev/fuse` or disks; a line without effect stops no other, `ahl check` names it.
- It counts from AHL's next start (`ahl stop`). Android cannot read or change the file.
- Every device there is one the drawing process of each app may open: name only what the driver needs, and please report it so that AHL gets to know the driver.

### A kernel without pressure stall information

Where `/proc/pressure/memory` is missing (Alpine's kernels, unless started with `psi=1`), Android's low memory killer runs but gets no signal: apps in the background are not ended early when memory gets short.

## Backup of everything

AHL Settings, Storage, or `ahl backup FILE` and `ahl restore FILE`: one file (a tar; `rust/backup` says what is in it), not encrypted, for the user alone (mode 0600). The apps end for it.
A restore replaces what is there and keeps it in `earlier-N` of the data directory. Not in the file: the files in the desktop's own folders, caches, logs. The keys of AndroidKeyStore
are in it; Android's screen lock has its key in the desktop's keyring, so another computer asks for the recovery code (AHL Settings, Privacy).

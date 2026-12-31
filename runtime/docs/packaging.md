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

The recipes for Debian and Ubuntu, Fedora and openSUSE, Alpine and Arch are in `packaging/`. On the distribution itself, with its packaging tools (`build-essential debhelper dh-apparmor`,
`rpm-build` (Fedora, openSUSE), `alpine-sdk`, `base-devel`), in about a minute and without the network once the archives of `LINUX_SOURCES` are there:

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

## The package sources

With them the system's package manager installs AHL and updates it with everything else. For x86_64 and arm64 (aarch64). On Arch and Alpine add a Vulkan driver and PipeWire yourself (above).

Debian 13, Ubuntu 24.04 and Ubuntu 26.04:

```
sudo wget -P /etc/apt/sources.list.d "https://jimbambuli.github.io/ahl/apt/$(. /etc/os-release; echo $ID$VERSION_ID)/ahl.sources"
sudo apt update
sudo apt install ahl
```

Fedora 45 (dnf shows the key once and asks; it is the fingerprint below):

```
sudo curl -sSfo /etc/pki/rpm-gpg/RPM-GPG-KEY-ahl https://jimbambuli.github.io/ahl/ahl.asc
sudo dnf config-manager addrepo --from-repofile=https://jimbambuli.github.io/ahl/rpm/fedora/ahl.repo
sudo dnf install ahl
```

openSUSE Tumbleweed:

```
sudo curl -sSfo /etc/pki/rpm-gpg/RPM-GPG-KEY-ahl --create-dirs https://jimbambuli.github.io/ahl/ahl.asc
sudo rpm --import /etc/pki/rpm-gpg/RPM-GPG-KEY-ahl
sudo zypper addrepo --refresh https://jimbambuli.github.io/ahl/rpm/tumbleweed/ahl.repo
sudo zypper install ahl
```

Arch Linux:

```
curl -sSf https://jimbambuli.github.io/ahl/ahl.asc | sudo pacman-key --add -
sudo pacman-key --lsign-key e3c9f85d790483b65e6a921f13d2ca038cf2670c
curl -sSf https://jimbambuli.github.io/ahl/arch/ahl.conf | sudo tee -a /etc/pacman.conf
sudo pacman -Syu ahl
```

Arch Linux ARM: the same, but with `ahl-aarch64.conf` in the third line:

```
curl -sSf https://jimbambuli.github.io/ahl/arch/ahl-aarch64.conf | sudo tee -a /etc/pacman.conf
```

Alpine 3.24:

```
doas wget -P /etc/apk/keys https://jimbambuli.github.io/ahl/apk/ahl.rsa.pub
echo "v3 https://jimbambuli.github.io/ahl/apk/alpine$(. /etc/os-release; echo ${VERSION_ID%.*})" | doas tee -a /etc/apk/repositories
doas apk add -U ahl
```

- The key is the one of the updates, `updates` in `data/release-keys.txt`: E3C9 F85D 7904 83B6 5E6A 921F 13D2 CA03 8CF2 670C. For apt it is in `ahl.sources` and counts for this source alone.
- To get rid of a source again: remove `/etc/apt/sources.list.d/ahl.sources`, `/etc/yum.repos.d/ahl.repo` (openSUSE: `/etc/zypp/repos.d/ahl.repo`), the lines `[ahl]` (`[ahl-aarch64]`) in `/etc/pacman.conf` or AHL's line in `/etc/apk/repositories`.
- After an upgrade of Debian or Ubuntu to its next release, remove `ahl.sources` and add it again; on Alpine change the number in AHL's line: `ahl` is another package there.

How they are made: `runtime/make-ahl repositories`, on one machine, from the packages of all distributions in `out/packages` (`repositories check` names the tools it needs; Fedora has them all). The directories
are signed and go onto the update site (`make-ahl pages` takes them along); the packages stay files of the releases on GitHub.

- A directory names the files at the release's own tag (all but pacman's), and a release's files are never removed or replaced: a directory somebody read before the next release still finds its packages.
  So each release needs its packages in place before the directories (below).
- apt knows only addresses below its source. `apt/mirrors.txt` (apt-transport-mirror) gives the directories one place and the packages another, so `ahl-android` is there once for Debian and both Ubuntus.
- dnf and zypper read the same kind of directory. dnf takes the packages' address from it (`xml:base`); zypper does not, so its `ahl.repo` has the releases as the second address, where it looks
  for what the first lacks. `ahl-android` is there once for both.
- apk knows no OpenPGP, but RSA keys: `ahl.rsa.pub` is the same key in the form it reads. Its directory (`Packages.adb`, apk 3) has a rule for the packages' addresses. An Alpine package does not say for which Alpine it is, so `make-ahl packages` names the file after it.
- pacman knows no address that changes with the version. Its directory lies in each release beside the packages it names, and pacman asks GitHub for the latest one (`releases/latest/download`):
  so the two always fit together, but a directory read before a release finds its packages no more after it until `pacman -Sy`. `ahl.db` is x86_64's, another architecture has a name of its own (`ahl-aarch64.db`).
- RPMs are signed themselves too: dnf's default is to check each package (`pkg_gpgcheck`). So are Arch's (pacman's default), with a `.sig` beside each. A `.deb` is covered by the directory's checksum.
- The version `2026.12.30-0002` is `2026.12.30.0002` in every distribution, as a `-` divides a package's version from the package's own number.
- arm64: the directories take its packages in the same way (`aarch64` beside `x86_64`, apt in the same file), once they are in `out/packages`.

`tests/packages/repositories.sh` tries it all in the VMs, against a GitHub made up in the VM: set up as above, installed, forgeries refused, updated with the system, removed.

## A release

The version is the date and the number of the day's build, `YEAR.MONTH.DAY-NUMBER` with four digits (`2026.12.30-0001`; up to 0999, for AHL Settings' version code). A build in development has
`-dev+COMMIT` behind it and comes before the version itself.

From a clone of the released state, without uncommitted changes, `VERSION` set, tag `vVERSION` (another one: `AHL_TAG`). The keys and what each
variable means: [signing.md](signing.md).

1. `export AHL_RELEASE=1 AHL_SIGN_KEYS=DIR AHL_UPDATE_KEY=FILE AHL_UPDATE_URL=https://jimbambuli.github.io/ahl` and AHL Settings' key
   (`AHL_SETTINGS_KEYSTORE`, `AHL_SETTINGS_KEY_ALIAS`, `AHL_SETTINGS_KEY_PASSWORD_FILE`)
2. `runtime/make-ahl build`, and again with `--arch aarch64`
3. `runtime/make-ahl package` and `runtime/make-ahl android`, both again with `--arch aarch64`: each ends if the tree or AHL Settings is not of this version and commit, or if a key is not one of
   `data/release-keys.txt` (with the first release: enter the lines it prints, commit them and build again, since the tree has to be of that commit); asks AOSP's and Chromium's servers whether there are newer security fixes or a newer WebView (`tools/security.py current`)
   and ends if so, or if they do not answer (to make an old release once more: `AHL_RELEASE_PINNED=1`); checks the signatures, looks for code that is not 64-bit (`tools/abis.py`, as every build does) and for paths and
   names of the build machine (`tools/buildpaths.py`); a finding ends it
4. `runtime/make-ahl sources`
5. `runtime/make-ahl packages` on each distribution, all results together in `out/packages` of this machine (of `ahl-android` one for each format), then
   `runtime/make-ahl repositories`. Not again once its files are uploaded: the new signatures make them other files
6. `runtime/make-ahl pages`: the one update site of both architectures, with the package sources. It ends if a part of the other architecture is missing (its installations would
   lose their updates)
7. start `out/ahl-x86_64.AppImage` (and `ahl-aarch64.AppImage` on an ARM machine)
8. a release on GitHub with the state's tag, as a draft until all its files are there, then published as the latest one (never as a pre-release: from then on pacman has it). From `out/`: for each
   architecture the AppImage with its `.asc`, `ahl-android-VERSION-ARCH.tar.zst` with its `.sha256` and `.asc`, everything in `repositories/upload/vVERSION` (the packages, pacman's directory and
   signatures), `sources/` as one file `ahl-VERSION-sources.tar` (its many archives would bury the downloads), `ahl-VERSION-pages.tar` and `ahl-VERSION-pages.tar.sha256`
9. start the workflow "Publish updates" with the tag: from then on `AppImageUpdate` and the package managers get the release. It ends if something published now is missing in the new site,
   or if a package its directories name is not at its address or is another file. Only now, so that nobody gets an update whose files or sources are not there yet

Files that several versions of AHL are built from have releases of their own, each with the tag that its address names. Make them on GitHub as a pre-release, always: the latest release has to be one of AHL.

- `webview-NAME`: the finished WebView ([webview.md](webview.md))
- `videos`: the videos of the project's page; the workflow "Publish updates" puts those the page names into the site
- `virglrenderer-1.3.0`: `virglrenderer-1.3.0.tar.gz`, whose address and checksum are in `appimage/sources.sh`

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

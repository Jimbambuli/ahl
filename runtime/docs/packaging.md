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

AHL has two halves. The Android half (the world with its WebView, the broker, AHL Settings) is the same on every distribution: `make-ahl android` makes archives of it, one for
each of its parts. The Linux half (AHL's own programs in `rust/`, bubblewrap and Venus' render server with our patches) is built against the
distribution's own libraries, glibc or musl, in about a minute. No AOSP, no root rights:

```
runtime/make-ahl linux check                                      # what is missing, with the command that installs it
runtime/make-ahl linux                                            # CC, CFLAGS and LDFLAGS as usual, -jN
DESTDIR=$pkg PREFIX=/usr runtime/make-ahl install ahl-core-VERSION-ARCH.tar.zst     # all of AHL; the other parts' archives lie beside this one
```

| Package | What is in it | Its version | Packed |
|---|---|---|---|
| `ahl` | no files: it brings all the others | AHL's | |
| `ahl-linux` | the Linux half | AHL's | 3 MB (Alpine 6) |
| `ahl-core` | AHL's own part of the Android side: the broker, AHL Settings, the vendor partition, our apps and libraries | AHL's | 17 MB |
| `ahl-system` | the system the apps run on, AOSP with our patches | Android's version and its security patch level, `17.2027.01.05`; the same level once more: `17.2027.01.05.2` | 340 MB |
| `ahl-webview` | the WebView | Chromium's, `160.0.8195.60`; our second build of it: `160.0.8195.60.2` | 78 MB |
| `ahl-fonts` | the apps' fonts | Android's version and a number, `17.1` | 43 MB |

- `data/parts.txt` says which file is in which part, what the parts are called, and the versions no file says. Each file is in one part; the build ends at a file of none.
- They lie where they always did, in `PREFIX/lib/ahl`: several packages have files in the same directories. The AppImage has them all and knows no parts.
- `ahl-linux` and `ahl-core` are of one version. `ahl-core` needs the very `ahl-system` it was built with (the broker is compiled against its classes, the HALs against its libraries), and of `ahl-webview` and
  `ahl-fonts` that version or a newer one. The packages say so themselves, and AHL looks at each start (`lib/ahl/parts`: `needed` in `ahl-core`, a line in each part); it then names the package that does not fit.
- So an update brings what has changed: most of the time `ahl`, `ahl-linux` and `ahl-core`, about 20 MB.
- The same content has the same checksum in every build, whatever the time (`tools/parts.py`; the dates in AOSP's `build.prop` are the patch level's month). `out/parts-ARCH.txt` has every file with its checksum.
  In a release `make-ahl android` compares with the last one (`parts-ARCH.txt` on the update site) and says what differs. Another content under a version that is released ends it: a line `rebuild` or a new
  number in `data/parts.txt`, `WV_BUILD` in `components/webview.sh`. That is why changes to AOSP are best kept for the month's patch level.
- `make-ahl android system`: that archive alone (`core`, `system`, `webview`, `fonts`).
- An archive and its `.sha256` lie side by side; a release's `.asc` is its signature (`gpg --verify`, the key in `data/release-keys.txt`). An archive is at the release its version came with.
- It takes Rust 1.87 or newer (`AHL_CARGO` names another cargo than the system's); Ubuntu 24.04 has it as `cargo-1.89`, which `make-ahl` finds by itself, Debian 13 as `cargo-web`, in the place of `cargo`.
- Without the network: the source archives named in `appimage/sources.sh` (`LINUX_SOURCES`: bubblewrap, virglrenderer and the crates of `rust/Cargo.lock`) in a directory, `AHL_LINUX_SOURCES=DIR`. `AHL_BASE=DIR` is where it builds.
- `AHL_RELEASE=1` for a released version. From an archive of the sources without git, an archive that git or GitHub makes says itself which commit it is of; other sources get `-local` ("A release" below).
- It installs `PREFIX/lib/ahl`, `PREFIX/bin/ahl`, the menu entry with its icons and metainfo. `APPARMOR=1` adds AppArmor's profile in `/etc/apparmor.d` (Ubuntu).
  `PREFIX=~/.local` installs it for you alone (without it; `ahl --setup-sandbox` sets up what is missing).
- For packages of their own: `make-ahl install linux` installs the Linux half alone, `make-ahl install ARCHIVE` of another part than `ahl-core` that part (it is no more than unpacked below PREFIX). Nothing
  of an archive may be stripped, compressed or signed again.
- What the package depends on: the lines `run` of `data/packages.txt` and the libraries its programs link; the lines `wants` it recommends, a Vulkan driver first of all.
- `PREFIX/bin/ahl` alone says where AHL is and that the system updates it: AHL Settings then offers no updates of its own.
- An update while AHL runs replaces the files below it, also that of a part alone. AHL sees it once the package manager is done: with no app open it starts anew by itself; else
  the open apps go on, and the next start asks to restart AHL (its open apps are closed). In a terminal: `ahl stop`.

### The packages

One command on any of Debian, Ubuntu, Fedora, openSUSE or Arch makes those of all formats, without root and without a virtual machine. It takes the archives of a release, or those `make-ahl android` left in `out/`:

```
runtime/make-ahl packages check                     # what is missing, with the command that installs it
runtime/make-ahl packages ahl-*-x86_64.tar.zst      # out/packages; without a name: all archives in out/
runtime/make-ahl packages --format rpm,apk          # these formats alone; also with make-ahl sign
```

| Package | For |
|---|---|
| `.deb` | Debian 13, Ubuntu 24.04, Ubuntu 26.04 |
| `.rpm` | Fedora, openSUSE Tumbleweed |
| `.pkg.tar.zst` | Arch Linux, Arch Linux ARM |
| `.apk` | Alpine 3.24 |

- With `ahl-core`'s archive it builds the Linux half too (`components/packaged.sh`), once for glibc (2.39 or later, with the libraries of org.freedesktop.Sdk) and once for musl (with Alpine's, fetched from Alpine): about two minutes
  the first time, later only what has changed. `--arch aarch64` does the same for arm64 on the same machine.
- What a distribution has differs in FFmpeg alone. So `ahl-linux` has the video codecs' program for each major version of it (`PACKAGES_FFMPEG` in `appimage/sources.sh`), and AHL starts the one whose
  library is there. FFmpeg itself stays the distribution's, with its security updates and with the codecs the user has chosen. A new major version: one more line there, and its package in `data/packages.txt`.
- Names of packages are in `data/packages.txt` alone; a library that has none there ends the build. `packaging/pack.py` writes the formats; of a distribution's tools only `rpmbuild` is needed, which each has.
- They are not signed. What is signed are the package sources (below). The same input gives the same packages.
- They are packed beside each other, as many at once as the machine has processors and free memory for. A part that is as it was the last time (`work/made` keeps the last three of each, some 10 GB for both architectures) is neither archived nor packed again.
- A file's name has a `.` where the version has a `~`: GitHub takes none in the name of a release's file.
- `AHL_LEVEL=3` compresses less, for a quick try.
- In your own distribution's way (the AUR, an overlay): the two commands above, `make-ahl linux` and `make-ahl install`, are all a recipe needs.
- Removing: `ahl`, and the parts as no longer needed: `sudo apt autopurge ahl`, `sudo dnf remove ahl`, `sudo zypper remove -u ahl`, `sudo pacman -Rns ahl`, `doas apk del ahl`. The apps and their data are left;
  `ahl --uninstall` before it takes AHL's entries out of your home, with `--purge` the data too.
- An AppImage and the package beside each other have the same apps and data; one runs at a time, the menu starts the AppImage. AHL says so and how to keep one.
- Fedora, Debian and Ubuntu install what is recommended with it. On Alpine and Arch add a Vulkan driver (`mesa-vulkan-ati`, `vulkan-radeon`, ...) and PipeWire yourself.
- Alpine: the package has the kernel's FUSE loaded at each start of the system. Alpine's own kernels for x86_64 are built without `CONFIG_USERFAULTFD`: with
  them the first start, and the first one after an update, compiles Android's own code once for the kernel (about 55 MB).
- Before a release `tests/packages/run.sh` tries them in a VM of each distribution: installed by the package manager alone, started, updated, removed.

Up to 2026.12.31-0003 there were two packages, `ahl` and `ahl-android`. The system's update puts the new ones in their place (`WHOLE` in `packaging/build.sh`). apt's `upgrade` removes no package, so Debian and Ubuntu get
`ahl-android` once more, as a transitional package without files, which `apt autoremove` takes away. It is made with each `ahl-system`, and can go (`package_part`, its rule in `packaging/repositories.sh`) when nobody updates
from the two packages any more: a year after the first release of the parts, and not before Ubuntu's next LTS is out. Later than that one of them is updated with `apt full-upgrade`.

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
echo "v3 https://jimbambuli.github.io/ahl/apk/alpine3.24" | doas tee -a /etc/apk/repositories
doas apk add -U ahl
```

- The key is the one of the updates, `updates` in `data/release-keys.txt`: E3C9 F85D 7904 83B6 5E6A 921F 13D2 CA03 8CF2 670C. For apt it is in `ahl.sources` and counts for this source alone.
- To get rid of a source again: remove `/etc/apt/sources.list.d/ahl.sources`, `/etc/yum.repos.d/ahl.repo` (openSUSE: `/etc/zypp/repos.d/ahl.repo`), the lines `[ahl]` (`[ahl-aarch64]`) in `/etc/pacman.conf` or AHL's line in `/etc/apk/repositories`.
- After an upgrade of Debian or Ubuntu to its next release, remove `ahl.sources` and add it again; on Alpine change the number in AHL's line.

How they are made: `runtime/make-ahl repositories --keys DIR`, from the packages in `out/packages` (`repositories check` names the tools it needs; Fedora has them all). The directories
are signed and go onto the update site (`make-ahl pages` takes them along); the packages stay files of the releases on GitHub.

- A part that has not changed is not made again: the directories name the released file, which keeps its bytes, its signature and, for apt, dnf and zypper, its address at the older release. What is released is in
  `packages.sha256` on the update site; `out/released` keeps the files, and what is not there is fetched.
- apk's directory has one rule for all addresses, and pacman's names files beside itself. So their packages of the unchanged parts hang at every release, the same files again: nobody loads them twice.
- A directory names the files at the release's own tag (all but pacman's), and a release's files are never removed or replaced (all but pacman's directory, below): a directory somebody read before the next release
  still finds its packages. So each release needs its packages in place before the directories (below).
- apt knows only addresses below its source. `apt/mirrors.txt` (apt-transport-mirror) gives the directories one place and the packages another, so a part is there once for Debian and both Ubuntus.
- dnf and zypper read the same kind of directory. dnf takes the packages' address from it (`xml:base`); zypper does not, so its `ahl.repo` has the releases as the second address, where it looks
  for what the first lacks. A part is there once for both.
- apk knows no OpenPGP, but RSA keys: `ahl.rsa.pub` is the same key in the form it reads. Its directory (`Packages.adb`, apk 3) has a rule for the packages' addresses. `apk` itself is taken from Alpine, as for the packages.
- pacman knows no address that changes with the version. Its directory lies in each release beside the packages it names, and pacman asks GitHub for the latest one (`releases/latest/download`):
  so the two always fit together, but a directory read before a release finds its packages no more after it until `pacman -Sy`. `ahl.db` is x86_64's, another architecture has a name of its own (`ahl-aarch64.db`).
- RPMs are signed themselves too: dnf's default is to check each package (`pkg_gpgcheck`). So are Arch's (pacman's default), with a `.sig` beside each. A `.deb` is covered by the directory's checksum.
- A release has the same version in every distribution. That of a build in development is written as each package manager orders it before its day's release ("A release" below).
- Every distribution has a directory of its own all the same (`SYSTEMS_DEB`, `SYSTEMS_RPM`, `SYSTEMS_APK` in `packaging/repositories.sh`), so that one could get other packages without a change for its users. A new release of one: one more there.
- arm64: the directories take its packages in the same way (`aarch64` beside `x86_64`, apt in the same file), once they are in `out/packages`.

`tests/packages/repositories.sh` tries it all in the VMs, against a GitHub made up in the VM: set up as above, installed, forgeries refused, updated with the system (from the two packages of before, to AHL's next version, to a
newer WebView alone with an app open), removed, installed anew.

## A release

The version is the date, `YEAR.MONTH.DAY`, as `VERSION` has it; a second one on the same day has `.1` behind it. A build in development is named after its commit alone, `YEAR.MONTH.DAY-HHMM-COMMIT`:
the commit's time in UTC and its first 7 digits. With changes that are not committed (in AHL Settings' repository too, if it is another one), or from sources without git, `-local` is behind it. So each
build is newer than all of the day before, and the release newer than what was built on its day. `components/version.sh` makes every form of it:

| | in development | a release |
|---|---|---|
| AHL, the AppImage, the tag `v...` | `2027.01.08-0943-a67ae30` | `2027.01.08`, `2027.01.08.1` |
| deb, rpm | `2027.01.08~0943.a67ae30` | the same |
| pacman | `2027.01.08dev0943.a67ae30` | the same |
| apk | `2027.01.08_pre0943` (it takes a commit only behind a `~`) | the same |
| AHL Settings' version code | 1500 a day from 2027-01-01 on, and the minute | and 1440, 1441 |

The other parts keep their own versions. In development one with another content than the published one gets a later version by itself, by the commit's time: `17.2027.01.05.1-202701080943` is after
`17.2027.01.05` and before the release's next, `17.2027.01.05.2`; if `17.2027.01.05` is not released yet, it is `17.2027.01.05-202701080943`, before it. With the same content it keeps the version, and nobody loads it again.
What is published, `parts-ARCH.txt` at the update site says (`AHL_RELEASED_PARTS=FILE`: this list instead), in development also the one of the last build with `make-ahl dev`; and a part that was
only built here last keeps its version as long as it has the same content.

`VERSION` must not be before the day of the release's commit (UTC): a build in development of that day would be newer.

From a clone of the released state, without uncommitted changes, `VERSION` set, tag `vVERSION` (another one: `AHL_TAG`). The keys and what each
variable means: [signing.md](signing.md).

1. `export AHL_RELEASE=1 AHL_KEYS=DIR AHL_UPDATE_URL=https://jimbambuli.github.io/ahl`; `AHL_KEYS` is what `--keys` is for one command. Who builds need not have the keys: without them steps 2, 3 and 5 make
   everything unsigned, and then `runtime/make-ahl sign --keys DIR` (also with `--arch aarch64`) signs what is there and packs it again, without compiling anything
2. `runtime/make-ahl quirks`: a workaround whose fix every supported distribution has by now goes: delete its file (`quirks/README.md`). Then
   `runtime/make-ahl build`, and again with `--arch aarch64`
3. `runtime/make-ahl package` and `runtime/make-ahl android`, both again with `--arch aarch64`: each ends if the tree or AHL Settings is not of this version and commit, or if a key is not one of
   `data/release-keys.txt` (with the first release: enter the lines it prints, commit them and build again, since the tree has to be of that commit); asks AOSP's and Chromium's servers whether there are newer security fixes or a newer WebView (`tools/security.py current`)
   and ends if so, or if they do not answer (to make an old release once more: `AHL_RELEASE_PINNED=1`); checks the signatures, looks for code that is not 64-bit (`tools/abis.py`, as every build does) and for paths and
   names of the build machine (`tools/buildpaths.py`); a finding ends it
4. `runtime/make-ahl sources`
5. `runtime/make-ahl packages`, with the archives of `ahl-core` and of the parts step 3 calls new, and again with `--arch aarch64`; then `runtime/make-ahl repositories`. Not again once its files are uploaded: the
   new signatures make them other files
6. `runtime/make-ahl pages`: the one update site of both architectures, with the package sources. It ends if a part of the other architecture is missing (its installations would
   lose their updates)
7. start `out/ahl-x86_64.AppImage` (and `ahl-aarch64.AppImage` on an ARM machine)
8. a release on GitHub with the state's tag, as a draft until all its files are there, then published as the latest one (never as a pre-release: from then on pacman has it). From `out/`: for each
   architecture the AppImage with its `.asc`, the archives of `ahl-core` and of the parts step 3 calls new with their `.sha256` and `.asc`, everything in `repositories/upload/vVERSION` (the packages, pacman's directory and
   signatures), `sources/` as one file `ahl-VERSION-sources.tar` (its many archives would bury the downloads), `ahl-VERSION-pages.tar` and `ahl-VERSION-pages.tar.sha256`
9. start the workflow "Publish updates" with the tag: from then on `AppImageUpdate` and the package managers get the release. It ends if something published now is missing in the new site,
   or if a package its directories name is not at its address or is another file (by the checksums GitHub has of it, nothing is downloaded). Only now, so that nobody gets an update whose files or sources are not there yet

### A part alone

A newer WebView, or other fonts, without a new version of AHL: the packages alone, the AppImage gets it with AHL's next version. From the state of the last release with nothing but the new version of the part in it (`VERSION` as it is):

1. steps 1 and 2 above for each architecture, then `runtime/make-ahl android webview` (also with `--arch aarch64`): it ends if `ahl-system` or `ahl-fonts` would be others than the released ones under their versions
2. `runtime/make-ahl packages ahl-webview-VERSION-ARCH.tar.zst`
3. `runtime/make-ahl repositories`: all else is the released files. `out/repositories/upload/vVERSION` has the new packages and pacman's directory
4. `runtime/make-ahl pages`, with the AppImages' `.zsync` of the last release in `out/`
5. at the last release of AHL on GitHub (no release of its own: the latest one has to be AHL's, and pacman reads that): add the packages first, then replace `ahl.db`, `ahl.db.sig` and arm64's (`gh release upload vVERSION
   FILE --clobber`), and replace the `pages` archive with its `.sha256`. Between the directory and its signature pacman refuses it for a moment
6. the workflow, as in step 9

### A build in development, for those who try it

```
runtime/make-ahl dev --keys DIR      # from a commit: both architectures, all formats, signed; out/dev
runtime/make-ahl dev --upload        # out/dev to GitHub; it needs gh, logged in, and no keys
```

- The first builds, starts AHL without a desktop or a graphics card and an app in it, and makes the packages, the AppImages and the package sources. Nothing leaves the machine.
- It is a channel beside the releases: the same package sources and update address with `/dev` in them (`https://jimbambuli.github.io/ahl/dev/`), the same keys. There is no switch in AHL: who installs from there, or starts an
  AppImage from there, gets its updates from there.
- Its files are at one release on GitHub, `dev-builds`, a pre-release that stays. A part that is as it was is not uploaded again: apt, dnf and zypper are sent to the file where it is, be it a release's. apk and pacman
  know one address for all, so the unchanged parts of a release hang at `dev-builds` once too.
- The upload's order: the files, pacman's directory, the site's other directories (the workflow "Publish updates", as for a release; it takes `dev` along in both cases), and once they are published, what the last three builds
  do not name is removed. If it ends in between, run it again. The commit has to be on GitHub: the tag moves to it, so that the source is there.
- After a release the channel stays as it is until the next `make-ahl dev`.

Files that several versions of AHL are built from have releases of their own, each with the tag that its address names. Make them on GitHub as a pre-release, always: the latest release has to be one of AHL.

- `webview-NAME`: the finished WebView ([webview.md](webview.md))
- `videos`: the videos of the project's page; the workflow "Publish updates" puts those the page names into the site
- `dev-builds`: the builds in development (above)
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

`ahl check` (`ahl-x86_64.AppImage check`) says it point by point, also before the first start and without a desktop session; what is missing is in AHL Settings, Troubleshooting, too. The text holds no
personal data. The points and their limits: `rust/checks`.
A line "Vulkan driver" for each graphics card (in AHL Settings only in the copied report) has the driver's full version and what it lacks of what Android and AHL ask for: `rust/check/src/lacks.rs`.

### Several graphics cards

AHL draws with the card the desktop draws with, which the compositor names (`linux-dmabuf`, version 4; without that the one the firmware began with). An app may have another one: AHL Settings, Performance, the app,
Graphics card. The row is there only where more than one card has a Vulkan driver. The app's render server then sees that card's device files alone, and the buffers of its windows lie in main memory, in rows, where
both cards reach them. A chosen card that is not there (an external one) counts as not chosen until it is back. Videos are decoded by the desktop's card for every app, since Android has one list of codecs.
Of the installed Vulkan drivers a render server loads those of the machine's cards only (`VULKAN` in `rust/sandbox/src/gpu.rs`), and those AHL does not know.

### A graphics driver whose devices AHL does not know

The process that draws for an app sees, of `/dev`, only the files of the graphics drivers in `rust/sandbox/src/gpu.rs`. With another driver `ahl check` says "The driver finds your graphics card, but not
in AHL's sandbox: it lacks a device file", with the file's name, and AHL's start says the same ("Your graphics card is not found in AHL's sandbox" means that no such file lacks). The way out until AHL knows the driver: `~/.config/ahl/gpu-devices` (below `$XDG_CONFIG_HOME` where that is set), a path a line.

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

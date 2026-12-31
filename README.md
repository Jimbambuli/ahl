# AHL

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/hero-dark.webp">
  <img src="docs/img/hero-light.webp" width="1600" alt="AHL's penguin behind the windows of AHL Settings, Angry Birds 2, Asphalt Legends and Duolingo">
</picture>

**Android™ apps on the Linux desktop.** Each app is a window of your desktop and runs in a sandbox of its own. No root, no
virtual machine, no kernel module.

**[Website](https://jimbambuli.github.io/ahl/)** · **[Download](https://github.com/Jimbambuli/ahl/releases/latest)** ·
[What works](#what-works) · [Known limits](#known-limits) · [Questions](#questions)

| Asphalt Legends | Angry Birds 2 |
|---|---|
| ![Asphalt Legends with a green sports car on a road through a city at dusk](docs/img/asphalt.webp) | ![Angry Birds 2 with a bird in flight](docs/img/angry-birds-2.webp) |

| Duolingo | Shazam | Snapseed |
|---|---|---|
| ![Duolingo with a Spanish lesson](docs/img/duolingo.webp) | ![Shazam, ready to listen](docs/img/shazam.webp) | ![Snapseed adjusting a picture of mountains at sunset](docs/img/snapseed.webp) |

[![A race in Asphalt Legends, fullscreen in AHL](docs/img/video-asphalt.webp)](https://jimbambuli.github.io/ahl/#videos)

[Watch AHL in motion](https://jimbambuli.github.io/ahl/#videos): a race, two apps side by side, picture-in-picture.

<!-- more apps -->
<details>
<summary><b>More apps</b></summary>

| Hill Climb Racing 2 | SimCity BuildIt |
|---|---|
| ![Hill Climb Racing 2 at the start of a race](docs/img/hill-climb-racing-2.webp) | ![SimCity BuildIt with the land for a new city beside the highway](docs/img/simcity-buildit.webp) |

| Geometry Dash Lite | Google Earth |
|---|---|
| ![Geometry Dash Lite with the first jump ahead](docs/img/geometry-dash-lite.webp) | ![Google Earth with the globe among the stars](docs/img/google-earth.webp) |

| Concepts | Railbound |
|---|---|
| ![Concepts with a drawing of a penguin, the sea and the sun](docs/img/concepts.webp) | ![Railbound with rails laid between a carriage and its train](docs/img/railbound.webp) |

| WhatsApp | Subway Surfers | Candy Crush Saga | Cut the Rope |
|---|---|---|---|
| ![WhatsApp with a chat of notes to yourself](docs/img/whatsapp.webp) | ![Subway Surfers with a runner between two trains](docs/img/subway-surfers.webp) | ![Candy Crush Saga with a board full of sweets](docs/img/candy-crush-saga.webp) | ![Cut the Rope with a sweet on a rope above Om Nom](docs/img/cut-the-rope.webp) |

All of them, and larger: [the gallery of the website](https://jimbambuli.github.io/ahl/#apps)

</details>
<!-- /more apps -->

AHL runs the framework of the Android Open Source Project (version 17) itself, with a list of patches.

## Install

**Pick your system.** The packages bring AHL and all its updates with the system's own updates. The AppImage is one file for these systems
(all but Alpine) and for others with glibc 2.39 or newer.

| Your system | PC (x86_64) | ARM (arm64) |
|---|---|---|
| Debian 13, Ubuntu 24.04, Ubuntu 26.04 | package | package |
| Fedora 45 | package | package |
| openSUSE Tumbleweed | package | package |
| Arch Linux | package | package |
| Alpine 3.24 | package | package |
| Another recent one with glibc 2.39 or newer, or just to try it | [AppImage](https://github.com/Jimbambuli/ahl/releases/latest/download/ahl-x86_64.AppImage) | [AppImage](https://github.com/Jimbambuli/ahl/releases/latest/download/ahl-aarch64.AppImage) |

Open the line of your system for its steps. They are the same on a PC and on ARM, except for Arch Linux.

<details>
<summary><b>Debian 13, Ubuntu 24.04, Ubuntu 26.04</b></summary>

```
sudo wget -P /etc/apt/sources.list.d "https://jimbambuli.github.io/ahl/apt/$(. /etc/os-release; echo $ID$VERSION_ID)/ahl.sources"
sudo apt update
sudo apt install ahl
```

</details>

<details>
<summary><b>Fedora 45</b></summary>

```
sudo curl -sSfo /etc/pki/rpm-gpg/RPM-GPG-KEY-ahl https://jimbambuli.github.io/ahl/ahl.asc
sudo dnf config-manager addrepo --from-repofile=https://jimbambuli.github.io/ahl/rpm/fedora/ahl.repo
sudo dnf install ahl
```

dnf shows the key once and asks. It is `E3C9 F85D 7904 83B6 5E6A 921F 13D2 CA03 8CF2 670C`.

</details>

<details>
<summary><b>openSUSE Tumbleweed</b></summary>

```
sudo curl -sSfo /etc/pki/rpm-gpg/RPM-GPG-KEY-ahl --create-dirs https://jimbambuli.github.io/ahl/ahl.asc
sudo rpm --import /etc/pki/rpm-gpg/RPM-GPG-KEY-ahl
sudo zypper addrepo --refresh https://jimbambuli.github.io/ahl/rpm/tumbleweed/ahl.repo
sudo zypper install ahl
```

</details>

<details>
<summary><b>Arch Linux</b></summary>

```
curl -sSf https://jimbambuli.github.io/ahl/ahl.asc | sudo pacman-key --add -
sudo pacman-key --lsign-key e3c9f85d790483b65e6a921f13d2ca038cf2670c
curl -sSf https://jimbambuli.github.io/ahl/arch/ahl.conf | sudo tee -a /etc/pacman.conf
sudo pacman -Syu ahl
```

On Arch Linux ARM the third line is another one:

```
curl -sSf https://jimbambuli.github.io/ahl/arch/ahl-aarch64.conf | sudo tee -a /etc/pacman.conf
```

Add a Vulkan driver for your graphics card and PipeWire yourself, if they are not there yet.

</details>

<details>
<summary><b>Alpine 3.24</b></summary>

```
doas wget -P /etc/apk/keys https://jimbambuli.github.io/ahl/apk/ahl.rsa.pub
echo "v3 https://jimbambuli.github.io/ahl/apk/alpine$(. /etc/os-release; echo ${VERSION_ID%.*})" | doas tee -a /etc/apk/repositories
doas apk add -U ahl
```

Add a Vulkan driver for your graphics card and PipeWire yourself, if they are not there yet.

</details>

<details>
<summary><b>Another system: the AppImage</b></summary>

Download [`ahl-x86_64.AppImage`](https://github.com/Jimbambuli/ahl/releases/latest/download/ahl-x86_64.AppImage) for a PC or
[`ahl-aarch64.AppImage`](https://github.com/Jimbambuli/ahl/releases/latest/download/ahl-aarch64.AppImage) for ARM. Allow it to run in the
file manager (Properties) and double-click it, or for a PC:

```
chmod +x ahl-x86_64.AppImage
./ahl-x86_64.AppImage
```

It needs glibc 2.39 or newer and FUSE 3. On Ubuntu, AHL asks once for your password: Ubuntu lets only programs with a profile make
sandboxes. Updates come through AHL Settings, **Updates**: only what changed is downloaded.

</details>

### What your system has to have

A package brings most of this along, or your desktop has it already. With the AppImage, look here if something is missing.
`ahl-x86_64.AppImage check` (or `ahl check`) goes through the list and says what to do.

**Needed**

| | What for |
|---|---|
| A Wayland desktop | the windows; tested with KDE Plasma and GNOME |
| The Vulkan loader (`libvulkan.so.1`) and the Vulkan driver of your graphics card, for AMD and Intel Mesa's | drawing |
| D-Bus | menu, notifications and everything else that apps do with the desktop |
| FUSE 3 (`fusermount3`, `/dev/fuse`) | the AppImage itself, and the apps' shared storage |
| User namespaces in the kernel | the sandboxes |
| glibc 2.39 or newer | the AppImage only |

**Recommended**

| | What for |
|---|---|
| PipeWire | sound, microphone, cameras, MIDI. With PulseAudio alone there is sound, but no cameras and MIDI; with neither, apps are silent |
| `libva` and the VA-API driver of your graphics card | video on the graphics card; without them it runs on the processor. Fedora's own drivers leave out H.264 and H.265, RPM Fusion has complete ones |
| `xdg-desktop-portal` and the portal of your desktop | choosing files, links, screen sharing, printing, location |
| BlueZ | Bluetooth |
| fontconfig, `xdg-user-dirs` | the fonts of your desktop, your folders such as Downloads and Pictures |
| pcsc-lite | NFC readers |

From the AppImage to a package: end AHL, install the package and delete the AppImage. Your apps and their data stay.

## First steps

1. Start **AHL** from the menu. AHL Settings opens.
2. Set up **Aurora Store** to get apps from Google Play, without a Google account if you like. Or open an APK file (also `.apks`,
   `.xapk`, `.apkm`) with AHL.
3. Some apps need Google's services: set up **microG**, a free replacement, in the same place.

## What works

- **Windows:** one for each app, with your desktop's title bar, resizable, with fullscreen and picture-in-picture
- **Desktop:** menu entries, notifications, clipboard, drag and drop, shared folders, links and files
- **Sound and video:** playback, recording, hardware video decoding
- **Devices:** cameras, Bluetooth, game controllers, touch screens, USB devices, location, fingerprint readers
- **ARM apps on a PC:** apps with only 64-bit ARM code run through Digitalis, a translator based on Berberis of the
  Android Open Source Project

## Known limits

- **Play Integrity** and **Widevine** are not there. Apps that insist on them do not work, or not fully.
- **A game closes right after it has loaded, with microG:** decline its sign-in to Google Play Games. microG does not offer everything
  some games ask of it. Signed in already: microG's settings, Google accounts, the menu, managed game accounts, change the account for games, sign out.
- **Some apps start only with the Play Store itself,** because Google Play delivers their code encrypted, for example Ticket to Ride.
- **32-bit apps** do not run: AHL is 64-bit only.
- **No phone calls and no mobile data** through AHL. SIM, network state and SMS come from the desktop's modem.
- **No VPN apps.** AHL uses the desktop's network.
- **GNOME:** the picture-in-picture window stays on top only if you choose so in its window menu.
- **NVIDIA** graphics are untested, please tell me how it goes. Tested: AMD, Intel (UHD 630) and, more briefly, Qualcomm Adreno 640.
- **arm64** is newer and much less tested than x86_64.

## Questions

**Can I use apps I paid for?** Sign in to Aurora Store with the Google account that bought them to download them. An app that checks
its licence asks microG, where answering such requests is a switch. Whether an app accepts the answer is up to the app.

**Do banking apps work?** Those that ask for Play Integrity do not, and AHL does not try to get around it. Others may; try them.

**Does it run on the Steam Deck?** It is meant to run in Desktop Mode. This has not been tested on a real Steam
Deck yet. Game Mode is not supported.

**Where is my data?** In `~/.local/share/ahl`.

## Report a bug

In AHL Settings, open **Troubleshooting** and save a report. AHL removes your user name, passwords, addresses and the like as far as it
recognises them, but an app's log can still hold personal data, so look through it first. Then open an
[issue](https://github.com/Jimbambuli/ahl/issues/new/choose) with the report, your desktop, your graphics card, the app and what you did.

## Privacy

AHL has no account, no telemetry and no advertising. Apps talk to their own servers, as on a phone.

<details>
<summary>The addresses AHL itself connects to</summary>

| Address | When | What for |
|---|---|---|
| `gitlab.com` | when you set up Aurora Store | download |
| `microg.org` | when you set up or update microG; daily only if you switch it on | download, new versions |
| `nominatim.openstreetmap.org` | when you search for a place | the place's coordinates |
| `tile.openstreetmap.org` | when you switch on the detailed map | map tiles |
| `api.opentopodata.org` | when you look up an altitude | the altitude |
| `www.gstatic.com` | daily, unless you switch it off under Privacy | Android's list by which apps notice forged servers (Certificate Transparency) |
| `jimbambuli.github.io`, `github.com` | when AHL looks for updates (you choose how often, or never) | updates |

</details>

## Build it yourself

AHL has two halves: the programs of the Linux side, small and quickly built, and the Android side, which is AOSP and large. For the first
one you need nothing of the second but the finished archive of a release.

**The Linux side alone:** about 2 minutes, 3 GB of disk space and no root rights but for the packages it needs. `runtime/make-ahl linux check`
names them for your distribution.

```
git clone -b v2026.12.31-0003 https://github.com/Jimbambuli/ahl
cd ahl
export AHL_RELEASE=1
runtime/make-ahl linux
wget https://github.com/Jimbambuli/ahl/releases/download/v2026.12.31-0003/ahl-android-2026.12.31-0003-x86_64.tar.zst{,.sha256}
PREFIX=$HOME/.local runtime/make-ahl install ahl-android-2026.12.31-0003-x86_64.tar.zst
```

How to make a package of it: [runtime/docs/packaging.md](runtime/docs/packaging.md#packages-of-a-distribution).

**Everything, with Android:** about 2 hours the first time on a fast PC, 35 GB of downloads, 210 GB of disk space and at least 32 GB of memory.
Later builds make only what has changed, often in a few minutes. `runtime/make-ahl check` names what is missing.

```
git clone https://github.com/Jimbambuli/ahl
cd ahl
runtime/make-ahl setup
runtime/make-ahl build
runtime/make-ahl package
```

More: [runtime/docs/building.md](runtime/docs/building.md). The branch `main` changes daily; for a released version check out its tag, `v` and
the version. You need Rust 1.85 or newer.

## For developers

- [How AHL works](docs/architecture.md): the parts, with a picture, and how they work together
- [Contributing](CONTRIBUTING.md): build one part, test it, where things belong
- [runtime/README.md](runtime/README.md) and [settings/README.md](settings/README.md): the folders of the code
- [Security](SECURITY.md): how to report a hole in confidence

## Licence

AHL is free software under the [GNU General Public License, version 3 or later](LICENSE). The licences of its parts are in AHL
Settings, under About AHL.

AHL grew out of [APK Starter](https://github.com/Jimbambuli/apk-starter). It is developed largely with AI assistance, directed and
tested by its maintainer.

Android is a trademark of Google LLC. Google Play is a trademark of Google LLC. Angry Birds 2, Asphalt Legends, Candy Crush Saga, Concepts,
Cut the Rope, Duolingo, Geometry Dash Lite, Google Earth, Hill Climb Racing 2, KAMI 2, Lichess, Philips Hue, Railbound, Shazam, SimCity BuildIt,
Snapseed, Subway Surfers, WhatsApp and all other names are trademarks of their owners; their apps are shown as examples. AHL is not
affiliated with Google or with the makers of the apps shown.

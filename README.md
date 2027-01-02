# AHL

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/img/hero-dark.webp">
  <img src="docs/img/hero-light.webp" width="1600" alt="AHL's penguin behind the windows of AHL Settings, Angry Birds 2, Asphalt Legends and Duolingo">
</picture>

**Android™ apps on the Linux desktop.** Each app is a window of your desktop and runs in a sandbox of its own. No root, no
virtual machine, no kernel module.

AHL stands for AOSP Host Layer: it runs the Android Open Source Project's own framework on your Linux desktop.

**[Website](https://jimbambuli.github.io/ahl/)** · **[Download](https://github.com/Jimbambuli/ahl/releases/latest)** ·
[Install](#install) · [Known limits](docs/limits.md) · [Help](docs/help.md)

| Asphalt Legends (video) | Angry Birds 2 |
|---|---|
| [![A race in Asphalt Legends, fullscreen in AHL](docs/img/video-asphalt.webp)](https://jimbambuli.github.io/ahl/#videos) | ![Angry Birds 2 with a bird in flight](docs/img/angry-birds-2.webp) |

<!-- more apps -->
<details>
<summary><b>More apps and videos</b></summary>

| Duolingo | Shazam | Snapseed |
|---|---|---|
| ![Duolingo with a Spanish lesson](docs/img/duolingo.webp) | ![Shazam, ready to listen](docs/img/shazam.webp) | ![Snapseed adjusting a picture of mountains at sunset](docs/img/snapseed.webp) |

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

All of them, and larger: [the gallery](https://jimbambuli.github.io/ahl/#apps) and [the videos](https://jimbambuli.github.io/ahl/#videos) of the website

</details>
<!-- /more apps -->

## Does it run on my computer?

You need a Wayland desktop, such as KDE Plasma or GNOME, and a graphics card with a Vulkan driver. [All requirements](docs/requirements.md) · [Tested graphics cards](docs/graphics.md)

## Install

| Your system | PC and ARM |
|---|---|
| Debian 13, Ubuntu 24.04, Ubuntu 26.04 | [package](docs/install.md#debian-and-ubuntu) |
| Fedora 45 | [package](docs/install.md#fedora) |
| openSUSE Tumbleweed | [package](docs/install.md#opensuse-tumbleweed) |
| Arch Linux | [package](docs/install.md#arch-linux) |
| Alpine 3.24, postmarketOS edge | [package](docs/install.md#alpine-and-postmarketos) |
| Another recent one, or just to try it | [AppImage](docs/install.md#the-appimage) |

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

**What does not:** many banking apps, streaming services that insist on Widevine, and apps with only 32-bit code. [All limits](docs/limits.md)

## More

- [Help](docs/help.md): tips for your desktop, questions, how to report a bug
- [Privacy](docs/privacy.md): no account, no telemetry, no advertising
- [How AHL works](docs/architecture.md): Android 17 from the Android Open Source Project itself, with a list of patches
- [Build it yourself](runtime/docs/building.md)
- [Contributing](CONTRIBUTING.md) and [Security](SECURITY.md)

## Licence

AHL is free software under the [GNU General Public License, version 3 or later](LICENSE). The licences of its parts are in AHL
Settings, under About AHL.

AHL grew out of [APK Starter](https://github.com/Jimbambuli/apk-starter). It is developed largely with AI assistance, directed and
tested by its maintainer.

Android is a trademark of Google LLC. Google Play is a trademark of Google LLC. Angry Birds 2, Asphalt Legends, Candy Crush Saga, Concepts,
Cut the Rope, Duolingo, Geometry Dash Lite, Google Earth, Hill Climb Racing 2, KAMI 2, Lichess, Philips Hue, Railbound, Shazam, SimCity BuildIt,
Snapseed, Subway Surfers, WhatsApp and all other names are trademarks of their owners; their apps are shown as examples. AHL is not
affiliated with Google or with the makers of the apps shown.

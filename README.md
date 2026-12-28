<p align="center">
  <img src="runtime/data/desktop/io.github.Jimbambuli.AHL.svg" width="160" alt="AHL's icon: a penguin with antennas">
</p>

# AHL: run Android apps on Linux

Each Android app is a window of your desktop and runs in a sandbox of its own. No root, no virtual machine, no kernel module.

**[Website](https://jimbambuli.github.io/ahl/)** · [Building from source](#building-from-source)

> **The first beta is on its way.** There is no download yet; this is the code it is made from.

AHL runs the framework of the Android Open Source Project (version 16) itself, with a list of patches, ART, hwui and Skia. A broker
connects it to the desktop: windows over Wayland, sound and cameras over PipeWire, notifications, clipboard, files, Bluetooth, USB
devices, NFC readers, location and fingerprint readers. Apps with only 64-bit ARM code run on a PC through
[Digitalis](https://github.com/DigitalisX64/digitalis). It will come as one file, an AppImage, that updates itself.

- `runtime/`: the broker, the window layer, the build system (`make-ahl`), the AOSP patches
- `settings/`: AHL Settings, AHL's own Android app

## Building from source

```
git clone https://github.com/Jimbambuli/ahl
cd ahl
runtime/make-ahl setup     # check the machine, fetch the pinned sources (AOSP 16 and the rest), apply our patches
runtime/make-ahl build     # the Android world, the programs for the desktop, AHL Settings
runtime/make-ahl package   # the AppImage
```

A first build takes about 2 hours, 35 GB of downloads and 210 GB of disk space. Requirements, what is fetched and pinned where, the signing
keys and troubleshooting: [runtime/README.md](runtime/README.md).

[runtime/tests/cts](runtime/tests/cts/README.md) runs AOSP's Compatibility Test Suite on AHL, as a development tool (its results are no
official CTS report).

## Licence

AHL is free software under the [GNU General Public License, version 3 or later](LICENSE).

AHL grew out of [APK Starter](https://github.com/Jimbambuli/apk-starter). It is developed largely with AI assistance, directed and
reviewed by its maintainer.

Android is a trademark of Google LLC.

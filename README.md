# AHL (work in progress)

Android apps on the Linux desktop.

Apps run on the framework of AOSP 16 itself (with a list of small patches), with
ART, hwui and Skia; each app gets its own Wayland window, and a
small broker provides Android's system services over binder on Unix sockets.
Each app runs in its own sandbox. Hardware comes from Linux and the desktop
(PipeWire, portals, BlueZ, ModemManager, GeoClue, fprintd), shipped as a
Flatpak with the id `io.github.Jimbambuli.AHL`.

- `runtime/`: broker, window layer, build system (`build`), AOSP patches
- `settings/`: AHL Settings, AHL's own Android app (Material 3)

## Building from source

```
git clone https://github.com/Jimbambuli/ahl
cd ahl
runtime/make-ahl setup     # check the machine, fetch the pinned sources (AOSP 16 and the rest), apply our patches
runtime/make-ahl build     # the Android world (Soong), our host programs (Meson), AHL Settings (Gradle)
runtime/make-ahl package   # the Flatpak bundle ~/ahl-build/out/ahl-x86_64.flatpak and an OSTree repository
```

A first build takes about 2 hours, 35 GB of downloads and 210 GB of disk space (measured; details there). Requirements, what is fetched and pinned where,
the signing key of AHL Settings and troubleshooting: [runtime/README.md](runtime/README.md#building-from-source).

[runtime/tests/cts](runtime/tests/cts/README.md) runs AOSP's Compatibility Test Suite on AHL, as a development tool
(its results are no official CTS report).

Not released yet (version 0.9.9 in progress). AHL grew out of
[APK Starter](https://github.com/Jimbambuli/apk-starter), which is built on
Android Translation Layer and stays a separate project.

Ideas and contributors are welcome.

Android is a trademark of Google LLC. The Android robot is reproduced or
modified from work created and shared by Google and used according to terms
described in the Creative Commons 3.0 Attribution License.

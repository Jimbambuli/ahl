# AHL: AOSP Host Layer (work in progress)

AHL runs Android apps on the Linux desktop. Apps run on the unchanged AOSP 16
framework with ART, hwui and Skia; each app gets its own Wayland window, and a
small broker provides Android's system services over binder on Unix sockets.
Each app runs in its own sandbox. Hardware comes from Linux and the desktop
(PipeWire, portals, BlueZ, ModemManager, GeoClue, fprintd), shipped as a
Flatpak with the id `io.github.Jimbambuli.AHL`.

- `runtime/`: broker, window layer, build system (`bau`), AOSP patches
- `starter-app/`: AHL Settings, AHL's own Android app (Material 3)

Not released yet (version 0.9.9 in progress). AHL grew out of
[APK Starter](https://github.com/Jimbambuli/apk-starter), which is built on
Android Translation Layer and stays a separate project.

Ideas and contributors are welcome.

Android is a trademark of Google LLC. The Android robot is reproduced or
modified from work created and shared by Google and used according to terms
described in the Creative Commons 3.0 Attribution License.

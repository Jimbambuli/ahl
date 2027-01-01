# What your system has to have

A package brings most of this along, or your desktop has it already. With the AppImage, look here if something is missing.
`ahl-x86_64.AppImage check` (or `ahl check`) goes through the list and says what to do.

**Needed**

| | What for |
|---|---|
| A Wayland desktop | the windows; tested with KDE Plasma and GNOME |
| The Vulkan loader (`libvulkan.so.1`) and the Vulkan driver of your graphics card, for AMD and Intel Mesa's, for NVIDIA its own from version 570.86 on | drawing |
| D-Bus | menu, notifications and everything else that apps do with the desktop |
| FUSE 3 (`fusermount3`, `/dev/fuse`) | the AppImage itself, and the apps' shared storage |
| User namespaces in the kernel | the sandboxes |
| glibc 2.39 or newer | the AppImage only |

**Recommended**

| | What for |
|---|---|
| PipeWire | sound, microphone, cameras, MIDI. With PulseAudio alone there is sound, but no cameras and MIDI; with neither, apps are silent |
| `libva` and the VA-API driver of your graphics card | video on the graphics card; without them it runs on the processor. Fedora's own drivers leave out H.264 and H.265, RPM Fusion has complete ones. NVIDIA's own driver needs `nvidia-vaapi-driver` 0.0.18 or newer (Fedora, Arch: `libva-nvidia-driver`); Debian 13 and Ubuntu up to 26.04 have an older one |
| `xdg-desktop-portal` and the portal of your desktop | choosing files, links, screen sharing, printing, location |
| BlueZ | Bluetooth |
| fontconfig, `xdg-user-dirs` | the fonts of your desktop, your folders such as Downloads and Pictures |
| pcsc-lite | NFC readers |

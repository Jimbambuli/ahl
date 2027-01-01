# AHL: the runtime

Everything of AHL but its settings app (`../settings`): the patches and modules for AOSP, the broker, the helpers on the Linux side, the build and the tests.
What the parts are and how they work together: [the architecture overview](../docs/architecture.md). How to take part: [CONTRIBUTING.md](../CONTRIBUTING.md).

## Build it

From the top of a clone of the whole repository, on an x86_64 Linux machine with 250 GB of free space and at least 32 GB of memory:

```
runtime/make-ahl check      # what the machine lacks, with the command that installs it
runtime/make-ahl setup      # fetch the pinned sources (about 35 GB) and apply the patches
runtime/make-ahl build      # build every component and AHL Settings
runtime/make-ahl package    # ~/ahl-build/out/ahl-x86_64.AppImage
```

Each command can be run again and goes on where it stopped. Everything is written below `AHL_BASE` (default `~/ahl-build`). The Linux side alone needs no AOSP and
is built in about a minute: `runtime/make-ahl linux`.

| Read | About |
| --- | --- |
| [docs/building.md](docs/building.md) | requirements, what is fetched and where it is pinned, one part alone, arm64, cleaning up, troubleshooting |
| [docs/tests.md](docs/tests.md) | the smoke tests, the CTS, the other tests |
| [docs/packaging.md](docs/packaging.md) | the AppImage, packages for distributions, the steps of a release, licences |
| [docs/updates.md](docs/updates.md) | how an AppImage updates itself, the update site |
| [docs/signing.md](docs/signing.md) | the keys, of the Android world, the updates and AHL Settings |
| [docs/webview.md](docs/webview.md) | the WebView: which version, how it is built |
| [aosp/security/README.md](aosp/security/README.md) | Android's security fixes and the patch level |
| [aosp/vendor/ahl/hal/README.md](aosp/vendor/ahl/hal/README.md) | each HAL, and where AHL differs from a device |
| [tests/cts/README.md](tests/cts/README.md) | Android's Compatibility Test Suite on AHL |

## Without a desktop

On a server, or for tests of apps, AHL runs without a desktop and without a GPU: a Vulkan driver on the CPU (Mesa's lavapipe, `mesa-vulkan-drivers` or `vulkan-swrast`)
draws, and the buffers are plain shared memory.

```
ahl headless --size 1080x1920      # a display of that size no one sees; until: ahl stop
ahl install app.apk && ahl start com.example.app
ahl shell input tap 540 960
ahl screenshot picture.png
```

## What is where

| Folder | What it has |
| --- | --- |
| `make-ahl`, `build`, `components/` | the command for people, the build system below it, and a recipe for each component |
| `aosp/` | the pinned AOSP (`manifest.xml`, `local_manifests/`), the security fixes (`security/`), our patches (`patches/`), our modules (`vendor/ahl/`) |
| `quirks/` | workarounds for faults of others, a file each ([quirks/README.md](quirks/README.md)) |
| `broker/` | the broker, in Java (`src/ahl/`), the small C libraries loaded into Android's processes (`jni/`), classes for the compiler alone (`stubs/`) |
| `rust/` | AHL's programs on the Linux side, all in Rust: the command `ahl` with the start and the sandboxes, the helpers of the HALs, the shared storage, the start window ([rust/README.md](rust/README.md)) |
| `data/` | lists and settings: which Android services and modules are in the world and why, D-Bus names, licences, packages, CTS lists, desktop files |
| `appimage/`, `packaging/` | how the AppImage and the packages of the distributions are made |
| `cross/` | Meson's settings for building bubblewrap and the render server for arm64 |
| `tools/` | programs of the build and of a release ([tools/README.md](tools/README.md)); `tools/pages/` is the project's web page |
| `tests/` | the tests ([docs/tests.md](docs/tests.md)) |

## What AHL sees of the desktop

The Android world runs in a sandbox (`rust/host`), and in it every app in one of its own (`rust/sandbox`). Of the desktop the world has:

- AHL's data in `~/.local/share/ahl`, and the folders Download, Documents, Pictures, Music and Videos, each with a switch in AHL Settings: only the system's
  packages see them, apps through them with Android's permissions. No other file of the home
- of the desktop's menu and the session's autostart nothing: `ahl` writes AHL's entries there when the world asks for one, with a command of its own (`rust/host/src/entries.rs`, `autostart.rs`)
- of the computer's sleep only this: for the next alarm clock of an app (no other alarm of Android's) `ahl` sets a timer of the user's systemd (`rust/host/src/alarm.rs`), which wakes the computer a minute before and
  starts AHL where it does not run. It needs systemd 254 or newer and no root; without it an alarm rings only while the computer is awake. Switch: AHL Settings, Desktop integration; off at first on a computer with a lid.
  The computer is not woken when it went to sleep with its lid closed and on battery
- the sockets of Wayland, PipeWire (or PulseAudio), `pcscd` (NFC readers) and SensorFW
- the GPU for the render servers of the processes that draw, the game controllers in `/dev/input` (other input devices stay the desktop's), the network
- on D-Bus, through a filter, the services in `data/dbus-names.txt`, which says what each is for (the helpers for Bluetooth, modem, fingerprint, sensors and location are in sandboxes of their own and reach their own service alone), and the desktop portals: documents, files, links, e-mail,
  the Secret for the screen lock's key, location, screen cast, printing and USB devices, each opened after the desktop's dialog

No app reaches the desktop's buses or sockets itself; apps without INTERNET have no network. Each app has a network of its own (a network namespace); for one with INTERNET a program
of AHL's outside its sandbox (`rust/appnet`) makes the connections: to the internet, the local network and other apps, but not to what this computer offers to itself alone (127.0.0.1).
AHL tells you when an app was kept from such a service; a switch on the app's page in AHL Settings, Allow services of this computer, lets it. A service on all addresses of the computer
is reachable at the computer's address, as from any other device in the network.
With a kernel before Linux 6.12, or without Landlock, they are separated from the desktop less well; with a Landlock before version 10 an app made to do harm
can still reach services at 127.0.0.1 over UDP. `ahl check` says so.

Connections AHL makes by itself, without an app of yours:

- `www.gstatic.com` (Google), as every Android device: the list of certificate logs (Certificate Transparency), against which Android checks the certificates of the apps that ask for it and of all
  built for Android 17. After each start and then once a day, about 25 kB; Google sees the address of your connection, "AndroidDownloadManager" with the version of Android, the model and the build (AHL's, the same for all), and no account or identifier.
  Without the list, or with one older than 70 days, connections work without this check. Switch: AHL Settings, Privacy. Off, nothing is asked and the list is deleted, at once and without a
  restart; an app that runs may use the one it has read for up to 10 minutes more.
- `microg.org`, only if you switch it on (AHL Settings, Google services) and microG is installed: at most once in 24 hours, when AHL Settings opens, whether there is a newer version.
- the update site (GitHub), only when you press "Look now" or choose how often in AHL Settings, Updates: whether there is a newer AHL.

## Licence and icon

AHL is under the GNU General Public License, version 3 or later (`aosp/vendor/ahl/LICENSE`); the licences of what it delivers: [docs/packaging.md](docs/packaging.md), "Licences".

The icon is in `data/desktop/io.github.Jimbambuli.AHL.svg` (symbolic: `data/desktop/io.github.Jimbambuli.AHL-symbolic.svg`): a penguin with antennas.
Android is a trademark of Google LLC.

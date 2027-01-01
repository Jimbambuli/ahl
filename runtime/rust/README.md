# AHL's own programs of the desktop's side

`base` is what they share, `ahl` the start, `host`, `sandbox`, `world`, `backup`, `update` and `checks` its parts. A helper of a HAL is a crate and a process of its own (`ahl_NAME`); those that link no library of the desktop are one program,
`helpers`, by the name it is called by: their code is on the disk and in the memory once. Parts share code, not rights,
and a library of the desktop is loaded where it is needed alone.

| Crate, program | for | the desktop's side |
|---|---|---|
| `desktop`, `ahl_desktop` | the broker (`ahl.DesktopBridge`); AHL's start (`ask`) | the session and the system bus: portals, notifications, tray, media, settings |
| `audio_pipewire`, `audio_pulse` (both on `audio`) | the audio HAL | the sound server |
| `camera`, `ahl_camera` | the camera HAL | PipeWire's cameras |
| `vaapi`, `ahl_vaapi`; `vaapi_codec`, its codec process, which links FFmpeg | the Codec2 HAL | the GPU's video codecs |
| `midi`, `ahl_midi` | the broker (`ahl.DesktopMidi`) | PipeWire's MIDI ports |
| `realtime`, `ahl_realtime` | the helpers of PipeWire | the Realtime portal |
| `modem`, `ahl_modem` | the radio HAL | ModemManager |
| `sensors`, `ahl_sensors` | the sensors HAL | iio-sensor-proxy, SensorFW |
| `location`, `ahl_location` | the GNSS HAL | the location portal, or the place set by hand |
| `fprint`, `ahl_fprint` | the fingerprint HAL | fprintd |

## The apps' network
`appnet` makes the apps' sockets of the internet and connects them, outside their sandboxes: an app reaches everything but what the computer keeps to itself at its loopback
addresses. `appnet/src/program/main.rs` says how, `broker/jni/appnet.h` is the zygote's part, `tests/appnet.sh` the proof without a world. Every app has a
network namespace of its own; started with `AHL_OWN_NETWORK=0` AHL leaves the apps in the computer's network, to compare. An app that the user lets (AHL Settings, the app's page; `ahl shell config put PACKAGE computer 1`)
reaches the computer's services at localhost too, and so do its downloads, whose sockets the network's service names as the app's. The broker (`ahl.AppNet`) says who may,
hears once of each app that was kept from one, and ends the program if it no longer answers.

## The command `ahl` and its parts
`ahl` is one ELF without a shell or another program in between: the user's commands (`ahl/src/main.rs`) and its own parts, each a process of its own with the rights of its place:

| `ahl ...` | is | crate |
|---|---|---|
| `broker`, `broker-next` | beside the world as long as it runs: holds `broker.lock`, makes the world's sandbox, starts the next world | `ahl`, `host` |
| `world` | init's part in that sandbox | `world` |
| `sandbox ROLE ...` | a process of the world in its own sandbox | `sandbox` |
| `not-started LABEL` | the broker's word to the user that an app he opened did not start | `host` |
| `update serve`, `update-job ...` | beside the world: AHL's updates; one look or one load of it | `update` |
| `check`, `check serve` | the user's command; beside the world: the answers for AHL Settings (`check.fifo` beside the data) | `checks` |
| `backup [--without-data] FILE`, `restore FILE`, `backup-box ...` | the user's commands; what they do with the apps' files, in a sandbox | `backup` |

The parts are libraries that `ahl/src/parts.rs` calls, the one place that puts `host` and them together. `host::Install` says which AHL this is (tree, version, data directory by `at`, AppImage or package,
`menu`); what the system lacks is asked in `host::need`, by the start and by `checks::Host`.

## One way to run
One thread waits in `base::wait::any` for every descriptor the program serves (the HAL's socket, a library's descriptor, a pidfd, an inbox) and owns all state. No async runtime:
Wayland, PipeWire's loop, FUSE and AHL's own sockets are descriptors already, a runtime would be a second loop around them and far more code than AHL's. A library with a loop of its
own (D-Bus) runs in a thread that hands values to an inbox (`base::inbox`) and no state. A program with a descriptor per app may wait with epoll instead (`storage`), and give what waits for a disk to threads that know a file and no state.

- `splash` shows a picture and no more: the logo drawn from `data/logo.txt`, below it a picture of name and version that `build` makes (`tools/logo-text.py`). What there is to say or to ask is a notification (`host::message`), which every desktop shows, reads aloud and keeps; so AHL needs no toolkit and no fonts.
- A helper of a HAL is in a sandbox of its own (`sandbox/src/helper.rs`), with the one way to the desktop it is there for; `ahl_desktop` is not: it is the broker's own way to both buses, and the broker knows it by its process.
- The AppImage has `ahl` and `ahl_desktop` static, with musl: where the system's glibc is too old for the others they say so (`host/src/need.rs`).
- A helper starts with `base::helper`, its messages go through `base::message`; `base/examples/echo.rs` has the whole shape.
- D-Bus: `base::bus` (feature `bus` of `base`). `Bus::open` once, `listen` and `watch` for signals and names, `call` with a key of the helper's own type; the answers, signals
  and owners come from `events()` in the loop. `Objects` keeps what a service has. `ask` waits: only before the helper serves. `base/tests/bus.rs` has examples.
- The other side is not trusted: a message becomes a type of its own (`TryFrom<&[u8]>`, by `base::wire`) before anything is done with it, its descriptors are `OwnedFd` from the start.
- States are enums. Errors are `base::Result`; nothing from outside panics. Integers have a width.
- `unsafe` only at the border to a C library, or for a call of the kernel that has no safe form in `rustix`, in one module of the helper that needs it (`#![allow(unsafe_code)]` there); everywhere else `#![forbid(unsafe_code)]`.
- What is another's to change is reached by `base::dir`, never by a path that was checked before.

## backup, update, checks
Libraries that `ahl` calls; none needs a program of the desktop but bwrap, and the update tool the system's gpg.
- `backup::Backup`: `make`, `fits` and `restore` for the command line, `asked` between two worlds, `settle` at every start, `delete`. Its `stop` is a descriptor (`base::signals::arrive`). An error's status is `ahl`'s: 130 is
  cancelled. What touches the apps' files or somebody's file is `ahl backup-box`, in a sandbox with that one directory. `restore` calls back with the packages that are in it, for the menu entries of the others.
- `update::serve` runs in a process of its own beside the broker, until SIGTERM or the end of the process above; `job` is this program and `update-job`. `update::replaced`: the old AppImage. `update::settled`: a package's files are.
- `checks::Checks`: `print` for the terminal, `serve` beside the broker, `closed` when no world comes up. `checks::Host` is what the start itself asks.
- Each alone, for tests: `cargo build --examples`, `tests/backup.sh`, `tests/updates.sh`.

## Libraries
| For | Crate | |
|---|---|---|
| system calls | `rustix` | no libc crate, no `unsafe` |
| D-Bus | `zbus` 5 with `async-io` | in a thread (`base::bus`); no GLib |
| Wayland | `wayland-client`, `wayland-protocols` | its Rust backend, no libwayland |
| Vulkan's loader | `ash` | loaded, not linked: AHL is built and starts without it |
| the local date | `tz-rs` | no dependencies, no `unsafe`; the rules of the time zone's file are longer than all that needs them |
| tar | none | the crate `tar` has no sparse files of the pax format, which every backup has, and unpacks by paths |
| FUSE | none | `storage` is the kernel to MediaProvider and the file system to the kernel, and passes most messages on as they are; `fuser` mounts for itself and has the second half alone |
| PipeWire | none; `pw`, on `dl` | a binding of what is used, the library loaded at run time: a program starts without it, the build needs no headers. The crate `pipewire` links it, needs libclang and 47 crates more, and has no filters (MIDI) |
| PulseAudio, PC/SC | none; `audio_pulse/src/pulse.rs`, `nfc/src/pcsc.rs` | as PipeWire |
| JPEG | none; `camera/src/turbo.rs`, on `dl`: libjpeg-turbo | as PipeWire; `jpeg-encoder` takes 2 to 2.6 times as long for a frame |
| FFmpeg, libva | none: `vaapi_codec/build.rs` asks the C compiler | the distributions have four versions of FFmpeg, whose structures differ; a binding crate needs libclang to build, or is for one of them |

Another one only where it saves more code of AHL's than it brings. All have to build with the `rust-version` of `Cargo.toml` (Debian 13's compiler) and come from Cargo.lock:
`cargo update -p NAME --precise VERSION` where the newest needs a later one. `components/linux.sh` builds without the network; `data/licenses.txt` names the licence of each.

`testtools`: the tests' programs, built with `--workspace` only.

`cargo test` (needs `dbus-daemon` and PipeWire, no server); `cargo clippy --all-targets` and `cargo fmt --check` have nothing to say. `tests/sandbox-args.sh compare REV`: what a change does to the sandboxes.

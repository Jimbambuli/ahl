# AHL's own programs of the desktop's side

`base` is what they share, `ahl` the start, `sandbox` its part for the sandboxes, `backup`, `update` and `checks` those for the data in one file, the AppImage's updates and the look at the computer. A helper of a HAL is a crate and a process of its own (`ahl_NAME`); those without a library of the desktop are one program,
`helpers`, by the name it is called by: their code is on the disk and in the memory once. Parts share code, not rights,
and a library of the desktop is loaded where it is needed alone.

| Crate, program | for | the desktop's side |
|---|---|---|
| `desktop`, `ahl_desktop` | the broker (`ahl.DesktopBridge`); AHL's start (`ask`) | the session and the system bus: portals, notifications, tray, media, settings |
| `modem`, `ahl_modem` | the radio HAL | ModemManager |
| `sensors`, `ahl_sensors` | the sensors HAL | iio-sensor-proxy, SensorFW |
| `location`, `ahl_location` | the GNSS HAL | the location portal, or the place set by hand |
| `fprint`, `ahl_fprint` | the fingerprint HAL | fprintd |

## One way to run
One thread waits in `base::wait::any` for every descriptor the program serves (the HAL's socket, a library's descriptor, a pidfd, an inbox) and owns all state. No async runtime:
Wayland, PipeWire's loop, FUSE and AHL's own sockets are descriptors already, a runtime would be a second loop around them and far more code than AHL's. A library with a loop of its
own (D-Bus, PulseAudio's callbacks) runs in a thread that hands values to an inbox (`base::inbox`) and no state. A program with a descriptor per app may wait with epoll instead (`storage`), and give what waits for a disk to threads that know a file and no state.

- `splash` has GTK's loop instead of `wait::any`: the same shape, one thread that owns all state; `window` shows what `screen` says, which knows no GTK.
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
| GTK 3, Vulkan's loader | none; `ash` | loaded, not linked: AHL is built and starts without them. GTK for `splash` alone: the desktop's fonts, theme, X11, keyboard and screen reader in Rust are almost 90 crates and up to 0.7 s for the first look at the fonts |
| the local date | `tz-rs` | no dependencies, no `unsafe`; the rules of the time zone's file are longer than all that needs them |
| tar | none | the crate `tar` has no sparse files of the pax format, which every backup has, and unpacks by paths |
| FUSE | none | `storage` is the kernel to MediaProvider and the file system to the kernel, and passes most messages on as they are; `fuser` mounts for itself and has the second half alone |
| PipeWire, PulseAudio, PC/SC | `pipewire`, `libpulse-binding`, `pcsc` | bindings: their protocols have no other implementation to rely on |

Another one only where it saves more code of AHL's than it brings. All have to build with the `rust-version` of `Cargo.toml` (Debian 13's compiler) and come from Cargo.lock:
`cargo update -p NAME --precise VERSION` where the newest needs a later one. `components/linux.sh` builds without the network; `data/licenses.txt` names the licence of each.

`testtools`: the tests' programs, built with `--workspace` only.

`cargo test` (needs `dbus-daemon`); `cargo clippy --all-targets` and `cargo fmt --check` have nothing to say. `tests/sandbox-args.sh compare REV`: what a change does to the sandboxes.

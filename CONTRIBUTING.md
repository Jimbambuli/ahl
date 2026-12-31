# Contributing to AHL

Bug reports, ideas and changes are welcome. For a bug or an app that does not work, the [issue forms](https://github.com/Jimbambuli/ahl/issues/new/choose) ask for what is needed.
For a hole in the security see [SECURITY.md](SECURITY.md).

Before a larger change, please open an issue and say what you want to do and where. It saves you work if the thing belongs elsewhere.
Read [How AHL works](docs/architecture.md) first: it takes ten minutes and names the folder of each part.

## Build

The whole of AHL needs an x86_64 Linux machine with 250 GB of free space and 32 GB of memory or more; the first build takes about two hours on a fast one:

```
git clone https://github.com/Jimbambuli/ahl
cd ahl
runtime/make-ahl check      # what is missing, with the command that installs it
runtime/make-ahl setup
runtime/make-ahl build
runtime/make-ahl package    # ~/ahl-build/out/ahl-x86_64.AppImage
```

After a change `runtime/make-ahl build` builds again only what the change touches. For less than everything:

| You change | Enough to see whether it builds |
| --- | --- |
| `runtime/rust/` (the Linux side) | `runtime/make-ahl linux`: a minute or two, without AOSP; needs Rust 1.85 or newer |
| `runtime/broker/src/` | `runtime/make-ahl build --only broker` |
| `runtime/aosp/vendor/ahl/`, `runtime/aosp/patches/`, `runtime/broker/jni/` | `runtime/make-ahl build --only device` |
| `settings/` | Gradle alone: [settings/README.md](settings/README.md), "Building" |

More: [runtime/docs/building.md](runtime/docs/building.md).

## Test

Smoke parts run AHL in a test desktop session of its own, one function each. Run those of the part you changed:

```
export AHL_JDK=${AHL_BASE:-$HOME/ahl-build}/work/aosp17/prebuilts/jdk/jdk21/linux-x86
runtime/build --parts clipboard,dnd
```

The Linux side has tests of its own: `cargo test` in `runtime/rust/` needs neither AOSP nor a running AHL.

[runtime/docs/tests.md](runtime/docs/tests.md) says what they need, where the results are and how to write one. A new function comes with a part of its own, a corrected fault with a check that
failed before. A change to a sandbox, or to who may reach what, needs a test that shows that the forbidden thing fails. Never make a test weaker so that it passes.

Say in the pull request what you ran and on which desktop and GPU, and what you could not test.

## Where things belong

**Leave Android unchanged.** Look for the first of these places where the problem can be solved properly:

1. a helper on the Linux side (`runtime/rust/`), a HAL (`runtime/aosp/vendor/ahl/hal/`) or the broker (`runtime/broker/`)
2. Android's own configuration: a property, a resource overlay or a flag (`runtime/aosp/vendor/ahl/product/`, `overlay/`, `release/`)
3. a patch of AOSP (`runtime/aosp/patches/`), if nothing else is right

A patch has one purpose. Its head says what AOSP does, why that does not fit, and what stays as it was; it gets a line in `series` with its group. A correction of one of AHL's patches goes into that
patch, not on top of it. If the fault is AOSP's own and has nothing to do with AHL, say so.

And:

- **No special rules for single apps.** If one app does not work, find what AHL does differently from a device, and correct that. Others will need it too.
- **No rules of its own where Android has some.** Permissions, the life of processes and access to files are decided by AOSP's services.
- **No new rights without need.** What the world sees of the desktop is in `runtime/rust/host/` and `runtime/data/dbus-names.txt`. A pull request that adds to it has to say why nothing less will do.
- **No hardware that is not there.** Android learns of the devices the desktop has. The few exceptions are named in the [HAL README](runtime/aosp/vendor/ahl/hal/README.md).
- **No files of Google's.** Nothing from Google's apps, Play services or devices' images, neither in the repository nor in a build. AOSP's code is fine.
- **No getting around protection.** AHL does not deceive Play Integrity, copy protection or the checks of apps.
- **64-bit only.**

## Style

- Write as the file around it is written. In AOSP patches that is the style of AOSP's file.
- The Linux side is Rust, the rules are in [runtime/rust/README.md](runtime/rust/README.md): what comes from outside never ends a program, `unsafe` only at the border to a C library, a new crate only if
  it saves more code than it brings. `cargo fmt --check` and `cargo clippy --all-targets` have nothing to say. No new C for the Linux side, and no script that runs on the user's computer.
- Inside Android, C and C++ use integer types of a fixed width (`int32_t`, `uint64_t`), except where an interface asks for another.
- Comments are short, mostly one line, and say why. What the code does, the code says.
- Everything in the repository is in English: code, comments, messages of commits.
- A commit does one thing. Its first line says what and where, for example `composer: the pointer's shape follows the theme`.
- No personal data in logs, tests or screenshots: no names, paths, addresses.

## Faults of others

AHL changes nothing for a fault that is not its own, be it a driver's, a desktop's or a library's: report it to that project, it is to be fixed there. The only exception is a fault without whose workaround AHL does not work for many. Such a workaround is a file of its own in `runtime/quirks`, with a header that names the fault, the versions it affects and the one with the fix, and it goes when every supported distribution has that version.

## Translations

The texts of a language are in `settings/app/src/main/res/values-LANGUAGE/strings.xml` and, for the messages of the Linux side, in `runtime/rust/host/src/texts.rs`. The release build of AHL Settings (`:app:assembleRelease`) and `cargo test` in `runtime/rust/` check them.

## Licence

AHL is under the [GNU General Public License, version 3 or later](LICENSE), and your contribution comes under the same. Patches of other projects stay under the licence of the file they change.
Files taken from elsewhere need a compatible licence and a note of where they are from.

AHL is developed largely with AI assistance, directed and tested by its maintainer.

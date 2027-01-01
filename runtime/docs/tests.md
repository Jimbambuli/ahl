# Tests

| What | Where | Run it when |
| --- | --- | --- |
| Smoke parts: AHL in a test desktop session of its own, one function each | `tests/smoke/`, the test apps in `tests/apps/` | always, for the part you change |
| CTS: Android's own Compatibility Test Suite | `tests/cts/` ([README](../tests/cts/README.md)) | a system service, a HAL or a patch changes |
| Tests without a world | `tests/*.sh`, `tests/redaction/` | the build, the release, the updates or the error report change |
| Packages in a VM of each distribution | `tests/packages/` | a release comes |
| Probes: by hand, with a real camera, an APK of yours or the internet | `tests/probes/` | you look for a cause |
| Hardware: Bluetooth devices, a machine without free memory | `tests/hardware/` | by hand, on a machine meant for it: read the head of the script first |

## Smoke parts

After `make-ahl build`, with the same `AHL_BASE`:

```
export AHL_JDK=${AHL_BASE:-$HOME/ahl-build}/work/aosp17/prebuilts/jdk/jdk21/linux-x86   # as make-ahl sets it
runtime/build --parts clipboard,dnd
```

This builds what has changed, puts the tree together and runs the parts named (`tests/smoke/parts/NAME.part`), and always `dexopt`. Without `--parts` all of them run, which takes long;
with `--keep-going` a failure does not end the run.

- The result is a line per part. Everything else is in `$AHL_BASE/work/log/build/smoke-NAME`: `summary.txt` has a line for each check, beside it are logs and screenshots.
- A part without progress for 90 s, or longer than its limit, is ended and counts as failed (`tools/wd.sh`).
- A test never touches your desktop: it has its own home, runtime directory, D-Bus, compositor and sound server. Keep it so: `tests/smoke/world.sh` sets this up, and
  `tests/smoke/pwprivate.sh` starts a PipeWire that knows neither your devices nor the network.
- Needed beside AHL's own requirements: `kwin_wayland`, `dbus-run-session`, PipeWire with WirePlumber, `ffmpeg`, `spectacle`, Python with PyGObject, NumPy and Pillow, and a Vulkan driver.
  Parts whose name ends in `mutter` need GNOME's `mutter`, those ending in `pulse` PulseAudio.
- `tests/smoke/new-path-open.txt` names what the parts do not cover yet, and the parts that are there but not run, each with the reason.

The branch `main` changes daily, and not every part passes at every commit. Compare with a run without your change before you look for the fault in it.

### A new part

One file in `tests/smoke/parts/` and usually one script beside the others. `clipboard.part` with `clipboard.sh` is a good example:

- `group` (1 to 3 run beside each other, 0 alone after them), `order`, and `files`: what of `tests/smoke` the part needs in the tree
- `part()` runs the script under `guard`, which ends it when it hangs
- the script sources `world.sh`: `world_init`, `world_start`, its steps, `world_stop`, a `chk "what holds" "test"` for each check, `world_end`

Drive the world by Android's own commands (`sh activity`, `sh input`, `dumpsys`) and look at what a user or an app sees. An app for the test goes into `tests/apps/`; `tests/apps/build.sh` builds
it. Test apps are never part of a package.

## Tests without a world

The programs of the Linux side have their own tests: `cargo test` in `rust/` (needs `dbus-daemon`).

| Script | Checks |
| --- | --- |
| `tests/tools.sh` | small pieces of the tools and of the command `ahl` (built with cargo, or `AHL_PROGRAM=FILE`) |
| `tests/release.sh` | the checks of a release and the update site, on a made-up tree |
| `tests/dev.sh` | the channel of builds in development (`make-ahl dev`): what it refuses, which files it keeps, the upload, against a made-up GitHub |
| `tests/updates.sh` | AHL's updates, with the real update tool on made-up AppImages |
| `tests/appnet.sh` | the apps' network (`rust/appnet`): who may reach what, on a made-up computer in a made-up network |
| `tests/backup.sh` | `ahl backup` and `ahl restore`, on a made-up data directory |
| `tests/sandbox-args.sh` | what a change does to the sandboxes: `compare REV` shows each argument that differs |
| `tests/webview-choice.sh` | which WebView a build takes |
| `tests/alarm.sh` | the timer that wakes the computer for an alarm, with a real systemd: in a virtual machine only, which it puts to sleep |
| `tests/redaction.sh` | what the error report leaves out |
| `tests/aosp-series.sh` | how patches are put on the AOSP tree and taken off again |
| `tests/quirks.sh` | the headers of the workarounds for faults of others (`quirks/`) |
| `tests/aosp-same.sh` | whether two patch series give the same AOSP tree: for work on the patches that must change nothing |
| `tests/forks.sh` | that the end of a process is told that ended before its start was known |
| `tests/pid.sh` | that a process that has the number of an ended one is not ended in its place |
| `tests/zygote.sh` | that a refusal of the kernel counts as done for the zygote alone, not for an app |
| `tests/seal.sh` | that a process confined as an isolated one changes nothing about a file, by no call |
| `tests/cells.sh` | which parts of a window the composer shows where other windows' layers lie over it, also with very many layers |
| `tests/pdu.sh` | the SMS of the radio HAL, also malformed ones of an app |
| `tests/vaapi.sh` | the Codec2 HAL with a VA-API helper that stops answering |

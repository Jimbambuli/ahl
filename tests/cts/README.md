# CTS on AHL

`tests/cts/cts` runs AOSP's Compatibility Test Suite on AHL. AOSP's own `cts-tradefed`, unchanged, does the work: it installs,
runs, shards and retries. `cts` builds the suite, starts the test worlds, and reads the results.

A test world is an AHL world with AOSP's `adbd`, which only the test part of a source build has. Each has its own home, D-Bus,
headless compositor, cameras and sound. Tradefed and its adb server run in a network namespace of their own without USB: they
never see your phones, your adb server or your own AHL.

**This is a development tool. Its results are no official CTS report and say nothing about Android compatibility.**

## What the machine needs

- AHL built from this repository (`make-ahl setup`, `make-ahl build`, see [building.md](../../docs/building.md)), with the same
  `AHL_BASE`. The AOSP tree is needed too, the suite is built from it.
- Linux with user namespaces and Landlock ABI 6 (kernel 6.12 or later): without its signal scope the world's `adbd` does not start.
- `kwin_wayland`, `dbus-run-session`, `bwrap`, `setpriv`, `python3`, PipeWire (`pipewire`, `pipewire-pulse`, `wireplumber`,
  `pw-cli`, `pactl`) and GStreamer (`gst-launch-1.0` with its PipeWire and PulseAudio plugins)
- `pasta` (package passt) and `/dev/net/tun`, for the modules with test networks
- Space: 6.5 GB for 250 modules, 11 GB for 430, 19 GB for 740 with 7 GB of media files; about 250 GB in AOSP's `out/`, up to 60 GB of logs,
  and up to 50 GB more for some minutes while a module with large files runs
- Memory: about 1.5 GB for the first world with Tradefed, 0.6 GB for each further one

## A small selection

```
cd runtime/tests/cts
./cts build CtsMidiTestCases CtsAdbHostTestCases
./cts run CtsMidiTestCases CtsAdbHostTestCases
```

`build` makes the modules, the helper APKs they install, and Tradefed, and puts them into `$AHL_BASE/work/cts/android-cts`. It
also downloads the media files a module names in its configuration (from `dl.google.com`, once, into `work/cts/media`), as the
test worlds have no way to the internet. Modules built earlier stay in the suite.

Nor does Tradefed ask Google's server for newer dynamic configurations, though the signature and codec modules want an answer: it gets one
without entries from a file (AOSP's `UrlReplacement`, `tradefed.sh`), and the suite's own configurations are used.

`run` takes whole modules, or `MODULE:CLASS` and `MODULE:CLASS#METHOD`. `--worlds N` runs at most N worlds at the same time.
`--tree DIR` tests another assembled tree. What follows `--` goes to Tradefed.

`./cts build --default` and `./cts run --group default` take the short selection of `data/cts-modules.txt`; the build script's
`build --cts` does the same.
Long modules (camera, codecs, security, keystore, views, window manager) are not in it: run them by name.

## The modules of a change

```
./cts touched                     # the files changed since main
./cts touched audio midi          # places with these words
./cts run $(./cts touched)
```

`data/cts-areas.txt` names the modules for the places of the repository and, for a patch, of the AOSP tree. Between releases these
are enough; the whole suite runs before a release. Files without an entry are named on stderr.

## A sample

```
./cts run --worlds 4 --sample 10 CtsOsTestCases CtsViewTestCases CtsAppSecurityHostTestCases
```

`--sample N` runs only about N tests of each module, to find causes quickly over many modules. The selection is always the same one, spread over
the module's classes, and a larger N has the tests of a smaller one; small modules run whole. AndroidJUnitRunner and GTest pick the tests
themselves (one shard of a power of two), host tests and dEQP get include filters. N is approximate: the number of a module's tests is estimated
from its files, the cases of a parameterized test and native tests in an APK are not seen. A sample has shorter time limits for a
single test. `result` says nothing about tests that did not run.

Counting takes up to four minutes for 400 modules.

Begin with few modules and tests, then raise both: `./cts build MODULE...` adds modules to the suite. On 24 threads the first build of 215 modules,
dEQP, SkQP and the neural networks tests among them, took 35 minutes; 57 modules with 5 tests
each ran in 14 minutes in 4 worlds beside that build. 165 modules with 10 tests each took 20 minutes in 8 worlds, 6 media modules alone 20 more.
About 700 modules, all that are not left out, with 10 tests each: about two hours in 5 to 8 worlds, the builds beside them. Build with fewer cores
(`taskset`) while worlds run: under a high load single tests may fail that pass alone.

## The whole suite

```
./cts build
./cts run --worlds 4 --all
```

Expect hours for the build and days for the run. `--group NAME` takes only the modules of one component as AOSP's module
configurations name it (`art`, `framework`, `media`, `security` and so on). Prefer groups: each is a run of its own.

## Going on with a run

^C or a TERM signal ends Tradefed and stops the worlds. Then, or after a crash of the machine:

```
./cts run --resume RUN            # what has not run yet
./cts run --resume RUN --failed   # the failed tests too
```

The run ends itself in the same way when the machine has less than a quarter of its memory available (`--min-free GB`) or less
than a tenth, at most 50 GB, of a disk it uses (`--min-disk GB`). Tests that would fill the machine's memory or disk on purpose are left
out (`data/cts-modules.txt`): on a device both are the test's alone, here they are the desktop's too.

This is Tradefed's own `retry`. It goes on behind the last finished module (a module that was running starts again), and its
result contains the earlier ones. The tree must be the same: Tradefed compares the build fingerprint.

## Reading the results

```
./cts result [RUN]                # the last run without RUN
./cts why [--run RUN] [TEST...]   # messages and stacks, grouped by cause; TEST is a part of a name
./cts compare RUN1 RUN2           # tests whose result differs
```

`result` prints a line for each module: `ok` (nothing red but known failures), `red`, `skipped`, or `UNFINISHED`. It lists
new red tests, and known failures that pass now. It exits with 1 if there is any of these or an unfinished module. Do not rely on
Tradefed's own exit code: 0 only means that it ran to its end.

Tradefed's reports (`test_result.html`) are in `RUN/KIND/results/DATE` (one per session), its logs and the devices' logcat in `RUN/KIND/logs`,
the worlds' own logs in `RUN/KIND/wN`.

## Lists

- `data/cts-exceptions.txt`: the known failures, each `class#method` under a `[reason]`. Add a test only when its cause is known;
  the cases of a parameterized test count under the method's name. Remove a test when it passes.
- `data/cts-unreliable.txt`: tests with a race, seen both red and green on one build. `result` names and counts the red ones, but not
  as new. A test that depends on the selection or the order does not belong here.
- `data/cts-areas.txt`: the modules to run for a changed place (`cts touched`). Add a module that turned red and was not named.
- `data/cts-modules.txt`: the modules that need a world with test networks or Bluetooth, the ones that run alone, the ones left out
  of `--group` and `--all` (a module you name runs anyway), the short selection, and the options Tradefed gets, all with reasons.

## What cannot work

- root, several users and work profiles, updates of APEXes and the system image, 32-bit code, input methods, virtual machines
- modules that need two devices
- tests that forward a port between the host and an app: the adb shell has no network
- the tests of the security bulletins (`@AsbSecurityTest`): AOSP's CTS plan leaves them to its Security Test Suite
- tests that check a real radio, SIM or modem; without the hardware they skip themselves

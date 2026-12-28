# Tools of AHL Settings

Checks of the app in a test desktop session, and two helpers. The runtime's smoke parts `settingsui`, `settingsvals`, `settingsquit` and `firststeps`
(`runtime/docs/tests.md`) check the app too and are the first ones to run. Each script says at its top how it is used.

| File | For |
| --- | --- |
| `update-test.sh` with `InstallerTest.java`, `SetupUpdateTest.java` | the limits of what an app gives to install, and the look for newer microG versions, with a JDK alone |
| `ahl-check-first-steps.sh`, `ahl-check-setup-window.sh` | the page First steps and its setups, against a source on this machine (`-build.sh` makes the test build, `-source.py` is the source) |
| `ahl-check-microg-update.sh` | microG's update, against a source on this machine; `-real.sh` once with the real one |
| `ahl-check-outside.sh` | who may offer an app for installation |
| `ahl-check-map.sh` with `ahl-check-map-tiles.py` | the detailed map asks for each tile once |
| `natural-earth-map.py` | makes the world map of the page Location |

The other `ahl-check-*.sh` are from an earlier way of running apps: most of them wait for a line `first_frame` in the app's log, which nothing writes any more. They still say
what to check, but do not run. The same goes for `build.sh`, `prep.sh`, `setup.sh`, `ui.sh` and `microg-test.sh`, which need an Android emulator set up by a script that is not in the repository.
Do not build on them; a check that is still wanted becomes a smoke part of the runtime.

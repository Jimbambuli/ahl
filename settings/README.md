# AHL Settings

AHL Settings (package `io.github.jimbambuli.ahl.settings`) is the app of AHL in the Android world: the
installed apps, adding an APK, the desktop settings of each app and the home screen role.

## Pages

The window shows the list of pages and the page chosen side by side from a width of 720 dp (as AOSP Settings' two panes),
one after the other below it (Jetpack's SlidingPaneLayout; AOSP Settings' activity embedding needs the WindowManager
extensions, which the device world does not ship). The pages, by subject and in the same order in every language: Apps (the
installed apps; an app's details: Android's pages of it, its window, gestures and input, debugging), Google services (microG),
Updates; Display, Input and gestures, Desktop integration; Devices, Location, Privacy; Performance, Storage and backup,
Troubleshooting; at the end About AHL and Quit AHL, which ends AHL as `ahl stop` does (it asks first while other apps run) and
says why AHL runs now. Where Android has its own page (dark theme, text
and display size, privacy dashboard, keyboards, notifications, opening links, an app's info, permissions and notifications,
developer options, an app's languages), a row opens that page; AHL Settings itself shows only what exists only in AHL. A page can
be opened from outside by its name (`am start -n io.github.jimbambuli.ahl.settings/.MainActivity --es page STORAGE`).

The page First steps sets up Aurora Store and microG and opens an APK file. It comes by itself only at the first start in a
world without apps, later from About AHL. `tools/ahl-check-first-steps.sh` checks its setups against a local source.

Language and region are the desktop's: the runtime takes them from the desktop's LANG and LC_* (hour cycle, first day of the week
and temperature unit from LC_TIME and LC_MEASUREMENT) when AHL starts, and the page Display only shows them. A number format of a
region other than LC_TIME's and the paper size (LC_PAPER) have no place in Android's locale.

An app can be dragged to the desktop from the list and from the head of its page: with a mouse by moving it pressed, with a
finger after a long press. The drag is that of AOSP's launchers (`ClipDescription.MIMETYPE_APPLICATION_ACTIVITY`); the broker
gives the desktop a link to the app's menu entry for it, for AHL Settings alone. An app without a menu entry has nothing to
drag: a message says so and offers the entry.

## Storage and backup, Updates

Storage shows the space the installed apps take (`StorageStats`, as Android's app info shows it: app, data without cache, cache),
clears the caches of all apps or of one (the broker calls `PackageManager.deleteApplicationCacheFiles`, which needs the system's
signature permission; the world's compiled code stays on Troubleshooting) and says where AHL keeps the data on the desktop and whether Android's own backup service is part of the world.
Updates shows the installed version, looks for a newer AHL (on a button, or as often as the user chooses) and loads it; a package of a distribution is updated
by the system, and the page says so. How updates work: `runtime/docs/updates.md`. For the apps' updates it opens Aurora Store. While microG is installed, Updates and Google services have a row that asks the microG repository for newer versions of microG Services and the Companion, only when tapped or, with a switch on Google services that is off as installed, at most once in 24 hours when AHL Settings is opened (no service, no timer; without a network it stays silent, what it finds is shown as the same row); the update is downloaded and checked as the setup does (checksum, version, microG's signature) and installed over the present packages, so accounts and settings stay. `tools/update-test.sh` tests it against a local source, `tools/ahl-check-microg-update.sh` the pages. There is no list of apps with an update: Android has no source of it.

## Performance and Troubleshooting

Performance shows one running app, live: its frames as the desktop showed them (the Wayland bridge's presentation times of
the app's window, through the broker, only while the page is open), frame times, discarded frames, the time from a key or
click to the next frame shown, and Android's own count (gfxinfo); memory (PSS) and processor time of its processes; its
sound streams (AudioFlinger: underruns, latency); its last cold and warm start (ApplicationStartInfo); the graphics path
(the app's renderer, ANGLE and Vulkan, the GPU and driver as SurfaceFlinger names them); its window, the scale and refresh
rate; storage (Android's App info); crashes and hangs; jobs and wake locks; on a laptop on battery an estimate of its power.
Network traffic per app is not shown: the world counts the traffic of the whole computer only.

Storage also has the backup of everything in one file and its restore (`Backups.java`; the runtime's `ahl backup`): the desktop's
file dialog picks the file, AHL ends, writes or reads it with a window that says how far it is, starts again and tells the outcome.

Troubleshooting: whether this computer suits AHL (`CheckPage.java`; the runtime's `ahl check`); the error report of the app or of AHL (a zip made by the broker with the
rules of the debug recordings: no home folder, user or computer name, credentials, e-mail or network addresses, as far as they are recognised), saved where the user
picks it in the desktop's file dialog; the app's log, live, with a filter; its crashes and hangs with their stacks (DropBox);
starting it for a debugger (JDWP, `ahl debug`); Android's developer options; restarting AHL and clearing its cache (the compiled
code and the apps' caches; their data stays); at the end what AHL is built from (commits, Android's build), the active HALs, the
graphics and sound path, the features and the self-test. About AHL has only the versions that tell a user something,
and rows to the pages Contributors, and License and sources. The rights for it are those AOSP Settings has for the same: DUMP, READ_DROPBOX_DATA, REAL_GET_TASKS,
PACKAGE_USAGE_STATS.

## Where things are

| Folder | What it has |
| --- | --- |
| `app/` | the app: a class per page (`*Page.java`), `AppSettingsStore.java` talks to the broker |
| `location-provider-stubs/` | classes for the compiler alone (see "Location") |
| `splitdemo/` | a test app made as an App Bundle, to try installing split APKs; not delivered |
| `tools/` | checks and helpers ([tools/README.md](tools/README.md)) |
| `CONTRIBUTORS.md` | the people on the page Contributors, a line each; its head says how to add one (`buildSrc/` reads it, `tools/build-test.sh`) |
| `licences/` | licence texts: AHL's and that of the libraries |

## Building

Every library and Gradle plugin is taken only with the SHA-256 in `gradle/verification-metadata.xml`. After a change of a version write the file anew, with an empty
`GRADLE_USER_HOME`, and look at what changed: `gradle --write-verification-metadata sha256 :app:assembleRelease :app:assembleDebug :splitdemo:bundleDebug`.

The whole of AHL, AHL Settings included, is built with `runtime/make-ahl` (`runtime/docs/building.md`),
which also fetches Gradle and the Android SDK and makes the signing key. AHL Settings alone, with Gradle 8.13, a JDK 17 or
newer and an Android SDK with `platforms;android-36`:

```
cd settings
export ANDROID_HOME=/path/to/android-sdk
# your key (once): keytool asks for a password; put the same password into ~/ahl-settings.pass (only for you: chmod 600)
keytool -genkeypair -keystore ~/ahl-settings.p12 -storetype PKCS12 -alias ahl-settings -keyalg RSA -keysize 4096 -validity 10000 -dname "CN=AHL Settings"
export AHL_SETTINGS_KEYSTORE=~/ahl-settings.p12 AHL_SETTINGS_KEY_ALIAS=ahl-settings AHL_SETTINGS_KEY_PASSWORD_FILE=~/ahl-settings.pass
# AHL's version: the runtime tree's (its build writes data/version), and the versionCode that goes with it
export AHL_VERSION=$(cat /path/to/tree/data/version)
export AHL_VERSION_CODE=$(. ../runtime/components/version.sh; ahl_version_code $AHL_VERSION)
gradle --no-daemon :app:assembleRelease
```

The APK is `app/build/outputs/apk/release/app-release.apk`: not debuggable, without R8 (for work on the app: `assembleDebug`). Without `AHL_SETTINGS_KEYSTORE` Gradle signs it with your debug key
(`~/.android/debug.keystore`). What another key means for a world: `runtime/docs/signing.md`, "AHL Settings and its key".

### Translations

English is `app/src/main/res/values/strings.xml`, each language has its own `values-LANGUAGE/strings.xml`; `values-de-rCH` has only what differs from `values-de`. A new text comes in
every language. The release build ends if a language lacks a text, has one that English does not have (Android's lint) or has other placeholders (`%1$s`; `buildSrc/`).

## Location

The page Location: a place can be set by hand, on a small world map that is part of the app, or by name; the name search
asks OpenStreetMap's Nominatim only when the search button is pressed. With «Detailed map» switched on, the map loads
OpenStreetMap's tiles of the part shown (`MapTiles`: AHL Settings' User-Agent, a cache on the disk as the servers' headers
allow, no prefetching, at most two requests at a time, the attribution on the map). The page chooses what apps get: the desktop's location (else the place set by hand), only the place set by
hand, or the place set by hand also as GPS position. AHL's broker keeps these settings. For the GPS position the altitude is typed
or looked up on a button (`ElevationLookup`: OpenTopoData's public service, dataset mapzen; only when the button is pressed, the
place's coordinates go to api.opentopodata.org, the source is shown under the field, the value can be changed by hand).

The app is also Android's network location provider (`NetworkLocationService`, bound by LocationManagerService): it reports
the locations the broker gives. It is compiled against stubs of the device's library `com.android.location.provider`
(module `location-provider-stubs`, compile only, not packaged).

The world map is made from [Natural Earth](https://www.naturalearthdata.com/) 1:110m land (public domain) by
`tools/natural-earth-map.py`. Place search: [Nominatim](https://nominatim.org/), data © [OpenStreetMap
contributors](https://www.openstreetmap.org/copyright) (ODbL); map tiles: OpenStreetMap's standard tile layer, © OpenStreetMap
contributors.

## Licences

AHL Settings is under the GNU General Public License, version 3 or later (`licences/GPL-3.0.txt`). The build writes the licence
of every library it packs into the APK (`assets/licenses`, `app/build.gradle`: from the libraries' POMs) and ends if one is not
known. The page License and sources opens Android's page with the texts of everything in the world, these among them (`runtime/tools/licenses.py`).

## Icon

The launcher icon is AHL's (`app/src/main/res/mipmap-anydpi/ic_launcher.xml`): a penguin with antennas. On About AHL it moves
(`Logo.java`), from the same file as the window at AHL's start: `app/src/main/res/raw/logo.txt` is a copy of the runtime's `data/logo.txt`.

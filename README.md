# AHL Settings

AHL Settings (package `io.github.jimbambuli.ahl.settings`) is the app of AHL (AOSP Host Layer) in the Android world: the
installed apps, adding an APK, the desktop settings of each app, the home screen role and the widget host.

## Pages

The window shows the list of pages and the page chosen side by side from a width of 720 dp (as AOSP Settings' two panes),
one after the other below it (Jetpack's SlidingPaneLayout; AOSP Settings' activity embedding needs the WindowManager
extensions, which the device world does not ship). The pages: Apps (the installed apps; an app's details: Android's pages
of it, its window, gestures and input, debugging), Location, Input and gestures, Devices, Display, Privacy, Google services
(microG), Desktop integration, Performance, Troubleshooting, About AHL. Where Android has its own page (dark theme, text
and display size, privacy dashboard, keyboards, notifications, opening links, an app's info, permissions and notifications,
developer options), a row opens that page; AHL Settings itself shows only what exists only in AHL. Places are kept for later
pages (`MainActivity.Section`: language and region, storage and backup, updates).

## Performance and Troubleshooting

Performance shows one running app, live: its frames as the desktop showed them (the Wayland bridge's presentation times of
the app's window, through the broker, only while the page is open), frame times, discarded frames, the time from a key or
click to the next frame shown, and Android's own count (gfxinfo); memory (PSS) and processor time of its processes; its
sound streams (AudioFlinger: underruns, latency); its last cold and warm start (ApplicationStartInfo); the graphics path
(the app's renderer, ANGLE and Vulkan, the GPU and driver as SurfaceFlinger names them); its window, the scale and refresh
rate; storage (Android's App info); crashes and hangs; jobs and wake locks; on a laptop on battery an estimate of its power.
Network traffic per app is not shown: the world keeps no traffic statistics.

Troubleshooting: the error report of the app or of AHL (a zip of apk-starter-debug's format, made by the broker with the
rules of the debug recordings: no home folder, user name, computer name, e-mail or network addresses), saved where the user
picks it in the desktop's file dialog; the app's log, live, with a filter; its crashes and hangs with their stacks (DropBox);
starting it for a debugger (JDWP, `ahl debug`); AHL's and Android's versions, the active HALs, the graphics and sound path
and the features; Android's developer options; restarting AHL and clearing its cache (the compiled code and the apps'
caches; their data stays). The rights for it are those AOSP Settings has for the same: DUMP, READ_DROPBOX_DATA, REAL_GET_TASKS,
PACKAGE_USAGE_STATS.

## Building

The whole of AHL, AHL Settings included, is built with `runtime/make-ahl` (`runtime/README.md`, "Building from source"),
which also fetches Gradle and the Android SDK and makes the signing key. AHL Settings alone, with Gradle 8.13, a JDK 17 or
newer and an Android SDK with `platforms;android-36`:

```
cd settings
export ANDROID_HOME=/path/to/android-sdk
# your key (once): keytool asks for a password; put the same password into ~/ahl-settings.pass (only for you: chmod 600)
keytool -genkeypair -keystore ~/ahl-settings.p12 -storetype PKCS12 -alias ahl-settings -keyalg RSA -keysize 4096 -validity 10000 -dname "CN=AHL Settings"
export AHL_SETTINGS_KEYSTORE=~/ahl-settings.p12 AHL_SETTINGS_KEY_ALIAS=ahl-settings AHL_SETTINGS_KEY_PASSWORD_FILE=~/ahl-settings.pass
# AHL's version: the runtime tree's (its build writes data/version from runtime/VERSION)
export AHL_VERSION=$(cat /path/to/tree/data/version)
gradle --no-daemon :app:assembleDebug
```

The APK is `app/build/outputs/apk/debug/app-debug.apk`. Without `AHL_SETTINGS_KEYSTORE` Gradle signs it with your debug key
(`~/.android/debug.keystore`). What another key means for a world: `runtime/README.md`, "AHL Settings and its key".

## Location

The page Location: a place can be set by hand, on a small world map that is part of the app, or by name; the name search
asks OpenStreetMap's Nominatim only when the search button is pressed. With «Detailed map» switched on, the map loads
OpenStreetMap's tiles of the part shown (`MapTiles`: AHL Settings' User-Agent, a cache on the disk as the servers' headers
allow, no prefetching, at most two requests at a time, the attribution on the map). The page chooses what apps get: the desktop's location (else the place set by hand), only the place set by
hand, or the place set by hand also as GPS position. AHL's broker keeps these settings.

The app is also Android's network location provider (`NetworkLocationService`, bound by LocationManagerService): it reports
the locations the broker gives. It is compiled against stubs of the device's library `com.android.location.provider`
(module `location-provider-stubs`, compile only, not packaged).

The world map is made from [Natural Earth](https://www.naturalearthdata.com/) 1:110m land (public domain) by
`tools/natural-earth-map.py`. Place search: [Nominatim](https://nominatim.org/), data © [OpenStreetMap
contributors](https://www.openstreetmap.org/copyright) (ODbL); map tiles: OpenStreetMap's standard tile layer, © OpenStreetMap
contributors.

## Icon

The launcher icon is AHL's (`app/src/main/res/drawable/ic_launcher_*.xml`).
The Android robot is reproduced or modified from work created and shared by Google and used according to terms described in the Creative Commons 3.0 Attribution License.

# AHL Settings

AHL Settings (package `io.github.jimbambuli.ahl.settings`) is the app of AHL (AOSP Host Layer) in the Android world: the
installed apps, adding an APK, the desktop settings of each app, the home screen role and the widget host.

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
gradle --no-daemon :app:assembleDebug
```

The APK is `app/build/outputs/apk/debug/app-debug.apk`. Without `AHL_SETTINGS_KEYSTORE` Gradle signs it with your debug key
(`~/.android/debug.keystore`). What another key means for a world: `runtime/README.md`, "AHL Settings and its key".

## Location

«Location» in the main menu opens the location page. A place can be set by hand, on a small world map that is part of the
app (no map tiles are downloaded) or by name; the name search asks OpenStreetMap's Nominatim only when the search button
is pressed. The page chooses what apps get: the desktop's location (else the place set by hand), only the place set by
hand, or the place set by hand also as GPS position. AHL's broker keeps these settings.

The app is also Android's network location provider (`NetworkLocationService`, bound by LocationManagerService): it reports
the locations the broker gives. It is compiled against stubs of the device's library `com.android.location.provider`
(module `location-provider-stubs`, compile only, not packaged).

The world map is made from [Natural Earth](https://www.naturalearthdata.com/) 1:110m land (public domain) by
`tools/natural-earth-map.py`. Place search: [Nominatim](https://nominatim.org/), data © [OpenStreetMap
contributors](https://www.openstreetmap.org/copyright) (ODbL).

## Icon

The launcher icon is AHL's (`app/src/main/res/drawable/ic_launcher_*.xml`).
The Android robot is reproduced or modified from work created and shared by Google and used according to terms described in the Creative Commons 3.0 Attribution License.

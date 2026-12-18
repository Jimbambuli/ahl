#!/bin/bash
# build.sh (test host): builds the starter app (debug APK + splitdemo bundle)
SA_BASE=${SA_BASE:-$HOME/build}   # the base directory on the test host (SDK, Gradle, the app's checkout)
. $SA_BASE/android-sdk/fr1/emu-env.sh
export GRADLE_USER_HOME=$SA_BASE/gradle-home
cd ${SA_DIR:-$SA_BASE/starter-app}
echo "sdk.dir=$ANDROID_SDK_ROOT" > local.properties
nice -n 10 $SA_BASE/gradle/gradle-8.13/bin/gradle --no-daemon -q :app:assembleDebug :splitdemo:bundleDebug "$@" > $SA_BASE/starter-app-build.log 2>&1
rc=$?
grep -E "error:|warning:|FAILURE|What went wrong" -A3 $SA_BASE/starter-app-build.log | head -40
ls -la app/build/outputs/apk/debug/*.apk splitdemo/build/outputs/bundle/debug/*.aab 2>/dev/null | awk '{print $5, $9}'
exit $rc

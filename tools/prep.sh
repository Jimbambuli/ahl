#!/bin/bash
# prep.sh (test host): fetches bundletool, builds splitdemo.apks and an APK of the base only
SA_BASE=${SA_BASE:-$HOME/build}   # the base directory on the test host (SDK, Gradle, the app's checkout)
set -e
. $SA_BASE/android-sdk/fr1/emu-env.sh
mkdir -p $SA_BASE/starter-app-test && cd $SA_BASE/starter-app-test
[ -f bundletool.jar ] || wget -q -O bundletool.jar https://github.com/google/bundletool/releases/download/1.18.1/bundletool-all-1.18.1.jar
ks=$ANDROID_USER_HOME/debug.keystore; [ -f $ks ] || ks=$(ls $SA_BASE/android-sdk/user/.android/debug.keystore 2>/dev/null || true)
[ -f "$ks" ] || ks=$(find $SA_BASE/android-sdk/user $HOME/.android -name debug.keystore 2>/dev/null | head -1)
echo keystore=$ks
rm -f splitdemo.apks
java -jar bundletool.jar build-apks --bundle=$SA_BASE/starter-app/splitdemo/build/outputs/bundle/debug/splitdemo-debug.aab \
  --output=splitdemo.apks --ks=$ks --ks-pass=pass:android --ks-key-alias=androiddebugkey --key-pass=pass:android
unzip -l splitdemo.apks | awk 'NR>3 && $4 ~ /apk$/ {print $4}' | tr '\n' ' '; echo
unzip -o -q splitdemo.apks splits/base-master.apk && cp splits/base-master.apk splitdemo-base-only.apk
unzip -p splitdemo-base-only.apk AndroidManifest.xml | strings -el | grep -i -m3 "split" || true

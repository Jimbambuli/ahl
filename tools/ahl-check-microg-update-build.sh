#!/bin/bash
# ahl-check-microg-update-build.sh SRC OUT PORT: the app of SRC (a copy of the worktree) built with microG's source on 127.0.0.1:PORT
# (cleartext allowed) for ahl-check-microg-update.sh: a test build only, the signer stays the real one. env as the normal build (JAVA_HOME, ANDROID_SDK_ROOT, GRADLE_USER_HOME, AHL_VERSION)
set -e
S=$(readlink -f $1); P=$3; W=$(mktemp -d); trap 'rm -rf $W' EXIT
(cd $S && tar -c --exclude='*/build' --exclude=.git .) | tar -x -C $W
sed -i "s#\"https://microg.org/fdroid/repo/index-v1.json\"#\"http://127.0.0.1:$P/index.json\"#; s#\"https://microg.org/fdroid/repo/\"#\"http://127.0.0.1:$P/\"#" $W/app/src/main/java/io/github/jimbambuli/ahl/settings/Setup.java
grep -q "127.0.0.1:$P/index.json" $W/app/src/main/java/io/github/jimbambuli/ahl/settings/Setup.java
sed -i 's#<application#<application android:usesCleartextTraffic="true"#' $W/app/src/main/AndroidManifest.xml
cd $W && echo "sdk.dir=$ANDROID_SDK_ROOT" > local.properties
nice -n 10 ${GRADLE:?} --no-daemon -q :app:assembleDebug
cp app/build/outputs/apk/debug/app-debug.apk $2

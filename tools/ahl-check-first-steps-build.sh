#!/bin/bash
# ahl-check-first-steps-build.sh SRC OUT PORT: the app of SRC (a copy of the worktree) built for ahl-check-first-steps.sh: a test build only, with
# Aurora Store's and microG's sources on 127.0.0.1:PORT (cleartext allowed). microG's signer stays the real one; Aurora Store's is F-Droid's
# (AURORA_TEST_SIGNER), whose APK the check uses. env as the normal build (JAVA_HOME, ANDROID_SDK_ROOT, GRADLE_USER_HOME, AHL_VERSION), GRADLE
set -e
S=$(readlink -f $1); U=http://127.0.0.1:$3; W=$(mktemp -d); trap 'rm -rf $W' EXIT
SIGNER=${AURORA_TEST_SIGNER:-5c83c7672b929955dc0a1db89a5e6ae4389e2eae7ec939956041694e5815f532}
(cd $S && tar -c --exclude='*/build' --exclude=.git .) | tar -x -C $W
F=$W/app/src/main/java/io/github/jimbambuli/ahl/settings/Setup.java
sed -i "s#\"https://microg.org/fdroid/repo/index-v1.json\"#\"$U/index.json\"#; s#\"https://microg.org/fdroid/repo/\"#\"$U/\"#
  s#\"https://gitlab.com/api/v4/projects/6922885/releases?per_page=10\"#\"$U/releases.json\"#; s#\"https://gitlab.com/-/project/6922885\"#\"$U\"#
  s#\(AURORA_SIGNER = \"\)[0-9a-f]*#\1$SIGNER#" $F
[ $(grep -c "\"$U[/\"]" $F) = 4 ] && grep -q "$SIGNER" $F && ! grep -q '"https://' $F
sed -i 's#<application#<application android:usesCleartextTraffic="true"#' $W/app/src/main/AndroidManifest.xml
cd $W && echo "sdk.dir=$ANDROID_SDK_ROOT" > local.properties
nice -n 10 ${GRADLE:?} --no-daemon -q :app:assembleDebug
cp app/build/outputs/apk/debug/app-debug.apk $2

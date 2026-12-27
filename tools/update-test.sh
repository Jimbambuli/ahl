#!/bin/bash
# update-test.sh: the check for newer microG versions (Setup.java) against a local source on this machine, no network but the loopback.
# env: ANDROID_JAR (platforms/android-36/android.jar), ORG_JSON (a org.json jar: android.jar's is a stub), JAVA_HOME (JDK 17 or newer)
set -e
D=$(dirname $(readlink -f $0)); W=$(mktemp -d); trap 'rm -rf $W' EXIT
S=$D/../app/src; J=${JAVA_HOME:+$JAVA_HOME/bin/}
${J}javac -d $W -cp $ORG_JSON:$ANDROID_JAR $S/main/java/io/github/jimbambuli/ahl/settings/Setup.java $D/SetupUpdateTest.java
${J}java -cp $W:$ORG_JSON:$ANDROID_JAR io.github.jimbambuli.ahl.settings.SetupUpdateTest

#!/bin/bash
# update-test.sh: the limits of what an app gives to install (Installer.java) and the check for newer microG versions (Setup.java) against a local source on this machine, no network but the loopback.
# env: ANDROID_JAR (platforms/android-36/android.jar), ORG_JSON (a org.json jar: android.jar's is a stub), JAVA_HOME (JDK 17 or newer)
set -e
D=$(dirname $(readlink -f $0)); W=$(mktemp -d); trap 'rm -rf $W' EXIT
S=$D/../app/src; J=${JAVA_HOME:+$JAVA_HOME/bin/}
P=io/github/jimbambuli/ahl/settings
printf 'package io.github.jimbambuli.ahl.settings;\nfinal class Apps { static java.util.Set<String> libAbis(java.util.zip.ZipFile z) { return java.util.Set.of(); } }\n' > $W/Apps.java   # all Installer needs of it
${J}javac -d $W -cp $ORG_JSON:$ANDROID_JAR $S/main/java/$P/{Setup,Installer}.java $W/Apps.java $D/{SetupUpdateTest,InstallerTest}.java
for t in InstallerTest SetupUpdateTest; do ${J}java -cp $W:$ORG_JSON:$ANDROID_JAR io.github.jimbambuli.ahl.settings.$t; done

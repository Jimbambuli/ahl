#!/bin/bash
# build-test.sh: what the build (buildSrc/) takes from CONTRIBUTORS.md, which translations it refuses. env: JAVA_HOME (JDK 17 or newer)
set -e
D=$(dirname $(readlink -f $0)); W=$(mktemp -d); trap 'rm -rf $W' EXIT; J=${JAVA_HOME:+$JAVA_HOME/bin/}
${J}javac -encoding UTF-8 -d $W $D/../buildSrc/src/main/java/ahl/*.java $D/{Contributors,Placeholders}Test.java
${J}java -cp $W ContributorsTest $D/../CONTRIBUTORS.md
${J}java -cp $W PlaceholdersTest $D/../app/src/main/res $W

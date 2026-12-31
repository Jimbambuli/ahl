#!/bin/bash
# contributors-test.sh: what the build takes from CONTRIBUTORS.md and what ends it. env: JAVA_HOME (JDK 17 or newer)
set -e
D=$(dirname $(readlink -f $0)); W=$(mktemp -d); trap 'rm -rf $W' EXIT; J=${JAVA_HOME:+$JAVA_HOME/bin/}
${J}javac -encoding UTF-8 -d $W $D/../buildSrc/src/main/java/ahl/ContributorsFile.java $D/ContributorsTest.java
${J}java -cp $W ContributorsTest $D/../CONTRIBUTORS.md

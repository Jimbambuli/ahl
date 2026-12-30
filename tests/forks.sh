#!/bin/bash
# forks.sh: the end of a process a zygote forked is told to ActivityManager also when its report comes before the answer about its start (broker/src/ahl/Forks.java), with a JDK alone
set -e
R=$(cd "$(dirname "$0")/.." && pwd); W=$(mktemp -d); trap 'rm -rf --one-file-system "$W"' EXIT
javac --release 11 -nowarn -d "$W" "$R/broker/src/ahl/Forks.java" "$R/tests/forks/ForksTest.java"
java -cp "$W" ahl.ForksTest

#!/bin/bash
# redaction.sh [LOG...]: what the error report leaves out of a line and what it keeps (broker/src/ahl/Redaction.java), with a JDK alone; LOG: the lines of these files it changes
set -e
R=$(cd "$(dirname "$0")/.." && pwd); W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
javac --release 11 -nowarn -d "$W" "$R/broker/src/ahl/Redaction.java" "$R/tests/redaction/RedactionTest.java" 2>&1 | grep -v '^warning' || true
java -cp "$W" ahl.RedactionTest "$@"

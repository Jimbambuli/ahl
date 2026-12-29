#!/bin/bash
# cells.sh: whose the parts of a window are where other windows' layers lie over it (composer3/Cells.h), against the plain way of finding it, and its time
# with many layers. Needs a C++20 compiler (CXX), no AOSP; some seconds. rc 1 if a check fails.
set -e
T=$(mktemp -d); trap 'rm -rf $T' EXIT
${CXX:-c++} -std=c++20 -O2 -Wall -Wextra -Wconversion -Werror -o $T/cells "$(dirname "$0")/cells.cpp"
$T/cells

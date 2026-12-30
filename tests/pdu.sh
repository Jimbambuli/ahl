#!/bin/bash
# pdu.sh: the radio HAL's SMS PDUs (hal/radio/Pdu.cpp), also malformed ones of an app. Needs a C++20 compiler (CXX), no AOSP; some seconds. rc 1 if a check fails.
set -e
T=$(mktemp -d); trap 'rm -rf $T' EXIT
cd "$(dirname "$0")"
${CXX:-c++} -std=c++20 -O1 -Wall -Wextra -Werror -D_GLIBCXX_ASSERTIONS -o $T/pdu pdu.cpp ../aosp/vendor/ahl/hal/radio/Pdu.cpp
$T/pdu

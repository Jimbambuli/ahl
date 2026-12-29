#!/bin/bash
# vaapi.sh: the Codec2 HAL's side of the VA-API helper (hal/codec2/Vaapi.cpp) with a helper that stops answering. Needs a C++20 compiler (CXX), no AOSP and
# no GPU; 20 s, its longest limit. rc 1 if a check fails.
set -e
H=$(cd "$(dirname "$0")/.." && pwd -P); T=$(mktemp -d); trap 'rm -rf $T' EXIT
mkdir $T/log; printf '#include <cstdio>\n#define ALOGE(f, ...) fprintf(stderr, "     log: " f "\\n" __VA_OPT__(,) __VA_ARGS__)\n#define ALOGI ALOGE\n' > $T/log/log.h
${CXX:-c++} -std=c++20 -O1 -Wall -Wextra -o $T/vaapi -I $T -I $H/aosp/vendor/ahl/hal/codec2 $H/tests/vaapi.cpp $H/aosp/vendor/ahl/hal/codec2/Vaapi.cpp -pthread
$T/vaapi

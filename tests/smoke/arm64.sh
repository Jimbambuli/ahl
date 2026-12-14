#!/bin/bash
# Smoke test "arm64": arm64 code of apps on the device world, through its native bridge (Berberis with Digitalis' arm64
# guest, ro.dalvik.vm.native.bridge; AHL 8.3 §13 step 8), in a desktop session of the test's own (world.sh):
#  - hello installed with --abi arm64-v8a, as PackageManagerService installs an app of that ABI: its JNI library from its
#    native library directory lib/arm64, and Vulkan from arm64 code on a SurfaceView (the bridge's proxy of libvulkan, Venus);
#  - nbtest (tests/apps/nbtest) installed as x86_64 and as arm64-v8a: JNI in both directions with arguments on the stack
#    and a native thread that attaches itself, thread-local storage (the library's own, pthread keys, bionic's buffers of
#    basename and dirname), signals (to itself, to another thread, blocked, a timer's, a fault recovered from on an alternate
#    stack), direct system calls, and code written at run time, run, changed and run again, each on the main thread and on a
#    Java thread: the same lines from both;
#  - a native app (nattest: android.app.NativeActivity with the NDK's glue, no Java code) as x86_64 and as arm64 code:
#    android_main with its data directory and asset, an EGL window on its surface, 120 frames by the choreographer, a
#    pointer and a key from its input queue (resize, rest and hidden: part native, open);
#  - refused alike: a system call AOSP's seccomp filter of apps does not allow (swapoff, a direct call) ends the process with
#    SIGSYS, from arm64 code as from x86_64 code (the filter is the process', the translated call is one of the process);
#  - no 32-bit ARM: an APK with armeabi-v7a code only is not installed (INSTALL_FAILED_NO_MATCHING_ABIS).
# Isolated processes with arm64 code: part iso (its run arm64).
# usage: arm64.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.hello; N=io.github.jimbambuli.ahl.nbtest; NT=io.github.jimbambuli.ahl.nattest
world_start
inst() { local abi=$1 a; shift; for a; do sh package install --abi $abi -S $(stat -c %s $a) < $a; done > $O/install-$abi-$(basename $1 .apk).txt 2>&1; }
. $(dirname $(readlink -f $0))/arm64check.sh || exit 1   # arm64_nb, arm64_nb_check, lwait
arm64_nb $B
k=0
for abi in x86_64 arm64-v8a; do
  inst $abi $B/nattest.apk; k=$((k + 1))
  start nat-$abi $NT/android.app.NativeActivity; lwait 'nattest *: NAT frames 120' $k 60
  read wx wy < <(winpos $NT); sh input tap $(( ${wx:-0} + 100 )) $(( ${wy:-0} + 160 )) >> $O/drive.txt 2>&1; lwait 'nattest *: NAT motion action 1 ' $k 10
  key 29; lwait 'nattest *: NAT key up code 29' $k 10
  sh activity force-stop $NT >> $O/drive.txt 2>&1; sh package uninstall $NT >> $O/drive.txt 2>&1
done
sh package install -S $(stat -c %s $B/st_arm.apk) < $B/st_arm.apk > $O/install-arm.txt 2>&1
inst arm64-v8a $B/hello.apk
start hello $P/.Main
waitfor 'HELLO onResume' 30
tap Button#4 "$P/"; waitfor 'HELLO vulkan ' 60
world_stop
{ applog $P; grep -a "HELLO " $L; } > $O/app.log
arm64_nb_check
grep -a 'nattest *: NAT ' $L | sed 's/.*nattest *: \(NAT .*\)/\1/' | awk -v o=$O '/^NAT start / {k++} {print > (o "/nat-" (k == 1 ? "x86_64" : "arm64-v8a") ".txt")}'
for abi in x86_64:x86_64 arm64-v8a:arm64; do f=$O/nat-${abi%:*}.txt; touch $f
  chk "a native app (NativeActivity) as ${abi#*:} code: android_main with its data directory and asset, an EGL window, 120 frames, a pointer and a key from its input queue" \
    "grep -q '^Success' $O/install-${abi%:*}-nattest.txt && grep -qE '^NAT start ${abi#*:} sdk [0-9]+ data writable asset asset of the native app vm ok' $f && grep -qE '^NAT window [0-9]+x[0-9]+ egl ok' $f && grep -q '^NAT frames 120' $f && grep -qE '^NAT motion action 0 .* pointers 1 ' $f && grep -q '^NAT key up code 29' $f"
done
chk "no 32-bit ARM: an APK with armeabi-v7a code only is not installed" "grep -q 'INSTALL_FAILED_NO_MATCHING_ABIS' $O/install-arm.txt"
chk "hello installed with --abi arm64-v8a and started: its arm64 JNI library from its native library directory" \
  "grep -q '^Success' $O/install-arm64-v8a-hello.txt && grep -q '^Status: ok' $O/start-hello.txt && grep -qE 'HELLO native arm64 via snprintf add 42 dir /data/app/.*/lib/arm64' $O/app.log"
chk "Vulkan from arm64 code on a SurfaceView: 30 frames ($(grep -ao 'HELLO vulkan .*' $O/app.log | head -1))" "grep -qE 'HELLO vulkan .* 30 frames' $O/app.log"
# the processes whose native code is x86_64 (by their own lines) have no line of the translator's start
chk "the native bridge starts in the arm64 processes only" "grep -aq 'berberis: Initialized Berberis' $L && grep -a 'System.err: NB abi \|nattest *: NAT start \|berberis: Initialized Berberis' $L | awk '/NB abi x86_64|NAT start x86_64/ {x[\$3] = 1} /Initialized Berberis/ {b[\$3] = 1} END {for (p in x) if (p in b) exit 1}'"
world_end

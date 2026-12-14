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
#  - refused alike: a system call AOSP's seccomp filter of apps does not allow (swapoff, a direct call) ends the process with
#    SIGSYS, from arm64 code as from x86_64 code (the filter is the process', the translated call is one of the process);
#  - no 32-bit ARM: an APK with armeabi-v7a code only is not installed (INSTALL_FAILED_NO_MATCHING_ABIS).
# Isolated processes with arm64 code: part iso (its run arm64).
# usage: arm64.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
H=io.github.jimbambuli.ahl.hello; N=io.github.jimbambuli.ahl.nbtest
world_start
inst() { local abi=$1 a; shift; for a; do sh package install --abi $abi -S $(stat -c %s $a) < $a; done > $O/install-$abi-$(basename $1 .apk).txt 2>&1; }
exitinfo() { dumpsys activity exit-info $N > $O/exit-$1.txt 2>&1; }
# nbwait K S: nbtest's K-th "NB done" in the world's logcat (each of its processes writes one), within S seconds
nbwait() { for i in $(seq $(( $2 * 10 ))); do [ $(grep -ac 'System.err: NB done' $L) -ge $1 ] && return 0; sleep 0.1; done; return 1; }
n=0
for abi in x86_64 arm64-v8a; do
  inst $abi $B/nbtest.apk
  n=$((n + 1)); start nb-$abi $N/.Main; nbwait $n 90
  # the process that makes the forbidden call: a new one (it ends before a first frame: not -W)
  sh activity force-stop $N >> $O/drive.txt 2>&1
  sh activity start-activity -n $N/.Main --ez forbidden true > $O/start-forbidden-$abi.txt 2>&1
  n=$((n + 1)); nbwait $n 60
  for i in $(seq 100); do exitinfo $abi; grep -q 'status=31' $O/exit-$abi.txt && break; sleep 0.2; done
  sh package uninstall $N >> $O/drive.txt 2>&1
done
sh package install -S $(stat -c %s $B/st_arm.apk) < $B/st_arm.apk > $O/install-arm.txt 2>&1
inst arm64-v8a $B/hello.apk
start hello $H/.Main
waitfor 'HELLO onResume' 30
tap Button#4 "$H/"; waitfor 'HELLO vulkan ' 60
world_stop
{ applog $H; grep -a "HELLO " $L; } > $O/app.log
# nbtest's lines by process, in the order of the runs: x86_64's checks, x86_64's forbidden call, then arm64's two
grep -a 'System.err: NB ' $L | sed 's/.*System.err: \(NB .*\)/\1/' | awk -v o=$O 'BEGIN {split("x86_64 x86_64-forbidden arm64-v8a arm64-v8a-forbidden", f, " "); k = 1}
  {print > (o "/nb-" f[k] ".txt")} /^NB done/ {k++}'
for abi in x86_64 arm64-v8a; do touch $O/nb-$abi.txt $O/nb-$abi-forbidden.txt; grep -vE '^NB (abi|done)' $O/nb-$abi.txt > $O/nb-$abi-checks.txt; done
chk "nbtest as x86_64 code: every check ok (jni, mixed, tls, signals, syscalls, code; main thread and a Java thread)" \
  "grep -q '^NB abi x86_64 dir /data/app/.*/lib/x86_64' $O/nb-x86_64.txt && [ \$(grep -cE '^NB (jni|tls|signals|syscalls|code) (main|thread) ok ' $O/nb-x86_64-checks.txt) = 10 ] && [ \$(grep -c '^NB mixed ' $O/nb-x86_64-checks.txt) = 2 ] && ! grep -q FAIL $O/nb-x86_64.txt"
chk "nbtest as arm64 code (installed --abi arm64-v8a, its library from lib/arm64): the same lines" \
  "grep -q '^Success' $O/install-arm64-v8a-nbtest.txt && grep -q '^NB abi arm64 dir /data/app/.*/lib/arm64' $O/nb-arm64-v8a.txt && [ -s $O/nb-arm64-v8a-checks.txt ] && cmp -s $O/nb-x86_64-checks.txt $O/nb-arm64-v8a-checks.txt"
chk "a system call AOSP's seccomp filter of apps does not allow ends the process with SIGSYS, from x86_64 code" \
  "grep -q 'status=31' $O/exit-x86_64.txt && grep -q '^NB abi x86_64 ' $O/nb-x86_64-forbidden.txt && ! grep -aq 'NB forbidden returned' $L"
chk "... and from arm64 code alike" "grep -q 'status=31' $O/exit-arm64-v8a.txt && grep -q '^NB abi arm64 ' $O/nb-arm64-v8a-forbidden.txt && ! grep -aq 'NB forbidden returned' $L"
chk "no 32-bit ARM: an APK with armeabi-v7a code only is not installed" "grep -q 'INSTALL_FAILED_NO_MATCHING_ABIS' $O/install-arm.txt"
chk "hello installed with --abi arm64-v8a and started: its arm64 JNI library from its native library directory" \
  "grep -q '^Success' $O/install-arm64-v8a-hello.txt && grep -q '^Status: ok' $O/start-hello.txt && grep -qE 'HELLO native arm64 via snprintf add 42 dir /data/app/.*/lib/arm64' $O/app.log"
chk "Vulkan from arm64 code on a SurfaceView: 30 frames ($(grep -ao 'HELLO vulkan .*' $O/app.log | head -1))" "grep -qE 'HELLO vulkan .* 30 frames' $O/app.log"
chk "the native bridge starts in the arm64 processes only" "grep -aq 'Initialized Berberis' $L && [ \$(grep -ac 'Initialized Berberis' $L) -le 4 ]"
world_end

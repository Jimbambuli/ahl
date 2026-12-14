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
H=io.github.jimbambuli.ahl.hello; N=io.github.jimbambuli.ahl.nbtest; NT=io.github.jimbambuli.ahl.nattest
world_start
inst() { local abi=$1 a; shift; for a; do sh package install --abi $abi -S $(stat -c %s $a) < $a; done > $O/install-$abi-$(basename $1 .apk).txt 2>&1; }
exitinfo() { dumpsys activity exit-info $N > $O/exit-$1.txt 2>&1; }
# lwait REGEX K S: the K-th line matching in the world's logcat, within S seconds (nbtest and nattest run once per ABI)
lwait() { for i in $(seq $(( $3 * 10 ))); do [ $(grep -acE "$1" $L) -ge $2 ] && return 0; sleep 0.1; done; return 1; }
for abi in x86_64 arm64-v8a; do
  inst $abi $B/nbtest.apk; c=$(grep -ac 'System.err: NB done' $L)
  start nb-$abi $N/.Main; lwait 'System.err: NB done' $((c + 1)) 90
  # the process that makes the forbidden call: a new one (it ends before a first frame: not -W). The world's exit record of
  # it, then the app stopped (ActivityManagerService starts a crashed top activity again)
  sh activity force-stop $N >> $O/drive.txt 2>&1
  sh activity start-activity -n $N/.Main --ez forbidden true > $O/start-forbidden-$abi.txt 2>&1
  for i in $(seq 40); do exitinfo $abi; grep -q 'status=31' $O/exit-$abi.txt && break; sleep 0.2; done
  sh activity force-stop $N >> $O/drive.txt 2>&1; sh package uninstall $N >> $O/drive.txt 2>&1
done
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
start hello $H/.Main
waitfor 'HELLO onResume' 30
tap Button#4 "$H/"; waitfor 'HELLO vulkan ' 60
world_stop
{ applog $H; grep -a "HELLO " $L; } > $O/app.log
# nbtest's lines of the first process of each ABI (the checks; its later processes make the forbidden call), without the ABI's own
for abi in x86_64:x86_64 arm64-v8a:arm64; do
  grep -a 'System.err: NB ' $L | awk -v a="NB abi ${abi#*:} " '!p && index($0, a) {p = $3} p && $3 == p' | sed 's/.*System.err: \(NB .*\)/\1/' > $O/nb-${abi%:*}.txt
  grep -vE '^NB (abi|done)' $O/nb-${abi%:*}.txt > $O/nb-${abi%:*}-checks.txt
done
chk "nbtest as x86_64 code: every check ok (jni, mixed, tls, signals, syscalls, code; main thread and a Java thread)" \
  "grep -q '^NB abi x86_64 dir /data/app/.*/lib/x86_64' $O/nb-x86_64.txt && [ \$(grep -cE '^NB (jni|tls|signals|syscalls|code) (main|thread) ok ' $O/nb-x86_64-checks.txt) = 10 ] && [ \$(grep -c '^NB mixed ' $O/nb-x86_64-checks.txt) = 2 ] && ! grep -q FAIL $O/nb-x86_64.txt"
chk "nbtest as arm64 code (installed --abi arm64-v8a, its library from lib/arm64): the same lines" \
  "grep -q '^Success' $O/install-arm64-v8a-nbtest.txt && grep -q '^NB abi arm64 dir /data/app/.*/lib/arm64' $O/nb-arm64-v8a.txt && [ -s $O/nb-arm64-v8a-checks.txt ] && cmp -s $O/nb-x86_64-checks.txt $O/nb-arm64-v8a-checks.txt"
# sigsys ARCH: a process of nbtest with code of ARCH was ended by the seccomp filter (the cause in its crash dump: the
# process' own call, swapoff, x86_64's 168)
sigsys() { grep -a 'System.err: NB abi \|DEBUG *: Cause: seccomp prevented call' $L | awk -v a="NB abi $1 " 'index($0, a) {p[$3] = 1} /disallowed x86_64 system call 168/ && p[$3] {f = 1} END {exit !f}'; }
chk "a system call AOSP's seccomp filter of apps does not allow ends the process with SIGSYS, from x86_64 code" \
  "grep -q 'reason=2 (SIGNALED) .*status=31' $O/exit-x86_64.txt && sigsys x86_64 && ! grep -aq 'NB forbidden returned' $L"
chk "... and from arm64 code alike" "grep -q 'reason=2 (SIGNALED) .*status=31' $O/exit-arm64-v8a.txt && sigsys arm64"
grep -a 'nattest *: NAT ' $L | sed 's/.*nattest *: \(NAT .*\)/\1/' | awk -v o=$O '/^NAT start / {k++} {print > (o "/nat-" (k == 1 ? "x86_64" : "arm64-v8a") ".txt")}'
for abi in x86_64:x86_64 arm64-v8a:arm64; do f=$O/nat-${abi%:*}.txt; touch $f
  chk "a native app (NativeActivity) as ${abi#*:} code: android_main with its data directory and asset, an EGL window, 120 frames, a pointer and a key from its input queue" \
    "grep -q '^Success' $O/install-${abi%:*}-nattest.txt && grep -qE '^NAT start ${abi#*:} sdk [0-9]+ data writable asset asset of the native app vm ok' $f && grep -qE '^NAT window [0-9]+x[0-9]+ egl ok' $f && grep -q '^NAT frames 120' $f && grep -qE '^NAT motion action 0 .* pointers 1 ' $f && grep -q '^NAT key up code 29' $f"
done
chk "no 32-bit ARM: an APK with armeabi-v7a code only is not installed" "grep -q 'INSTALL_FAILED_NO_MATCHING_ABIS' $O/install-arm.txt"
chk "hello installed with --abi arm64-v8a and started: its arm64 JNI library from its native library directory" \
  "grep -q '^Success' $O/install-arm64-v8a-hello.txt && grep -q '^Status: ok' $O/start-hello.txt && grep -qE 'HELLO native arm64 via snprintf add 42 dir /data/app/.*/lib/arm64' $O/app.log"
chk "Vulkan from arm64 code on a SurfaceView: 30 frames ($(grep -ao 'HELLO vulkan .*' $O/app.log | head -1))" "grep -qE 'HELLO vulkan .* 30 frames' $O/app.log"
chk "the native bridge starts in the arm64 processes only" "grep -aq 'Initialized Berberis' $L && [ \$(grep -ac 'Initialized Berberis' $L) -le 4 ]"
world_end

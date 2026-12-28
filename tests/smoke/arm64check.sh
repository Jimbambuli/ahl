# arm64check.sh (sourced by arm64.sh): nbtest (tests/apps/nbtest) as x86_64 and arm64 code on a running world, and the checks of its lines.
# The caller has sh, B (broker dir), O (output dir), L (world logcat) and chk. lwait REGEX K S: the K-th matching logcat line within S seconds
lwait() { for i in $(seq $(( $3 * 10 ))); do [ $(grep -acE "$1" $L) -ge $2 ] && return 0; sleep 0.1; done; return 1; }
# sigsys ARCH: a process of nbtest with ARCH code was ended by the seccomp filter (cause in its crash dump: swapoff, x86_64's 168). crash_dump writes the dump: "pid: N" is the process as the app's own log lines name it (4th field)
sigsys() { grep -aE 'System.err: NB abi |DEBUG *: (pid: |Cause: seccomp prevented call)' $L | awk -v a="NB abi $1 " '/NB abi / {p[$4] = index($0, a) > 0} /: pid: / {n = $0; sub(/.*: pid: /, "", n); d[$3] = p[n + 0]} /disallowed x86_64 system call 168/ && d[$3] {f = 1} END {exit !f}'; }
# arm64_nb APKDIR: nbtest installed per ABI and started, then a new process that makes a syscall the app filter forbids; the world's exit record and the app stopped (AMS restarts a crashed top activity)
arm64_nb() {
  local N=io.github.jimbambuli.ahl.nbtest abi c i
  for abi in x86_64 arm64-v8a; do
    sh package install --abi $abi -S $(stat -c %s $1/nbtest.apk) < $1/nbtest.apk > $O/install-$abi-nbtest.txt 2>&1
    c=$(grep -ac 'System.err: NB done' $L)
    sh activity start-activity -W -n $N/.Main > $O/start-nb-$abi.txt 2>&1; lwait 'System.err: NB done' $((c + 1)) 90
    sh activity force-stop $N >> $O/drive.txt 2>&1
    sh activity start-activity -n $N/.Main --ez forbidden true > $O/start-forbidden-$abi.txt 2>&1   # it ends before a first frame: not -W
    for i in $(seq 100); do sigsys ${abi%-v8a} && break; sleep 0.2; done; sleep 1   # its crash dump, then the world's record
    timeout 60 $T/own/bin/ahl sandbox am cmd dumpsys activity exit-info $N > $O/exit-$abi.txt 2>&1
    sh activity force-stop $N >> $O/drive.txt 2>&1; sh package uninstall $N >> $O/drive.txt 2>&1
  done
}

arm64_nb_check() {
  local abi rec="grep -q 'reason=5 (APP CRASH(NATIVE)) .*status=31' $O/exit-"   # crash_dump tells ActivityManagerService, as on a device
  for abi in x86_64:x86_64 arm64-v8a:arm64; do
    grep -a 'System.err: NB ' $L | awk -v a="NB abi ${abi#*:} " '!p && index($0, a) {p = $3} p && $3 == p' | sed 's/.*System.err: \(NB .*\)/\1/' > $O/nb-${abi%:*}.txt
    grep -vE "^NB (abi|ids|node|done)" $O/nb-${abi%:*}.txt > $O/nb-${abi%:*}-checks.txt
  done
  # the window has its task's size from its first frame (frameworks/native the-windows-a-host-shows-tasks-in), else the desktop resizes the task and a relaunch runs the checks twice in one process
  chk "nbtest's activity is not made again at its start (no relaunch: its window keeps its task's size)" \
    "! grep -aqE '\\[(30019|30020)\\] : \\[[0-9]+,[0-9]+,[0-9]+,io.github.jimbambuli.ahl.nbtest/' $L"
  chk "nbtest as x86_64 code: every check ok (jni, mixed, tls, signals, syscalls, code; main thread and a Java thread)" \
    "grep -q '^NB abi x86_64 dir /data/app/.*/lib/x86_64' $O/nb-x86_64.txt && [ \$(grep -cE '^NB (jni|tls|signals|syscalls|code) (main|thread) ok ' $O/nb-x86_64-checks.txt) = 10 ] && [ \$(grep -c '^NB mixed ' $O/nb-x86_64-checks.txt) = 2 ] && ! grep -q FAIL $O/nb-x86_64.txt"
  chk "nbtest as arm64 code (installed --abi arm64-v8a, its library from lib/arm64): the same lines" \
    "grep -q '^Success' $O/install-arm64-v8a-nbtest.txt && grep -q '^NB abi arm64 dir /data/app/.*/lib/arm64' $O/nb-arm64-v8a.txt && [ -s $O/nb-arm64-v8a-checks.txt ] && cmp -s $O/nb-x86_64-checks.txt $O/nb-arm64-v8a-checks.txt"
  chk "a system call AOSP's seccomp filter of apps does not allow ends the process with SIGSYS, from x86_64 code" \
    "grep -q 'reason=.* status=31' $O/exit-x86_64.txt && sigsys x86_64 && ! grep -aq 'NB forbidden returned' $L"
  chk "... and from arm64 code alike" "grep -q 'reason=.* status=31' $O/exit-arm64-v8a.txt && sigsys arm64"
  chk "... each told to ActivityManager as a native crash" "${rec}x86_64.txt && ${rec}arm64-v8a.txt"
  # getuid()/geteuid() are the Android uid from x86_64 code (libahl_d_appzygote) and arm64 code (the translator answers with the host libc: frameworks/libs/binary_translation kernel-api-take-ids-and-the-working-directory-of-a-guest) and in a program the app runs; the sandbox maps the uid
  for abi in x86_64:x86_64 arm64-v8a:arm64; do
    chk "${abi#*:} code's getuid() and geteuid() are the Android uid, and a program it runs reports it ($(sed -n 's/^NB ids //p' $O/nb-${abi%:*}.txt))" \
      "grep -qE '^NB ids java ([0-9]+) libc \\1 \\1 \\1 \\1 call [0-9]+ exec ${abi#*:} uid \\1 gid \\1\$' $O/nb-${abi%:*}.txt"
  done
  chk "the working directory in the app's directory of the shared storage has the device's path (getcwd), from x86_64 and from arm64 code" \
    "[ \$(cat $O/nb-x86_64.txt $O/nb-arm64-v8a.txt | grep -cE '^NB cwd ok /storage/emulated/0/Android/data/io.github.jimbambuli.ahl.nbtest/files small 34 none 14\$') = 2 ]"
  chk "the app's own directory in the shared storage is a directory for lstat of x86_64 code (of arm64 code: $(sed -n 's/^NB node //p' $O/nb-arm64-v8a.txt))" "grep -qx 'NB node dir' $O/nb-x86_64.txt"
  # a program of the app's native library directory run by execve/Runtime.exec: arm64 ones through the bridge's runner as binfmt_misc does on a device; a file without execute right and an ELF of an unknown machine are refused as the kernel refuses them
  chk "a program the app runs (execve, Runtime.exec), as x86_64 and as arm64 code: its arguments, environment and exit status; EACCES and ENOEXEC kept" \
    "[ \$(grep -cE '^NB exec (native|java) ok run ' $O/nb-x86_64-checks.txt) = 2 ] && [ \$(grep -cE '^NB exec (native|java) ok run ' $O/nb-arm64-v8a-checks.txt) = 2 ]"
  # negative: the program reaches what the app reaches, no more (tests/apps/nbtest/jni/reach.h)
  chk "a program the app runs reaches nothing the app does not, as x86_64 and as arm64 code ($(sed -n 's/^NB reach //p' $O/nb-arm64-v8a.txt))" \
    "grep -q '^NB reach same ' $O/nb-x86_64.txt && grep -q '^NB reach same ' $O/nb-arm64-v8a.txt"
}

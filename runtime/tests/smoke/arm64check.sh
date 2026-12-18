# arm64check.sh (sourced by tests/smoke/arm64.sh and flatpak/devcase-in.sh, devcase.sh, case arm64): nbtest (tests/apps/nbtest)
# on a running world as x86_64 and as arm64 code, and the checks of its lines. The caller has sh (the shell's cmd), B (the
# tree's broker directory), O (the output directory), L (the world's logcat file) and, for the checks, chk.
# lwait REGEX K S: the K-th line matching in the world's logcat, within S seconds
lwait() { for i in $(seq $(( $3 * 10 ))); do [ $(grep -acE "$1" $L) -ge $2 ] && return 0; sleep 0.1; done; return 1; }
# sigsys ARCH: a process of nbtest with code of ARCH was ended by the seccomp filter (the cause in its crash dump: the
# process' own call, swapoff, x86_64's 168)
sigsys() { grep -a 'System.err: NB abi \|DEBUG *: Cause: seccomp prevented call' $L | awk -v a="NB abi $1 " 'index($0, a) {p[$3] = 1} /disallowed x86_64 system call 168/ && p[$3] {f = 1} END {exit !f}'; }
# arm64_nb APKDIR: nbtest installed with each ABI and started: its checks' lines; then a new process of it that makes a
# system call the seccomp filter of apps does not allow, the world's exit record of it (exit-ABI.txt), and the app stopped
# (ActivityManagerService starts a crashed top activity again)
arm64_nb() {
  local N=io.github.jimbambuli.ahl.nbtest abi c i
  for abi in x86_64 arm64-v8a; do
    sh package install --abi $abi -S $(stat -c %s $1/nbtest.apk) < $1/nbtest.apk > $O/install-$abi-nbtest.txt 2>&1
    c=$(grep -ac 'System.err: NB done' $L)
    sh activity start-activity -W -n $N/.Main > $O/start-nb-$abi.txt 2>&1; lwait 'System.err: NB done' $((c + 1)) 90
    sh activity force-stop $N >> $O/drive.txt 2>&1
    sh activity start-activity -n $N/.Main --ez forbidden true > $O/start-forbidden-$abi.txt 2>&1   # it ends before a first frame: not -W
    for i in $(seq 100); do sigsys ${abi%-v8a} && break; sleep 0.2; done; sleep 1   # its crash dump, then the world's record
    timeout 60 bash $B/box.sh am cmd dumpsys activity exit-info $N > $O/exit-$abi.txt 2>&1
    sh activity force-stop $N >> $O/drive.txt 2>&1; sh package uninstall $N >> $O/drive.txt 2>&1
  done
}
# arm64_nb_check [norecord]: norecord (the Flatpak's case): without the world's exit record of the ended process (reason
# SIGNALED, status 31)
arm64_nb_check() {
  local abi rec="grep -q 'reason=2 (SIGNALED) .*status=31' $O/exit-"; [ "$1" = norecord ] && rec=": "
  # nbtest's lines of the first process of each ABI (the checks; its later processes make the forbidden call), without the ABI's own
  for abi in x86_64:x86_64 arm64-v8a:arm64; do
    grep -a 'System.err: NB ' $L | awk -v a="NB abi ${abi#*:} " '!p && index($0, a) {p = $3} p && $3 == p' | sed 's/.*System.err: \(NB .*\)/\1/' > $O/nb-${abi%:*}.txt
    grep -vE "^NB (abi|ids|done)" $O/nb-${abi%:*}.txt > $O/nb-${abi%:*}-checks.txt
  done
  # its window has its task's size from its first frame (the bridge takes the task's bounds from SurfaceFlinger,
  # frameworks-native-0045): the desktop does not resize the task at its start, Android does not make the activity again
  # (a relaunch runs the checks a second time in the same process)
  chk "nbtest's activity is not made again at its start (no relaunch: its window keeps its task's size)" \
    "! grep -aqE '\\[(30019|30020)\\] : \\[[0-9]+,[0-9]+,[0-9]+,io.github.jimbambuli.ahl.nbtest/' $L"
  chk "nbtest as x86_64 code: every check ok (jni, mixed, tls, signals, syscalls, code; main thread and a Java thread)" \
    "grep -q '^NB abi x86_64 dir /data/app/.*/lib/x86_64' $O/nb-x86_64.txt && [ \$(grep -cE '^NB (jni|tls|signals|syscalls|code) (main|thread) ok ' $O/nb-x86_64-checks.txt) = 10 ] && [ \$(grep -c '^NB mixed ' $O/nb-x86_64-checks.txt) = 2 ] && ! grep -q FAIL $O/nb-x86_64.txt"
  chk "nbtest as arm64 code (installed --abi arm64-v8a, its library from lib/arm64): the same lines" \
    "grep -q '^Success' $O/install-arm64-v8a-nbtest.txt && grep -q '^NB abi arm64 dir /data/app/.*/lib/arm64' $O/nb-arm64-v8a.txt && [ -s $O/nb-arm64-v8a-checks.txt ] && cmp -s $O/nb-x86_64-checks.txt $O/nb-arm64-v8a-checks.txt"
  chk "a system call AOSP's seccomp filter of apps does not allow ends the process with SIGSYS, from x86_64 code" \
    "${rec}x86_64.txt && sigsys x86_64 && ! grep -aq 'NB forbidden returned' $L"
  chk "... and from arm64 code alike" "${rec}arm64-v8a.txt && sigsys arm64"
  # the Android uid (AHL 8.3 §5: libc's answer, for compatibility): getuid() and geteuid() are Process.myUid(), from x86_64
  # code (libahl_d_appzygote in front of the host's libc) and from arm64 code (the guest's libc makes the system call, which
  # the translator answers with the host libc's function: frameworks-libs-binary_translation-0001), and in a program the app
  # runs (in a Flatpak libahl_d_appzygote hands the zygote's views on to it in its environment). The same natively, where
  # the sandbox maps the uid, and in a Flatpak, where the portal maps none. Recorded with them: the direct system call's answer
  for abi in x86_64:x86_64 arm64-v8a:arm64; do
    chk "${abi#*:} code's getuid() and geteuid() are the Android uid, and a program it runs reports it ($(sed -n 's/^NB ids //p' $O/nb-${abi%:*}.txt))" \
      "grep -qE '^NB ids java ([0-9]+) libc \\1 \\1 \\1 \\1 call [0-9]+ exec ${abi#*:} uid \\1 gid \\1\$' $O/nb-${abi%:*}.txt"
  done
  # a program of the app's native library directory, run by execve from the app's native code and by Runtime.exec: an arm64
  # one through the bridge's program runner, as the kernel of a device runs it (binfmt_misc; libahl_d_appzygote applies the
  # world's entries; in a portal sub-sandbox the runner and the guest's linker know the program by its device path,
  # libahl_d_appzygote's view of the app's code); a file without the right to execute and an ELF file of an unknown machine
  # are refused as the kernel refuses them (the lines are among those compared above)
  chk "a program the app runs (execve, Runtime.exec), as x86_64 and as arm64 code: its arguments, environment and exit status; EACCES and ENOEXEC kept" \
    "[ \$(grep -cE '^NB exec (native|java) ok run ' $O/nb-x86_64-checks.txt) = 2 ] && [ \$(grep -cE '^NB exec (native|java) ok run ' $O/nb-arm64-v8a-checks.txt) = 2 ]"
  # negative: the program is in the app's sandbox and reaches what the app reaches, no more (another app's data, the
  # system's, the sandbox' first process: the same answers in both; tests/apps/nbtest/jni/reach.h)
  chk "a program the app runs reaches nothing the app does not, as x86_64 and as arm64 code ($(sed -n 's/^NB reach //p' $O/nb-arm64-v8a.txt))" \
    "grep -q '^NB reach same ' $O/nb-x86_64.txt && grep -q '^NB reach same ' $O/nb-arm64-v8a.txt"
}

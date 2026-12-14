# arm64check.sh (sourced by tests/smoke/arm64.sh and flatpak/devcase-in.sh, devcase.sh, case arm64): nbtest (tests/apps/nbtest)
# on a running world as x86_64 and as arm64 code, and the checks of its lines. The caller has sh (the shell's cmd), B (the
# tree's broker directory), O (the output directory), L (the world's logcat file) and, for the checks, chk.
# lwait REGEX K S: the K-th line matching in the world's logcat, within S seconds
lwait() { for i in $(seq $(( $3 * 10 ))); do [ $(grep -acE "$1" $L) -ge $2 ] && return 0; sleep 0.1; done; return 1; }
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
    for i in $(seq 40); do timeout 60 bash $B/box.sh am cmd dumpsys activity exit-info $N > $O/exit-$abi.txt 2>&1; grep -q 'status=31' $O/exit-$abi.txt && break; sleep 0.2; done
    sh activity force-stop $N >> $O/drive.txt 2>&1; sh package uninstall $N >> $O/drive.txt 2>&1
  done
}
# sigsys ARCH: a process of nbtest with code of ARCH was ended by the seccomp filter (the cause in its crash dump: the
# process' own call, swapoff, x86_64's 168)
sigsys() { grep -a 'System.err: NB abi \|DEBUG *: Cause: seccomp prevented call' $L | awk -v a="NB abi $1 " 'index($0, a) {p[$3] = 1} /disallowed x86_64 system call 168/ && p[$3] {f = 1} END {exit !f}'; }
arm64_nb_check() {
  local abi
  # nbtest's lines of the first process of each ABI (the checks; its later processes make the forbidden call), without the ABI's own
  for abi in x86_64:x86_64 arm64-v8a:arm64; do
    grep -a 'System.err: NB ' $L | awk -v a="NB abi ${abi#*:} " '!p && index($0, a) {p = $3} p && $3 == p' | sed 's/.*System.err: \(NB .*\)/\1/' > $O/nb-${abi%:*}.txt
    grep -vE '^NB (abi|done)' $O/nb-${abi%:*}.txt > $O/nb-${abi%:*}-checks.txt
  done
  chk "nbtest as x86_64 code: every check ok (jni, mixed, tls, signals, syscalls, code; main thread and a Java thread)" \
    "grep -q '^NB abi x86_64 dir /data/app/.*/lib/x86_64' $O/nb-x86_64.txt && [ \$(grep -cE '^NB (jni|tls|signals|syscalls|code) (main|thread) ok ' $O/nb-x86_64-checks.txt) = 10 ] && [ \$(grep -c '^NB mixed ' $O/nb-x86_64-checks.txt) = 2 ] && ! grep -q FAIL $O/nb-x86_64.txt"
  chk "nbtest as arm64 code (installed --abi arm64-v8a, its library from lib/arm64): the same lines" \
    "grep -q '^Success' $O/install-arm64-v8a-nbtest.txt && grep -q '^NB abi arm64 dir /data/app/.*/lib/arm64' $O/nb-arm64-v8a.txt && [ -s $O/nb-arm64-v8a-checks.txt ] && cmp -s $O/nb-x86_64-checks.txt $O/nb-arm64-v8a-checks.txt"
  chk "a system call AOSP's seccomp filter of apps does not allow ends the process with SIGSYS, from x86_64 code" \
    "grep -q 'reason=2 (SIGNALED) .*status=31' $O/exit-x86_64.txt && sigsys x86_64 && ! grep -aq 'NB forbidden returned' $L"
  chk "... and from arm64 code alike" "grep -q 'reason=2 (SIGNALED) .*status=31' $O/exit-arm64-v8a.txt && sigsys arm64"
}

#!/bin/bash
# Smoke test "env": what an app without any permission sees of its process (tests/apps/envtest), as x86_64 and as arm64 code: the
# privileges of every thread from the loading of its library on, the environment, the auxiliary vector, signals' defaults, hidden API
# enforcement, a library loaded from its APK, programs run after fork and vfork. The whole reports stay in OUTDIR/ABI (java.txt, native.txt).
# (the shared storage and /proc by libc, system calls and Java alike)
# usage: env.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.envtest
ABIS=$(unzip -Z1 $B/envtest.apk | sed -n 's#^lib/\([^/]*\)/libenv.so$#\1#p')   # the ABIs of the machine
world_start
for abi in $ABIS; do
  sh package install --abi $abi -S $(stat -c %s $B/envtest.apk) < $B/envtest.apk > $O/install-$abi.txt 2>&1
  c=$(grep -ac 'envtest *: ENV ' $L); sh activity start-activity -W -n $P/.Main > $O/start-$abi.txt 2>&1
  for i in $(seq 400); do [ $(grep -ac 'envtest *: ENV ' $L) -gt $c ] && break; sleep 0.1; done
  mkdir -p $O/$abi; for f in java native; do cp $H/apps/$P/ce/files/$f.txt $O/$abi/; done
  sh activity force-stop $P >> $O/drive.txt 2>&1; sh package uninstall $P >> $O/drive.txt 2>&1
done
world_stop
. $(dirname $(readlink -f $0))/missing.sh
has() { grep -qxF "$2" $O/$abi/$1.txt; }
for abi in $ABIS; do
  N=$O/$abi/native.txt J=$O/$abi/java.txt; touch $N $J
  chk "$abi: every thread without no_new_privs and capabilities and under the seccomp filter, while the library is loaded, in JNI_OnLoad and later ($(grep -c '^T .*|Name' $N) lines)" \
    "[ \$(grep -cE '^T (constructor|onload|later) main\\|' $N) = 3 ] && ! grep '^T .*|Name' $N | grep -qv 'CapPrm: 0* CapBnd: 0* NoNewPrivs: 0 Seccomp: 2 '"
  chk "$abi: prctl by libc and by a direct system call say the same" "[ \$(grep -cE '^T .* self\\|prctl libc nnp 0 seccomp 2 direct nnp 0 seccomp 2\$' $N) = 3 ]"
  chk "$abi: nothing of the translator's or AHL's in the environment, native and Java" "grep -q '^C env|SYSTEMSERVERCLASSPATH=' $N && grep -q '^J env|' $J && ! cat $N $J | grep -aE '^[CJ] env\\|(QT_|BERBERIS|AHL|LD_|PWD=)'"
  for w in C D J; do cat $N $J | sed -n "s/^S $w //p" > $O/$abi/shared-$w.txt; done
  chk "$abi: the shared storage is one for libc, system calls and Java: $(wc -l < $O/$abi/shared-J.txt) answers" \
    "[ \$(wc -l < $O/$abi/shared-J.txt) -gt 25 ] && cmp $O/$abi/shared-C.txt $O/$abi/shared-D.txt && cmp $O/$abi/shared-C.txt $O/$abi/shared-J.txt"
  chk "$abi: ... a device's: the app's files by both names, its own directory, no other, the links" "grep -qxF 'read /sdcard/Download/envtest.txt|download' $O/$abi/shared-D.txt && grep -qxF 'name /sdcard/Download/envtest.txt|/storage/emulated/0/Download/envtest.txt' $O/$abi/shared-D.txt &&
    grep -qxF 'name /storage/emulated/0/Android/data/$P/files/own.txt|/storage/emulated/0/Android/data/$P/files/own.txt' $O/$abi/shared-D.txt && grep -qxF 'stat /storage/emulated/0/none|2' $O/$abi/shared-D.txt &&
    grep -qxF 'link /sdcard|/storage/self/primary' $O/$abi/shared-D.txt && grep -qxF 'cwd|/storage/emulated/0/Download' $O/$abi/shared-D.txt"
  # AOSP's policy for untrusted_app: proc_meminfo, proc_cpuinfo, proc_random, proc_perf; /proc/config.gz and the like are root's alone already
  chk "$abi: of /proc beside the processes an app opens what AOSP's policy lets it, by libc and system calls, of $(grep -c '^P D ' $N) files" \
    "[ \$(grep -c '^P D ' $N) -gt 300 ] && [ \"\$(sed -n 's/^P D \\(.*\\)|0\$/\\1/p' $N | grep -v '^/proc/sys/kernel/random/' | sort | tr '\\n' ' ')\" = '/proc/cpuinfo /proc/meminfo /proc/sys/kernel/perf_cpu_time_max_percent /proc/sys/kernel/perf_event_max_sample_rate /proc/sys/kernel/perf_event_mlock_kb /proc/sys/kernel/perf_event_paranoid ' ] && has native 'P D /proc/sys/kernel/random/boot_id|0'"
  chk "$abi: ... and is refused the others with EACCES" "! grep -E '^P [CD] ' $N | grep -vqE '\\|(0|13)\$' && diff <(sed -n 's/^P C //p' $N) <(sed -n 's/^P D //p' $N)"
  chk "$abi: uname is init's by libc and by a system call" "[ \$(grep -cE '^[CD] uname\\|Linux localhost .* localdomain\$' $N) = 2 ]"
  chk "$abi: AT_EXECFN is the zygote's program" "grep -qE '^C auxval 31\\|[0-9a-f]+ /system/bin/app_process64\$' $N"
  chk "$abi: SIGALRM has its default action and ends a process" "has native 'C sigaction 14|default flags 0 restorer no' && has native 'C child alarm|signal 14'"
  # a device's app is not dumpable after the zygote's uid change, and is once it says so: then its child debugs it
  chk "$abi: a child attaches to its parent once that made itself dumpable, by libc and by a system call, not before nor after" "has native 'C child attach parent|exit 1' && has native 'C dumpable libc|0 is 1' && has native 'C dumpable call|0 is 1' &&
    has native 'C child attach dumpable parent libc|exit 0' && has native 'C child attach dumpable parent call|exit 0' && [ \$(grep -cx 'C dumpable word|78' $N) = 2 ] && [ \$(grep -cx 'C dumpable back|0' $N) = 2 ] && [ \$(grep -cx 'C child attach parent again|exit 1' $N) = 2 ]"
  chk "$abi: SIGINT and SIGQUIT have their default action" "[ \$(grep -cE '^C sigaction (2|3)\\|default ' $N) = 2 ]"
  sed -n 's/^C missing|//p' $N > $O/$abi/missing.txt
  chk "$abi: a missing path is ENOENT, also after a malloc(): $(missing_wrong $O/$abi/missing.txt)" "[ '$(missing_wrong $O/$abi/missing.txt)' = none ]"
  chk "$abi: a hidden field is hidden" "has java 'J hidden field|denied'"
  chk "$abi: a library loaded by its place in the APK is there, no copy in the cache" "grep -qE '^J dlopen in APK\\|APK!/lib/$abi/libenv.so\$' $J && has java 'J loaded from|APK' && has java 'J cache|[]'"
  chk "$abi: programs run after fork and vfork, 25 times each: $(grep -aE '^C v?fork exec' $N | cut -d'|' -f2 | tr '\n' ' ')" "has native 'C fork exec|25 of 25' && has native 'C vfork exec|25 of 25'"
  chk "$abi: the app's render server makes no DRM syncobjs, as the composer's does: it ends the connection ($(grep '^C render server|' $N | cut -d'|' -f2))" "has native 'C render server|asked again 1, DRM syncobj made 0'"
  chk "$abi: popen's output and status" "grep -q '^C shell|uid=' $N && has native 'C popen|status 0' && has native 'C system|status 300'"
done
f=$O/arm64-v8a/native.txt; r=$(sed -n 's/^C reg midr_el1|//p' $f); hex() { printf '0x%x' $(( (0x${r:-0} >> $1) & $2 )); }
chk "arm64-v8a: MIDR_EL1 ($r) names the core of /proc/cpuinfo" "grep -q '^C /proc/cpuinfo|CPU part.*: '$(hex 4 0xfff)'\$' $f && grep -q '^C /proc/cpuinfo|CPU variant.*: '$(hex 20 0xf)'\$' $f && grep -q '^C /proc/cpuinfo|CPU implementer.*: '$(hex 24 0xff)'\$' $f"
chk "arm64-v8a: a feature AT_HWCAP tells of runs: $(grep -c '^C feature .*|told' $f)" "grep -q '^C feature .*|told runs' $f && ! grep '^C feature .*|told' $f | grep -qv 'told runs\$'"
chk "arm64-v8a: AT_PLATFORM is aarch64" "grep -qE '^C auxval 15\\|[0-9a-f]+ aarch64\$' $O/arm64-v8a/native.txt"
world_end

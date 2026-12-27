#!/bin/bash
# Smoke test "nativecrash": what Android and the user learn of an app's native crash (crashtest): ActivityManagerService's am_crash, the exit's reason and tombstone, the event for AHL Settings.
# env CRASH_ABI: the ABI crashtest is installed with (part nativecrasharm64: arm64-v8a, through the native bridge).
# usage: nativecrash.sh TREE OUTDIR    natively (the part): the world as ahl's sandbox (world.sh), the steps in it
#        nativecrash.sh in OUTDIR      inside the world's sandbox, beside the broker (Flatpak: flatpak/devcase.sh, case nativecrash; env CRASH_APKS: the test apps' directory)
#        nativecrash.sh check OUTDIR   the checks, appended to OUTDIR/summary.txt; exit 0 if all hold
P=io.github.jimbambuli.ahl.crash
if [ "$1" = in ]; then
  O=$2; B=/app/ahl/broker; . $B/layout.sh; ahl_layout $AHL_HOME; K=${CRASH_APKS:-$B}
  export LC_ALL=C; exec > $O/in.txt 2>&1
  . $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker.log
  sh() { timeout 60 bash $B/box.sh am cmd cmd "$@"; }
  app() { cat $AHL_LOG/$P*.log 2>/dev/null; }
  ends() { grep -acE "broker: (isolated )?process $P pid" $O/broker.log; }
  # NAME MODE [EXTRAS]: one crash of a new installation (after several in a short time Android asks the user), then what the app is told of it; events of this step in ev-NAME.txt
  one() { local n=$1 m=$2 k e i; shift 2; k=$(wc -l < $O/logcat.txt); e=$(ends); b=$(wc -l < $O/broker.log)
    { sh package uninstall $P; sh package install ${CRASH_ABI:+--abi $CRASH_ABI} -S $(stat -c %s $K/crash.apk) < $K/crash.apk; } >> $O/install.txt 2>&1
    sh activity start-activity -W -n $P/.Main --es mode $m "$@" >> $O/start.txt 2>&1
    for i in $(seq 200); do [ $(ends) -gt $e ] && break; sleep 0.1; done; sleep 1.5
    tail -n +$((b + 1)) $O/broker.log | grep -a "process $P pid" > $O/end-$n.txt; tail -n +$((b + 1)) $O/broker.log | grep -a 'was closing' > $O/closing-$n.txt
    sh activity broadcast --receiver-foreground -n $P/.Report --es mode $n >> $O/start.txt 2>&1
    for i in $(seq 100); do app | grep -aq "CR report done $n\$" && break; sleep 0.1; done
    app > $O/app-$n.txt; grep -a "CR exit $n " $O/app-$n.txt > $O/exit-$n.txt; tail -n +$((k + 1)) $O/logcat.txt > $O/ev-$n.txt
    sh activity force-stop $P > /dev/null 2>&1; sleep 0.5; }
  for m in plain chain restore iso; do one $m $m; done
  one finish plain --es finish 1; one java java; one javafinish java --es finish 1
  mkdir -p $O/ts; cp $AHL_SYS/tombstones/* $O/ts/
  # a report in another app's name: hello runs, crashtest reports its crash
  H=io.github.jimbambuli.ahl.hello; sh package install -S $(stat -c %s $K/hello.apk) < $K/hello.apk >> $O/install.txt 2>&1
  sh activity start-activity -W -n $H/.Main >> $O/start.txt 2>&1
  hp=$(grep -a "am_proc_start.*,$H," $O/logcat.txt | tail -1 | sed 's/.*am_proc_start: \[0,\([0-9]*\),\([0-9]*\),.*/\1 \2/'); set -- $hp; echo "$1 $2" > $O/victim.txt
  k=$(wc -l < $O/logcat.txt); rm -f $AHL_SYS/tombstones/*
  sh activity start-activity -W -n $P/.Main --es mode forge --ei pid $1 --ei uid $2 >> $O/start.txt 2>&1
  for i in $(seq 100); do app | grep -aq 'CR forge' && break; sleep 0.1; done; sleep 2
  app | grep -a 'CR forge' > $O/forge.txt; tail -n +$((k + 1)) $O/logcat.txt > $O/ev-forge.txt; grep -a "am_proc_start.*,$P," $O/logcat.txt | tail -1 > $O/forger.txt
  mkdir -p $O/forged; cp $AHL_SYS/tombstones/* $O/forged/
  app > $O/app.txt
  : > $O/in-done; exit 0
fi
if [ "$1" = check ]; then
  O=$2; ok=0
  chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
  for n in plain chain restore iso finish; do
    chk "$n: ActivityManagerService is told of it once (am_crash)" "[ \$(grep -ac 'am_crash.*Native crash' $O/ev-$n.txt) = 1 ]"
    case $n in *iso) continue;; esac
    chk "$n: the app is told a native crash by SIGSEGV with its tombstone: $(sed -n 's/.*CR exit [^ ]* //p' $O/exit-$n.txt)" "grep -qE 'reason 5 status 11 .* trace [0-9]{4,} bytes, the function true' $O/exit-$n.txt"
  done
  for n in plain chain restore java; do chk "$n: AHL Settings is told of it" "grep -qE 'ended: (native|crash),' $O/end-$n.txt && ! grep -q 'was closing' $O/closing-$n.txt"; done
  chk "iso: the app goes on, AHL Settings is not told" "grep -q 'isolated process $P pid .* ended: native,' $O/end-iso.txt && grep -aq 'CR iso gone' $O/app-iso.txt"
  for n in finish javafinish; do chk "$n: a crash after the last activity finished is recorded, not told" "grep -qE 'ended: (native|crash),' $O/end-$n.txt && grep -q '$P was closing: not told' $O/closing-$n.txt"; done
  chk "a report in another app's name is taken as the sender's own" "grep -q 'CR forge sent' $O/forge.txt && [ \$(grep -ac 'am_crash' $O/ev-forge.txt) = 1 ] && grep -aq 'am_crash.*$P,' $O/ev-forge.txt && python3 -I $(dirname $(readlink -f $0))/tombuid.py $O/forged/*.pb | grep -qx \"$(sed 's/.*am_proc_start: \[0,\([0-9]*\),\([0-9]*\),.*/\1 \2/' $O/forger.txt)\""
  exit $ok
fi
. $(dirname $0)/world.sh; world_init "$1" "$2"
rm -f $O/in-done $O/start.txt $O/install.txt
world_start --setenv CRASH_ABI "$CRASH_ABI" --setenv AHL_WORLD_IN "bash /app/ahl/broker/nativecrash.sh in $O"
for i in $(seq 2400); do [ -e $O/in-done ] && break; sleep 0.1; done
world_stop
bash $B/nativecrash.sh check $O || ok=1
world_end

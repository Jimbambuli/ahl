#!/bin/bash
# Smoke test "anr": an app whose receiver hangs: ActivityManagerService writes its report to /data/anr with the app's Java threads (AOSP's tombstoned), ends it, and
# the app reads the report as its exit's trace. Also the directories of init.rc a command or an app needs.
# usage: anr.sh TREE OUTDIR    natively (the part): the world as ahl's sandbox (world.sh), the steps in it
#        anr.sh in OUTDIR      inside the world's sandbox, beside the broker (Flatpak: flatpak/devcase.sh, case anr; env ANR_APKS: the test apps' directory)
#        anr.sh check OUTDIR   the checks, appended to OUTDIR/summary.txt; exit 0 if all hold
PH=io.github.jimbambuli.ahl.hello PV=io.github.jimbambuli.ahl.prov
if [ "$1" = in ]; then
  O=$2; B=/app/ahl/broker; . $B/layout.sh; ahl_layout $AHL_HOME; K=${ANR_APKS:-$B}; A=$AHL_SYS/anr
  export LC_ALL=C; exec > $O/in.txt 2>&1
  . $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker.log
  sh() { timeout 120 bash $B/box.sh am cmd cmd "$@"; }
  bc() { sh activity broadcast --receiver-foreground -a io.github.jimbambuli.ahl.$1 -n $2/$PH.Rcv ${3:+--ei ms $3} >> $O/broadcast.txt 2>&1; }
  for a in hello prov; do sh package install -S $(stat -c %s $K/$a.apk) < $K/$a.apk >> $O/install.txt 2>&1; done
  for i in $(seq 70); do echo old > $A/anr_old-$i; done; touch -d '2 days ago' $A/anr_old-*
  # both at once; each broadcast ends with the app, 10 s later
  bc HANG $PH 60000 & H1=$!; bc HANG $PV 60000 & wait $H1 $!; sleep 2
  ls -l $A > $O/reports.txt; cat $(grep -l "Cmd line: $PH\$" $A/anr_* | head -1) > $O/report.txt; grep -l "Cmd line: $PV\$" $A/anr_* > $O/other.txt
  bc EXITS $PH; for i in $(seq 300); do cat $AHL_LOG/$PH*.log | grep -a "RCV $PH exit" > $O/exits.txt; grep -q 'exits done' $O/exits.txt && break; sleep 0.1; done
  sh package snapshot-profile $PH > $O/profile.txt 2>&1; echo "rc=$?" >> $O/profile.txt; ls -l $AHL_SYS/misc/profman >> $O/profile.txt
  : > $O/in-done; exit 0
fi
if [ "$1" = check ]; then
  O=$2; ok=0
  chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
  chk "tombstoned runs as its rc file says, once" "[ \$(grep -c 'hals: started tombstoned ' $O/broker.log) = 1 ] && ! grep -q 'hals: tombstoned exited' $O/broker.log"
  chk "the report of the app that hung: its command line, its main thread in the receiver" "grep -q 'Cmd line: $PH\$' $O/report.txt && grep -q '\"main\" prio=' $O/report.txt && grep -q 'at $PH.Rcv.onReceive' $O/report.txt"
  chk "... the app reads it as its exit's trace: $(sed -n 's/.* exit reason/exit reason/p' $O/exits.txt | head -1)" "grep -q 'exit reason 6 trace [0-9]* own true other false main true' $O/exits.txt"
  chk "... no other process in it; the other app has its own report" "! grep 'exit reason 6' $O/exits.txt | grep -qv 'other false' && [ \$(wc -l < $O/other.txt) = 1 ]"
  chk "reports older than a day are gone, those of today stay" "! grep -q anr_old $O/reports.txt && [ \$(grep -c ' anr_20' $O/reports.txt) -ge 2 ]"
  chk "Environment.getDownloadCacheDirectory is there, not writable for an app" "grep -q 'cache /data/cache directory true writable false' $O/exits.txt"
  chk "cmd package snapshot-profile writes to /data/misc/profman" "grep -q '^rc=0' $O/profile.txt && grep -q ' $PH' $O/profile.txt"
  exit $ok
fi
. $(dirname $0)/world.sh; world_init "$1" "$2"
rm -f $O/in-done $O/broadcast.txt $O/install.txt
world_start --setenv AHL_WORLD_IN "bash /app/ahl/broker/anr.sh in $O"
for i in $(seq 1200); do [ -e $O/in-done ] && break; sleep 0.1; done
world_stop
bash $B/anr.sh check $O || ok=1
world_end

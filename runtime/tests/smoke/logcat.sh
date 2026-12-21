#!/bin/bash
# Smoke test "logcat": an app reads the log with its own logcat (as a crash reporter takes its log) on the world without a
# desktop session (world.sh), as on a device: its own lines, never another app's or the system's (owner's decision D1 of
# 20.12.2026: the sandbox' own logdr, ahl.LogReaders). hello writes lines of its own; then prov writes three and runs
# `logcat -d` (its lines, by its own pid), `-d -t 2` (the last two), `-d --pid` and `-T 1` (a stream that goes on). Each
# ends without waiting: logd asks LogcatManagerService (the service "logcat", SystemServer's StartLogcatManager) for the
# user's consent only for a reader of an app's uid with log credentials (LogReader.cpp), which no app's reader is to logd.
# usage: logcat.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2"
PV=io.github.jimbambuli.ahl.prov PH=io.github.jimbambuli.ahl.hello
world_start
install_apks $B/hello.apk $B/prov.apk
sh activity broadcast -a io.github.jimbambuli.ahl.LOGCAT -n $PH/$PH.Rcv --ez mark true > $O/broadcast.txt 2>&1
waitfor "RCV $PH logcat marked" 30
sh activity broadcast -a io.github.jimbambuli.ahl.LOGCAT -n $PV/$PH.Rcv >> $O/broadcast.txt 2>&1
waitfor "RCV $PV logcat exit" 60
world_stop
grep -h "RCV $PV logcat" $WL/$PV*.log > $O/logcat-app.txt 2>/dev/null
R=$(grep -o 'exit .*' $O/logcat-app.txt | head -1); read -r _ EX _ LN _ OW _ FO _ OT _ MS _ TX TN _ PX PN _ S1 S2 _ <<< "$R"
chk "LogcatManagerService runs (step logcat)" "grep -q 'system services: step logcat ok' $O/broker.log"
chk "the app's logcat -d ends at once (no wait for the user's consent): $R" "[ '$EX' = 0 ] && [ -n '$MS' ] && [ '$MS' -lt 5000 ]"
chk "... it reads its own lines: its three marks among $LN lines" "[ '${OW:-0}' -ge 3 ]"
chk "... each line its own process' (by its pid in its sandbox): $FO of another pid" "[ '$FO' = 0 ]"
chk "... none of another app (hello's marks): $OT" "[ '$OT' = 0 ] && grep -q 'RCV $PH logcat marked' $WL/$PH*.log"
chk "... -t 2: the last two of its own ($TX $TN), --pid: its own pid's ($PX $PN)" "[ '$TX' = 0 ] && [ '$TN' = 2 ] && [ '$PX' = 0 ] && [ -n '$PN' ] && [ \"\${PN%/*}\" = \"\${PN#*/}\" ] && [ \"\${PN%/*}\" -ge 3 ]"
chk "... -T 1: a stream from its last line, a line written later comes ($S1 $S2)" "[ '$S1' = first ] && [ '$S2' = late ]"
world_end

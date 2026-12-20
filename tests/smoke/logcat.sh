#!/bin/bash
# Smoke test "logcat": an app reads the log with its own logcat (`logcat -d`, as a crash reporter takes its log) on the world
# without a desktop session (world.sh): prov's receiver writes a line, runs logcat and reports what it got. It ends without
# waiting: logd asks LogcatManagerService (the service "logcat", SystemServer's StartLogcatManager) for the user's consent
# only for a reader of an app's uid that has log credentials (LogReader.cpp), else it answers at once. An app's sandbox has
# logd's socket for writing alone (logdw, broker/box.sh), not logdr: its logcat reads nothing (recorded; R44 design question:
# logd sees the desktop user's uid for every process of the world and could not keep an app to its own lines).
# usage: logcat.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2"
PV=io.github.jimbambuli.ahl.prov
world_start
install_apks $B/prov.apk
sh activity broadcast -a io.github.jimbambuli.ahl.LOGCAT -n $PV/io.github.jimbambuli.ahl.hello.Rcv > $O/broadcast.txt 2>&1
waitfor "RCV $PV logcat exit" 30
world_stop
grep -h "RCV $PV logcat" $WL/$PV*.log > $O/logcat-app.txt 2>/dev/null
chk "LogcatManagerService runs (step logcat)" "grep -q 'system services: step logcat ok' $O/broker.log"
chk "the app's logcat -d ends (no wait for the user's consent): $(grep -o 'exit .*' $O/logcat-app.txt | head -1)" "grep -qE 'logcat exit [0-9]+ lines [0-9]+ own [0-9]+ foreign [0-9]+ ms [0-9]{1,4} ' $O/logcat-app.txt"
echo "open (R44 design question) what the app's logcat read: $(grep -o 'lines .*' $O/logcat-app.txt | head -1)" >> $O/summary.txt
world_end

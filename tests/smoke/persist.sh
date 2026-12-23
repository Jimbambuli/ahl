#!/bin/bash
# Smoke test "persist": what was changed a moment before the world's end is there at the next start, whether it ends by AOSP's shutdown (ahl stop), the broker by SIGTERM alone (as at the property service's end; the Flatpak case session: the portal's end), or every process of the world by SIGTERM at once (systemd ends the scope of a session or an app so; the world as ahl starts it).
# usage: persist.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $0)/world.sh; world_init "$1" "$2"; . $(dirname $0)/persistlib.sh
broker_pid() { local p; for p in $(pgrep -s $BW); do tr '\0' ' ' < /proc/$p/cmdline 2> /dev/null | grep -q '^/system/bin/app_process64 .*ahl.D broker ' && echo $p && return; done; }
ended() { for i in $(seq 300); do kill -0 $BW 2> /dev/null || return 0; sleep 0.1; done; return 1; }
# cycle N NAME END-COMMAND: change N, the world's end at once, the next start on the same data: OUTDIR/stateN.txt
cycle() {
  local t; change $1 > $O/change$1.txt 2>&1
  t=$(date +%s%N); eval "$3" > $O/end$1.txt 2>&1; ended
  echo "time   the world's end by $2: $(( ($(date +%s%N) - t) / 1000000 )) ms" | tee -a $O/times.txt | sed 's/.*: //; s/ ms//' > $O/ms$1.txt
  cp $O/broker.log $O/broker$1.log; cp $L $O/logcat$1.txt; WKEEP=1 world_stop; WH=$H world_start; state > $O/state$1.txt 2> $O/state$1.err
}
rm -f $O/times.txt
world_start
install_apks $B/hello.apk $B/mod.apk
sh activity start-activity -W -n $M/.Main --es url job > $O/job.txt 2>&1   # its persisted job 7
state > $O/state0.txt 2> $O/state0.err
cycle 1 shutdown 'bash $B/box.sh am cmd shutdown'
cycle 2 SIGTERM 'kill -TERM $(broker_pid)'
world_stop
# the world as ahl starts it, a data directory of its own
all() { echo $1; local c; for c in $(pgrep -P $1); do all $c; done; }   # PID and every process below it, those in its sandboxes too
boot() { timeout 100 bash $B/ahl boot >> $O/boot.txt 2>&1; }
H=$(mktemp -d /tmp/ahl-world.XXXXXX); export AHL_HOME=$H AHL_TREE=$T AHL_STARTER_APK=$B/ststarter.apk AHL_LOGS=verbose; ahl_layout $H; mkdir -p $AHL_RUN
broker_sh() { local p; for p in $(pgrep -f "/ahl broker\$"); do grep -zqx "AHL_HOME=$H" /proc/$p/environ 2> /dev/null && echo $p && return; done; }
boot; install_apks $B/hello.apk; A=$(all $(broker_sh))
change 1 > $O/change3.txt 2>&1
t=$(date +%s%N); kill -TERM $A 2> /dev/null
for i in $(seq 300); do kill -0 $A 2> /dev/null || break; sleep 0.1; done; echo $(( ($(date +%s%N) - t) / 1000000 )) > $O/ms3.txt
N=$(wc -w <<< "$A") LEFT=$(ps -o pid=,args= -p $(tr ' \n' ',' <<< "$A" | sed 's/,$//') | cut -c1-160)
echo "time   the world's end by SIGTERM to its $N processes: $(cat $O/ms3.txt) ms" >> $O/times.txt
cp $H/log/broker.log $O/broker3.log; boot; state > $O/state3.txt 2> $O/state3.err
timeout 60 bash $B/ahl stop >> $O/boot.txt 2>&1; mkdir -p $O/log3; cp -r $H/log/. $O/log3/; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H
chk "before: nothing of it, mod's persisted job set" "grep -qx 'setting null' $O/state0.txt && grep -qx 'camera false' $O/state0.txt && grep -q '^job [1-9]' $O/state0.txt"
chk "shutdown: every change is there at the next start (lost: $(lost $O/state1.txt 1))" "[ -s $O/state1.txt ] && [ -z \"\$(lost $O/state1.txt 1)\" ]"
chk "SIGTERM: every change is there at the next start (lost: $(lost $O/state2.txt 2))" "[ -s $O/state2.txt ] && [ -z \"\$(lost $O/state2.txt 2)\" ]"
chk "... the broker wrote it by itself: $(grep -ho 'pending state .*' $O/broker2.log | head -1)" "grep -q 'broker: SIGTERM, ends' $O/broker2.log && grep -q 'broker: pending state written in' $O/broker2.log && ! grep -q 'ShutdownThread: Performing' $O/logcat2.txt"
# not the app's language: behind WindowManager's lock (ahl.DeviceLife.halt), which its thread keeps once SurfaceFlinger ended
chk "SIGTERM to all $N processes of the world: every change is there at the next start ($(grep -ho 'pending state .*' $O/broker3.log | head -1); lost: $(lost $O/state3.txt 1))" "[ $N -gt 20 ] && [ -s $O/state3.txt ] && [ -z \"\$(lost $O/state3.txt 1 | sed 's/locale ;//')\" ]"
chk "... every process ended (left: $LEFT)" "[ -z '$LEFT' ]"
chk "the world's end takes at most 5 s ($(cat $O/ms1.txt), $(cat $O/ms2.txt), $(cat $O/ms3.txt) ms)" "[ $(cat $O/ms1.txt) -le 5000 ] && [ $(cat $O/ms2.txt) -le 5000 ] && [ $(cat $O/ms3.txt) -le 5000 ]"
world_end

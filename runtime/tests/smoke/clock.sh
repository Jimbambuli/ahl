#!/bin/bash
# Smoke test "clock": alarms and timers an app asks for (android.provider.AlarmClock, clocktest) through AOSP's DeskClock, on world.sh with a desktop session, a fake notification service and a private
# PipeWire (pwprivate.sh) whose null sink is recorded: a timer and an alarm ring, also in the desktop's Do Not Disturb, and are stopped, snoozed and dismissed from the notification or by the app;
# the world stays for them and ends without them; one that came due while the machine slept (the world stopped) rings late; one that came due with the world ended is told as missed at the next start.
# usage: clock.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.clock; X=com.android.deskclock; N=$O/notify.log
rm -f $O/notify*.log $O/times-step.txt $O/*.raw $O/w-*.txt $O/entry*.txt; rm -rf $O/autostart; mkdir -p $O/autostart; ENTRY=$O/autostart/io.github.Jimbambuli.AHL.desktop
export TZ=UTC
up() {
  world_bus; python3 -I $B/notifyd.py $N >> $O/notifyd.log 2>&1 & NP=$!
  await 30 test -s $O/bus.txt; export DBUS_SESSION_BUS_ADDRESS=$(head -1 $O/bus.txt)
  world_pipewire
  world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0 --setenv AHL_AUTOSTART $O/autostart --setenv AHL_CLI ahl
}
down() { world_stop; kill $NP 2>/dev/null; cp $O/broker.log $O/broker-$1.log; cp $L $O/logcat-$1.txt; cp $N $O/notify-$1.log; }   # NAME
clock() { applog $P | grep -a 'CLOCK ' | sed 's/.*\(CLOCK .*\)/\1/'; }
do_() {   # COMMAND of the app
  local n=$(clock | grep -cF "CLOCK done $1") i
  sh activity start-activity -W -n $P/.Main --es do "$1" >> $O/drive.txt 2>&1
  for i in $(seq 100); do [ $(clock | grep -cF "CLOCK done $1") -gt $n ] && return 0; sleep 0.1; done; return 1
}
td() { gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications --method io.github.jimbambuli.ahl.TestNotify."$@" >> $O/drive.txt 2>&1; }
note() { grep "^NOTIFY " $N | grep -E "$1" | tail -1 | awk '{print $2}'; }   # REGEX: its last notification
mark() { NM=$(grep -c . $N); }
noted() { tail -n +$((NM + 1)) $N | grep -qE "^NOTIFY .*$1"; }   # REGEX: since the mark
step() { local e=$(date +%s%3N); echo "$1 $((S - T0)) $((e - T0))" >> $O/times-step.txt; S=$e; }   # NAME: the sound since the last step
minute() {   # [S]: AT, the next minute, S seconds away at least; W: its extras
  local n=$(date +%s); AT=$(( (n / 60 + 1) * 60 )); [ $((AT - n)) -ge ${1:-12} ] || AT=$((AT + 60))
  W="android.intent.extra.alarm.HOUR=$(date -d @$AT +%-H),android.intent.extra.alarm.MINUTES=$(date -d @$AT +%-M)"
}
family() { local p; echo $1; for p in $(pgrep -P $1); do family $p; done; }   # PID: it and all below; the apps have sessions of their own
shot() { views $X > $O/views-$1.txt; spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; }
SKIP=android.intent.extra.alarm.SKIP_UI=true; MSG=android.intent.extra.alarm.MESSAGE; LEN=android.intent.extra.alarm.LENGTH

up; install_apks $B/clocktest.apk
timeout 60 $T/own/bin/ahl sandbox am config put io.github.jimbambuli.ahl.settings background 30 > /dev/null 2>&1   # the shortest time without an open app (ahl.DeviceLife)
sh package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER > $O/launcher.txt 2>&1
dumpsys package $X > $O/package.txt; pgrep -s $BW -f "^$X" | wc -l > $O/before.txt; ls $O/autostart > $O/entry-before.txt
sh settings put system time_12_24 24 >> $O/drive.txt 2>&1; sh alarm set-timezone UTC >> $O/drive.txt 2>&1
do_ find; do_ next
parec -d out.monitor --format=s16le --rate=48000 --channels=1 --raw > $O/out.raw & REC=$!; T0=$(date +%s%3N); S=$T0

# a timer: its notification, it rings, stopped there
mark; do_ "SET_TIMER,$LEN=6,$MSG=Tea,$SKIP"; do_ finish; await 5 noted '[|]Tea[|]'; step t-runs
await 15 noted 'Tea.*,Stop,'; sleep 4; step t-rings
td Action $(note 'Tea.*,Stop,') action0; sleep 1.5; step t-stops; sleep 2; step t-quiet

# an alarm, with Do Not Disturb on and the desktop's notification sounds muted: snoozed in the notification, dismissed by the app
td Mode true true
pw-metadata -n route-settings 0 'restore.stream.Output/Audio.media.role:Notification' '{"mute":true,"volumes":[1.0],"channels":["MONO"]}' Spa:String:JSON > /dev/null 2>&1
minute; mark; do_ "SET_ALARM,$W,$MSG=Work,$SKIP"; do_ next; echo $AT > $O/at.txt; do_ finish; sleep 1; dumpsys alarm > $O/alarm.txt; step a-set
await 80 noted '[|]Work[|].*Snooze'; date +%s > $O/rang.txt; sleep 5; dumpsys activity activities > $O/activities.txt; shot rings; step a-rings
td Action $(note '[|]Work[|].*Snooze') action0; sleep 2; step a-snoozes; sleep 2; do_ next; step a-snoozed
do_ "DISMISS_ALARM,android.intent.extra.alarm.SEARCH_MODE=android.all"; sleep 2; do_ next
td Mode false false

do_ SHOW_ALARMS; await 10 eval "views $X | grep -q $X"; sleep 2; shot alarms; do_ SHOW_TIMERS; sleep 3; shot timers
key 4; sleep 1; do_ finish

# the machine sleeps as a timer runs out: the world is stopped, the clock is not
do_ "SET_TIMER,$LEN=8,$MSG=Nap,$SKIP"; do_ finish; sleep 2
PIDS=$(family $BW); kill -STOP $PIDS; sleep 12; kill -CONT $PIDS; S=$(date +%s%3N); mark
await 10 noted 'Nap.*,Stop,'; sleep 4; step n-rings; td Action $(note 'Nap.*,Stop,') action0; sleep 1

# nothing but a timer, longer than the world stays idle (30 s); then an alarm keeps the autostart entry over the world's end
mark; do_ "SET_TIMER,$LEN=50,$MSG=Long,$SKIP"; do_ finish; sleep 35; cp $ENTRY $O/entry.txt 2>/dev/null; await 40 noted 'Long.*,Stop,'
sleep 1; td Action $(note 'Long.*,Stop,') action0
kill $REC; wait $REC 2>/dev/null
minute 25; do_ "SET_ALARM,$W,$MSG=Missed,$SKIP"; do_ finish; sleep 7; WH=$H   # DeviceLife looks every 5 s
clock > $O/c-app.txt
WKEEP=1; down 1; cp $ENTRY $O/entry-after.txt 2>/dev/null
until [ $(date +%s) -ge $((AT + 20)) ]; do sleep 1; done

# the next start, after its time; then the notification is dismissed and the world ends with nothing left
: > $N; mark; up; await 40 noted '[|]Missed alarm[|]'; sleep 7
grep 'broker: \(stays\|nothing\)' $O/broker.log | tail -1 > $O/w-stays.txt
td Dismiss $(note '[|]Missed alarm[|]')
for i in $(seq 70); do kill -0 $BW 2>/dev/null || { echo "ended after $i s" > $O/w-ended.txt; break; }; sleep 1; done
WKEEP=; down 2; ls $O/autostart > $O/entry-end.txt

python3 -I - $O > $O/levels.txt <<'PY'
import sys, numpy as np
o = sys.argv[1]; a = np.fromfile(o + '/out.raw', dtype='<i2').astype(float) / 32768
for l in open(o + '/times-step.txt'):
    n, s, e = l.split(); c = a[int(s) * 48:int(e) * 48]; b = [np.abs(c[i:i + 4800]).max() for i in range(0, len(c) - 4799, 4800)]
    print(n, 'loud %.1f s, peak %.4f' % (sum(x > 0.005 for x in b) / 10, max(b, default=0)))
PY
cat $O/levels.txt
loud() { awk -v n=$1 '$1 == n {print $3}' $O/levels.txt; }; peak() { awk -v n=$1 '$1 == n {print $NF}' $O/levels.txt; }
rings() { awk -v v="$(loud $1)" 'BEGIN {exit !(v >= 0.5)}'; }; quiet() { awk -v v="$(peak $1)" 'BEGIN {exit !(v != "" && v < 0.001)}'; }
nexts() { sed -n 's/^CLOCK next //p' $O/c-app.txt | sed -n $1p; }
LATE=$(( $(cat $O/rang.txt) - $(cat $O/at.txt) )); SN=$(nexts 3); [[ $SN =~ ^[0-9]+$ ]] && SN=$((SN - $(cat $O/rang.txt))) || SN=0

chk "an app finds DeskClock for all seven calls" "[ \$(grep -c '^CLOCK find .* $X/' $O/c-app.txt) = 7 ]"
chk "no icon in the menu, no process of it before its first use ($(cat $O/before.txt)): PackageManager leaves it stopped" "[ -s $O/launcher.txt ] && ! grep -q '$X/' $O/launcher.txt && [ \$(cat $O/before.txt) = 0 ] && grep -q 'stopped=true' $O/package.txt"
chk "a timer: its notification with its label, no sound yet ($(peak t-runs))" "grep -qE '^NOTIFY .*[|]Tea[|]' $O/notify-1.log && quiet t-runs"
chk "... it rings ($(loud t-rings) s) until Stop in the notification ($(peak t-quiet) after it)" "rings t-rings && quiet t-quiet"
chk "an alarm set to the minute: Android's next alarm clock ($(nexts 1) before, $(nexts 2) set, $(cat $O/at.txt) meant)" "[ '$(nexts 1)' = none ] && [ '$(nexts 2)' = '$(cat $O/at.txt)' ]"
chk "... rings on time ($LATE s after it), heard with the desktop's Do Not Disturb on and its notification sounds muted ($(loud a-rings) s)" "[ $LATE -ge 0 ] && [ $LATE -le 4 ] && rings a-rings"
chk "... its window is there (AlarmActivity)" "grep -q 'ActivityRecord.*$X/.alarms.AlarmActivity' $O/activities.txt"
chk "... Snooze in the notification: quiet ($(peak a-snoozed)), the next alarm clock 10 minutes on ($SN s)" "quiet a-snoozed && [ $SN -ge 590 ] && [ $SN -le 620 ]"
chk "... dismissed by the app: no next alarm clock ($(nexts 4))" "[ '$(nexts 4)' = none ]"
chk "SHOW_ALARMS and SHOW_TIMERS open DeskClock" "grep -q '$X/$X.DeskClock' $O/views-alarms.txt && grep -q '$X/$X.DeskClock' $O/views-timers.txt"
chk "a timer that ran out as the machine slept rings after it woke up ($(loud n-rings) s)" "rings n-rings"
chk "the world stays for a timer alone, longer than 30 s, with the autostart entry" "grep -q 'broker: stays, alarm of $X' $O/broker-1.log && grep -q 'Long.*,Stop,' $O/notify-1.log && [ -s $O/entry.txt ] && [ ! -s $O/entry-before.txt ]"
chk "the entry stays over the world's end with an alarm set" "[ -s $O/entry-after.txt ]"
chk "an alarm that came due with the world ended: told as missed at the next start, the world stays for it" "grep -q '[|]Missed alarm[|]' $O/notify-2.log && grep -q 'broker: stays, alarm of $X' $O/w-stays.txt"
chk "... the notification dismissed: the world ends, the entry goes" "[ -s $O/w-ended.txt ] && [ ! -s $O/entry-end.txt ]"
chk "no command failed, no crash" "! grep -q 'CLOCK FAILED' $O/c-app.txt && ! grep -aqE 'FATAL EXCEPTION|Fatal signal' $O/logcat-1.txt $O/logcat-2.txt"
world_end

#!/bin/bash
# Smoke test "wake": the computer wakes for the next alarm clock and for nothing else (ahl.DesktopAlarm): what the broker says to ahl outside the world, which this test plays (the timer itself: tests/alarm.sh, in a
# virtual machine). A timer of the clock app is no alarm clock. Not on battery with the lid closed; the switch; what stays when the world ends; off at first on a computer with a lid.
# usage: wake.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" -- "$@"
P=io.github.jimbambuli.ahl.clock S=io.github.jimbambuli.ahl.settings A=$O/alarm; rm -rf $A; mkdir -p $A
desktop() {   # LID: whether the computer has one (true, false)
  rm -f $O/desk.ctl $O/bus*; mkfifo $O/desk.ctl; python3 -I $B/deskfake.py gnome $O/bus $1 < $O/desk.ctl > $O/deskfake-$1.log 2>&1 & DF=$!
  exec 7> $O/desk.ctl; await 5 grep -q '^session ' $O/deskfake-$1.log
  export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^system //p' $O/deskfake-$1.log) DBUS_SESSION_BUS_ADDRESS=$(sed -n 's/^session //p' $O/deskfake-$1.log)
}
gone() { exec 7>&-; kill $DF 2> /dev/null; wait $DF 2> /dev/null; }
desk() { echo "$*" >&7; }
( while sleep 0.05; do s=$(cat $A/at 2> /dev/null || echo none); [ "$s" = "$(cat $A/set 2> /dev/null)" ] || echo -n "$s" > $A/set; done ) & FOLLOWS=$!   # ahl outside
config() { timeout 60 $T/own/bin/ahl sandbox am config "$@" 2>&1; }
do_() { local n=$(applog $P | grep -cF "CLOCK done $1"); sh activity start-activity -W -n $P/.Main --es do "$1" >> $O/drive.txt 2>&1; await 10 eval "[ \$(applog $P | grep -cF 'CLOCK done $1') -gt $n ]"; }
is() { [ "$(cat $A/at 2> /dev/null || echo none)" = "$1" ]; }
held() { grep -c '^released sleep delay' $O/deskfake-false.log; }
desktop false; WORLD_MAX_S=300 world_start --setenv AHL_ALARM $A; install_apks $B/clocktest.apk; config get $S > $O/config1.txt
do_ "SET_TIMER,android.intent.extra.alarm.LENGTH=3000,android.intent.extra.alarm.SKIP_UI=true"; sleep 3; is none && timer=no
AT=$(( ($(date +%s) / 3600 + 2) * 3600 )); do_ "SET_ALARM,android.intent.extra.alarm.HOUR=$(date -d @$AT +%-H),android.intent.extra.alarm.MINUTES=0,android.intent.extra.alarm.SKIP_UI=true"
await 10 is $((AT * 1000)) && alarm=yes; cat $A/at > $O/at.txt
desk lid true; desk mains true; desk sleep true; await 6 eval '[ $(held) = 1 ]'; is $((AT * 1000)) && mains=there; desk sleep false; sleep 2
desk mains false; desk sleep true; await 6 eval '[ $(held) = 2 ]'; is none && [ "$(cat $A/set)" = none ] && bag=none; desk sleep false; await 5 is $((AT * 1000)) && back=yes; sleep 1
config put $S wake off > /dev/null; await 5 is none && off=none; config put $S wake on > /dev/null; await 5 is $((AT * 1000)) && on=there
# the time zone changes: the clock app rings at the same time of the day there, which is another instant
Z0=$(readlink -f /etc/localtime | sed 's|.*/zoneinfo/||'); Z=America/New_York; ZT=$(TZ=$Z date -d "$(TZ=$Z date +%F) $(date -d @$AT +%H):00" +%s); [ $ZT -gt $(date +%s) ] || ZT=$((ZT + 86400))
sh alarm set-timezone $Z > /dev/null 2>&1; await 10 is $((ZT * 1000)) && zone=there; sh alarm set-timezone $Z0 > /dev/null 2>&1; await 10 is $((AT * 1000)) && zone=$zone.back
WKEEP=1 world_stop; WH=$H; cp $O/broker.log $O/broker-1.log; is $((AT * 1000)) && kept=yes; gone
desktop true; world_start --setenv AHL_ALARM $A; await 60 grep -q 'the computer wakes for the alarm' $O/broker.log && again=yes; is $((AT * 1000)) && again=$again.same
config put $S wake > /dev/null; await 10 is none && lid=none; config get $S > $O/config2.txt
config put $S wake on > /dev/null; await 5 is $((AT * 1000)); do_ "DISMISS_ALARM,android.intent.extra.alarm.SEARCH_MODE=android.all"; await 10 is none && dismissed=none
world_stop; gone; kill $FOLLOWS
chk "a computer without a lid: on at first" "grep -q 'wake=on' $O/config1.txt"
chk "a timer of the clock app wakes nothing" "[ '$timer' = no ]"
chk "an alarm clock does, at its time ($(cat $O/at.txt))" "[ '$alarm' = yes ]"
chk "asleep with the lid closed on mains: it stays" "[ '$mains' = there ]"
chk "... on battery: it is gone before the computer sleeps, and back after" "[ '$bag' = none ] && [ '$back' = yes ]"
chk "the switch: off, on" "[ '$off' = none ] && [ '$on' = there ]"
chk "another time zone ($Z0, $Z: $ZT): the computer wakes when the alarm rings there, and back" "[ '$zone' = there.back ]"
chk "the world ends: the alarm still wakes the computer; the next world keeps it" "[ '$kept' = yes ] && [ '$again' = yes.same ]"
chk "a computer with a lid: off without a choice" "[ '$lid' = none ] && grep -q 'wake=off' $O/config2.txt"
chk "the alarm is dismissed, soon after the start: nothing wakes the computer" "[ '$dismissed' = none ]"
world_end

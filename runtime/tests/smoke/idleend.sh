#!/bin/bash
# Smoke test "idleend": the world ends by itself once no app is open for as long as AHL Settings says (ahl.DeviceLife; here its shortest choice, 30 s), also with an app's jobs and alarms planned,
# but not while a transfer the user started runs; without an autostart entry. An older version's switch for the background becomes "always", an app without compiled code is compiled at the next start (ahl.AppCode). It shuts down as a device does, as `ahl stop` does: AOSP's ShutdownThread writes the services' state, then sys.powerctl ends the broker.
# Checked on the next start on the same data: hello's permission, app ops, a global setting and its UsageStats record survived (UsageStatsService writes only after 20 min or at shutdown), the command sockets are gone.
# usage: idleend.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $0)/world.sh; world_init "$1" "$2"
P=io.github.jimbambuli.ahl.hello M=io.github.jimbambuli.ahl.mod S=io.github.jimbambuli.ahl.settings
rm -rf $O/autostart; mkdir -p $O/autostart; ENV=(--setenv AHL_AUTOSTART $O/autostart --setenv AHL_CLI ahl)
cfg() { timeout 60 $T/own/bin/ahl sandbox am config get $S 2>/dev/null | sed -n 's/^background=//p'; }
WORLD_MAX_S=400 world_start "${ENV[@]}"   # it ends by itself long before
install_apks $B/hello.apk $B/mod.apk
{ echo "default $(cfg)"; for v in 30 45 always; do timeout 60 $T/own/bin/ahl sandbox am config put $S background $v > /dev/null 2>&1; echo "put $v: $(cfg)"; done
  timeout 60 $T/own/bin/ahl sandbox am config put $P background 30 > /dev/null 2>&1 && echo "put for another app"; timeout 60 $T/own/bin/ahl sandbox am config put $S background 30 > /dev/null 2>&1; echo "last $(cfg)"; } > $O/config.txt
{ sh package grant $P android.permission.CAMERA; sh appops set $P RUN_ANY_IN_BACKGROUND ignore; sh settings put global ahl_idleend 7
  sh appops note $P VIBRATE; } > $O/set.txt 2>&1
sh package grant $M android.permission.POST_NOTIFICATIONS >> $O/set.txt 2>&1
start hello $P/.Main; waitfor 'HELLO onResume' 30; sh activity force-stop $P >> $O/set.txt 2>&1   # its use (UsageStatsService)
state() {   # N: what the world has of it, OUTDIR/stateN.txt
  { dumpsys package $P | grep -m1 'android.permission.CAMERA: granted='; sh appops get $P RUN_ANY_IN_BACKGROUND
    echo "setting $(sh settings get global ahl_idleend)"; sh appops get $P VIBRATE
    echo "usage $(dumpsys usagestats | grep -c "package=$P ")"; } > $O/state$1.txt 2>&1; }
state 1
code() { sh package art dump $P 2>/dev/null | grep -oE '\[status=[^]]*\] \[reason=[^]]*\]' | head -1; }
sh package compile -m verify -f $P > $O/verify.txt 2>&1; echo "hello left $(code)" > $O/code.txt   # as an older version's install left it
# used again for a moment 20 s later, shorter than the broker's look every 5 s: the 30 s begin anew
sleep 20; start again $P/.Main; sh activity force-stop $P >> $O/set.txt 2>&1; sleep 17; echo "ended $(grep -c 'broker: nothing to do for' $O/broker.log)" > $O/moment.txt
start mod $M/.Main --es url later,transfer,finish; waitfor 'MOD transfer runs' 30
jobs() { dumpsys jobscheduler $M | grep -c "JOB .*/7: .*$M/.Job"; }   # its planned job
echo "jobs $(jobs) alarms $(dumpsys alarm | grep -c "tag=.*$M/.Alarm")" > $O/planned.txt
T0=$(date +%s); for i in $(seq 1800); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done   # by itself: within 180 s
echo "time   the world's end by itself: $(( $(date +%s) - T0 )) s after the last command" >> $O/times.txt
ls -A $AHL_RUN/sock $AHL_SHELL > $O/sockets.txt 2>&1
cp $O/broker.log $O/broker1.log; cp $L $O/logcat1.txt
ls $O/autostart > $O/entry1.txt
WKEEP=1 world_stop
CF=$(find $H -path '*/system/app-config' 2>/dev/null | head -1); sed -i "s/^$S background .*/$S background 1/" $CF; grep background $CF > $O/config-old.txt   # as an older version's switch left it
WH=$H world_start "${ENV[@]}"   # the next start, on the same data
state 2; await 60 grep -q "broker: app code: $P compiled" $O/broker.log; echo "hello now $(code)" >> $O/code.txt; echo "jobs $(jobs)" >> $O/planned.txt; echo "taken over $(cfg)" >> $O/config.txt
await 15 grep -q 'broker: stays, always' $O/broker.log; sleep 2; ls $O/autostart > $O/entry2.txt
world_stop
chk "the world was told: hello's CAMERA granted, RUN_ANY_IN_BACKGROUND ignore, a setting, VIBRATE noted, hello used ($(tr '\n' ' ' < $O/state1.txt | cut -c1-200))" \
  "grep -q 'CAMERA: granted=true' $O/state1.txt && grep -q 'RUN_ANY_IN_BACKGROUND: ignore' $O/state1.txt && grep -q '^setting 7\$' $O/state1.txt && grep -q 'VIBRATE: .*time=' $O/state1.txt && grep -q '^usage [1-9]' $O/state1.txt"
chk "it ended by itself with nothing to do" "grep -q 'broker: nothing to do for [0-9]* s, ends' $O/broker1.log && ! kill -0 $BW 2>/dev/null"
chk "the setting: 300 s without a choice, the choices only, only of AHL Settings ($(tr '\n' ' ' < $O/config.txt))" \
  "[ \"\$(head -5 $O/config.txt | tr '\n' ,)\" = 'default 300,put 30: 30,put 45: 30,put always: always,last 30,' ]"
chk "an app open for a moment between two looks: the 30 s begin anew ($(grep -h 'again:' $O/times.txt); $(cat $O/moment.txt))" "grep -q 'again: first frame' $O/times.txt && grep -qx 'ended 0' $O/moment.txt"
chk "an app's job and alarms in an hour did not keep it ($(head -1 $O/planned.txt)), nor put it into the autostart" \
  "grep -q '^jobs 1 alarms [1-9]' $O/planned.txt && ! grep -q 'broker: stays, \(job\|alarm\)' $O/broker1.log && [ ! -s $O/entry1.txt ]"
chk "... the job is there at the next start" "[ \"\$(sed -n 2p $O/planned.txt)\" = 'jobs 1' ]"
chk "a transfer the user started (45 s, no window) kept it to its end, then 30 s more ($(cat $O/times.txt | tail -1))" \
  "grep -q 'broker: stays, a transfer of $M' $O/broker1.log && grep -aq 'MOD transfer done' $O/logcat1.txt && awk '/end by itself:/ {t = \$(NF - 5)} END {exit !(t >= 65 && t <= 110)}' $O/times.txt"
chk "an older version's switch: always, the world stays, with the autostart entry" \
  "grep -q ' background 1\$' $O/config-old.txt && grep -qx 'taken over always' $O/config.txt && grep -q 'broker: stays, always' $O/broker.log && [ -s $O/entry2.txt ]"
chk "an app installed without compiled code is compiled whole after the next start, by itself ($(tr '\n' ' ' < $O/code.txt))" "grep -q '^hello left .status=verify' $O/code.txt && grep -q '^hello now .status=speed. .reason=install' $O/code.txt"
chk "... as a device shuts down: AOSP's ShutdownThread wrote the app ops before its low-level shutdown, then sys.powerctl ended the broker" \
  "sed -n '/broker: nothing to do for/,\$p' $O/broker1.log | grep -q 'sys.powerctl: the broker ends\|the broker ended' && grep -q 'AppOps *: Writing app ops before shutdown' $O/logcat1.txt && grep -q 'ShutdownThread: Performing low-level shutdown' $O/logcat1.txt"
chk "... its sockets for commands gone ($(tr '\n' ' ' < $O/sockets.txt))" "! grep -qx 'broker.sock\|shell.sock\|ahl.sock' $O/sockets.txt"
# AOSP's "Finishing system update…" (PreBootBroadcaster, channel UPDATES) shows at the first start of a new world only, not at a later start without an update
chk "the first start is AOSP's first boot: PRE_BOOT_COMPLETED with the system update's notification" "grep -aq 'PreBootBroadcaster: Pre-boot of' $O/logcat1.txt && grep -aq 'PreBootBroadcaster.*Notification(channel=UPDATES' $O/logcat1.txt"
chk "... the next start without an update: none, no notification" "! grep -aq 'PreBootBroadcaster' $L"
chk "the next start has them: the permission, the mode, the setting" "grep -q 'CAMERA: granted=true' $O/state2.txt && grep -q 'RUN_ANY_IN_BACKGROUND: ignore' $O/state2.txt && grep -q '^setting 7\$' $O/state2.txt"
chk "... and the access of VIBRATE: $(grep VIBRATE $O/state2.txt | head -1)" "grep -q 'VIBRATE: .*time=' $O/state2.txt"
chk "... and hello's use (UsageStatsService writes it 20 min later, or at its shutdown): $(grep '^usage' $O/state2.txt)" "grep -q '^usage [1-9]' $O/state2.txt"
world_end

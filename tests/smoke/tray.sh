#!/bin/bash
# Smoke test "tray": AHL in the desktop's system tray (ahl.DesktopTray): nothing without a tray; one that comes later gets the icon, as one that comes again; the menu: the open apps, whose windows
# a click activates with the desktop's token, the apps used last, why the world runs, AHL Settings, quit; the switch of AHL Settings; the icon is there before Android's services, says when AHL starts and ends, and goes with the world. KWin test session, its own bus and tray (trayhost.py).
# usage: tray.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $0)/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.hello F=io.github.jimbambuli.ahl.perftest S=io.github.jimbambuli.ahl.settings TT=$O/tray.txt
rm -f $O/tray.in $O/menu-*.txt; : > $TT; mkfifo $O/tray.in
world_bus
tray() { python3 -I $B/trayhost.py < $O/tray.in >> $TT 2>&1 & TP=$!; exec 5> $O/tray.in; }
trayend() { exec 5>&-; wait $TP; }
n() { grep -c "$1" $TT; }
more() { [ $(n "$1") -gt $2 ]; }   # REGEX N: more than N lines by now
menu() { local e=$(n '^end'); echo menu >&5; await 20 more '^end' $e; awk '/^end/ {l = m; m = ""} /^entry/ {m = m $0 "\n"} END {printf "%s", l}' $TT > $O/menu-$1.txt; }   # NAME
click() { echo "click $1" >&5; await 20 grep -q "^clicked $1" $TT; }
token() { $T/own/bin/testlaunch $1 > $O/token.txt 2> $O/token.log & LP=$!; await 10 grep -q '^token ' $O/token.txt; echo "token $(sed -n 's/^token //p' $O/token.txt)" >&5; sleep 0.5; }   # the desktop's token of a click
cfg() { timeout 60 $T/own/bin/ahl sandbox am config "$@" 2> /dev/null; }
focus() { dumpsys window 2> /dev/null | grep -m1 'mCurrentFocus=' | grep -q "$1/"; }
tray; : > $O/broker.log; { await 60 more '^icon' 0; grep -c 'step boot ok' $O/broker.log > $O/early.txt; menu early; } & W=$!   # a world that starts beside a tray
WORLD_MAX_S=120 world_start 5>&-; wait $W; await 20 more '^title AHL ends at' 0; menu up; trayend; world_stop; mv $TT $O/tray-early.txt; : > $TT
world_bus; WORLD_MAX_S=280 world_start
install_apks $B/hello.apk $B/perftest.apk $B/fakegms.apk
sleep 1; grep 'broker: tray' $O/broker.log > $O/without.txt
tray; await 20 more '^icon' 0; menu none
start hello $P/.Main; start perf $F/.Main; await 20 focus $F; menu open
HL=$(sh package dump $P > /dev/null 2>&1; cfg get $P | sed -n 's/^label=//p') FL=$(cfg get $F | sed -n 's/^label=//p')
token $P; click "$HL"; await 20 focus $P && echo "hello in front" >> $O/steps.txt; kill $LP 2> /dev/null
sh activity force-stop $F; sleep 1; menu recent
token $F; click "$FL"; await 30 focus $F && echo "perftest started" >> $O/steps.txt; kill $LP 2> /dev/null
sh activity start-foreground-service -n com.google.android.gms/io.github.jimbambuli.ahl.push.Push > $O/push.txt 2>&1   # microG's connection for push messages is no reason (fakegms)
sh activity force-stop $F; sh activity force-stop $P; t=$(n '^title AHL ends at'); await 15 more '^title AHL ends at' $t; menu ends; date '+%H:%M' > $O/ends-now.txt
sh activity force-stop com.google.android.gms
cfg put $S background always > /dev/null; await 15 more '^title AHL always keeps running' 0; menu always
u=$(n '^layout updated'); t=$(n '^title AHL ends at'); cfg put $S background > /dev/null; await 15 more '^title AHL ends at' $t; sleep 11
echo "quiet: layout updated $(( $(n '^layout updated') - u ))" >> $O/steps.txt
start hello $P/.Main; r=$(n '^title AHL is running'); await 15 more '^title AHL is running' 0; menu again
trayend; i=$(n '^icon'); tray; await 20 more '^icon' $i && echo "a new tray has it" >> $O/steps.txt
g=$(n '^gone'); cfg put $S tray off; await 10 more '^gone' $g && echo "switched off" >> $O/steps.txt
i=$(n '^icon'); cfg put $S tray; await 10 more '^icon' $i && echo "switched on" >> $O/steps.txt
menu last; click 'Open AHL Settings'; await 20 grep -q "START u0 .*$S/" $L && echo "settings started" >> $O/steps.txt
g=$(n '^gone'); menu quit; click 'Quit AHL'; T0=$(date +%s); for i in $(seq 600); do kill -0 $BW 2> /dev/null || break; sleep 0.1; done
kill -0 $BW 2> /dev/null || echo "ended after $(( $(date +%s) - T0 )) s" >> $O/steps.txt
more '^gone' $g && echo "gone at the end" >> $O/steps.txt
world_stop
chk "without a tray: nothing, not a word" "[ ! -s $O/without.txt ]"
chk "a tray that comes later has the icon; a click opens the menu" "grep -q '^item .* /StatusNotifierItem' $TT && grep -q '^icon io.github.Jimbambuli.AHL-symbolic .*menu only' $TT"
TIME='[0-9]{1,2}:[0-9]{2}([^0-9][AP]M)?'
minutes() { grep -oE "$TIME" $1 | head -1 | sed 's/[^0-9APM:]/ /g' | { read t h; date -d "$t $h" +%s; }; }   # FILE: its first time of day
left() { echo $(( ($(minutes $O/menu-ends.txt) - $(minutes $O/ends-now.txt) + 86400) % 86400 / 60 )); }
chk "no app open: the head with the time of the end, AHL Settings, quit ($(head -1 $O/menu-none.txt))" "head -1 $O/menu-none.txt | grep -qE '^entry 1 disabled AHL ends at $TIME\$' && ! grep -q 'Only AHL Settings' $O/menu-none.txt && grep -qx 'entry 1 enabled Open AHL Settings' $O/menu-none.txt && tail -1 $O/menu-none.txt | grep -qx 'entry 1 enabled Quit AHL'"
chk "the open apps, the one used last first ($HL, $FL)" "[ \"\$(sed -n 2,3p $O/menu-open.txt)\" = \"\$(printf 'entry 1 enabled %s\\n' '$FL' '$HL')\" ]"
chk "a click brings the app's window to the front, with the desktop's token" "grep -qx 'hello in front' $O/steps.txt && grep -q 'wanted from the tray\$' $O/broker.log"
chk "a closed app is among the ones used recently, a click starts it" "grep -qx 'entry 1 submenu Recently used' $O/menu-recent.txt && grep -qx 'entry 2 enabled $FL' $O/menu-recent.txt && grep -qx 'perftest started' $O/steps.txt"
chk "an app open: AHL is running" "head -1 $O/menu-open.txt | grep -qx 'entry 1 disabled AHL is running' && head -1 $O/menu-again.txt | grep -qx 'entry 1 disabled AHL is running'"
chk "the last app closed: head, title and tooltip say when AHL ends, five minutes on ($(head -1 $O/menu-ends.txt), at $(cat $O/ends-now.txt))" \
  "grep -qE '^title AHL ends at $TIME\$' $TT && grep -qE '^tooltip AHL ends at $TIME\$' $TT && [ $(left) -ge 4 ] && [ $(left) -le 5 ]"
chk "the desktop hears of it once: no countdown ($(grep ^quiet $O/steps.txt))" "grep -qx 'quiet: layout updated 1' $O/steps.txt"
chk "set to always go on: head, title and tooltip say so" "head -1 $O/menu-always.txt | grep -qx 'entry 1 disabled AHL always keeps running' && grep -qx 'tooltip AHL always keeps running' $TT"
chk "the tray gone and there again (Plasma's restart)" "grep -qx 'a new tray has it' $O/steps.txt"
chk "the switch of AHL Settings: gone, back" "grep -qx 'switched off' $O/steps.txt && grep -qx 'switched on' $O/steps.txt"
chk "AHL Settings from the menu" "grep -qx 'settings started' $O/steps.txt"
chk "while AHL starts: the icon before Android's services, its menu only says so" "grep -qx 0 $O/early.txt && head -1 $O/menu-early.txt | grep -qx 'entry 1 disabled AHL is starting' && ! grep -q enabled $O/menu-early.txt && grep -qx 'entry 1 enabled Quit AHL' $O/menu-up.txt"
chk "while AHL ends: head and tooltip say so, the icon stays to the end" "grep -qx 'title AHL is ending' $TT && grep -qx 'tooltip AHL is ending' $TT && awk '/^title AHL is ending/ {e = NR} /^gone/ && e && !g {g = NR} /^item/ && e && !g {bad = 1} END {exit !(e && g > e && !bad)}' $TT"
chk "quit: AOSP's shutdown, the world ends, the icon with it ($(grep '^ended' $O/steps.txt))" "grep -q '^ended' $O/steps.txt && grep -qx 'gone at the end' $O/steps.txt && grep -q 'the user ends AHL (the tray)' $O/broker.log && grep -q 'ShutdownThread' $L"
world_end

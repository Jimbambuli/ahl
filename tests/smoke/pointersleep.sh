#!/bin/bash
# Smoke test "pointersleep": the desktop's pointer over an app's window while Android's display sleeps and wakes (the desktop idle, deskfake.py): its hover and its
# pressed button end with the display, the app gets the pointer again after it, and InputDispatcher sees one consistent stream (else it ends system_server).
# usage: pointersleep.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.gesturetest
rm -f $O/desk.ctl; mkfifo $O/desk.ctl; python3 -I $B/deskfake.py gnome $O/bus < $O/desk.ctl > $O/deskfake.log 2>&1 & DF=$!
exec 7> $O/desk.ctl; await 5 grep -q '^session ' $O/deskfake.log
export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^system //p' $O/deskfake.log) DBUS_SESSION_BUS_ADDRESS=$(sed -n 's/^session //p' $O/deskfake.log)
WORLD_MAX_S=${AHL_PART_LIMIT:-280} world_start; install_apks $B/gesturetest.apk
cnt() { applog $P | grep -cE "$1"; }
more() { [ $(cnt "$1") -gt $2 ]; }
offs() { grep -c 'Disabling AHL Wayland pointer' $L; }
server() { pgrep -s $BW -f '^/system/bin/app_process64.*ahl.D broker|^system_server' | head -1; }
wake() { dumpsys power | sed -n 's/^ *mWakefulness=//p' | head -1; }
is() { [ "$(wake)" = $1 ]; }
# the ends of a hover: the app's exit, or its window was stopped first (ViewRootImpl makes the exit a cancel then)
ends() { echo $(( $(cnt "$OUT") + $(grep -c 'Cancelling event (window is stopped):MotionEvent' $L) )); }
IN='hover ACTION_HOVER_ENTER' OUT='hover ACTION_HOVER_EXIT' DOWN='touch ACTION_DOWN' UP='touch ACTION_(UP|CANCEL)'
place() { screenshot $O/shot-$1.png; python3 -I $B/windowshot.py $O/shot-$1.png 3366cc > $O/areas-$1.txt 2>&1
  read -r X Y < <(awk '$1 == "area" && $4 * $5 > m {m = $4 * $5; x = $2 + int($4 / 2); y = $3 + int($5 / 2)} END {if (m) print x, y}' $O/areas-$1.txt); }
asleep() { local n=$(offs); echo "idle true" >&7; await 20 is Asleep && await 10 eval "[ \$(offs) -gt $n ]"; }   # the reader disabled the pointer
awake() { echo "idle false" >&7; await 20 is Awake; sleep 1; }
# got PATTERN STEPS: a new line of the app's log after the pointer's steps
got() { local p=$1 n=$(cnt "$1"); shift; input "$@"; await 5 more "$p" $n; }
start main $P/.Main; waitfor "hwc3-wayland: -> broker: shown" 20; sleep 2; place main
$T/own/bin/fakein sleep 600000 > $O/seat.txt 2>&1 &   # the seat keeps its pointer between the steps
SS=$(server); input abs 5 5 sleep 200; seen=1; got "$IN" abs $X $Y sleep 200 && seen=0
ended=0 stayed=0 came=0 click=0 R=${ROUNDS:-4}
for i in $(seq $R); do
  n=$(ends); asleep && await 5 eval "[ \$(ends) -gt $n ]" && ended=$((ended + 1)); awake
  got "$DOWN" abs $((X + 10 * i)) $Y sleep 100 btn 273 1 sleep 100 btn 273 0 sleep 100 && stayed=$((stayed + 1))   # it never left the window
  got "$OUT" abs 5 5 sleep 200; got "$IN" abs $X $Y sleep 200 && came=$((came + 1))
  got "$UP" btn 272 1 sleep 50 btn 272 0 sleep 100 && click=$((click + 1))
done
# a button held as the display goes to sleep, let go while it sleeps
input abs $X $Y sleep 200; held=1 after=1; n=$(cnt "$UP") d=$(cnt "$DOWN"); input btn 273 1 sleep 12000 btn 273 0 & HOLD=$!
await 5 more "$DOWN" $d && asleep && await 5 more "$UP" $n && held=0
wait $HOLD; awake; got "$DOWN" abs $((X + 5)) $Y sleep 100 btn 273 1 sleep 100 btn 273 0 && after=0
# it leaves the window while the display sleeps, and comes back
asleep; input abs 5 5 sleep 200; awake; back=1; got "$DOWN" abs $X $Y sleep 100 btn 273 1 sleep 100 btn 273 0 sleep 100 && back=0
# the window under it ends while the display sleeps, another one opens below it
asleep; sh activity force-stop $P > $O/stop.txt 2>&1; sleep 1; awake; start again $P/.Main; sleep 2; place again
input abs 5 5 sleep 200; new=1; got "$IN" abs $X $Y sleep 300 && new=0
SE=$(server); grep -aE 'Expected ACTION_HOVER_MOVE|F InputDispatcher|Got hover event|FATAL EXCEPTION IN SYSTEM' $L > $O/fatal.txt
world_stop; exec 7>&-; kill $DF 2>/dev/null; wait $DF 2>/dev/null
chk "the pointer hovers over the app's window" "[ $seen = 0 ]"
chk "the display goes to sleep below it: the app's hover ends ($ended of $R)" "[ $ended = $R ]"
chk "... awake again, the pointer moves and presses in the window it never left: the app has it again ($stayed of $R)" "[ $stayed = $R ]"
chk "... it leaves and comes back ($came of $R), a click arrives ($click of $R)" "[ $came = $R ] && [ $click = $R ]"
chk "a button held as the display goes to sleep: its press ends for the app" "[ $held = 0 ]"
chk "... let go meanwhile, the next press arrives" "[ $after = 0 ]"
chk "the pointer left while the display slept: back in the window its press arrives" "[ $back = 0 ]"
chk "its window ended while the display slept: it hovers over the next one" "[ $new = 0 ]"
chk "InputDispatcher found no inconsistent hover, system_server is the same process (${SS:-none}, ${SE:-none})" "[ ! -s $O/fatal.txt ] && [ -n '$SS' ] && [ '$SS' = '$SE' ]"
world_end

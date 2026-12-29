#!/bin/bash
# Smoke test "turn": the desktop's display turns as a phone's does (KWin, 1080x2400 at scale 3): Android's display has the new shape, a maximized and a fullscreen window
# fill it, a finger arrives where it touches, the app's process stays; turned quickly several times, too. A game made for a landscape screen is not resized.
# usage: turn.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
G=io.github.jimbambuli.ahl.gesturetest F=$T/own/bin/fakein; rm -f $O/steps.txt $O/drive.txt
export WORLD_OUTPUT=1080x2400; WORLD_SCALE=3 WORLD_MAX_S=380 world_start
note() { echo "$*" >> $O/steps.txt; }
drive() { python3 -I $B/appdrive.py $O $L $O $F "$@" >> $O/drive.txt 2>&1; }
turn() { kscreen-doctor output.1.rotation.$1 >> $O/drive.txt 2>&1; sleep ${2:-0}; }
shape() { dumpsys window displays | grep -m1 -oE 'cur=[0-9]+x[0-9]+' | cut -d= -f2; }
shaped() { [ "$(shape)" = $1 ]; }
task() { dumpsys activity activities | grep -A60 "Task{.*$G" | grep -m1 -oE 'mBounds=Rect\([^)]*\)'; }
filled() {   # NAME: the screen's size and the box of what is drawn on it (the test desktop itself is black)
  spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1
  python3 -I -c "import sys; from PIL import Image; i = Image.open(sys.argv[1]).convert('RGB'); print(*i.size, *(i.getbbox() or (0, 0, 0, 0)))" $O/shot-$1.png
}
touched() { tail -n +$1 $L | grep -aqiE 'GEST .*down'; }
state() {   # NAME WxH X Y: Android's shape, the task, what is drawn, a finger at the output's logical X, Y
  await 10 shaped $2; sleep 3; local m
  note "$1 display $(shape) task $(task) drawn $(filled $1)"
  m=$(($(wc -l < $L) + 1)); $F tdown 0 $3 $4 tframe sleep 80 tup 0 tframe sleep 100 >> $O/drive.txt 2>&1
  await 5 touched $m; note "$1 touch $(($3 * 3)) $(($4 * 3)): $(tail -n +$m $L | grep -ai 'GEST .*down' | head -1 | sed 's/.*GEST *: //' | cut -c1-140)"
}
pidnow() { dumpsys activity processes | grep -m1 -oE "[0-9]+:$G/" | cut -d: -f1; }
$F hold & FH=$!   # a seat with a touch screen for the whole test
install_apks $B/gesturetest.apk
start gest $G/.Main; sleep 2; drive $G maximize:1; P1=$(pidnow)
state upright 1080x2400 100 600
turn left; state across 2400x1080 700 200
turn none; state back 1080x2400 300 700
turn left; turn none; turn left; state quick 2400x1080 700 300
now=left next=none   # twelve times three turns in a row, the later ones while Android still takes the first
for gap in 0 0.01 0.02 0.03 0.05 0.08 0 0.01 0.02 0.03 0.05 0.08; do
  turn $next $gap; turn $now $gap; turn $next; x=$now; now=$next next=$x
  n=2400x1080; [ $now = left ] || n=1080x2400
  if await 5 shaped $n; then note "row $gap ok"; else note "row $gap $(shape), not $n"; fi
done
state many 2400x1080 700 300
drive $G fullscreen:1; sleep 1; state full 2400x1080 750 340
turn none; state fullback 1080x2400 340 750
P2=$(pidnow); kill $FH; world_stop
for x in "upright 1080 2400" "across 2400 1080" "back 1080 2400" "quick 2400 1080" "many 2400 1080" "full 2400 1080" "fullback 1080 2400"; do set -- $x
  l=$(grep "^$1 display" $O/steps.txt)
  chk "$1: Android's display is $2x$3, the window fills the screen (${l#* })" "[[ '$l' == '$1 display $2x$3 '*' drawn $2 $3 0 0 $2 $3' ]]"
  # the desktop's title bar above the app's area, as high as its theme and font make it (at most 60 dp); none in fullscreen
  b=$(sed -nE 's/.*mBounds=Rect\(0, 0 - [0-9]+, ([0-9]+)\).*/\1/p' <<< "$l"); b=$(($3 - ${b:-0})); [ $b -gt 0 ] && [ $b -le 180 ] || b=9999; [[ $1 = full* ]] && b=0
  l=$(sed -n "s/^$1 touch //p" $O/steps.txt)
  chk "$1: a finger arrives where it touches ($l)" "python3 -I -c 'import re, sys
n = [float(x) for x in re.findall(r\"[0-9]+(?:\\.[0-9]+)?\", sys.argv[1])]; sys.exit(not any(abs(n[i] - n[0]) <= 3 and abs(n[i + 1] + int(sys.argv[2]) - n[1]) <= 3 for i in range(2, len(n) - 1)))' '$l' $b"
done
chk "turned three times in a row, Android's display ends as the output does ($(grep -c '^row .* ok$' $O/steps.txt) of 12)" "[ $(grep -c '^row .* ok$' $O/steps.txt) = 12 ]"
chk "the app's process is the same all the time ($P1, $P2), no ANR, no crash" "[ -n '$P1' ] && [ '$P1' = '$P2' ] && ! grep -aqE 'ANR in|FATAL EXCEPTION' $L"
world_end

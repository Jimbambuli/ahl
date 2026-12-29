#!/bin/bash
# Smoke test "sizechoice": which size an app's next window has (KWin, 1600x1000): the user's later choice counts, the drag of its window or AHL Settings' size (AppConfig size);
# a turned display that cuts a free window is no choice: turned back the window has its size again. Fullscreen from the start in the world's first window, asked for after its first configure.
# (KWin cuts and restores by itself, but not after a drag or a move of the window: then AHL does.)
# usage: sizechoice.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
G=io.github.jimbambuli.ahl.gesturetest F=$T/own/bin/fakein; rm -f $O/steps.txt $O/drive.txt
export WORLD_OUTPUT=1600x1000; WORLD_MAX_S=480 world_start
note() { echo "$*" >> $O/steps.txt; }
drive() { python3 -I $B/appdrive.py $O $L $O $F $G "$@" >> $O/drive.txt 2>&1; }
config() { timeout 60 $T/own/bin/ahl sandbox am config "$@" 2>> $O/drive.txt; }
size() { config get $G | sed -n 's/^ *size=//p'; }
geo() { drive geo:; awk '/^GEO / {print $(NF-4) "x" $(NF-3)}' $O/drive.txt | tail -1; }
shape() { dumpsys window displays | grep -m1 -oE 'cur=[0-9]+x[0-9]+' | cut -d= -f2; }
shaped() { [ "$(shape)" = $1 ]; }
turn() { kscreen-doctor output.1.rotation.$1 >> $O/drive.txt 2>&1; await 10 shaped $2; sleep 3; }
open() { start $1 $G/.Main; sleep 2; }
shut() { local n=$(grep -c 'hwc3-wayland: -> broker: gone ' $L); drive close:; waitfor 'hwc3-wayland: -> broker: gone ' 10 $((n + 1)); sleep 2; }
install_apks $B/gesturetest.apk
# the world's first window: fullscreen as it was closed
config put $G fullscreen 1 > /dev/null; open full; note "first $(geo) sizes $(grep -oE 'task [0-9]+ at [0-9,]+ [0-9]+x[0-9]+' $L | tail -2 | awk '{print $NF}' | tr '\n' ' ')"
drive fullscreen:0; sleep 2; shut; note "first closed fullscreen $(config get $G | sed -n 's/^ *fullscreen=//p')|"
config put $G fullscreen > /dev/null; config put $G size > /dev/null
# dragged, then AHL Settings' size, then closed; the window restored from maximized is still the older size
open older; drive resize:700,500; sleep 2; config put $G size 640x480 > /dev/null; drive maximize:1; sleep 2; drive maximize:0; sleep 2; note "older window $(geo)"; shut; note "older $(size)"
# AHL Settings' size, then dragged
open later; config put $G size 600x450 > /dev/null; drive resize:720,520; sleep 2; shut; note "later $(size)"
# in fullscreen: the size set there stays, though the desktop tells the window's states again
open infull; drive fullscreen:1; sleep 2; config put $G size 660x440 > /dev/null; drive minimize:1; sleep 1; drive minimize:0; sleep 1; drive fullscreen:0; sleep 2; shut; note "infull $(size)"
# turned: cut, back
open turned; drive move:100,100; drive resize:1300,600; sleep 2; note "turned before $(geo) task $(shape)"
turn left 1000x1600; note "turned cut $(geo)"; turn none 1600x1000; note "turned back $(geo)"
turn left 1000x1600; geo > /dev/null; Y=$(awk '/^GEO / {print int($(NF-5)) - 15}' $O/drive.txt | tail -1)   # its title bar
$F abs 300 $Y sleep 200 btn 272 1 sleep 200 abs 320 $((Y + 60)) sleep 200 abs 340 $((Y + 120)) sleep 200 btn 272 0 sleep 300 >> $O/drive.txt 2>&1
note "moved $(geo)"; turn none 1600x1000; note "moved back $(geo)"
turn left 1000x1600; shut; note "turned closed $(size)"; turn none 1600x1000
# sized by the user while turned: that stays
open own; drive move:100,100; drive resize:1300,600; sleep 2; turn left 1000x1600; drive move:-60,100 edge:-300; sleep 2; note "own turned $(geo)"; turn none 1600x1000; note "own $(geo)"; shut; note "own closed $(size)"
# a desktop that maximizes every new window (KWin with a rule, as a phone's shell does): the world's first window, remembered in fullscreen, is not asked into it
config put $G fullscreen 1 > /dev/null
WH=$H WKEEP=1 world_stop; cp $L $O/logcat-1.txt; cp $O/broker.log $O/broker-1.txt; mkdir -p $XDG_CONFIG_HOME
printf '[General]\ncount=1\nrules=all\n\n[all]\nDescription=all\ntypes=1\nmaximizehoriz=true\nmaximizehorizrule=3\nmaximizevert=true\nmaximizevertrule=3\n' > $XDG_CONFIG_HOME/kwinrulesrc
WH=$H world_start; config get $G > $O/config-max.txt; open max; note "max $(geo) $(grep -oE 'broker: state [0-9]+ .*' $L | cut -d' ' -f4- | sort -u | tr '\n' ' ')|"
world_stop
OWN=$(sed -n 's/^own turned //p' $O/steps.txt)
st() { grep -qE "^$1\$" $O/steps.txt; }
is() { grep "^$1" $O/steps.txt | tr '\n' ' '; }
chk "the world's first window starts in fullscreen ($(is first))" "st 'first 1600x1000 .*' && grep -q 'fullscreen from the start, the desktop does not maximize' $O/logcat-1.txt"
chk "... shown at no other size first" "[ \"\$(grep -E 'first frame|task [0-9]+ at ' $O/logcat-1.txt | grep -c .)\" -gt 0 ] && ! grep -qE 'hwc3-wayland: task [0-9]+: toplevel configured' <(sed '/fullscreen from the start, the desktop/q' $O/logcat-1.txt)"
chk "... left before it is closed: no longer remembered" "st 'first closed fullscreen (null)?\\|'"
chk "AHL Settings' size counts, not the window's older one ($(is older))" "st 'older window 700x500' && st 'older 640x480'"
chk "a window sized after it counts ($(is later))" "st 'later 720x520'"
chk "a size set while the window is fullscreen stays ($(is infull))" "st 'infull 660x440'"
chk "the turned display cuts the free window, turned back it has its size ($(is turned))" "st 'turned before 1300x600 .*' && grep -qE '^turned cut ([1-9]?[0-9]{2}|1000)x600' $O/steps.txt && st 'turned back 1300x600'"
chk "... also when it was moved meanwhile ($(is moved))" "st 'moved back 1300x600' && grep -q 'has its own size again' $O/broker-1.txt"
chk "... closed while cut: the user's size is remembered" "st 'turned closed 1300x600'"
chk "... sized by the user while turned: it stays ($(is own))" "[ -n '$OWN' ] && [ '$OWN' != 1000x600 ] && st 'own $OWN' && st 'own closed $OWN'"
chk "where the desktop maximizes every window the world's first one is maximized, never fullscreen ($(is max))" "grep -q '^ *fullscreen=1' $O/config-max.txt && grep -qE '^max 1600x[0-9]+ maximized' $O/steps.txt && ! grep -q '^max .*fullscreen' $O/steps.txt"
world_end

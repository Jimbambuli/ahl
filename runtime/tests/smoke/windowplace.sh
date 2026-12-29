#!/bin/bash
# Smoke test "windowplace": an app's window opens where it was and as large as it was, start after start (KWin's sessions; Mutter: the size alone).
# The size has two keepers, the desktop's session and the app's setting: after each step both have the same one.
# usage: windowplace.sh TREE OUTDIR AHL-SETTINGS-APK [STARTS]; env WORLD_SCALE (default 1.5), PLACE_BAR (the window bar: system, back, nav), PLACE_APPS (settings hello game), PLACE_CASES (hand chosen activity android max stop kill), PLACE_PORTAL=1 (the app ids of a Flatpak: AHL Settings' is the product's)
. $(dirname $(readlink -f $0))/world.sh; WORLD_OUTPUT=2560x1440; world_init "$1" "$2" desktop -- "$@"
ST=io.github.jimbambuli.ahl.settings; HE=io.github.jimbambuli.ahl.hello; FX=io.github.jimbambuli.ahl.fix; N=${4:-5}; export WORLD_SCALE=${WORLD_SCALE:-1.5}
export XDG_CURRENT_DESKTOP=KDE
if [ ! -f "$3" ]; then echo "FAIL AHL Settings' APK (AHL_SETTINGS_APK) missing" >> $O/summary.txt; ok=1; world_end; fi
WARGS=(--setenv XDG_CURRENT_DESKTOP KDE --ro-bind $(readlink -f $3) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk)
[ -z "$PLACE_PORTAL" ] || WARGS+=(--setenv AHL_DESKTOP_DATA portal)
world_start "${WARGS[@]}"
: > $O/place.txt
config() { timeout 60 $T/own/bin/ahl sandbox am config "$@" >> $O/drive.txt 2>&1; }
appid() { [ -n "$PLACE_PORTAL" ] || { echo $1; return; }; [ $1 = $ST ] && echo io.github.Jimbambuli.AHL || echo io.github.Jimbambuli.AHL.$1; }
main() { case $1 in $ST) echo $1/.MainActivity;; $FX) echo $1/.Game;; *) echo $1/.Main;; esac; }
win() { python3 -I $(dirname $(readlink -f $0))/windowplace.py $O $2 $(appid $1) "${@:3}"; }
task() { grep -aoE "hwc3-wayland: task [0-9]+: xdg_toplevel \"[^\"]*\" app id $(appid $1) " $L | tail -1 | grep -oE 'task [0-9]+' | cut -d' ' -f2; }
stored() { sed -n "s/^$1 $2 //p" $H/broker/system/app-config; }
say() { echo "$*" >> $O/place.txt; }
settled() {   # APP: its window's "X Y W H CW CH" once it stays the same for a second
  local a b= n=0 i; for i in $(seq 60); do a=$(win $1 get); if [ "$a" = "$b" ] && [ "$a" != none ]; then n=$((n + 1)); [ $n -ge 4 ] && break; else n=0; fi; b=$a; sleep 0.25; done; echo $a; }
launch() { sh activity start-activity -W -n $(main $1) >> $O/drive.txt 2>&1; }
gone() { [ "$(win $1 get)" = none ]; }
closed() {   # APP [HOW]: its window goes: its close button, "stop": the app stopped by force
  if [ "$2" = stop ]; then sh activity force-stop $1; else sh ahl.desktop_tasks request $(task $1) close; fi >> $O/drive.txt 2>&1
  await 10 gone $1; sleep 0.8; }
same() {   # APP WHAT EXPECTED: "X Y CW CH", both keepers' size
  local x y w h cw ch; read -r x y w h cw ch <<< "$(settled $1)"
  say "$1 $2: $x $y $cw $ch, frame $w $h, stored $(stored $1 size) (expected $3)"
  near "$x $y $cw $ch" "$3" && await 5 stores $1 "$cw" "$ch"; }
stores() {   # APP W H: the app's setting; of a game that is not resizable without the world's caption
  local w h; IFS=x read -r w h <<< "$(stored $1 size)"
  if [ $1 = $FX ]; then near "$w ${h:-0}" "$2 $(awk -v h=$3 'BEGIN {print h - 48}')"; else near "$w ${h:-0}" "$2 $3"; fi; }
near() { awk -v a="$1" -v b="$2" 'BEGIN {n = split(a, x, " "); if (n < 2 || n != split(b, y, " ")) exit 1; for (i in x) if (x[i] - y[i] > 1 || y[i] - x[i] > 1) exit 1}'; }   # to a pixel of the desktop's
now() { settled $1 | awk '{print $1, $2, $5, $6}'; }
starts() {   # APP WHAT EXPECTED [HOW]: N starts, each at that place in that size
  local i good=0; for i in $(seq $N); do launch $1; same $1 "$2, start $i" "$3" && good=$((good + 1)); closed $1 $4; done
  chk "$1: $2: $good of $N starts at the same place in the same size ($3)" "[ $good = $N ] && [ -n '$3' ]"; }

install_apks $B/hello.apk $B/fix.apk
config put $FX bar back   # a game that is not resizable, between the world's bars
config put $ST background always; [ -z "$PLACE_BAR" ] || config put $ST bar $PLACE_BAR; [ -z "$PLACE_BAR" ] || config put $HE bar $PLACE_BAR
has() { [ $A != $FX ] || [ $1 = hand ] || return 1; [[ " ${PLACE_CASES:-hand chosen activity android max stop kill} " == *" $1 "* ]]; }
for a in ${PLACE_APPS:-settings hello game}; do
  case $a in settings) A=$ST;; hello) A=$HE;; game) A=$FX;; *) A=$a;; esac
  launch $A; settled $A > /dev/null
  # by hand: the desktop moves and sizes it
  win $A set 600 300 900 700; E=$(now $A); say "$A by hand: $E"; closed $A
  chk "$A: the desktop's session of its windows is kept" "[ -n '$(stored $A session)' ]"
  ! has hand || starts $A "size by hand" "$E"
  if has chosen; then   # chosen in AHL Settings: larger, then smaller
  for s in 1000x600 700x500; do
    config put $A size $s; W=$(cut -d' ' -f1,2 <<< "$E")
    starts $A "size $s chosen in AHL Settings" "$W ${s/x/ }"; E="$W ${s/x/ }"; done
  # chosen while its window is open: of the next one
  launch $A; settled $A > /dev/null; config put $A size 800x550; closed $A; E="$W 800 550"; starts $A "size chosen while it is open" "$E"
  fi
  if has activity; then   # its launcher icon again, Android starts into its task: the window stays
  read -r x y _ <<< "$E"; config put $A size 750x450; E="$x $y 750 450"; launch $A; same $A "before another activity" "$E"
  sh activity start-activity -n $(main $A) --activity-clear-top >> $O/drive.txt 2>&1; sleep 1
  chk "$A: another activity started into its task leaves its window as it is" "same $A 'another activity' '$E'"; closed $A
  starts $A "after another activity" "$E"
  fi
  if has android; then   # the app's side sizes its task: the desktop keeps the window's middle, and both keep the new size
  launch $A; settled $A > /dev/null; sh activity task resize $(task $A) 0 0 1200 900 >> $O/drive.txt 2>&1; sleep 1; E=$(now $A); say "$A sized by Android: $E"; closed $A
  chk "$A: sized by Android itself: its window has the size ($E)" "[ '$(cut -d' ' -f3 <<< "$E")' = $(python3 -c "print('%g' % round(1200 / $WORLD_SCALE))") ]"
  starts $A "sized by Android itself" "$E"
  fi
  if has max; then   # maximized and back
  launch $A; settled $A > /dev/null; win $A do 'w.setMaximize(true, true);'; settled $A > /dev/null; win $A do 'w.setMaximize(false, false);'
  chk "$A: maximized and back: its place and size again" "same $A 'maximized and back' '$E'"; closed $A
  starts $A "maximized and back" "$E"
  # closed maximized: it opens maximized; a size chosen since then: a window of that size
  launch $A; settled $A > /dev/null; win $A do 'w.setMaximize(true, true);'; M=$(now $A); closed $A; launch $A; E=$(now $A); say "$A closed maximized: $M, opens: $E"
  chk "$A: closed maximized it opens maximized ($E)" "near '$E' '$M'"; win $A do 'w.setMaximize(false, false);'; E=$(now $A); say "$A ... then restored: $E"; closed $A
  starts $A "closed maximized, then restored" "$E"
  launch $A; settled $A > /dev/null; win $A do 'w.setMaximize(true, true);'; settled $A > /dev/null; closed $A; config put $A size 900x600; launch $A; E=$(now $A); say "$A closed maximized, 900x600 chosen: $E"; closed $A
  chk "$A: closed maximized, then a size chosen in AHL Settings: it opens at that size ($E)" "[ '$(cut -d' ' -f3- <<< "$E")' = '900 600' ]"
  starts $A "closed maximized, a size chosen" "$E"
  # chosen while it is open, maximized and back since then: still the next one's
  launch $A; settled $A > /dev/null; config put $A size 850x500; win $A do 'w.setMaximize(true, true);'; settled $A > /dev/null; win $A do 'w.setMaximize(false, false);'; settled $A > /dev/null; closed $A
  read -r x y _ <<< "$E"; E="$x $y 850 500"; starts $A "size chosen while it is open, maximized since then" "$E"
  # closed fullscreen: it opens fullscreen; out of it, the desktop's size is the one kept
  launch $A; settled $A > /dev/null; win $A do 'w.fullScreen = true;'; M=$(now $A); closed $A; launch $A; E=$(now $A); say "$A closed fullscreen: $M, opens: $E"
  chk "$A: closed fullscreen it opens fullscreen ($E)" "near '$E' '$M' && near '$M' '0 0 $(python3 -c "print(2560 / $WORLD_SCALE, 1440 / $WORLD_SCALE)")'"; win $A do 'w.fullScreen = false;'; E=$(now $A); say "$A ... then a window: $E"; closed $A
  starts $A "closed fullscreen, then a window" "$E"
  fi
  if has stop; then   # stopped by force, sized just before
  launch $A; settled $A > /dev/null; win $A set 500 200 950 650; sleep 0.3; E=$(now $A); closed $A stop
  starts $A "stopped by force" "$E" stop
  fi
done
A=$HE; if has kill; then   # the world ends at once, a window just sized (its last size not written yet): the desktop's session has it
launch $A; settled $A > /dev/null; win $A set 400 250 1000 700; E=$(now $A); say "$A the world is killed: $E"
win $A set 420 270 880 620; sleep 0.25; E="420 270 880 $(awk -v h=620 -v f="$(win $A get)" 'BEGIN {split(f, a, " "); print h - a[4] + a[6]}')"
kill -KILL -- -$BW; await 10 gone $A; say "$A stored as it was killed: $(stored $A size), its window $E"
mv $O/logcat.txt $O/logcat-1.txt; mv $O/broker.log $O/broker-1.log; kill $KP; wait $KP 2> /dev/null
WH=$H; world_start "${WARGS[@]}"
starts $A "the world killed" "$E"
fi
chk "no window waited in vain for its size" "! cat $O/logcat*.txt | grep -q 'not at its restored size'"
world_stop; world_end

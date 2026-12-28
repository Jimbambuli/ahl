#!/bin/bash
# Smoke test "overlay": apps' overlays (TYPE_APPLICATION_OVERLAY, a toast view of an app's own) lie on the desktop's active Android window, cut to it, and nowhere without one.
# Covers place at the edge of a small window, clicks on it, beside it and through it (AOSP's limit of opacity), a drag, keys, the change between windows, resize, maximized, fullscreen, a turned screen (KWin).
# env AHL_TEST_COMPOSITOR=kwin (default) | mutter
# usage: overlay.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
C=${AHL_TEST_COMPOSITOR:-kwin}; P=io.github.jimbambuli.ahl.hello; V=io.github.jimbambuli.ahl.prov; F=$T/own/bin/fakein
world_start
drive() { python3 -I $B/appdrive.py $O $L $O $F $P "$@" >> $O/drive.txt 2>&1; }   # KWin: the desktop's own actions on hello's newest window
shot() { screenshot $O/shot-$1.png; }
area() { python3 -I $B/windowshot.py $O/shot-$1.png $2 | awk '$1 == "area" && $4 * $5 > m {m = $4 * $5; a = $2 " " $3 " " $4 " " $5} END {print a}'; }   # NAME RRGGBB: the largest area, X Y W H
click() { input abs $1 $2 sleep 100 btn 272 1 sleep 60 btn 272 0 sleep 300; }
press() { input key $1 1 sleep 40 key $1 0 sleep 300; }
combo() { local k; local a=(); for k; do a+=(key $k 1); done; for k; do a+=(key $k 0); done; input "${a[@]}" sleep 600; }
lines() { grep -cE "$1" $L; }
overlay() {   # KIND | --remove: prov shows that overlay in place of the one before; its window in OV
  local n=$(lines "RCV $V overlay (shown|removed)")
  if [ "$1" = --remove ]; then set -- --ez remove true; elif [ -n "$1" ]; then set -- --es kind $1; fi
  sh activity broadcast -a io.github.jimbambuli.ahl.OVERLAY -n $V/$P.Rcv "$@" >> $O/overlay.txt 2>&1
  await 10 eval "[ \$(lines 'RCV $V overlay (shown|removed)') -gt $n ]"; sleep 1.5
  OV=$(grep -oE 'hwc3-wayland: task -[0-9]+: an overlay of uid' $L | tail -1 | awk '{print $3}' | tr -d :)
}
place() { grep -oE -- "hwc3-wayland: task $1: at .* on task [0-9]+'s window, [0-9]+x[0-9]+" $L | tail -1 | sed -E "s/.* at (-?[0-9]+),(-?[0-9]+) on task ([0-9]+)'s window, ([0-9]+)x([0-9]+)/\1 \2 \3 \4 \5/"; }   # OVERLAY: X Y TASK W H
size() { grep -oE "hwc3-wayland: task $1 at [0-9]+,[0-9]+ [0-9]+x[0-9]+" $L | tail -1 | sed 's/.* //; s/x/ /'; }   # TASK: W H
active() { grep -oE 'hwc3-wayland: -> broker: focus [0-9]+' $L | tail -1 | awk '{print $NF}'; }
newtask() { local n=$(lines 'hwc3-wayland: -> broker: shown [0-9]+'); sh activity start-activity -f 0x18000000 -n $P/.Main > /dev/null 2>&1
  await 30 eval "[ \$(lines 'hwc3-wayland: -> broker: shown [0-9]+') -gt $n ]"; sleep 1; grep -oE 'hwc3-wayland: -> broker: shown [0-9]+' $L | tail -1 | awk '{print $NF}'; }
touches() { lines "HELLO touch ACTION_DOWN at [0-9]+,[0-9]+ task $1"; }

install_apks $B/hello.apk $B/prov.apk; sh appops set $V SYSTEM_ALERT_WINDOW allow >> $O/install.txt 2>&1
start hello $P/.Main; waitfor "hwc3-wayland: -> broker: shown" 30; sleep 1
T1=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | head -1 | awk '{print $3}' | tr -d :)
shot one; read -r X Y W H1 <<< "$(area one 2a7f62)"; click $((X + W / 2)) $((Y + H1 / 2)); waitfor "hwc3-wayland: -> broker: focus $T1" 10
if [ $C = kwin ]; then drive move:40,40 resize:600,700; sleep 2; fi
shot one; read -r X Y W H1 <<< "$(area one 2a7f62)"; CX=$((X + W / 2)); CY=$((Y + H1 * 3 / 4))
timeout 60 $T/own/bin/ahl sandbox am cmd dumpsys activity containers > $O/containers.txt 2>&1

# a bubble an app puts at the screen's right edge: at the window's
overlay bubble; B1=$OV; shot bubble; read -r OX OY OW OH <<< "$(area bubble 00838f)"; read -r PX PY PT PW PH <<< "$(place $B1)"; read -r TW TH <<< "$(size $T1)"; BAR=$((${PY:-0} - 200))   # the world's bar in the window (Mutter)
chk "an overlay at the screen's right edge (prov, no window of its own): on the active window of task $T1 ($TW x $TH), at its right edge: ${PX:-?},${PY:-?} ${PW:-?}x${PH:-?}" "[ '$PT' = '$T1' ] && [ $((${PX:-0} + 120)) = '$TW' ] && [ '$PW $PH' = '120 120' ]"
chk "... on the screen teal at ${OX:-?},${OY:-?} ${OW:-?}x${OH:-?} there, no window of the desktop's own" "[ -n '$OH' ] && [ ${OW:-0} -ge 104 ] && [ ${OH:-0} -ge 104 ] && [ $((${OX:-0} + ${OW:-0})) -ge $((X + W - 16)) ] && [ $((${OX:-0} + ${OW:-0})) -le $((X + W + 16)) ] && ! grep -qE 'hwc3-wayland: task $B1: (xdg_toplevel|a layer)' $L"
n=$(touches $T1); t=$(lines 'RCV overlay touch ACTION_UP moved 0,0'); click $((OX + OW / 2)) $((OY + OH / 2))
chk "a click on it is the overlay's, not the app's under it" "[ \$(lines 'RCV overlay touch ACTION_UP moved 0,0') = $((t + 1)) ] && [ \$(touches $T1) = $n ]"
click $CX $CY; chk "a click beside it is the app's" "[ \$(touches $T1) = $((n + 1)) ] && [ \$(lines 'RCV overlay touch ACTION_UP moved 0,0') = $((t + 1)) ]"
NL=$(wc -l < $L); a=(abs $((OX + OW / 2)) $((OY + OH / 2)) sleep 100 btn 272 1 sleep 60)
for i in $(seq 40); do a+=(abs $((OX + OW / 2 - 5 * i)) $((OY + OH / 2 + 3 * i)) sleep 16); done
a+=(sleep 100 abs $((OX + OW / 2 - 199)) $((OY + OH / 2 + 120)) sleep 100 abs $((OX + OW / 2 - 200)) $((OY + OH / 2 + 120)))   # slow at its end: Android extrapolates a fast pointer (by 2 px here), and takes that back
input "${a[@]}" sleep 100 btn 272 0 sleep 500
read -r DX DY _ <<< "$(place $B1)"
tail -n +$((NL + 1)) $L | grep -oE -- "task $B1: at -?[0-9]+,-?[0-9]+ on" | sed 's/.* at //; s/ on//; s/,/ /' > $O/drag.txt
BACK=$(awk 'NR > 1 && ($1 > x + 3 || $2 < y - 3) {b++} {x = $1; y = $2} END {print b + 0}' $O/drag.txt)
chk "a drag moves it with the pointer, by -200,+120: from ${PX:-?},${PY:-?} to ${DX:-?},${DY:-?}, $(wc -l < $O/drag.txt) places on the way, $BACK of them backwards" "[ $((${PX:-0} - 200)) = '$DX' ] && [ $((${PY:-0} + 120)) = '$DY' ] && [ \$(wc -l < $O/drag.txt) -ge 10 ] && [ $BACK = 0 ]"

# another window of Android's: the overlay is on the active one alone
T2=$(newtask); if [ $C = kwin ]; then drive move:800,300; fi; sleep 1
[ "$(active)" = "$T2" ] || { if [ $C = kwin ]; then drive tapxy:60,60; else combo 56 15; fi; sleep 1; }
sleep 1; shot second; read -r _ _ PT _ <<< "$(place $B1)"
n2=$(python3 -I $B/windowshot.py $O/shot-second.png 00838f | grep -c '^area ')
chk "another window active (task $T2): the overlay is on it ($PT), once on the screen ($n2)" "[ '$(active)' = '$T2' ] && [ '$PT' = '$T2' ] && [ '$n2' = 1 ]"
sh activity stack remove $T2 > /dev/null 2>&1; waitfor "hwc3-wayland: -> broker: gone $T2( |\$)" 10; sleep 1
[ "$(active)" = "$T1" ] && [ $C = mutter ] || click $CX $CY; sleep 1; shot back; read -r _ _ PT _ <<< "$(place $B1)"
chk "... and back on the first (${PT:-?}) when that is active again" "[ '$PT' = '$T1' ] && [ -n '$(area back 00838f)' ]"

# another program active
v=$(lines 'RCV overlay visibility [^0]'); $T/own/bin/testlaunch $P > $O/launch.txt 2>&1 & LP=$!
await 10 eval "[ \$(lines 'hwc3-wayland: -> broker: outside') -ge 1 ]"; sleep 1.5; shot outside; read -r HX HY HW HH <<< "$(area outside 2a7f62)"
chk "another program active: the overlay is on no window, hello's window is still there; for its app it stays visible" "[ -z '$(area outside 00838f)' ] && [ -n '$HH' ] && grep -q 'hwc3-wayland: task $B1: overlay destroyed' $L && [ \$(lines 'RCV overlay visibility [^0]') = $v ]"
kill $LP; wait $LP 2> /dev/null; sleep 1
[ "$(active)" = "$T1" ] && [ $C = mutter ] || click $CX $CY; sleep 1; shot inside
chk "... there again with the window" "[ -n '$(area inside 00838f)' ]"

# the window's size and states
if [ $C = kwin ]; then drive resize:420,480; sleep 2; shot small; read -r PX PY _ PW PH <<< "$(place $B1)"; read -r TW TH <<< "$(size $T1)"
  chk "a smaller window ($TW x $TH): the overlay stays whole within it, at ${PX:-?},${PY:-?} ${PW:-?}x${PH:-?}" "[ '$TW $TH' = '420 480' ] && [ '$PW $PH' = '120 120' ] && [ -n '$(area small 00838f)' ]"; fi
state() {   # NAME: the overlay lies whole within the window of the new state, and a click on it is its own
  sleep 2.5; shot $1; local t=$(lines 'RCV overlay touch ACTION_UP moved 0,0'); read -r PX PY _ PW PH <<< "$(place $B1)"; read -r TW TH <<< "$(size $T1)"; read -r OX OY OW OH <<< "$(area $1 00838f)"
  [ -n "$OH" ] && click $((OX + OW / 2)) $((OY + OH / 2))
  chk "$1 ($TW x $TH): the overlay on it at ${PX:-?},${PY:-?} ${PW:-?}x${PH:-?}, on the screen at ${OX:-?},${OY:-?}; a click on it is its own" "[ '$PW $PH' = '120 120' ] && [ -n '$OH' ] && [ \$(lines 'RCV overlay touch ACTION_UP moved 0,0') = $((t + 1)) ]"; }
if [ $C = kwin ]; then
  drive maximize:1; state maximized; overlay bubble; B1=$OV; read -r PX _ <<< "$(place $B1)"; read -r TW _ <<< "$(size $T1)"
  chk "... a new one is at its right edge (${PX:-?} of $TW)" "[ $((${PX:-0} + 120)) = '$TW' ]"
  drive fullscreen:1; state fullscreen; drive fullscreen:0; sleep 1; drive maximize:0; state restored
  kscreen-doctor output.1.rotation.left > $O/turn.txt 2>&1; sleep 3; state turned
  kscreen-doctor output.1.rotation.normal >> $O/turn.txt 2>&1; sleep 3; drive move:40,40 resize:600,700; state "turned-back"
else combo 125 103; state maximized; press 87; state fullscreen; press 87; sleep 1; combo 125 108; state restored; fi
overlay --remove; shot removed; chk "gone when its app removes it" "[ -z '$(area removed 00838f)' ]"

# keys, and what lies over the app without taking touches
X=$((OX - PX)); Y=$((OY - PY)); W=$TW; H1=$TH; CX=$((X + W / 2)); CY=$((Y + H1 * 3 / 4))   # hello's window, from the last overlay's place on it
k=$(lines "HELLO key up KEYCODE_A task $T1"); overlay field; press 30; click $CX $CY; n=$(lines 'RCV overlay key KEYCODE_A')
chk "an overlay that takes the keys has them over the active window, not the app under it" "[ $n = 1 ] && [ \$(lines 'HELLO key up KEYCODE_A task $T1') = $k ]"
overlay --remove; press 30; chk "... the app again when it is gone" "[ \$(lines 'HELLO key up KEYCODE_A task $T1') = $((k + 1)) ]"
shot before
differ() { python3 -I -c "
import sys, numpy as np; from PIL import Image
a, b = (np.asarray(Image.open(f).convert('RGB')).astype(int) for f in sys.argv[1:3]); d = np.abs(a - b).max(axis=2) > 24
x, y, w, h = (int(v) for v in sys.argv[3:7]); b = int(sys.argv[7]); i = d[y + b + 8:y + h - 8, x + 8:x + w - 8]; bar = d[y + 8:y + b - 8, x + 8:x + w - 8]; m = np.ones(d.shape, bool); m[max(0, y - 80):y + h + 80, max(0, x - 80):x + w + 80] = False
print('%.2f %.3f' % (i.mean(), max(d[m].mean(), bar.mean() if b > 16 else 0)))" $O/shot-before.png $O/shot-$1.png $X $Y $W $H1 $BAR 2>&1; }   # NAME: the parts of the pixels changed within the window and outside it (its bar too)
for kind in alpha0 zero clear filter; do
  n=$(touches $T1); k=$(lines "HELLO key up KEYCODE_A task $T1"); overlay $kind; shot $kind; click $CX $CY; press 30; read -r IN OUT <<< "$(differ $kind)"
  [ $kind = filter ] && SEEN="[ '$IN' = 1.00 ]" || SEEN="[ '$IN' = 0.00 ]"
  chk "an overlay without focus and touches ($kind): $IN of the window and $OUT of the rest of the screen changed; a click and a key go to the app" "$SEEN && [ '$OUT' = 0.000 ] && [ \$(touches $T1) = $((n + 1)) ] && [ \$(lines 'HELLO key up KEYCODE_A task $T1') = $((k + 1)) ]"
done
overlay beyond; shot beyond; read -r PX PY _ PW PH <<< "$(place $OV)"; read -r OX OY OW OH <<< "$(area beyond 00838f)"; t=$(lines 'RCV overlay touch ACTION_UP moved 0,0'); [ -n "$OH" ] && click $((OX + OW / 2)) $((OY + OH / 2))
chk "an overlay half beyond the window's edge is cut there (${PW:-?}x${PH:-?} of it at ${PX:-?}; on the screen ${OW:-?}x${OH:-?}), its part in the window takes a click" "[ '$PW $PH' = '60 120' ] && [ $((${PX:-0} + 60)) = $W ] && [ ${OW:-0} -ge 48 ] && [ ${OW:-0} -le 64 ] && [ ${OH:-0} -ge 104 ] && [ -z '$(area beyond ff0000)' ] && [ \$(lines 'RCV overlay touch ACTION_UP moved 0,0') = $((t + 1)) ]"
overlay stack; shot stack; read -r OX OY OW OH <<< "$(python3 -I -c "
import sys, numpy as np; from PIL import Image
a = np.asarray(Image.open(sys.argv[1]).convert('RGB')).astype(int); y, x = np.nonzero((a[..., 0] > 200) & (a[..., 1] < 60) & (a[..., 2] < 60)); print(x.min(), y.min(), x.max() - x.min() + 1, y.max() - y.min() + 1) if len(x) else print()" $O/shot-stack.png)"
n=$(touches $T1); click $((${OX:-0} + ${OW:-0} / 2)) $((${OY:-0} + ${OH:-0} / 2)); n1=$(touches $T1); click $CX $CY
chk "three untouchable overlays of an app over each other, more opaque together than AOSP's limit (${OW:-?}x${OH:-?} at ${OX:-?},${OY:-?}): no touch through them, one beside them" "[ '${OW:-0}' -ge 190 ] && [ $n1 = $n ] && [ \$(touches $T1) = $((n + 1)) ] && grep -q 'Untrusted touch due to occlusion by $V' $L"
overlay --remove
sh activity broadcast -a $P.TOAST_VIEW -p $P > $O/toast.txt 2>&1; waitfor 'HELLO toast view shown' 5; sleep 1; shot toast; read -r OX OY OW OH <<< "$(area toast 6a1b9a)"
chk "an app's own toast view is on its window: ${OW:-?}x${OH:-?} at ${OX:-?},${OY:-?} (window at $X,$Y)" "[ ${OW:-0} -ge 144 ] && [ ${OX:-0} -ge $X ] && [ ${OY:-0} -ge $Y ]"
sleep 4; shot toastgone; chk "... gone with the toast" "[ -z '$(area toastgone 6a1b9a)' ]"
chk "the areas of the overlays are in WindowManager's hierarchy" "grep -q AppOverlays $O/containers.txt"
chk "nothing crashed, no error of the Wayland connection" "! grep -qE 'FATAL EXCEPTION|compositor.s connection broke|overlay area: task' $L $O/broker.log"
world_stop; world_end

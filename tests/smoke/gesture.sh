#!/bin/bash
# Smoke test "gesture": the desktop's touch gestures for an app (owner 19.12.2026, R28; AHL 8.3 §7), in a test session of its
# own as cursor.sh (KWin, or Mutter with AHL_TEST_COMPOSITOR=mutter). The test app gesturetest logs what it sees (GEST lines:
# touch events, AOSP's ScaleGestureDetector, the turn of two fingers, GestureDetector's onScroll and onLongPress, the wheel).
#  - the left button held is a long press (GestureDetector.onLongPress), a drag with it scrolls (onScroll);
#  - Ctrl + wheel: two fingers of the gesture touch screen (source touchscreen) around the pointer (their centre where the
#    click was), first the mouse's hover exit, then DOWN, POINTER_DOWN, MOVEs, POINTER_UP, UP, then the hover again; two detents
#    up zoom in by 1.25^2, one down out by 0.8, half a detent (KWin: a continuous axis) in proportion; ScaleGestureDetector scales;
#  - Ctrl + Shift + wheel: the two fingers turn by 15 degrees a detent (two down: 30, clockwise), apart as they were;
#  - a touchpad's pinch (zwp_pointer_gestures_v1 through gestureproxy.py, the protocol's events as the compositor sends them
#    for a touchpad): scale 1.5 and rotation 10 degrees are two fingers 1.5 times as far apart and turned by 10 degrees
#    around the pointer; a touchpad's swipe and hold reach no app (as AOSP's touchpad: the system's navigation, a fling stop);
#  - Shift + wheel and the wheel alone stay the wheel (ACTION_SCROLL; with Shift its meta state: AOSP's scroll views take it);
#  - the app's setting off (AppConfig gestures 0, as AHL Settings sets it): Ctrl + wheel is the wheel with Ctrl's meta state.
# usage: gesture.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; P=io.github.jimbambuli.ahl.gesturetest
C=${AHL_TEST_COMPOSITOR:-kwin}; case $C in kwin|mutter) ;; *) echo "gesture.sh: AHL_TEST_COMPOSITOR kwin or mutter" >&2; exit 2;; esac
if [ -z "$AHL_WINDOW_SESSION" ]; then   # the test session's bus (no service activation: nothing outlives it)
  rm -rf $O/xdg; mkdir -p $O/xdg $O/home; chmod 700 $O/xdg
  export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg XDG_CONFIG_HOME=$O/home/.config XDG_DATA_HOME=$O/home/.local/share XDG_CACHE_HOME=$O/home/.cache
  export LANG=C.UTF-8 QT_QPA_PLATFORM=wayland DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus AHL_WINDOW_SESSION=1
  unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN
  exec dbus-run-session --config-file=$T/data/bus.conf -- bash $0 "$@"
fi
[ "$XDG_RUNTIME_DIR" = $O/xdg ] || exit 2   # never the desktop's own session
ok=0; : > $O/summary.txt; rm -f $O/done $O/shot-*.png
H=$(mktemp -d /tmp/ahl-window.XXXXXX)   # short: its sockets' paths have at most 108 bytes
mkdir -p $XDG_CONFIG_HOME/glib-2.0/settings
if [ $C = kwin ]; then
  QT_LOGGING_RULES="kwin_core.debug=true" KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 kwin_wayland --virtual --no-lockscreen --socket ahlwin --width 1600 --height 1400 > $O/kwin.log 2>&1 & KP=$!
else
  MUTTER_DEBUG=focus,prefs GSETTINGS_BACKEND=keyfile mutter --headless --wayland --no-x11 --wayland-display ahlwin --virtual-monitor 1600x1400@60 > $O/kwin.log 2>&1 & KP=$!
fi
for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahlwin ] && break; sleep 0.2; done
export WAYLAND_DISPLAY=ahlwin
# the world's compositor connection through the touchpad's stand-in (gestureproxy.py: the compositor's own messages unchanged)
mkfifo $O/gest.in
python3 -I $B/gestureproxy.py $XDG_RUNTIME_DIR/ahlgest $XDG_RUNTIME_DIR/ahlwin $O/gest.in > $O/proxy.txt 2>&1 & GP=$!
for i in $(seq 50); do grep -q '^ready' $O/proxy.txt && break; sleep 0.1; done
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind-try /dev/udmabuf /dev/udmabuf --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H
  --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk --setenv WAYLAND_DISPLAY ahlgest)   # as window.sh
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
setsid nice -n 19 "${SB[@]}" bash -c 'bash /app/ahl/broker/device-world.sh & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > '$O'/logcat.txt 2>&1 &
  for i in $(seq 1800); do [ -e '$O'/done ] && break; kill -0 $w || break; sleep 0.1; done
  kill $w; wait $w' > $O/broker.log 2>&1 & BW=$!
for i in $(seq 1200); do grep -q 'broker: serving /' $O/broker.log && break; kill -0 $BW 2>/dev/null || break; sleep 0.1; done
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
sh() { timeout 120 bash $B/box.sh am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS
shell() { timeout 120 bash $B/box.sh am cmd "$@"; }    # the shell's own commands (config, start)
L=$O/logcat.txt
waitfor() { for i in $(seq $(( $2 * 10 ))); do [ $(grep -cE "$1" $L) -ge ${3:-1} ] && return 0; sleep 0.1; done; return 1; }
F=$T/own/bin/fakein
if [ $C = mutter ]; then   # the seat: a remote desktop session of Mutter with a screen cast of its monitor (as window.sh)
  mkdir -p $XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d
  printf 'wireplumber.profiles = {\n  main = {\n%s  }\n}\n' "$(for m in alsa alsa-midi bluez bluez-midi v4l2 libcamera; do echo "    monitor.$m = disabled"; done)" \
    > $XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d/no-devices.conf
  pipewire > $O/pipewire.log 2>&1 & PWP=$!
  for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/pipewire-0 ] && break; sleep 0.1; done
  wireplumber > $O/wireplumber.log 2>&1 & WPP=$!
  mkfifo $O/seat.in; AHL_SEAT_SCREEN=1 python3 -I $B/mutterseat.py < $O/seat.in > $O/seat.txt 2>&1 & MS=$!; exec 7> $O/seat.in
  for i in $(seq 100); do grep -q '^ready' $O/seat.txt && break; sleep 0.1; done
fi
seat() { local n=$(grep -c '^done' $O/seat.txt); printf '%s\n' "$@" >&7
  for i in $(seq 600); do [ $(grep -c '^done' $O/seat.txt) -ge $((n + $#)) ] && break; sleep 0.1; done; }
# STEPS... (abs X Y, btn CODE 1|0, key CODE 1|0, wheel DETENTS (down positive; a part of one: KWin's continuous axis, Mutter's
# smooth scroll), sleep MS; screenshot pixels = logical, scale 1): KWin's fake input in one process, Mutter's seat line by line
input() { if [ $C = kwin ]; then local a=(); while [ $# -gt 0 ]; do case $1 in wheel) a+=(axis $(awk -v d=$2 'BEGIN {print d * 10}')); shift 2;;
    abs|btn|key) a+=($1 $2 $3); shift 3;; sleep) a+=($1 $2); shift 2;; esac; done; $F "${a[@]}"
  else local a=(); while [ $# -gt 0 ]; do case $1 in abs|btn|key) a+=("$1 $2 $3"); shift 3;; sleep) a+=("sleep $2"); shift 2;;
    wheel) case $2 in *.*) a+=("saxis $(awk -v d=$2 'BEGIN {print d * 10}')");; *) a+=("axis $2");; esac; shift 2;; esac; done; seat "${a[@]}"; fi; }
shot() { if [ $C = kwin ]; then spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; else seat "shot $O/shot-$1.png"; fi
  python3 -I $B/windowshot.py $O/shot-$1.png 3366cc > $O/areas-$1.txt 2>&1; }
area() { awk '$1 == "area" && $4 * $5 > m {m = $4 * $5; a = $2 " " $3 " " $4 " " $5} END {if (m) print a}' $O/areas-$1.txt 2>/dev/null; }
pad() { local n=$(grep -cE '^(sent|not bound)' $O/proxy.txt); printf '%s\n' "$@" > $O/gest.in
  for i in $(seq 50); do [ $(grep -cE '^(sent|not bound)' $O/proxy.txt) -ge $((n + $#)) ] && break; sleep 0.1; done; }
mark() { M=$(wc -l < $L); }
# the app's lines since the mark (STEP.txt) and the bridge's (STEP.bridge)
keep() { sleep ${2:-1}; tail -n +$((M + 1)) $L | grep -a ' GEST *: ' | sed 's/.* GEST *: //' > $O/$1.txt
  tail -n +$((M + 1)) $L | grep -a 'hwc3-wayland: \(two fingers\|the two fingers\|Ctrl\|wheel\|touchpad\|the pointer.s gestures\)' | sed 's/.*hwc3-wayland: //' > $O/$1.bridge; }
sh package install -S $(stat -c %s $B/gesturetest.apk) < $B/gesturetest.apk > $O/install.txt 2>&1
shell config put $P size 900x700 > $O/config-size.txt 2>&1   # room for two fingers of AOSP's minimal scaling span around its middle
shell start $P > $O/start.txt 2>&1
waitfor 'GEST *: onResume' 60 && waitfor "hwc3-wayland: task [0-9]+: app $P " 20
T1=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | head -1 | awk '{print $3}' | tr -d :)
waitfor "hwc3-wayland: -> broker: shown $T1( |\$)" 20; waitfor "hwc3-wayland: task $T1: the mouse's shortcuts are touch gestures" 5; sleep 2
# KWin: one fake-input client for the whole test, so the seat keeps its pointer and keyboard between the steps' clients
# (KWin's seat has them only while one is there: each client's end takes them, a new wl_pointer of the bridge each time)
[ $C = kwin ] && { $F abs 800 700 hold > $O/fakein-hold.txt 2>&1 & FH=$!; sleep 1; }
shot one; read -r X Y W Hh < <(area one)
CX=$((X + W / 2)); CY=$((Y + Hh / 2))
if [ -n "$Hh" ]; then
  input abs $CX $CY sleep 300
  mark; input abs $CX $CY sleep 200 btn 272 1 sleep 60 btn 272 0 sleep 300; keep click                                    # the reference: where the pointer is
  mark; input btn 272 1 sleep 900 btn 272 0 sleep 300; keep longpress                               # the left button held
  mark; a=(btn 272 1 sleep 50); for i in 1 2 3 4 5 6; do a+=(abs $((CX + 12 * i)) $CY sleep 20); done
  input "${a[@]}" btn 272 0 sleep 100 abs $CX $CY sleep 300; keep drag
  mark; input key 29 1 sleep 100 wheel -2 sleep 700 key 29 0 sleep 200; keep zoomin                  # Ctrl + 2 detents up
  mark; input key 29 1 sleep 100 wheel 1 sleep 700 key 29 0 sleep 200; keep zoomout                  # Ctrl + 1 detent down
  mark; input key 29 1 sleep 100 wheel -0.5 sleep 700 key 29 0 sleep 200; keep zoomhalf             # Ctrl + half a detent up
  mark; input key 29 1 key 42 1 sleep 100 wheel 2 sleep 700 key 42 0 key 29 0 sleep 200; keep turn  # Ctrl + Shift + 2 down
  mark; pad "pinch begin 2"; sleep 0.2; pad "pinch update 0 0 1.1 2" "pinch update 0 0 1.25 3" "pinch update 0 0 1.5 5"
  sleep 0.2; pad "pinch end 0"; keep pinch
  mark; pad "swipe begin 3" "swipe update 40 0" "swipe update 40 0" "swipe end 0" "hold begin 2" "hold end 0"; keep swipehold
  mark; input key 42 1 sleep 100 wheel 1 sleep 300 key 42 0 sleep 200; keep shiftwheel             # Shift + wheel
  mark; input wheel 1 sleep 300; keep wheel                                                         # the wheel alone
  shell config put $P gestures 0 > $O/config-off.txt 2>&1; waitfor "hwc3-wayland: task $T1: the mouse's shortcuts are no touch gestures" 10
  sleep 1; mark; input key 29 1 sleep 100 wheel -1 sleep 500 key 29 0 sleep 200; keep off            # the setting off
  shell config put $P gestures > $O/config-on.txt 2>&1
fi

touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done
[ $C = mutter ] && { exec 7>&-; wait $MS 2>/dev/null; kill $WPP $PWP 2>/dev/null; wait $WPP $PWP 2>/dev/null; }
kill $GP $FH 2>/dev/null; wait $GP $FH 2>/dev/null
kill $KP 2>/dev/null; wait $KP 2>/dev/null
grep -aE 'hwc3-wayland: (two fingers|the two fingers|Ctrl|wheel|touchpad|the pointer.s gestures|task [0-9]+: the mouse.s shortcuts)|GEST *:|InputReader: Device added' $L | cut -c1-260 > $O/gesture.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
f() { cat $O/$1.txt 2>/dev/null; }
# the reference point (view pixels) and checks of the two fingers' strokes in STEP.txt: one stroke, its centre at the reference
read -r RX RY < <(grep -m1 'touch ACTION_DOWN n 1 mouse' $O/click.txt 2>/dev/null | grep -oE 'p0=[-0-9.]+,[-0-9.]+' | tr '=,' '  ' | awk '{print $2, $3}')
stroke() { grep 'two fingers turn' $O/$1.txt 2>/dev/null; }
strokes() { stroke $1 | wc -l; }
val() { stroke $1 | tail -1 | awk -v k=$2 '{for (i = 1; i <= NF; i++) if ($i == k) {print $(i + 1); exit}}'; }
centred() { stroke $1 | tail -1 | grep -oE 'centre [-0-9.]+,[-0-9.]+' | tr ',' ' ' | awk -v x=$RX -v y=$RY '{d = ($2 - x) ^ 2 + ($3 - y) ^ 2; exit !(d <= 4 * 4)}'; }
near() { awk -v a="$1" -v b="$2" -v t="$3" 'BEGIN {exit !(a != "" && b != "" && (a - b) <= t && (b - a) <= t)}'; }
# AOSP's ScaleGestureDetector in STEP: it began (with the span then) and ended once, its factors' product between LO and HI and
# the span at its end over that at its begin (as the product must be)
scaled() { [ $(grep -c 'scale begin' $O/$1.txt) = 1 ] && [ $(grep -c 'scale end' $O/$1.txt) = 1 ] &&
  awk -v lo=$2 -v hi=$3 '/scale begin/ {b = $4} /scale end/ {p = $4; e = $6} END {exit !(b > 0 && p > lo && p < hi && (p - e / b) ^ 2 < 0.0001)}' $O/$1.txt; }
zoom() { grep -oE 'zoom now [0-9.]+' $O/$1.bridge 2>/dev/null | tail -1 | awk '{print $3}'; }
order() {   # the stroke's events in order: the mouse's hover exit, DOWN, POINTER_DOWN, a MOVE, POINTER_UP, UP (touchscreen), the hover again
  grep -E '^(hover|touch)' $O/$1.txt | awk '/hover ACTION_HOVER_EXIT mouse/ && s == 0 {s = 1; next} /touch ACTION_DOWN n 1 touchscreen/ && s == 1 {s = 2; next}
    /touch ACTION_POINTER_DOWN\(1\) n 2 touchscreen/ && s == 2 {s = 3; next} /touch ACTION_MOVE n 2 touchscreen/ && s == 3 {s = 4; next}
    /touch ACTION_POINTER_UP\(1\) n 2 touchscreen/ && s == 4 {s = 5; next} /touch ACTION_UP n 1 touchscreen/ && s == 5 {s = 6; next}
    /hover ACTION_HOVER_ENTER mouse/ && s == 6 {s = 7} END {exit s != 7}'; }
echo "compositor $C" >> $O/summary.txt
chk "the bridge has the pointer's gestures (zwp_pointer_gestures_v1 with hold): $(grep -o "the pointer's gestures.*" $L | head -1 | cut -c1-80)" "grep -q \"hwc3-wayland: the pointer's gestures (zwp_pointer_gestures_v1 3): pinch, swipe, hold\" $L"
chk "the world has the gesture touch screen beside the pointer: a touch screen of its own" "grep -qE \"InputReader: Device added: id=[0-9]+, eventHubId=3, name='AHL Wayland gestures', .*sources=TOUCHSCREEN\$\" $L"
chk "the reference click: the mouse's DOWN at $RX,$RY" "[ -n '$RY' ]"
chk "the left button held: a long press there ($(grep -m1 onLongPress $O/longpress.txt 2>/dev/null))" "grep -qE 'onLongPress at [0-9.]+,[0-9.]+ mouse' $O/longpress.txt && [ -n '$RX' ] && grep 'onLongPress' $O/longpress.txt | grep -oE 'at [-0-9.]+,[-0-9.]+' | tr ',' ' ' | awk -v x=$RX -v y=$RY '{exit !((\$2 - x) ^ 2 + (\$3 - y) ^ 2 <= 4)}'"
chk "a drag with it scrolls ($(grep -m1 onScroll $O/drag.txt 2>/dev/null))" "grep -q 'onScroll' $O/drag.txt && ! grep -q onLongPress $O/drag.txt"
chk "Ctrl + two detents up: one stroke of two fingers, the events in order (hover exit, DOWN, POINTER_DOWN, MOVE, POINTER_UP, UP, hover enter)" "[ \$(strokes zoomin) = 1 ] && order zoomin"
chk "... their centre at the pointer ($(stroke zoomin | grep -oE 'centre [-0-9.,]+'), reference $RX,$RY)" "centred zoomin"
chk "... apart 1.25^2 times as far: ratio $(val zoomin ratio), the bridge's zoom $(zoom zoomin); not turned ($(val zoomin turn))" "near '$(val zoomin ratio)' 1.5625 0.016 && near '$(zoom zoomin)' 1.5625 0.0005 && near '$(val zoomin turn)' 0 0.3"
chk "... AOSP's ScaleGestureDetector scales: $(grep -m1 'scale begin' $O/zoomin.txt), $(grep 'scale end' $O/zoomin.txt | tail -1)" "scaled zoomin 1.3 1.57"
chk "... smoothly: the fingers moved in several events ($(grep -c 'touch ACTION_MOVE n 2' $O/zoomin.txt))" "[ \$(grep -c 'touch ACTION_MOVE n 2' $O/zoomin.txt) -ge 5 ]"
chk "Ctrl + one detent down: apart 0.8 times as far: ratio $(val zoomout ratio), centre at the pointer; ScaleGestureDetector: $(grep 'scale end' $O/zoomout.txt | tail -1)" "[ \$(strokes zoomout) = 1 ] && order zoomout && centred zoomout && near '$(val zoomout ratio)' 0.8 0.01 && scaled zoomout 0.8 0.97"
if [ $C = kwin ]; then
  chk "Ctrl + half a detent up (a continuous axis): in proportion, 1.25^0.5: ratio $(val zoomhalf ratio), the bridge's zoom $(zoom zoomhalf)" "[ \$(strokes zoomhalf) = 1 ] && near '$(val zoomhalf ratio)' 1.1180 0.01 && near '$(zoom zoomhalf)' 1.1180 0.0005"
else
  chk "Ctrl + half a detent up (Mutter's smooth scroll): the fingers as the bridge's zoom says: ratio $(val zoomhalf ratio), zoom $(zoom zoomhalf)" "[ \$(strokes zoomhalf) = 1 ] && near '$(val zoomhalf ratio)' '$(zoom zoomhalf)' 0.01 && awk -v z='$(zoom zoomhalf)' 'BEGIN {exit !(z > 1 && z < 1.25)}'"
fi
chk "Ctrl + Shift + two detents down: the two fingers turn 30 degrees clockwise ($(val turn turn)), apart as before (ratio $(val turn ratio)), centre at the pointer, events in order" "[ \$(strokes turn) = 1 ] && order turn && centred turn && near '$(val turn turn)' 30 0.5 && near '$(val turn ratio)' 1 0.01"
chk "a touchpad's pinch (scale 1.5, rotation 2+3+5 degrees): two fingers 1.5 times as far apart ($(val pinch ratio)), turned 10 degrees ($(val pinch turn)), centre at the pointer, events in order" "grep -q 'sent pinch end' $O/proxy.txt && [ \$(strokes pinch) = 1 ] && order pinch && centred pinch && near '$(val pinch ratio)' 1.5 0.015 && near '$(val pinch turn)' 10 0.5"
chk "... ScaleGestureDetector scales: $(grep -m1 'scale begin' $O/pinch.txt), $(grep 'scale end' $O/pinch.txt | tail -1)" "scaled pinch 1.3 1.51"
chk "a touchpad's swipe of three fingers and its hold: the bridge has them, no app gets anything (AOSP: the system's)" "grep -q 'touchpad swipe of 3 fingers' $O/swipehold.bridge && grep -q 'touchpad hold of 2 fingers' $O/swipehold.bridge && ! grep -qE '^(touch|wheel)' $O/swipehold.txt"
chk "Shift + wheel stays the wheel with Shift's meta state ($(grep -m1 wheel $O/shiftwheel.txt)), no fingers" "grep -qE '^wheel v -1.000 h 0.000 mouse at .* meta 0x41\$' $O/shiftwheel.txt && ! grep -q '^touch' $O/shiftwheel.txt"
chk "the wheel alone stays the wheel ($(grep -m1 wheel $O/wheel.txt))" "grep -qE '^wheel v -1.000 h 0.000 mouse at .* meta 0x0\$' $O/wheel.txt && ! grep -q '^touch' $O/wheel.txt"
chk "the app's setting off (gestures 0): the bridge hears it, Ctrl + wheel is the wheel with Ctrl's meta state ($(grep -m1 wheel $O/off.txt)), no fingers" "grep -q \"task $T1: the mouse's shortcuts are no touch gestures\" $L && grep -qE '^wheel v 1.000 h 0.000 mouse at .* meta 0x3000\$' $O/off.txt && ! grep -q '^touch' $O/off.txt"
chk "no crash, no error of the input reader" "! grep -aqE 'FATAL EXCEPTION|Fatal signal|InputReader.*(error|Error)' $L"
chk "every process ended with the test: the world's, the proxy and the compositor" "! pgrep -s $BW > /dev/null && ! kill -0 $KP 2>/dev/null && ! kill -0 $GP 2>/dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H
cat $O/summary.txt
exit $ok

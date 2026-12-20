#!/bin/bash
# Smoke test "touch": the desktop's touch screen for an app (wl_touch; R43, AHL 8.3 §7), in a test session of its own as
# gesture.sh (KWin, or Mutter with AHL_TEST_COMPOSITOR=mutter; their touch: KWin's fake input, Mutter's remote desktop session).
# The test app gesturetest logs what it sees (GEST lines: each touch event with its pointers, flags, device and event time).
#  - the world has a touch screen ("AHL Wayland touch screen", multi-touch) only once the seat has touch, and none before;
#  - a tap is a DOWN and an UP of that touch screen where a click of the mouse at the same point is, its event time the
#    compositor's (the time of wl_touch.down, in ms);
#  - two fingers: DOWN, POINTER_DOWN, MOVEs of both, POINTER_UP, UP, pointer ids 0 and 1, apart as far as the desktop's fingers
#    are; AOSP's ScaleGestureDetector scales;
#  - (KWin) the compositor cancels the points (wl_touch.cancel): the app gets ACTION_CANCEL with FLAG_CANCELED, no UP;
#  - (Mutter, the bridge decorates the window) a point on the band beside the window is on the bridge's surface but not
#    Android's;
#  - the mouse and the gestures of R28 go on beside it: a click after the touches is the mouse's, Ctrl + wheel still two
#    fingers of the gesture touch screen; with the app's setting "mouse as touch" a click is a finger of the pointer's device
#    and a touch the touch screen's;
#  - (KWin) the seat loses touch (its last fake input client ends): the touch screen goes;
#  - the hardware feature touchscreen (device-world.sh, the seat helper) only for a world that starts while the seat has touch
#    (KWin: a second world with a fake input client; Mutter: the helper after the first touch), faketouch always.
# usage: touch.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; P=io.github.jimbambuli.ahl.gesturetest
C=${AHL_TEST_COMPOSITOR:-kwin}; case $C in kwin|mutter) ;; *) echo "touch.sh: AHL_TEST_COMPOSITOR kwin or mutter" >&2; exit 2;; esac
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
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind-try /dev/udmabuf /dev/udmabuf --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H
  --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk --setenv WAYLAND_DISPLAY ahlwin)   # as window.sh
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
# world [N]: a world (its logcat logcatN.txt, broker.log or brokerN.log), until doneN; BW its session
world() { setsid nice -n 19 "${SB[@]}" bash -c 'bash /app/ahl/broker/device-world.sh & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > '$O'/logcat'$1'.txt 2>&1 &
  for i in $(seq 1800); do [ -e '$O'/done'$1' ] && break; kill -0 $w || break; sleep 0.1; done
  kill $w; wait $w' > $O/broker$1.log 2>&1 & BW=$!
  for i in $(seq 1200); do grep -q 'broker: serving /' $O/broker$1.log && break; kill -0 $BW 2>/dev/null || break; sleep 0.1; done; }
world_end() { touch $O/done$1; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
  kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done; }
world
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
# STEPS... (abs X Y, btn CODE 1|0, key CODE 1|0, wheel DETENTS (down positive), tdown ID X Y, tmove ID X Y, tup ID, tframe,
# tcancel, sleep MS; screen pixels = logical, scale 1): KWin's fake input in one process, Mutter's seat line by line (its
# touch has no frame of its own to send, Mutter frames each event, and no cancel)
input() { if [ $C = kwin ]; then local a=(); while [ $# -gt 0 ]; do case $1 in wheel) a+=(axis $(( $2 * 10 ))); shift 2;;
    tdown|tmove) a+=($1 $2 $3 $4); shift 4;; abs|btn|key) a+=($1 $2 $3); shift 3;;
    tup|sleep) a+=($1 $2); shift 2;; tframe|tcancel) a+=($1); shift;; esac; done; $F "${a[@]}"
  else local a=(); while [ $# -gt 0 ]; do case $1 in abs|btn|key) a+=("$1 $2 $3"); shift 3;; tdown|tmove) a+=("$1 $2 $3 $4"); shift 4;;
    sleep|tup) a+=("$1 $2"); shift 2;; wheel) a+=("axis $2"); shift 2;; tframe|tcancel) shift;; esac; done; seat "${a[@]}"; fi; }
shot() { if [ $C = kwin ]; then spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; else seat "shot $O/shot-$1.png"; fi
  python3 -I $B/windowshot.py $O/shot-$1.png 3366cc > $O/areas-$1.txt 2>&1; }
area() { awk '$1 == "area" && $4 * $5 > m {m = $4 * $5; a = $2 " " $3 " " $4 " " $5} END {if (m) print a}' $O/areas-$1.txt 2>/dev/null; }
mark() { M=$(wc -l < $L); }
# the app's lines since the mark (STEP.txt) and the bridge's (STEP.bridge)
keep() { sleep ${2:-1}; tail -n +$((M + 1)) $L | grep -a ' GEST *: ' | sed 's/.* GEST *: //' > $O/$1.txt
  tail -n +$((M + 1)) $L | grep -a 'hwc3-wayland: \(touch\|two fingers\|the two fingers\|the seat\)' | sed 's/.*hwc3-wayland: //' > $O/$1.bridge; }
sh package install -S $(stat -c %s $B/gesturetest.apk) < $B/gesturetest.apk > $O/install.txt 2>&1
shell config put $P size 900x700 > $O/config-size.txt 2>&1
shell start $P > $O/start.txt 2>&1
waitfor 'GEST *: onResume' 60 && waitfor "hwc3-wayland: task [0-9]+: app $P " 20
T1=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | head -1 | awk '{print $3}' | tr -d :)
waitfor "hwc3-wayland: -> broker: shown $T1( |\$)" 20; sleep 2
before=$(grep -c "name='AHL Wayland touch screen'" $L)   # the seat has no touch yet (KWin: no fake input client; Mutter: no touch yet)
# the world's hardware features at its start (device-world.sh: the seat helper): no touchscreen without touch on the seat
sh package list features > $O/features.txt 2>&1; $T/own/bin/ahl_seat > $O/seat-before.txt 2>&1
# KWin: one fake-input client for the whole test (the seat has a pointer, a keyboard and touch while it is there)
[ $C = kwin ] && { $F abs 800 700 hold > $O/fakein-hold.txt 2>&1 & FH=$!; sleep 1; }
shot one; read -r X Y W Hh < <(area one)
CX=$((X + W / 2)); CY=$((Y + Hh / 2))
if [ -n "$Hh" ]; then
  [ $C = mutter ] && { input tdown 0 4 4 sleep 100 tup 0 sleep 300; }   # Mutter makes its touch screen with the first touch (on no window)
  $T/own/bin/ahl_seat > $O/seat-after.txt 2>&1
  waitfor "InputReader: Device added: .*name='AHL Wayland touch screen'" 10
  input abs $CX $CY sleep 300
  mark; input abs $CX $CY sleep 200 btn 272 1 sleep 60 btn 272 0 sleep 300; keep click                 # the reference: the mouse there
  mark; input tdown 0 $CX $CY tframe sleep 80 tup 0 tframe sleep 300; keep tap                            # a tap there
  mark; a=(tdown 0 $((CX - 150)) $CY tframe sleep 60 tdown 1 $((CX + 150)) $CY tframe sleep 60)          # two fingers apart
  for i in 1 2 3 4 5 6 7 8 9 10; do a+=(tmove 0 $((CX - 150 - 10 * i)) $CY tmove 1 $((CX + 150 + 10 * i)) $CY tframe sleep 20); done
  input "${a[@]}" sleep 60 tup 1 tframe sleep 60 tup 0 tframe sleep 300; keep two
  [ $C = kwin ] && { mark; input tdown 0 $CX $CY tframe sleep 60 tmove 0 $((CX + 30)) $CY tframe sleep 60 tcancel sleep 300; keep cancel; }
  [ $C = mutter ] && { mark; input tdown 0 $((X - 6)) $CY sleep 80 tup 0 sleep 300; keep shadow; }        # the band beside the window
  mark; input abs $CX $CY sleep 200 btn 272 1 sleep 60 btn 272 0 sleep 300; keep click2                # the mouse after the touches
  mark; input key 29 1 sleep 100 wheel -2 sleep 700 key 29 0 sleep 200; keep zoom                       # Ctrl + wheel: the gesture fingers
  # the app's setting "mouse as touch" (its next start): the left button a finger of the pointer's device, a touch the touch screen's
  shell config put $P mouse 1 > $O/config-mouse.txt 2>&1; sh activity force-stop $P > /dev/null 2>&1; sleep 1; shell start $P > $O/start2.txt 2>&1
  waitfor "hwc3-wayland: task [0-9]+: app $P " 20 2; T2=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | tail -1 | awk '{print $3}' | tr -d :)
  waitfor "hwc3-wayland: -> broker: shown $T2( |\$)" 20; sleep 2; shot finger; read -r X2 Y2 W2 H2 < <(area finger)
  [ -n "$H2" ] && { mark; input abs $((X2 + W2 / 2)) $((Y2 + H2 / 2)) sleep 200 btn 272 1 sleep 60 btn 272 0 sleep 200 \
    tdown 0 $((X2 + W2 / 2)) $((Y2 + H2 / 2)) tframe sleep 60 tup 0 tframe sleep 300; keep finger; }
fi
if [ $C = kwin ]; then   # the seat loses touch: the fake input client ends
  mark; kill $FH 2>/dev/null; wait $FH 2>/dev/null; sleep 2; keep gone
fi

world_end; BW1=$BW
if [ $C = kwin ]; then   # a world that starts while the seat has touch (a fake input client again): the feature touchscreen
  $F abs 800 700 hold > $O/fakein-hold2.txt 2>&1 & FH=$!; sleep 1
  world 2; sh package list features > $O/features2.txt 2>&1; world_end 2
fi
[ $C = mutter ] && { exec 7>&-; wait $MS 2>/dev/null; kill $WPP $PWP 2>/dev/null; wait $WPP $PWP 2>/dev/null; }
[ -n "$FH" ] && { kill $FH 2>/dev/null; wait $FH 2>/dev/null; }   # (KWin's; a bare wait would wait for the compositor)
kill $KP 2>/dev/null; wait $KP 2>/dev/null
grep -aE "hwc3-wayland: (touch|the seat|two fingers|the two fingers)|GEST *:|InputReader: Device (added|removed)|event hub source" $L | cut -c1-260 > $O/touch.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
# the first DOWN of STEP: its p0 (view pixels)
down() { grep -m1 "touch ACTION_DOWN n 1 $2" $O/$1.txt 2>/dev/null | grep -oE 'p0=[-0-9.]+,[-0-9.]+' | tr '=,' '  ' | awk '{print $2, $3}'; }
read -r RX RY < <(down click mouse); read -r TX TY < <(down tap touchscreen)
near() { awk -v a="$1" -v b="$2" -v t="$3" 'BEGIN {exit !(a != "" && b != "" && (a - b) <= t && (b - a) <= t)}'; }
dev() { grep -E "^touch ACTION_[A-Z_()0-9]+ n [0-9]+ touchscreen" $O/$1.txt 2>/dev/null | grep -vc "dev AHL_Wayland_touch_screen "; }
order() {   # DOWN, POINTER_DOWN(1), MOVE n 2, POINTER_UP(1), UP of the touch screen, in this order
  grep '^touch' $O/$1.txt | awk '/touch ACTION_DOWN n 1 touchscreen/ && s == 0 {s = 1; next} /touch ACTION_POINTER_DOWN\(1\) n 2 touchscreen/ && s == 1 {s = 2; next}
    /touch ACTION_MOVE n 2 touchscreen/ && s == 2 {s = 3; next} /touch ACTION_POINTER_UP\(1\) n 2 touchscreen/ && s == 3 {s = 4; next}
    /touch ACTION_UP n 1 touchscreen/ && s == 4 {s = 5} END {exit s != 5}'; }
# the tap's event time at the app (ns of CLOCK_MONOTONIC) in ms of 32 bits, and the compositor's time of its wl_touch.down
tapT=$(grep -m1 'touch ACTION_DOWN n 1 touchscreen' $O/tap.txt 2>/dev/null | grep -oE ' t [0-9]+$' | awk '{printf "%d", ($2 / 1000000) % 4294967296}')
tapW=$(grep -m1 -E 'touch [0-9]+ down on task' $O/tap.bridge 2>/dev/null | grep -oE "compositor's [0-9]+ ms" | awk '{print $2}')
ratio() { grep 'two fingers turn' $O/$1.txt 2>/dev/null | tail -1 | awk '{for (i = 1; i <= NF; i++) if ($i == "ratio") print $(i + 1)}'; }
echo "compositor $C" >> $O/summary.txt
chk "no touch screen in the world before the seat has touch" "[ '$before' = 0 ]"
chk "the seat has touch: the world's touch screen, multi-touch ($(grep -m1 -oE "Device added: .*name='AHL Wayland touch screen'.*" $L | cut -c1-120))" \
  "grep -q 'hwc3-wayland: the seat has touch' $L && grep -qE \"InputReader: Device added: id=[0-9]+, eventHubId=4, name='AHL Wayland touch screen', .*sources=TOUCHSCREEN\$\" $L"
chk "the reference click: the mouse's DOWN at $RX,$RY" "[ -n '$RY' ]"
chk "a tap: DOWN and UP of the touch screen, at the click's place ($TX,$TY)" "near '$TX' '$RX' 1.5 && near '$TY' '$RY' 1.5 && grep -q 'touch ACTION_UP n 1 touchscreen' $O/tap.txt && [ \$(dev tap) = 0 ]"
chk "... its event time the compositor's: the app's $tapT ms, wl_touch.down's $tapW ms" "[ -n '$tapW' ] && [ '$tapT' = '$tapW' ]"
chk "two fingers: DOWN, POINTER_DOWN, MOVEs of both, POINTER_UP, UP of the touch screen, pointer ids 0 and 1" \
  "order two && grep 'touch ACTION_MOVE n 2 touchscreen' $O/two.txt | grep -q ' p0=.* p1=' && [ \$(dev two) = 0 ]"
chk "... apart as the desktop's fingers: ratio $(ratio two) (300 -> 500 px)" "near '$(ratio two)' 1.6667 0.02"
chk "... AOSP's ScaleGestureDetector scales: $(grep -m1 'scale begin' $O/two.txt), $(grep 'scale end' $O/two.txt | tail -1)" \
  "grep -q 'scale begin' $O/two.txt && grep 'scale end' $O/two.txt | awk '{exit !(\$4 > 1.3)}'"
if [ $C = kwin ]; then
  chk "the compositor cancels the points: ACTION_CANCEL with FLAG_CANCELED ($(grep -m1 ACTION_CANCEL $O/cancel.txt | grep -oE 'flags 0x[0-9a-f]+')), no UP" \
    "grep -q 'touch ACTION_CANCEL n 1 touchscreen.* flags 0x20 ' $O/cancel.txt && ! grep -q 'touch ACTION_UP' $O/cancel.txt && grep -q 'touch cancelled by the compositor: 1 points' $O/cancel.bridge"
  chk "the seat loses touch: the touch screen goes" "grep -q 'hwc3-wayland: the seat has no touch' $L && grep -qE \"InputReader: Device removed: id=[0-9]+, eventHubId=4, name='AHL Wayland touch screen'\" $L"
fi
[ $C = mutter ] && chk "a point on the band beside the window: not Android's ($(grep -m1 -o 'off .*' $O/shadow.bridge))" \
  "grep -qE \"touch [0-9]+ down on task $T1 off Android's window\" $O/shadow.bridge && ! grep -q '^touch' $O/shadow.txt"
chk "the mouse beside it: a click after the touches is the mouse's ($(down click2 mouse))" "grep -q 'touch ACTION_DOWN n 1 mouse' $O/click2.txt"
chk "the gestures beside it: Ctrl + wheel is one stroke of the gesture touch screen ($(grep -c 'two fingers turn' $O/zoom.txt))" \
  "[ \$(grep -c 'two fingers turn' $O/zoom.txt) = 1 ] && grep 'touch ACTION_POINTER_DOWN' $O/zoom.txt | grep -q 'dev AHL_Wayland_gestures '"
chk "the app's setting \"mouse as touch\": a click a finger of the pointer's device, a touch the touch screen's" \
  "grep -q '^touch ACTION_DOWN n 1 touchscreen .* dev AHL_Wayland_pointer ' $O/finger.txt && grep -q '^touch ACTION_UP n 1 touchscreen .* dev AHL_Wayland_pointer ' $O/finger.txt && grep -q '^touch ACTION_DOWN n 1 touchscreen .* dev AHL_Wayland_touch_screen ' $O/finger.txt && grep -q '^touch ACTION_UP n 1 touchscreen .* dev AHL_Wayland_touch_screen ' $O/finger.txt"
chk "the world's features at a start without touch on the seat: faketouch, no touchscreen (the seat helper: '$(cat $O/seat-before.txt)')" \
  "grep -qx 'feature:android.hardware.faketouch' $O/features.txt && ! grep -q '^feature:android.hardware.touchscreen' $O/features.txt && [ ! -s $O/seat-before.txt ]"
chk "... the seat helper once the seat has touch: '$(cat $O/seat-after.txt 2>/dev/null)'" "grep -qx touch $O/seat-after.txt"
[ $C = kwin ] && chk "a world that starts while the seat has touch: the feature touchscreen, faketouch beside it, no multitouch level" \
  "grep -qx 'feature:android.hardware.touchscreen' $O/features2.txt && grep -qx 'feature:android.hardware.faketouch' $O/features2.txt && ! grep -q '^feature:android.hardware.touchscreen.multitouch' $O/features2.txt"
chk "no crash, no error of the input reader" "! grep -aqE 'FATAL EXCEPTION|Fatal signal|InputReader.*(error|Error)' $L"
chk "every process ended with the test: the world's and the compositor" "! pgrep -s $BW1 > /dev/null && ! pgrep -s $BW > /dev/null && ! kill -0 $KP 2>/dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H
cat $O/summary.txt
exit $ok

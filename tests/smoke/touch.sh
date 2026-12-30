#!/bin/bash
# Smoke test "touch": the desktop's touch screen for an app (wl_touch), test session as gesture.sh (KWin fake input, or Mutter remote desktop); app gesturetest logs GEST lines.
# The touch screen exists only once the seat has touch; a tap is DOWN/UP at the click's point with the compositor's time; two fingers give POINTER_DOWN/UP and scaling; KWin cancel gives ACTION_CANCEL; Mutter's bridge band is not Android's; mouse/Ctrl+wheel gestures go on; "mouse as touch" makes the left button a finger beside the mouse, from the start for a game, the user's choice before that; the features touchscreen, its .multitouch and faketouch and Configuration's finger in every world, with touch on the seat or not; an app's page (Desk) with Tab, Ctrl+Tab, hover, right click and a selection by the mouse.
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
H=$(mktemp -d /tmp/ahl-window.XXXXXX); mkdir -p $H.outside/log; : >> $H.outside/cmd.lock   # short: its sockets' paths have at most 108 bytes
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
  --dev-bind /dev/fuse /dev/fuse --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --bind $H.outside $H.outside --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H
  --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk --setenv WAYLAND_DISPLAY ahlwin)   # as window.sh
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
# world [N]: a world (logcatN.txt, broker.log or brokerN.log), until doneN; BW its session
world() { setsid nice -n 19 "${SB[@]}" bash -c '/app/ahl/own/bin/ahl world & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > '$O'/logcat'$1'.txt 2>&1 &
  for i in $(seq 1800); do [ -e '$O'/done'$1' ] && break; kill -0 $w || break; sleep 0.1; done
  kill $w; wait $w' > $O/broker$1.log 2>&1 & BW=$!
  . $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker$1.log $BW; }
world_end() { touch $O/done$1; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
  kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done; }
world
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
sh() { timeout 120 $T/own/bin/ahl sandbox am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS
shell() { timeout 120 $T/own/bin/ahl sandbox am cmd "$@"; }    # the shell's own commands (config, start)
L=$O/logcat.txt
waitfor() { for i in $(seq $(( $2 * 10 ))); do [ $(grep -cE "$1" $L) -ge ${3:-1} ] && return 0; sleep 0.1; done; return 1; }
F=$T/own/bin/fakein
if [ $C = mutter ]; then   # the seat: a remote desktop session of Mutter with a screen cast of its monitor (as window.sh)
  . $B/pwprivate.sh; pw_private $O; PWP=$PW_D WPP=$PW_W
  mkfifo $O/seat.in; AHL_SEAT_SCREEN=1 python3 -I $B/mutterseat.py < $O/seat.in > $O/seat.txt 2>&1 & MS=$!; exec 7> $O/seat.in
  for i in $(seq 100); do grep -q '^ready' $O/seat.txt && break; sleep 0.1; done
fi
seat() { local n=$(grep -c '^done' $O/seat.txt); printf '%s\n' "$@" >&7
  for i in $(seq 600); do [ $(grep -c '^done' $O/seat.txt) -ge $((n + $#)) ] && break; sleep 0.1; done; }
# STEPS (abs X Y, btn, key, wheel DETENTS (down positive), tdown/tmove ID X Y, tup ID, tframe, tcancel, sleep MS; pixels = logical): KWin fake input in one process, Mutter's seat line by line (no touch frame or cancel; Mutter frames each event)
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
# the world's hardware features without touch on the seat: the mouse drives a touch screen in every world
sh package list features > $O/features.txt 2>&1; sh activity get-config > $O/config1.txt 2>&1; $T/own/bin/ahl_seat > $O/seat-before.txt 2>&1
# KWin: one fake-input client for the whole test (the seat keeps touch while it is there)
[ $C = kwin ] && { $F at 5 5 > $O/fakein-bad.txt 2>&1; BAD=$?; }   # (no step of fakein)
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
  # two fingers apart, from more than AOSP's minimum scaling span on (32 mm from sw600dp on: 202 px)
  mark; a=(tdown 0 $((CX - 220)) $CY tframe sleep 60 tdown 1 $((CX + 220)) $CY tframe sleep 60)
  for i in 1 2 3 4 5 6 7 8 9 10; do a+=(tmove 0 $((CX - 220 - 16 * i)) $CY tmove 1 $((CX + 220 + 16 * i)) $CY tframe sleep 20); done
  input "${a[@]}" sleep 60 tup 1 tframe sleep 60 tup 0 tframe sleep 300; keep two
  [ $C = kwin ] && { mark; input tdown 0 $CX $CY tframe sleep 60 tmove 0 $((CX + 30)) $CY tframe sleep 60 tcancel sleep 300; keep cancel; }
  [ $C = mutter ] && { mark; input tdown 0 $((X - 6)) $CY sleep 80 tup 0 sleep 300; keep shadow; }        # the band beside the window
  mark; input abs $CX $CY sleep 200 btn 272 1 sleep 60 btn 272 0 sleep 300; keep click2                # the mouse after the touches
  mark; input key 29 1 sleep 100 wheel -2 sleep 700 key 29 0 sleep 200; keep zoom                       # Ctrl + wheel: the gesture fingers
  # a page with an action bar, buttons and text, by keyboard and mouse
  mark; input key 32 1 sleep 40 key 32 0; waitfor 'GEST *: desk ready' 20; sleep 1
  place() { grep -a "GEST *: place $1 " $L | tail -1 | sed 's/.*: place [a-z]* //'; }
  # (Mutter: Android's caption is part of the app's window, above the coloured area: the window's bottom counts)
  read -r SX SY SW SH < <(place surface); at() { read -r a b c d < <(place $1); echo $((X + (W - SW) / 2 + a - SX + c * $2 / 100)) $((Y + Hh - SH + b - SY + d / 2)); }   # NAME PERCENT of its width
  if [ -n "$SX" ] && [ -n "$(place words)" ]; then
    a=(); for i in 1 2 3 4 5 6; do a+=(key 15 1 sleep 40 key 15 0 sleep 200); done; input "${a[@]}"; keep dtab; shot desk
    mark; input key 29 1 sleep 40 key 15 1 sleep 40 key 15 0 sleep 40 key 29 0 sleep 300; keep dcluster
    mark; input abs $(at first 50) sleep 300 abs $(at second 50) sleep 300; keep dhover
    mark; input btn 273 1 sleep 60 btn 273 0 sleep 500; keep dright; input key 1 1 sleep 40 key 1 0 sleep 500
    mark; a=(abs $(at words 5) sleep 200 btn 272 1 sleep 60); for i in 20 40 60 80 95; do a+=(abs $(at words $i) sleep 40); done; input "${a[@]}" btn 272 0 sleep 300; keep dselect
  fi
  # the app's setting "mouse as touch" (next start): the left button a finger, all else the mouse's
  shell config get $P > $O/config-default.txt 2>&1
  shell config put $P mouse 1 > $O/config-mouse.txt 2>&1; sh activity force-stop $P > /dev/null 2>&1; sleep 1; shell start $P > $O/start2.txt 2>&1
  waitfor "hwc3-wayland: task [0-9]+: app $P " 20 2; T2=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | tail -1 | awk '{print $3}' | tr -d :)
  waitfor "hwc3-wayland: -> broker: shown $T2( |\$)" 20; sleep 2; shot finger; read -r X2 Y2 W2 H2 < <(area finger)
  [ -n "$H2" ] && { mark; input abs $((X2 + W2 / 2)) $((Y2 + H2 / 2 + 9)) abs $((X2 + W2 / 2)) $((Y2 + H2 / 2)) sleep 200 btn 272 1 sleep 60 btn 272 0 sleep 200 \
    tdown 0 $((X2 + W2 / 2)) $((Y2 + H2 / 2)) tframe sleep 60 tup 0 tframe sleep 300; keep finger; }
  if [ -n "$H2" ]; then
    FX=$((X2 + W2 / 2)); FY=$((Y2 + H2 / 2)); FO=$((X2 - 60)); [ $FO -gt 0 ] || FO=$((X2 + W2 + 60))
    # an app that hides the pointer at a touch until the mouse moves (key B), then one that hides it for the mouse too (key N)
    look() { tail -n +$((M + 1)) $L | grep -aoE 'hwc3-wayland: pointer ([a-z_]+|own bitmap .*) on task' | grep -v ' touch ' > $O/$1.look; }
    input abs $((FX + 9)) $FY sleep 200 key 48 1 sleep 40 key 48 0 sleep 300
    mark; input btn 272 1 sleep 60 btn 272 0 sleep 700 btn 272 1 sleep 5 btn 272 0 sleep 700; keep fhide; look fhide
    mark; input abs $FX $FY sleep 300; keep fmove; look fmove
    mark; input key 49 1 sleep 40 key 49 0 sleep 300 abs $((FX + 9)) $FY sleep 300; keep fnone; look fnone
    mark; input btn 272 1 sleep 60 btn 272 0 sleep 500; keep fnone2; look fnone2
    sh activity force-stop $P > /dev/null 2>&1; sleep 1; shell start $P > $O/start2b.txt 2>&1; waitfor "hwc3-wayland: task [0-9]+: app $P " 20 3
    T2=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | tail -1 | awk '{print $3}' | tr -d :); waitfor "hwc3-wayland: -> broker: shown $T2( |\$)" 20; sleep 2
    mark; input abs $FX $FY sleep 200 btn 273 1 sleep 60 btn 273 0 sleep 300; keep fright
    mark; input btn 272 1 sleep 40 abs $((FX + 2)) $FY sleep 20 abs $((FX + 3)) $((FY + 2)) sleep 40 btn 272 0 sleep 300 abs $FX $FY sleep 200; keep ftap
    mark; input btn 274 1 sleep 60 btn 274 0 sleep 300; keep fmiddle
    mark; input btn 276 1 sleep 60 btn 276 0 sleep 300; keep fforward
    mark; input wheel 1 sleep 300; keep fwheel
    mark; input key 29 1 sleep 100 wheel -2 sleep 700 key 29 0 sleep 200; keep fzoom
    mark; input btn 272 1 sleep 60 abs $((FX + 40)) $FY sleep 60 wheel 1 sleep 60 btn 276 1 sleep 60 btn 276 0 sleep 60 btn 272 0 sleep 300 abs $FX $FY sleep 200; keep fdrag
    mark; input btn 272 1 sleep 60 abs $((FX + 40)) $FY sleep 60 btn 273 1 sleep 60 abs $((FX + 60)) $FY sleep 60 btn 273 0 sleep 60 abs $FX $FY sleep 60 btn 272 0 sleep 300; keep fsecond
    mark; input btn 273 1 sleep 60 btn 272 1 sleep 60 abs $((FX + 40)) $FY sleep 60 btn 273 0 sleep 60 abs $FX $FY sleep 60 btn 272 0 sleep 300; keep fafter
    mark; input btn 272 1 sleep 60 abs $((X2 + 4)) $FY sleep 60 abs $FO $FY sleep 100 btn 272 0 sleep 300 abs $FX $FY sleep 300; keep fout
    # the focus goes to another app's window while the finger is down
    G=${P%test}game; sh package install -S $(stat -c %s $B/gesturegame.apk) < $B/gesturegame.apk >> $O/install.txt 2>&1
    shell config get $G > $O/config-game.txt 2>&1; shell config put $G size 900x700 >> $O/config-size.txt 2>&1
    sh package install -S $(stat -c %s $B/gestureengine.apk) < $B/gestureengine.apk >> $O/install.txt 2>&1; shell config get ${P%test}engine > $O/config-engine.txt 2>&1
    mark; input btn 272 1 sleep 100; shell start $G > $O/start3.txt 2>&1
    waitfor "hwc3-wayland: task [0-9]+: app $G " 20; T3=$(grep -oE "hwc3-wayland: task [0-9]+: app $G " $L | tail -1 | awk '{print $3}' | tr -d :)
    waitfor "hwc3-wayland: -> broker: shown $T3( |\$)" 20; sleep 2; input btn 272 0 sleep 300; keep ffocus
    # the game, whose user chose nothing: a finger; then the user's choice: the mouse
    sh activity force-stop $P > /dev/null 2>&1; sleep 1; mark; input abs $FX $((FY + 9)) abs $FX $FY sleep 200 btn 272 1 sleep 60 btn 272 0 sleep 300; keep game
    mark; a=(abs $((FX + 100)) $FY sleep 200 btn 272 1 sleep 60); for i in 20 40 60 80 100 120 140 160 180 192 198 199 200; do a+=(abs $((FX + 100 - i)) $FY sleep 15); done
    # a swipe to the left in the game. While its events are less than 20 ms apart Android tells the app of a moving finger ahead of the last one, by half of the last
    # step at most, and the finger goes up there too (InputConsumer's resampling, rewriteMessage). As a hand's it ends slowly, with a step of one pixel
    input "${a[@]}" btn 272 0 sleep 300; keep gswipe
    shell config put $G mouse 0 >> $O/config-mouse.txt 2>&1; shell config get $G > $O/config-game0.txt 2>&1; sh activity force-stop $G > /dev/null 2>&1; sleep 1; shell start $G > $O/start4.txt 2>&1
    waitfor "hwc3-wayland: task [0-9]+: app $G " 20 2; T4=$(grep -oE "hwc3-wayland: task [0-9]+: app $G " $L | tail -1 | awk '{print $3}' | tr -d :)
    waitfor "hwc3-wayland: -> broker: shown $T4( |\$)" 20; sleep 2; mark; input abs $FX $((FY + 9)) abs $FX $FY sleep 200 btn 272 1 sleep 60 btn 272 0 sleep 300; keep game0
  fi
fi
if [ $C = kwin ]; then   # the seat loses touch: the fake input client ends
  mark; kill $FH 2>/dev/null; wait $FH 2>/dev/null; sleep 2; keep gone
fi

world_end; BW1=$BW
if [ $C = kwin ]; then   # a world that starts while the seat has touch (a fake input client again): the same features
  $F abs 800 700 hold > $O/fakein-hold2.txt 2>&1 & FH=$!; sleep 1
  world 2; sh package list features > $O/features2.txt 2>&1; sh activity get-config > $O/config2.txt 2>&1; world_end 2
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
# the tap's event time at the app (ns CLOCK_MONOTONIC) in ms of 32 bits, and the compositor's time of its wl_touch.down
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
chk "... apart as the desktop's fingers: ratio $(ratio two) (440 -> 760 px)" "near '$(ratio two)' 1.7273 0.02"
chk "... AOSP's ScaleGestureDetector scales: $(grep -m1 'scale begin' $O/two.txt), $(grep 'scale end' $O/two.txt | tail -1)" \
  "grep -q 'scale begin' $O/two.txt && grep 'scale end' $O/two.txt | awk '{exit !(\$4 > 1.3)}'"
chk "the app's window has its kept size from the start: AOSP's minimum scaling span of a window from sw600dp on, 32 mm ($(grep -m1 -o 'window sw.*' $L))" \
  "grep -qE 'GEST *: window sw [6-9][0-9][0-9] minimum scaling span 202\$' $L"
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
chk "the app's setting \"mouse as touch\": a click a finger of the gesture touch screen, a touch the touch screen's" \
  "grep -q '^touch ACTION_DOWN n 1 touchscreen .* tool 1 buttons 0 .* dev AHL_Wayland_gestures ' $O/finger.txt && grep -q '^touch ACTION_UP n 1 touchscreen .* tool 1 buttons 0 .* dev AHL_Wayland_gestures ' $O/finger.txt && grep -q '^touch ACTION_DOWN n 1 touchscreen .* dev AHL_Wayland_touch_screen ' $O/finger.txt && grep -q '^touch ACTION_UP n 1 touchscreen .* dev AHL_Wayland_touch_screen ' $O/finger.txt"
# the events of STEP in short, without moves: h+ h- (hover enter, exit), D U C (touch down, up, cancel), each with m (mouse) or f (finger, tool 1 without buttons)
seq_() { awk '{k = ""} /^hover ACTION_HOVER_ENTER/ {k = "h+"} /^hover ACTION_HOVER_EXIT/ {k = "h-"} /^touch ACTION_DOWN/ {k = "D"} /^touch ACTION_UP/ {k = "U"} /^touch ACTION_CANCEL/ {k = "C"}
    k != "" {w = "?"; if (/ mouse .* tool 3 /) w = "m"; if (/ touchscreen .* tool 1 buttons 0 /) w = "f"; printf "%s%s%s", s, k, w; s = " "}' $O/$1.txt 2>/dev/null; }
# a one-finger swipe of STEP: its MOVEs and how far UP is from DOWN in x
swipe() { awk '/^touch ACTION_(DOWN|MOVE|UP) n 1 touchscreen/ {match($0, /p0=[-0-9.]+/); x = substr($0, RSTART + 3, RLENGTH - 3)
    if (/ACTION_DOWN/) d = x; else if (/ACTION_MOVE/) n++; else printf "%d %.1f", n, x - d}' $O/$1.txt 2>/dev/null; }
chk "... an app that hides the pointer at a touch: it stays after the click, without a move ($(tail -1 $O/fhide.look 2>/dev/null))" \
  "[ \$(grep -c '^touch ACTION_UP ' $O/fhide.txt) = 2 ] && grep -qx 'pointer empty' $O/fhide.txt && ! grep -qE 'pointer (hidden|own bitmap)' $O/fhide.look"
chk "... and is there once the mouse moves ($(tail -1 $O/fmove.look 2>/dev/null))" "grep -qx 'pointer default' $O/fmove.txt && ! grep -qE 'pointer (hidden|own bitmap)' $O/fmove.look"
chk "... an app that hides it for the mouse too: hidden, also after a click ($(tail -1 $O/fnone.look 2>/dev/null))" "tail -1 $O/fnone.look | grep -q 'pointer hidden' && grep -q '^touch ACTION_UP ' $O/fnone2.txt && ! grep -qv 'pointer hidden' $O/fnone2.look"
chk "... the mouse's hover ends before the finger and comes back after it ($(seq_ finger))" "seq_ finger | grep -qE 'h-m Df Uf h\\+m'"
chk "... a click with three pixels of motion stays a tap, no scroll (AOSP's slop: $(grep -m1 -oE 'slop [0-9]+' $L))" \
  "grep -q '^touch ACTION_MOVE n 1 touchscreen' $O/ftap.txt && grep -qx 'onSingleTapUp touchscreen' $O/ftap.txt && ! grep -q onScroll $O/ftap.txt"
# a contact of 7 mm of at most 30 at the display's 160 dpi
touching="major 44.0 minor 44.0 size 0.233 pressure 1.00"
chk "a finger has a contact: 7 mm, by the mouse and on the touch screen ($(grep -m1 -oE 'major.*pressure [0-9.]+' $O/finger.txt))" \
  "[ \$(grep '^touch ACTION_DOWN n 1 touchscreen' $O/finger.txt | grep -c '$touching') = 2 ] && grep '^touch ACTION_POINTER_DOWN' $O/fzoom.txt | grep -q '$touching'"
chk "the display's xdpi and ydpi are its density ($(grep -m1 -oE 'display density.*' $L))" "grep -qE 'GEST *: display density 160 xdpi 160.0 ydpi 160.0 slop 8\$' $L"
chk "... the right button is the mouse's ($(seq_ fright), $(grep -m1 -oE 'tool 3 buttons 2' $O/fright.txt))" "seq_ fright | grep -qE 'Dm Um h\\+m\$' && grep -q '^touch ACTION_DOWN n 1 mouse .* tool 3 buttons 2 ' $O/fright.txt && ! grep -q touchscreen $O/fright.txt"
chk "... so is the middle one ($(seq_ fmiddle))" "seq_ fmiddle | grep -qE 'Dm Um h\\+m\$' && grep -q '^touch ACTION_DOWN n 1 mouse .* tool 3 buttons 4 ' $O/fmiddle.txt"
chk "... the forward button is Android's key, no touch ($(grep -m1 '^key' $O/fforward.txt))" "grep -qx 'key down 125' $O/fforward.txt && grep -qx 'key up 125' $O/fforward.txt && ! grep -q '^touch' $O/fforward.txt"
chk "... the wheel is the mouse's ($(grep -m1 '^wheel' $O/fwheel.txt))" "grep -qE '^wheel v -1.000 h 0.000 mouse at .* tool 3 buttons 0 meta 0x0\$' $O/fwheel.txt && ! grep -q '^touch' $O/fwheel.txt"
chk "... Ctrl + wheel stays one stroke of two fingers, no wheel ($(grep -c 'two fingers turn' $O/fzoom.txt))" "[ \$(grep -c 'two fingers turn' $O/fzoom.txt) = 1 ] && ! grep -q '^wheel' $O/fzoom.txt"
chk "... the wheel and the forward button during a drag: neither ends the touch, no key comes late ($(seq_ fdrag))" "seq_ fdrag | grep -qE 'h-m Df Uf h\\+m' && [ \$(grep -c ACTION_DOWN $O/fdrag.txt) = 1 ] && grep -q '^touch ACTION_MOVE n 1 touchscreen' $O/fdrag.txt && ! grep -q ACTION_CANCEL $O/fdrag.txt && ! grep -qE '^(key|wheel)' $O/fdrag.txt"
chk "... the right button during the touch: Android cancels the touch, the mouse's click goes on, the finger does not come back ($(seq_ fsecond))" "seq_ fsecond | grep -qE 'Df Cf (h\\+m h-m )?Dm Um' && ! seq_ fsecond | grep -q Uf"
chk "... the left button during a right click: Android cancels the click, the touch goes on to its end ($(seq_ fafter))" "seq_ fafter | grep -qE 'Dm Cm Df Uf' && ! seq_ fafter | grep -qE 'Um|Cf'"
chk "... dragged out of the window and let go there: one touch with its end, hover again once back ($(seq_ fout))" "seq_ fout | grep -qE 'Df Uf' && [ \$(seq_ fout | grep -o Df | wc -l) = 1 ] && seq_ fout | grep -qE 'h\\+m\$'"
chk "... another app takes the focus meanwhile: the touch has one end ($(seq_ ffocus))" "[ \$(seq_ ffocus | grep -o 'Df' | wc -l) = 1 ] && [ \$(seq_ ffocus | grep -oE '[UC]f' | wc -l) = 1 ]"
chk "the default: off for an app, on for a game (its category), as the settings page gets it" "grep -qx 'mouse_touch=false' $O/config-default.txt && grep -qx 'mouse_touch=true' $O/config-game.txt && grep -qx 'mouse=null' $O/config-game.txt"
chk "... the game's left button is a finger from the start ($(seq_ game))" "seq_ game | grep -q 'Df Uf' && ! seq_ game | grep -q Dm"
chk "... a swipe with it in the game: one finger down, on its way and up, 200 px to the left ($(swipe gswipe))" "swipe gswipe | awk '{exit !(\$1 >= 5 && \$2 > -201 && \$2 < -199)}' && seq_ gswipe | grep -qE 'h-m Df Uf h\\+m' && ! grep -qE '^touch .* mouse' $O/gswipe.txt"
chk "... and for an app that has a game engine's library and does not say it is a game" "grep -qx 'mouse_touch=true' $O/config-engine.txt && grep -qx 'mouse=null' $O/config-engine.txt"
chk "... the user's choice goes before it: off, the mouse ($(seq_ game0))" "grep -qx 'mouse_touch=false' $O/config-game0.txt && grep -qx 'mouse=0' $O/config-game0.txt && seq_ game0 | grep -q 'Dm Um' && ! seq_ game0 | grep -q Df"
# FILE: the touch features, sorted
touchfeatures() { sed -n 's/^feature:android\.hardware\.\([a-z]*touch.*\)/\1/p' $O/$1.txt 2>/dev/null | sort | tr '\n' ' '; }
all="faketouch touchscreen touchscreen.multitouch "
chk "the world's features at a start without touch on the seat: faketouch, touchscreen, gestures of two fingers, no more ($(touchfeatures features); the seat helper: '$(cat $O/seat-before.txt)')" \
  "[ '$(touchfeatures features)' = '$all' ] && grep -q '^scale ' $O/seat-before.txt && ! grep -qx touch $O/seat-before.txt"
chk "... the seat helper once the seat has touch: '$(cat $O/seat-after.txt 2>/dev/null)'" "grep -qx touch $O/seat-after.txt"
[ $C = kwin ] && chk "a world that starts while the seat has touch: the same ($(touchfeatures features2))" "[ '$(touchfeatures features2)' = '$all' ]"
chk "Configuration.touchscreen: finger, with the mouse alone$([ $C = kwin ] && echo ' and with a touch screen')" \
  "grep -q -- '-finger-' $O/config1.txt && { [ $C != kwin ] || grep -q -- '-finger-' $O/config2.txt; }"
chk "Tab goes through a page's buttons and text, shown (no touch mode), and passes over the action bar as AOSP does with a touchscreen ($(sed -n 's/^focus \([a-z]*\) .*/\1/p' $O/dtab.txt 2>/dev/null | tr '\n' ' '))" \
  "[ \$(grep -xE 'focus (first|second|words) touchmode false' $O/dtab.txt | sort -u | wc -l) = 3 ] && ! grep -q '^focus bar' $O/dtab.txt"
chk "... Ctrl + Tab goes to the action bar ($(grep -m1 '^focus' $O/dcluster.txt))" "grep -qx 'focus bar touchmode false' $O/dcluster.txt"
chk "... the mouse hovers over a button" "grep -q '^hover first ACTION_HOVER_ENTER' $O/dhover.txt && grep -q '^hover first ACTION_HOVER_EXIT' $O/dhover.txt"
chk "... its right button opens a context menu" "grep -qx 'context menu of second' $O/dright.txt"
chk "... a drag with it selects text ($(grep '^selection' $O/dselect.txt | tail -1))" "grep -q '^selection' $O/dselect.txt"
[ $C = kwin ] && chk "the test's input refuses a step it does not know ($(cat $O/fakein-bad.txt))" "[ '$BAD' = 2 ]"
chk "no crash, no error of the input reader" "! grep -aqE 'FATAL EXCEPTION|Fatal signal|InputReader.*(error|Error)' $L"
chk "every process ended with the test: the world's and the compositor" "! pgrep -s $BW1 > /dev/null && ! pgrep -s $BW > /dev/null && ! kill -0 $KP 2>/dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H $H.outside
cat $O/summary.txt
exit $ok

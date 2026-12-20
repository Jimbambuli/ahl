#!/bin/bash
# Smoke test "capture": Pointer Capture (View.requestPointerCapture) of an app on the desktop (R43, AHL 8.3 §7), in a test
# session of its own as gesture.sh (KWin, or Mutter with AHL_TEST_COMPOSITOR=mutter). The test app gesturetest asks for the
# capture with its key C and lets it go with U, and logs the capture's changes and the captured events (GEST lines).
#  - the world has a relative mouse beside the pointer ("AHL Wayland relative pointer", source mouse);
#  - the app's request reaches the bridge from the reader (frameworks-native-0048, the event hub library's listener): it locks
#    the desktop's pointer on the app's window (zwp_pointer_constraints_v1), the app has the capture;
#  - the pointer's relative motion (zwp_relative_pointer_v1), its buttons and the wheel are captured events of the app
#    (SOURCE_MOUSE_RELATIVE), the motions' sum the desktop's; the app gets no hover of the mouse meanwhile, the desktop's
#    pointer is hidden;
#  - Escape ends it: the lock goes, the app's capture ends, the key is not the app's; the pointer shows again as the mouse
#    moves, a click is the mouse's;
#  - a capture asked for while a button is held: its release is the mouse's (the app's UP where it pressed), what follows
#    is captured, the pointer stays hidden;
#  - the app's own release ends the lock;
#  - another window of the desktop active (testdnd, the desktop's focus leaves the app): the lock and the capture end.
# usage: capture.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; P=io.github.jimbambuli.ahl.gesturetest
C=${AHL_TEST_COMPOSITOR:-kwin}; case $C in kwin|mutter) ;; *) echo "capture.sh: AHL_TEST_COMPOSITOR kwin or mutter" >&2; exit 2;; esac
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
# STEPS... (abs X Y, rel DX DY (a relative motion: what a locked pointer gets), btn CODE 1|0, key CODE 1|0, wheel DETENTS
# (down positive), sleep MS; screen pixels = logical, scale 1): KWin's fake input in one process, Mutter's seat line by line
input() { if [ $C = kwin ]; then local a=(); while [ $# -gt 0 ]; do case $1 in wheel) a+=(axis $(( $2 * 10 ))); shift 2;;
    abs|btn|key|rel) a+=($1 $2 $3); shift 3;; sleep) a+=($1 $2); shift 2;; esac; done; $F "${a[@]}"
  else local a=(); while [ $# -gt 0 ]; do case $1 in abs|btn|key) a+=("$1 $2 $3"); shift 3;; rel) a+=("move $2 $3"); shift 3;;
    sleep) a+=("$1 $2"); shift 2;; wheel) a+=("axis $2"); shift 2;; esac; done; seat "${a[@]}"; fi; }
shot() { if [ $C = kwin ]; then spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; else seat "shot $O/shot-$1.png"; fi
  python3 -I $B/windowshot.py $O/shot-$1.png 3366cc > $O/areas-$1.txt 2>&1; }
area() { awk '$1 == "area" && $4 * $5 > m {m = $4 * $5; a = $2 " " $3 " " $4 " " $5} END {if (m) print a}' $O/areas-$1.txt 2>/dev/null; }
mark() { M=$(wc -l < $L); }
# the app's lines since the mark (STEP.txt) and the bridge's (STEP.bridge)
keep() { sleep ${2:-1}; tail -n +$((M + 1)) $L | grep -a ' GEST *: ' | sed 's/.* GEST *: //' > $O/$1.txt
  tail -n +$((M + 1)) $L | grep -a 'hwc3-wayland: \(Pointer Capture\|pointer [a-z_]* on task\)' | sed 's/.*hwc3-wayland: //' > $O/$1.bridge; }
sh package install -S $(stat -c %s $B/gesturetest.apk) < $B/gesturetest.apk > $O/install.txt 2>&1
shell config put $P size 900x700 > $O/config-size.txt 2>&1
shell start $P > $O/start.txt 2>&1
waitfor 'GEST *: onResume' 60 && waitfor "hwc3-wayland: task [0-9]+: app $P " 20
T1=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | head -1 | awk '{print $3}' | tr -d :)
waitfor "hwc3-wayland: -> broker: shown $T1( |\$)" 20; sleep 2
# KWin: one fake-input client for the whole test (the seat has a pointer and a keyboard while it is there)
[ $C = kwin ] && { $F abs 800 700 hold > $O/fakein-hold.txt 2>&1 & FH=$!; sleep 1; }
shot one; read -r X Y W Hh < <(area one)
CX=$((X + W / 2)); CY=$((Y + Hh / 2))
cap() { local n=$1; shift; mark; input "$@"; waitfor "GEST *: capture $n" 5 $(( $(grep -c "GEST *: capture $n" $L) + 1 )); keep "$step"; }
if [ -n "$Hh" ]; then
  input abs $CX $CY sleep 200 btn 272 1 sleep 60 btn 272 0 sleep 500   # the window active, its view with the keyboard
  step=on; cap on key 46 1 sleep 60 key 46 0 sleep 500                                                   # C: the app asks
  mark; a=(); for i in 1 2 3 4 5; do a+=(rel 10 0 sleep 30); done; input "${a[@]}" rel 0 -7 sleep 300
  waitfor "GEST *: captured ACTION_MOVE .* y -7\.0 " 30; keep move   # the last motion there (a busy world: late)
  mark; input btn 272 1 sleep 60 btn 272 0 sleep 200 wheel 1 sleep 300; keep buttons
  step=escape; cap off key 1 1 sleep 60 key 1 0 sleep 500                                                # Escape
  mark; input abs $((CX + 40)) $CY sleep 100 btn 272 1 sleep 60 btn 272 0 sleep 300; keep after          # the mouse's again
  step=held; cap on abs $CX $CY sleep 100 btn 272 1 sleep 100 key 46 1 sleep 60 key 46 0 sleep 400 btn 272 0 sleep 200 rel 5 0 sleep 300   # C with the button held
  step=held2; cap off key 1 1 sleep 60 key 1 0 sleep 500
  step=on2; cap on key 46 1 sleep 60 key 46 0 sleep 500
  step=release; cap off key 22 1 sleep 60 key 22 0 sleep 500                                            # U: the app lets go
  step=on3; cap on key 46 1 sleep 60 key 46 0 sleep 500
  step=focus; mark; $T/own/bin/testdnd capture-test > $O/testdnd.log 2>&1 & DP=$!                        # another window active
  waitfor "GEST *: capture off" 10 $(grep -c "GEST *: capture off" $L | awk '{print $1 + 1}'); sleep 1; keep focus
  kill $DP 2>/dev/null; wait $DP 2>/dev/null
fi

touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done
[ $C = mutter ] && { exec 7>&-; wait $MS 2>/dev/null; kill $WPP $PWP 2>/dev/null; wait $WPP $PWP 2>/dev/null; }
[ -n "$FH" ] && { kill $FH 2>/dev/null; wait $FH 2>/dev/null; }   # (KWin's; a bare wait would wait for the compositor)
kill $KP 2>/dev/null; wait $KP 2>/dev/null
grep -aE "hwc3-wayland: Pointer Capture|GEST *:|InputReader: Device added|event hub source: .*(Capture|capture)" $L | cut -c1-260 > $O/capture.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
f() { cat $O/$1.txt 2>/dev/null; }
b() { cat $O/$1.bridge 2>/dev/null; }
# the captured motions of STEP: their count and the sums of X and Y (a captured mouse's X and Y are its relative motion)
sums() { grep '^captured ACTION_MOVE' $O/$1.txt 2>/dev/null | awk '{n++; x += $6; y += $8} END {printf "%d %.1f %.1f", n, x, y}'; }
read -r MN MX MY < <(sums move)
echo "compositor $C" >> $O/summary.txt
chk "the world has a relative mouse beside the pointer ($(grep -m1 -oE "Device added: .*name='AHL Wayland relative pointer'.*" $L | cut -c1-110))" \
  "grep -qE \"InputReader: Device added: id=[0-9]+, eventHubId=5, name='AHL Wayland relative pointer', .*sources=MOUSE\$\" $L"
chk "the app's request (C): the reader's capture reaches the bridge, the pointer is locked on the app's window, the app has it" \
  "grep -q 'event hub source: Pointer Capture on' $L && grep -q 'Pointer Capture: the pointer locked on task $T1' $O/on.bridge && grep -q 'Pointer Capture: the desktop holds the pointer on task $T1' $O/on.bridge && grep -q '^capture on has true' $O/on.txt"
shapes() { cat "$@" 2>/dev/null | grep -oE '^pointer [a-z_]+ on task' | awk '{print $2}' | sort -u | tr '\n' ' '; }
chk "... the desktop's pointer is hidden while it lasts ($(shapes $O/on.bridge $O/move.bridge $O/buttons.bridge))" \
  "[ \"\$(sed -n '/locked on task/,\$p' $O/on.bridge | cat - $O/move.bridge $O/buttons.bridge | grep -oE '^pointer [a-z_]+ on task' | sort -u)\" = 'pointer hidden on task' ]"
chk "the pointer's relative motion: captured moves of the relative mouse (SOURCE_MOUSE_RELATIVE 0x20004), $MN of them, their sum $MX,$MY (50,-7)" \
  "[ '${MN:-0}' -ge 2 ] && [ '$MX' = 50.0 ] && [ '$MY' = -7.0 ] && ! grep '^captured' $O/move.txt | grep -qv 'source 0x20004 '"
chk "... and no hover of the mouse meanwhile" "! grep -q '^hover' $O/move.txt"
chk "its button and the wheel: captured ($(grep -c '^captured' $O/buttons.txt) events: $(grep -oE '^captured ACTION_[A-Z_]+' $O/buttons.txt | sort -u | awk '{print $2}' | tr '\n' ' '))" \
  "grep -q '^captured ACTION_BUTTON_PRESS .* buttons 1 ' $O/buttons.txt && grep -q '^captured ACTION_BUTTON_RELEASE .* buttons 0 ' $O/buttons.txt && grep -q '^captured ACTION_SCROLL .* vscroll -1.000' $O/buttons.txt"
chk "Escape ends it: the lock goes, the app's capture ends, the key is not the app's" \
  "grep -q 'Pointer Capture: the lock on task $T1 ended: the user.s Escape' $O/escape.bridge && grep -q 'event hub source: the desktop ended Pointer Capture' $L && grep -q '^capture off has false' $O/escape.txt && ! grep -q '^key .* 111\$' $O/escape.txt"
chk "... the pointer shows again as the mouse moves ($(shapes $O/after.bridge)), a click is the mouse's ($(grep -m1 'touch ACTION_DOWN' $O/after.txt | cut -d' ' -f1-5))" \
  "grep -q '^pointer default on task' $O/after.bridge && grep -q '^touch ACTION_DOWN n 1 mouse' $O/after.txt && ! grep -q '^captured' $O/after.txt"
held() { sed -n '/^capture on/,$p' $O/held.txt 2>/dev/null; }
chk "a capture asked for with a button held: its release is the mouse's UP, then the motion is captured, no hover meanwhile, the pointer stays hidden" \
  "held | grep -q '^touch ACTION_UP n 1 mouse' && held | grep -q '^captured ACTION_MOVE source 0x20004 x 5.0' && ! held | grep -qE '^(hover|captured ACTION_BUTTON)' && [ \"\$(sed -n '/locked on task/,\$p' $O/held.bridge | grep -oE '^pointer [a-z_]+ on task' | sort -u)\" = 'pointer hidden on task' ]"
chk "... Escape ends it, without an exit of the mouse" "grep -q '^capture off' $O/held2.txt && ! grep -q '^hover' $O/held2.txt"
chk "the app's own release (U) ends the lock" "grep -q '^capture on has true' $O/on2.txt && grep -q '^capture off has false' $O/release.txt && grep -q 'Pointer Capture: the lock on task $T1 ended: Android ended it' $O/release.bridge"
chk "another window of the desktop active: the lock and the app's capture end ($(b focus | grep -o 'ended: .*' | head -1))" \
  "grep -q '^capture on has true' $O/on3.txt && grep -q '^capture off has false' $O/focus.txt && grep -q 'Pointer Capture: the lock on task $T1 ended' $O/focus.bridge"
chk "no crash, no error of the input reader" "! grep -aqE 'FATAL EXCEPTION|Fatal signal|InputReader.*(error|Error)' $L"
chk "every process ended with the test: the world's and the compositor" "! pgrep -s $BW > /dev/null && ! kill -0 $KP 2>/dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H
cat $O/summary.txt
exit $ok

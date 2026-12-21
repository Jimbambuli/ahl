#!/bin/bash
# Smoke test "cursor": the pointer's look over an app's window and the window's minimal size in the Wayland bridge (AHL 8.3
# §7; pendencies 3ai and 3aj), in a test session of its own as windowbar.sh (KWin, or Mutter with AHL_TEST_COMPOSITOR=mutter):
#  - the desktop draws the pointer: over hello the icon its views choose (frameworks-native-0032: the mouse tool is an
#    absolute mouse, PointerChoreographer's controller is the desktop's, EventHubSource sends the icon to the bridge) as a
#    shape of the desktop's theme (cursor-shape-v1): the layout's colour and a button the default arrow (AOSP 16), the text field
#    text, the button Notify the hand it chose (cursor-shape "pointer"); the Vulkan button's own bitmap (PointerIcon.create) on the pointer's surface;
#  - the bridge's resize band shows the arrows of its edges (right e_resize, bottom s_resize, corner se_resize);
#  - the pointer that comes from another client's window (testdnd) gets the default arrow when it enters hello's window,
#    whatever that client or hello's button showed before (the enter's serial);
#  - the minimal size (pendency 3aj): the task's (220 dp without the app's own, Task.adjustForMinimalTaskDimensions) is the
#    window's (xdg_toplevel.set_min_size); drags on the band far below it in height and width end at it, the task and the
#    window keep the same size, a click still arrives in hello and a later drag still resizes the window.
# usage: cursor.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; P=io.github.jimbambuli.ahl.hello
C=${AHL_TEST_COMPOSITOR:-kwin}; case $C in kwin|mutter) ;; *) echo "cursor.sh: AHL_TEST_COMPOSITOR kwin or mutter" >&2; exit 2;; esac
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
  --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk)   # as window.sh
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
setsid nice -n 19 "${SB[@]}" bash -c 'bash /app/ahl/broker/device-world.sh & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > '$O'/logcat.txt 2>&1 &
  for i in $(seq '$(( ${AHL_PART_LIMIT:-180} * 10 ))'); do [ -e '$O'/done ] && break; kill -0 $w || break; sleep 0.1; done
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
# STEPS... of the pointer (abs X Y, btn CODE 1|0, key CODE 1|0, sleep MS; screenshot pixels = logical, scale 1): KWin's fake
# input in one process, Mutter's seat line by line
input() { if [ $C = kwin ]; then $F "$@"; else local a=(); while [ $# -gt 0 ]; do case $1 in abs|btn|key) a+=("$1 $2 $3"); shift 3;; sleep) a+=("sleep $2"); shift 2;; esac; done; seat "${a[@]}"; fi; }
shot() { if [ $C = kwin ]; then spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; else seat "shot $O/shot-$1.png"; fi
  python3 -I $B/windowshot.py $O/shot-$1.png 2a7f62 > $O/areas-$1.txt 2>&1; }
area() { awk '$1 == "area" && $4 * $5 > m {m = $4 * $5; a = $2 " " $3 " " $4 " " $5} END {if (m) print a}' $O/areas-$1.txt 2>/dev/null; }   # hello's largest pixels: X Y W H
at() { grep -oE -- "hwc3-wayland: task $1 at [0-9]+,[0-9]+ [0-9]+x[0-9]+" $L | tail -1 | awk '{split($6, s, "x"); print s[1], s[2]}'; }
sh package install -S $(stat -c %s $B/hello.apk) < $B/hello.apk > $O/install.txt 2>&1
shell config put $P bar back > $O/config-bar.txt 2>&1   # the world's caption and the bridge's band (the default bar is the desktop's)
shell start $P > $O/start.txt 2>&1
waitfor 'HELLO onResume' 60 && waitfor "hwc3-wayland: task [0-9]+: app $P " 20
T1=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | head -1 | awk '{print $3}' | tr -d :)
waitfor "hwc3-wayland: -> broker: shown $T1( |\$)" 20; waitfor "HELLO views .* task $T1" 10; sleep 2
# another client's window the pointer comes from (testdnd: 100x100, 7f3f1f; the compositors place it over hello's middle)
$T/own/bin/testdnd cursor-test > $O/testdnd.log 2>&1 & DP=$!
for i in $(seq 50); do grep -q shown $O/testdnd.log && break; sleep 0.1; done; sleep 1; shot one
python3 -I $B/windowshot.py $O/shot-one.png 7f3f1f > $O/areas-dnd.txt 2>&1
read -r DX DY DW DH < <(awk '$1 == "area" {print $2, $3, $4, $5; exit}' $O/areas-dnd.txt)
read -r X Y W Hh < <(area one); read -r TW TH < <(at $T1)
# a point of a view on the screen (logical = display pixels at scale 1; hello's colour spans the window's width and reaches its
# bottom, the views lie in window coordinates): NAME [DY]: a sixth of its width in (left of the other client's window over
# hello's middle), three quarters of its height down (hello's action bar covers the top of the text field), DY px further down
view() { grep -oE "HELLO views .* task $T1" $L | tail -1 | grep -oE "$1 [0-9]+,[0-9]+ [0-9]+x[0-9]+" | tr ',x' '  ' |
  awk -v x=$X -v y=$((Y + Hh - TH)) -v d=${2:-0} '{print x + $2 + int($4 / 6), y + $3 + int($5 * 3 / 4) + d}'; }
mark() { M=$(wc -l < $L); }
after() { for i in $(seq $(( ${2:-5} * 10 ))); do tail -n +$((M + 1)) $L | grep -qE "$1" && return 0; sleep 0.1; done; return 1; }
seen() { tail -n +$((M + 1)) $L | grep -E 'hwc3-wayland: pointer ([a-z_]+|own bitmap .*) on task' | sed 's/.*hwc3-wayland: //' | tr '\n' ';'; }
go() { input abs $1 $2 sleep 300; }
step() {   # NAME X Y PATTERN: the pointer to X Y, the bridge's pointer lines after it (NAME.seen), whether PATTERN came
  mark; go $2 $3; after "$4" 3; echo "$(seen)" > $O/$1.seen; tail -n +$((M + 1)) $L | grep -qE "$4"; }
r_label=1 r_edit=1 r_button=1 r_hand=1 r_own=1 r_e=1 r_s=1 r_se=1 r_back=1 r_foreign=1
if [ -n "$DH" ] && [ -n "$Hh" ] && [ -n "$TH" ]; then
  go $((DX + DW / 2)) $((DY + DH / 2))
  step label $(view vk 80) "pointer default on task $T1" && r_label=0
  step edit $(view edit) "pointer text on task $T1" && r_edit=0
  step button $(view button) "pointer default on task $T1" && r_button=0
  step hand $(view note) "pointer pointer on task $T1" && r_hand=0
  step own $(view vk) "pointer own bitmap 24x24 hot spot 2,2 on task $T1" && r_own=0
  step e $((X + W + 6)) $((Y + Hh / 2)) "pointer e_resize on task $T1" && r_e=0
  step s $((X + W / 2)) $((Y + Hh + 6)) "pointer s_resize on task $T1" && r_s=0
  step se $((X + W + 6)) $((Y + Hh + 6)) "pointer se_resize on task $T1" && r_se=0
  step back $(view note) "pointer pointer on task $T1" && r_back=0
  go $((DX + DW / 2)) $((DY + DH / 2))   # the other client's window: the bridge's window is left with the hand
  step foreign $(view vk 80) "pointer default on task $T1" && r_foreign=0
fi
kill $DP 2>/dev/null; wait $DP 2>/dev/null

# the minimal size: the bottom edge 720 px up, the right edge 720 px left (60 steps of 16 ms on the band), then a click in the
# middle of the window and a drag of the right edge 100 px to the right
band() {   # X Y DX DY: a drag from X Y by 60 steps of DX DY
  local a=(abs $1 $2 sleep 200 btn 272 1 sleep 50); for i in $(seq 60); do a+=(abs $(($1 + $3 * i)) $(($2 + $4 * i)) sleep 16); done
  input "${a[@]}" btn 272 0 sleep 300; sleep 2; }
read -r X Y W Hh < <(area one)
[ -n "$Hh" ] && band $((X + W / 2)) $((Y + Hh + 6)) 0 -12
shot low; read -r X Y W Hh < <(area low)
[ -n "$Hh" ] && band $((X + W + 6)) $((Y + Hh / 2)) -12 0
shot narrow; read -r X Y W Hh < <(area narrow); read -r NW NH < <(at $T1)
mark; [ -n "$Hh" ] && input abs $((X + W / 2)) $((Y + Hh / 2)) sleep 80 btn 272 1 sleep 50 btn 272 0 sleep 300
after "HELLO touch ACTION_UP at [0-9]+,[0-9]+ task $T1" 5; r_click=$?
[ -n "$Hh" ] && band $((X + W + 6)) $((Y + Hh / 2)) 2 0
shot wide; read -r _ _ WW _ < <(area wide); read -r GW GH < <(at $T1)

touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done
[ $C = mutter ] && { exec 7>&-; wait $MS 2>/dev/null; kill $WPP $PWP 2>/dev/null; wait $WPP $PWP 2>/dev/null; }
kill $KP 2>/dev/null; wait $KP 2>/dev/null
grep -E 'hwc3-wayland|HELLO (touch|onResume|views|window)|desktop tasks' $L $O/broker.log | cut -c1-240 > $O/cursor.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
s() { cat $O/$1.seen 2>/dev/null; }
echo "compositor $C" >> $O/summary.txt
chk "the desktop has cursor-shape-v1: the bridge sets the pointer's shapes, Android's images are never drawn" "grep -qE 'hwc3-wayland: pointer [a-z_]+ on task' $L && ! grep -q 'no cursor-shape-v1' $L"
chk "from the other client's window onto hello's colour below its buttons: the default arrow ($(s label))" "[ $r_label = 0 ]"
chk "... the text field: text ($(s edit))" "[ $r_edit = 0 ]"
chk "... a button: the default arrow, as AOSP 16 has it (enableArrowIconOnHoverWhenClickable) ($(s button))" "[ $r_button = 0 ] && ! grep -q 'pointer pointer' $O/button.seen"
chk "... the button Notify, which chose the hand (TYPE_HAND): cursor-shape pointer ($(s hand))" "[ $r_hand = 0 ]"
chk "... the Vulkan button: the app's own bitmap 24x24, hot spot 2,2, on the pointer's surface ($(s own))" "[ $r_own = 0 ]"
chk "... the compositor's connection holds (the pixels' pool is the compositor's to map)" "[ $r_own = 0 ] && ! grep -q \"hwc3-wayland: the compositor's connection broke\" $L"
chk "the band right of the window: e_resize ($(s e))" "[ $r_e = 0 ]"
chk "... below it: s_resize ($(s s)); the corner: se_resize ($(s se))" "[ $r_s = 0 ] && [ $r_se = 0 ]"
chk "back from the band onto Notify: the default, then hello's hand ($(s back))" "[ $r_back = 0 ] && grep -q '^pointer default on task $T1;.*pointer pointer on task $T1' $O/back.seen"
chk "the pointer enters hello's window from the other client's, where it left hello with Notify's hand: the default arrow at the enter ($(s foreign))" "[ $r_foreign = 0 ] && ! grep -q 'pointer pointer' $O/foreign.seen"
MIN=$(grep -oE "hwc3-wayland: task $T1: minimal size [0-9]+x[0-9]+" $L | tail -1 | awk '{print $NF}')
chk "the task's minimal size is the window's: $MIN (220 dp, the broker's minsize)" "grep -qE 'desktop tasks: task $T1 minimal size 220x220' $O/broker.log && [ '$MIN' = 220x220 ]"
chk "drags far below it in height and width end at it: the task ${NW}x$NH" "[ '$NW' = 220 ] && [ '$NH' = 220 ]"
chk "... the window shows the task's width ($W in the screenshot's 8 px cells, the task $NW)" "[ -n '$W' ] && [ -n '$NW' ] && [ \$(( W > NW ? W - NW : NW - W )) -le 8 ]"
chk "... a click in the window still arrives in hello" "[ $r_click = 0 ]"
chk "... a later drag of the right edge still resizes the window: ${NW}x$NH -> ${GW}x$GH (hello's colour $WW wide)" "[ -n '$GW' ] && [ -n '$NW' ] && [ '$GW' -ge \$(( NW + 100 )) ] && [ '$GH' = '$NH' ] && [ -n '$WW' ] && [ \$(( WW > GW ? WW - GW : GW - WW )) -le 8 ]"
chk "every process ended with the test: the world's and the compositor" "! pgrep -s $BW > /dev/null && ! kill -0 $KP 2>/dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H
cat $O/summary.txt
exit $ok

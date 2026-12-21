#!/bin/bash
# Smoke test "windowmode": windows of apps as on a desktop of Android (AOSP 16's desktop windowing), in a test session of its
# own (as part window: KWin --virtual or Mutter --headless, the world on the session's bus, everything ends with the test):
#  - a game as Unity builds one (fixtest's Game: resizeableActivity false, landscape only, every configuration change its
#    own, the system bars hidden; Angry Birds Friends' kind) is a freeform window of the desktop, not the whole screen
#    (AOSP: a non-resizable activity in multi-window on a large screen); its first bounds are landscape;
#  - the desktop resizes it: the task takes the size, the app keeps its own (size compatibility mode: AOSP scales it into
#    the task, the app is not told), a click lands where the app drew (the input's transform of the scaled window); floating
#    the window keeps the game's aspect ratio (of the size asked for the largest at which the game fills it between the
#    world's bars, xdg-shell: less than asked), dragged upright it stays across, no band beside the game; maximized (the
#    desktop's size) the game is scaled into it with a band beside it; owner's decision 20.12.2026;
#  - fullscreen at any time: F11 in the window (the desktop's convention) and the desktop's own (KWin's window menu:
#    scripting) make the window fullscreen and back, the task follows; Android's immersive mode stays the app's;
#  - the world's caption (the window bar back, set for the test; the default is the desktop's) and its navigation bar (the
#    bar nav) neither cover the scaled game nor leave a band beside it: scaled, the task's app bounds lie between them and
#    their insets are not the app's (ahl.WindowBar.fit, as WMShell's app bounds for a non-resizable app), the game's bands
#    at its top and bottom are seen whole, the top one right below the caption, smaller (KWin 700x700, Mutter 300 px narrower) and
#    larger (KWin 1400x900, Mutter 1270x800), with the bar nav as high as the window lets it; owner's decisions 20.12.2026;
#  - per app (AppConfig): the window's size is remembered (closed and started again: the same size, the game's own from the
#    start, not scaled: owner's decision 20.12.2026), fullscreen as well; its place under KDE (KWin: XDG_CURRENT_DESKTOP KDE,
#    xdg-session-management), not under GNOME (Mutter restores more than the place: no session asked for);
#    the phone mode (portrait, a phone's size and density: the app sees a small screen) and the tablet mode (landscape);
#  - picture-in-picture (fixtest's Video: enterPictureInPictureMode, 16:9, an action of its own): a small window of the
#    desktop above the others (KWin: a layer surface; Mutter: a toplevel, its window menu has "Always on Top"), with Android's
#    controls: the app's action, close, back to the full window;
#  - closing the game's window (its process ends itself as Unity's does) is no crash: the starter is told nothing; an
#    exception the app does not catch and SIGSEGV are (ApplicationExitInfo's reason);
#  - four large windows (hello, the bar back) fill Android's display, their tasks over each other there: a fifth app's task
#    behind the active one (started without the user: no activation) gets its window at once, the covered inactive windows
#    keep their captions (frameworks-native-0050, owner's decision 20.12.2026; R54: no window, empty captions).
# usage: windowmode.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt); env AHL_TEST_COMPOSITOR=kwin|mutter
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; FX=io.github.jimbambuli.ahl.fix; P=io.github.jimbambuli.ahl.hello
C=${AHL_TEST_COMPOSITOR:-kwin}; case $C in kwin|mutter) ;; *) echo "windowmode.sh: AHL_TEST_COMPOSITOR kwin or mutter" >&2; exit 2;; esac
if [ -z "$AHL_WINDOW_SESSION" ]; then   # the test session's bus (no service activation: nothing outlives it)
  rm -rf $O/xdg; mkdir -p $O/xdg $O/home; chmod 700 $O/xdg
  export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg XDG_CONFIG_HOME=$O/home/.config XDG_DATA_HOME=$O/home/.local/share XDG_CACHE_HOME=$O/home/.cache
  export LANG=C.UTF-8 QT_QPA_PLATFORM=wayland DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus AHL_WINDOW_SESSION=1
  export XDG_CURRENT_DESKTOP=$([ $C = kwin ] && echo KDE || echo GNOME)   # the desktop's name as a session of it sets it
  unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN
  exec dbus-run-session --config-file=$T/data/bus.conf -- bash $0 "$@"
fi
[ "$XDG_RUNTIME_DIR" = $O/xdg ] || exit 2   # never the desktop's own session
ok=0; : > $O/summary.txt; rm -f $O/done $O/shot-*.png
H=$(mktemp -d /tmp/ahl-wmode.XXXXXX)   # short: its sockets' paths have at most 108 bytes
mkdir -p $XDG_CONFIG_HOME/glib-2.0/settings
printf '[Windows]\nFocusStealingPreventionLevel=2\n' > $XDG_CONFIG_HOME/kwinrc
UR=/run/user/$(id -u); MS=()
if env XDG_RUNTIME_DIR=$UR DBUS_SESSION_BUS_ADDRESS=unix:path=$UR/bus systemd-run --user --scope -q -p CPUWeight=1000 true > /dev/null 2>&1; then
  MS=(env XDG_RUNTIME_DIR=$UR DBUS_SESSION_BUS_ADDRESS=unix:path=$UR/bus systemd-run --user --scope -q -p CPUWeight=1000 -p CollectMode=inactive-or-failed
    env XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS); fi
if [ $C = kwin ]; then
  QT_LOGGING_RULES="kwin_core.debug=true" KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 "${MS[@]}" kwin_wayland --virtual --no-lockscreen --socket ahlwin --width 1600 --height 1000 > $O/kwin.log 2>&1 & KP=$!
else
  GSETTINGS_BACKEND=keyfile "${MS[@]}" mutter --headless --wayland --no-x11 --wayland-display ahlwin --virtual-monitor 1600x1000 > $O/kwin.log 2>&1 & KP=$!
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
. $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker.log $BW
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
sh() { timeout 120 bash $B/box.sh am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS
config() { timeout 120 bash $B/box.sh am cmd config "$@"; }   # the starter's settings of an app (AppConfig)
L=$O/logcat.txt
waitfor() { for i in $(seq $(( $2 * 10 ))); do [ $(grep -cE "$1" $L) -ge ${3:-1} ] && return 0; sleep 0.1; done; return 1; }
newtask() { local n=$1 v; for i in $(seq 300); do v=$(tail -n +$((n + 1)) $L | grep -oE "hwc3-wayland: task [0-9]+: app $FX " | head -1 | awk '{print $3}' | tr -d :); [ -n "$v" ] && break; sleep 0.1; done; echo $v; }
at() { grep -oE -- "hwc3-wayland: task $1 at [0-9]+,[0-9]+ [0-9]+x[0-9]+" $L | tail -1 | awk '{split($5, p, ","); split($6, s, "x"); print p[1], p[2], s[1], s[2]}'; }
drive() { python3 -I $B/appdrive.py $O $L $O $T/own/bin/fakein $FX "$@"; }
F=$T/own/bin/fakein
if [ $C = mutter ]; then
  mkdir -p $XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d
  printf 'wireplumber.profiles = {\n  main = {\n%s  }\n}\n' "$(for m in alsa alsa-midi bluez bluez-midi v4l2 libcamera; do echo "    monitor.$m = disabled"; done)" \
    > $XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d/no-devices.conf
  pipewire > $O/pipewire.log 2>&1 & PWP=$!
  for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/pipewire-0 ] && break; sleep 0.1; done
  wireplumber > $O/wireplumber.log 2>&1 & WPP=$!
  mkfifo $O/seat.in; AHL_SEAT_SCREEN=1 python3 -I $B/mutterseat.py < $O/seat.in > $O/seat.txt 2>&1 & MSP=$!; exec 7> $O/seat.in
  for i in $(seq 100); do grep -q '^ready' $O/seat.txt && break; sleep 0.1; done
fi
seat() { local n=$(grep -c '^done' $O/seat.txt); printf '%s\n' "$@" >&7
  for i in $(seq 300); do [ $(grep -c '^done' $O/seat.txt) -ge $((n + $#)) ] && break; sleep 0.1; done; }
shot() { if [ $C = kwin ]; then spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; else seat "shot $O/shot-$1.png"; fi
  python3 -I $B/windowshot.py $O/shot-$1.png ${2:-d4652f} > $O/areas-$1.txt 2>&1; }
key() { if [ $C = kwin ]; then $F key $1 1 sleep 40 key $1 0 sleep 300; else seat "key $1 1" "sleep 40" "key $1 0" "sleep 300"; fi; }
click() { if [ $C = kwin ]; then $F abs $1 $2 sleep 80 btn 272 1 sleep 50 btn 272 0 sleep 300
  else seat "abs $1 $2" "sleep 80" "btn 272 1" "sleep 50" "btn 272 0" "sleep 300"; fi; }
combo() { seat "key $1 1" "key $2 1" "sleep 40" "key $2 0" "key $1 0" "sleep 300"; }   # Mutter: MODIFIER KEY
area() { grep -m1 '^area' $O/areas-$1.txt 2>/dev/null | awk '{print $2, $3, $4, $5}'; }   # the largest area of the colour: X Y W H
dump() { timeout 60 bash $B/box.sh am cmd dumpsys activity activities > $O/activities-$1.txt 2>&1; }
bands() { for c in 2f65d4 2fd465; do python3 -I $B/windowshot.py $O/shot-$1.png $c edges > $O/areas-$1-$c.txt 2>&1; done; }   # the game's bands, top and bottom
# the game's picture on the screen (its bands' outer edges): LEFT TOP RIGHT BOTTOM
pic() { local t b l r; read -r _ _ t _ < <(grep '^edges' $O/areas-$1-2f65d4.txt); read -r _ _ _ b _ < <(grep '^edges' $O/areas-$1-2fd465.txt)
  read -r _ _ l r < <(grep '^hedges' $O/areas-$1-2fd465.txt); echo $l $t $r $b; }
# Mutter: a drag with the pointer from X,Y by DX,DY in 40 steps of 16 ms (in the window's band: the bridge's resize)
mdrag() { local a=("abs $1 $2" "sleep 200" "btn 272 1" "sleep 50") i; for i in $(seq 40); do a+=("abs $(($1 + $3 * i / 40)) $(($2 + $4 * i / 40))" "sleep 16"); done
  seat "${a[@]}" "btn 272 0" "sleep 300"; }
for a in fix hello; do sh package install -S $(stat -c %s $B/$a.apk) < $B/$a.apk >> $O/install.txt 2>&1; done
config put $FX bar back > $O/config-bar.txt 2>&1; config put $P bar back >> $O/config-bar.txt 2>&1   # the world's caption
hdrive() { python3 -I $B/appdrive.py $O $L $O $T/own/bin/fakein $P "$@"; }
geo() { awk '/^GEO / {print $(NF-6), $(NF-5), $(NF-4), $(NF-3)}' $O/geo-$1.txt | tail -1; }   # the app's newest window: X Y W H (KWin)

if [ -z "$AHL_START_ONLY" ]; then   # (AHL_START_ONLY: only the starts of section 10, many times: AHL_START_REPEAT)
# 1. the game: a freeform window of its own, landscape
NL=$(wc -l < $L); sh activity start-activity -W -n $FX/.Game > $O/start-1.txt 2>&1
T1=$(newtask $NL); waitfor "hwc3-wayland: -> broker: shown $T1( |\$)" 30; waitfor "FIX +: game view" 10; sleep 2
grown() { for i in $(seq 150); do grep -q "desktop tasks: task $1 .* grows by the bars" $O/broker.log && break; sleep 0.1; done; sleep 1; }   # (the window grows by the world's bars once shown)
grown $T1
dump one; shot one; bands one; read -r X1 Y1 W1 H1 < <(at $T1); read -r AX AY AW AH < <(area one)
grep -E "FIX|hwc3-wayland: task $T1|desktop tasks: task $T1" $L $O/broker.log | cut -c1-240 > $O/game-1.txt
# 2. the desktop resizes it (KWin: scripting, 700x700; Mutter: its bottom right corner dragged 70 px right and 100 down,
# larger: one edge alone does not make it larger, the other one keeps the aspect ratio): the window at the game's aspect ratio
nr=$(grep -c "hwc3-wayland: -> broker: resize $T1 " $L)
if [ $C = kwin ]; then drive "resize:700,700" > $O/drive.txt 2>&1
else read -r PL PT PR PB < <(pic one); [ -n "$PB" ] && mdrag $((PR + 5)) $((PB + 5)) 70 100; fi > /dev/null 2>&1
waitfor "hwc3-wayland: -> broker: resize $T1 " 10 $((nr + 1)); sleep 3
dump two; shot two; read -r X2 Y2 W2 H2 < <(at $T1); read -r AX2 AY2 AW2 AH2 < <(area two)
NC2=$(grep -cE "FIX +: game config" $L); bands two
NT=$(grep -cE "FIX +: game touch" $L)
[ -n "$AH2" ] && click $((AX2 + AW2 / 2)) $((AY2 + AH2 / 2)) > /dev/null 2>&1
[ -n "$AH2" ] && click $((AX2 + AW2 / 4)) $((AY2 + AH2 / 4)) > /dev/null 2>&1
waitfor "FIX +: game touch" 5 $((NT + 2))
grep -oE "game touch [0-9]+ [0-9]+ in [0-9]+x[0-9]+" $L | tail -2 > $O/touches.txt
echo "screen $((AX2 + AW2 / 2)) $((AY2 + AH2 / 2)) $((AX2 + AW2 / 4)) $((AY2 + AH2 / 4))" >> $O/touches.txt
# 3. fullscreen: F11 in the window, again F11; the desktop's own (KWin scripting as its window menu)
[ -n "$AH2" ] && click $((AX2 + AW2 / 2)) $((AY2 + AH2 / 2)) > /dev/null 2>&1
nf=$(grep -c "hwc3-wayland: -> broker: state $T1 .*fullscreen" $L); key 87 > /dev/null 2>&1
waitfor "hwc3-wayland: -> broker: state $T1 .*fullscreen" 10 $((nf + 1)); sleep 2; shot full; read -r FW FH < <(at $T1 | awk '{print $3, $4}')
key 87 > /dev/null 2>&1; sleep 3; read -r X3 Y3 W3 H3 < <(at $T1)
if [ $C = kwin ]; then
  nf=$(grep -c "hwc3-wayland: -> broker: state $T1 .*fullscreen" $L); drive "fullscreen:1" >> $O/drive.txt 2>&1
  waitfor "hwc3-wayland: -> broker: state $T1 .*fullscreen" 10 $((nf + 1)); sleep 1; read -r KFW KFH < <(at $T1 | awk '{print $3, $4}')
  drive "fullscreen:0" >> $O/drive.txt 2>&1; sleep 2
  # larger than the game's own size: scaled up below the caption
  nr=$(grep -c "hwc3-wayland: -> broker: resize $T1 " $L); drive "resize:1400,900" >> $O/drive.txt 2>&1
  waitfor "hwc3-wayland: -> broker: resize $T1 " 10 $((nr + 1))
  drive "move:100,50" >> $O/drive.txt 2>&1; sleep 3   # (all of it on the screen, also with KWin's title bar for the bar nav)
  dump big; shot big; bands big; read -r X7 Y7 W7 H7 < <(at $T1)
fi
# the bar nav over the scaled game (KWin 1400x900, Mutter 1270x800: as high as the window lets it), then back again
setbar() { local n=$(grep -cE "$2" $O/broker.log); config put $FX bar $1 >> $O/config-bar.txt 2>&1
  for i in $(seq 100); do [ $(grep -cE "$2" $O/broker.log) -gt $n ] && break; sleep 0.1; done; sleep 3; }
setbar nav "window bar: task $T1 \(bar nav, decoration [a-z]+\): .*navigation bar [0-9]+ px"
dump nav; shot nav; bands nav; read -r XN YN WN HN < <(at $T1)
setbar back "window bar: task $T1 \(bar back, decoration [a-z]+\): caption [0-9]+ px with Back"
if [ $C = mutter ]; then   # smaller than the game's own size: Alt+F8, the right edge 300 px to the left (the height follows)
  nr=$(grep -c "hwc3-wayland: -> broker: resize $T1 " $L)
  { combo 56 66; key 106; for i in $(seq 30); do key 105; done; key 28; } > /dev/null 2>&1
  waitfor "hwc3-wayland: -> broker: resize $T1 " 10 $((nr + 1)); sleep 3
  dump small; shot small; bands small; read -r X9 Y9 W9 H9 < <(at $T1)
fi
# dragged upright: its right edge to the left, 40 px narrower than high without the ratio (KWin asks for sizes upright, Mutter
# for the window's height as it is now): the window stays across
read -r _ _ WB HB < <(at $T1); DX=$(( ${WB:-0} - ${HB:-0} + 40 ))
shot pre; bands pre; read -r PL PT PR PB < <(pic pre); na=$(grep -cE "hwc3-wayland: task $T1: [0-9]+x[0-9]+ asked" $L)
if [ $C = kwin ]; then drive "edge:-$DX,40,25" >> $O/drive.txt 2>&1
elif [ -n "$PB" ]; then mdrag $((PR + 5)) $(((PT + PB) / 2)) -$DX 0 > /dev/null 2>&1; fi
sleep 3; dump port; shot port; bands port; read -r XU YU WU HU < <(at $T1)
UP=$(grep -oE "hwc3-wayland: task $T1: [0-9]+x[0-9]+ asked, [0-9]+x[0-9]+" $L | tail -n +$((na + 1)) | awk '{split($4, a, "x"); if (a[1] < a[2]) n++} END {print n + 0}')
grep -oE "hwc3-wayland: task $T1: [0-9]+x[0-9]+ asked, [0-9]+x[0-9]+ .*" $L | tail -n +$((na + 1)) > $O/aspect-port.txt
read -r _ _ WL HL < <(at $T1)   # the size it has last
# its place on the desktop before it closes (the session of the desktop keeps it under KDE)
[ $C = kwin ] && drive "move:120,60" "geo:" > $O/geo-1.txt 2>&1   # (a new place: after the drag at 100,50)
# 4. closed on the desktop: its process ends (itself, as Unity's), no crash told; started again: after fullscreen the first size
NE=$(grep -c "ST ended $FX" $L)
if [ $C = kwin ]; then drive "close:=>FIX game destroy" >> $O/drive.txt 2>&1; else combo 56 62 > /dev/null 2>&1; fi
waitfor "hwc3-wayland: -> broker: gone $T1" 10; sleep 4
CLOSE_ENDED=$(( $(grep -c "ST ended $FX" $L) - NE ))
config get $FX > $O/config-1.txt 2>&1
NL=$(wc -l < $L); sh activity start-activity -W -n $FX/.Game > $O/start-2.txt 2>&1
T2=$(newtask $NL); waitfor "hwc3-wayland: -> broker: shown $T2( |\$)" 30; waitfor "FIX +: game view [0-9]+x[0-9]+ task $T2" 10; sleep 2
read -r X4 Y4 W4 H4 < <(at $T2); dump again; shot again
GV2=$(grep -oE "game view [0-9]+x[0-9]+ task $T2" $L | tail -1 | cut -d' ' -f3)   # (before it is maximized)
[ $C = kwin ] && drive "geo:" > $O/geo-2.txt 2>&1
# maximized (the desktop's size, KWin scripting, Mutter Alt+F10): the game scaled into it with a band beside it
nm=$(grep -cE "hwc3-wayland: -> broker: state $T2 maximized" $L)
if [ $C = kwin ]; then drive "maximize:1" >> $O/drive.txt 2>&1; else combo 56 68 > /dev/null 2>&1; fi
waitfor "hwc3-wayland: -> broker: state $T2 maximized" 10 $((nm + 1)); sleep 3
dump max; shot max; bands max; read -r XM YM WM HM < <(at $T2)
# 5. phone mode (portrait, a phone's size and density), then the tablet mode (each a new window: the one before closed)
gone() { sh ahl.desktop_tasks request $1 close > /dev/null 2>&1; waitfor "hwc3-wayland: -> broker: gone $1( |\$)" 10; sleep 2; }
gone $T2; config put $FX window phone > $O/config-phone.txt 2>&1; sleep 1
NL=$(wc -l < $L); sh activity start-activity -W -n $FX/.Video > $O/start-3.txt 2>&1   # (a resizable activity: a phone's screen)
T3=$(newtask $NL); [ -n "$T3" ] && waitfor "hwc3-wayland: -> broker: shown $T3( |\$)" 30; sleep 2
read -r X5 Y5 W5 H5 < <(at ${T3:-$T2}); shot phone 3a8fc0
grep -oE "video create task .*" $L | tail -1 > $O/phone-config.txt
[ -n "$T3" ] && gone $T3; config put $FX window tablet > $O/config-tablet.txt 2>&1; sleep 1
NL=$(wc -l < $L); sh activity start-activity -W -n $FX/.Video > $O/start-4.txt 2>&1
T4=$(newtask $NL); [ -n "$T4" ] && waitfor "hwc3-wayland: -> broker: shown $T4( |\$)" 30; sleep 2
read -r X6 Y6 W6 H6 < <(at ${T4:-$T2}); shot tablet 3a8fc0
grep -oE "video create task .*" $L | tail -1 > $O/tablet-config.txt
config put $FX window > /dev/null 2>&1; [ -n "$T4" ] && gone $T4
# 6. picture-in-picture: the video activity asks for it; a small window above the game's
NL=$(wc -l < $L); sh activity start-activity -W -n $FX/.Video --ez pip true > $O/start-pip.txt 2>&1
waitfor "FIX +: video pip true" 20; sleep 3; dump pip; shot pip 3a8fc0
TP=$(grep -oE "video create task [0-9]+" $L | tail -1 | awk '{print $4}')
read -r PX PY PW PH < <(at ${TP:-0})
[ $C = kwin ] && { drive "app:$FX" "geo:" > $O/geo-pip.txt 2>&1; }
read -r QX QY QW QH < <(area pip)
grep -E "FIX +: (video|pip)|hwc3-wayland: task $TP|desktop tasks: task $TP|picture-in-picture" $L $O/broker.log | cut -c1-240 > $O/pip.txt
# the controls: a click shows them (WindowBar); the app's action (the row at the bottom); the full window (the middle)
NA=$(grep -cE "FIX +: pip action" $L)
if [ -n "$QH" ]; then
  click $((QX + QW / 2)) $((QY + QH / 2)); sleep 0.3
  click $((QX + QW / 2)) $((QY + QH - 12)); waitfor "FIX +: pip action" 5 $((NA + 1)); shot pipmenu 3a8fc0
  # the middle: the full window's button while the controls are shown (they go after 3.5 s, as WMShell's: shown again first)
  # (the task's middle: the app's picture is below its own action bar, the window's bottom is the picture's)
  my=$((QY + QH - PH / 2))
  ns=$(grep -c 'picture-in-picture controls shown' $O/broker.log); click $((QX + QW / 2)) $my; sleep 0.5
  [ $(grep -c 'picture-in-picture controls shown' $O/broker.log) -gt $ns ] && click $((QX + QW / 2)) $my
  waitfor "FIX +: video pip false" 10
fi > /dev/null 2>&1
sleep 2; read -r EX EY EW EH < <(at ${TP:-0})
grep -E "picture-in-picture (controls|action|back)|FIX +: (pip|video pip)" $L $O/broker.log | cut -c1-240 >> $O/pip.txt
# 7. crashes: an exception the app does not catch and SIGSEGV are told; the end the app makes itself (quit) is not
NE=$(grep -c "ST ended $FX" $L)
sh activity broadcast -n $FX/.Cmd --es cmd crash > /dev/null 2>&1; waitfor "ST ended $FX" 20 $((NE + 1)); sleep 2
NL=$(wc -l < $L); sh activity start-activity -W -n $FX/.Game > /dev/null 2>&1; waitfor "FIX +: game resume" 20 $(( $(grep -c "FIX +: game resume" $L) )); sleep 2
NE2=$(grep -c "ST ended $FX" $L)
sh activity broadcast -n $FX/.Cmd --es cmd native > /dev/null 2>&1; waitfor "ST ended $FX" 20 $((NE2 + 1)); sleep 2
sh activity start-activity -W -n $FX/.Game > /dev/null 2>&1; sleep 3
NE3=$(grep -c "ST ended $FX" $L)
sh activity broadcast -n $FX/.Cmd --es cmd quit > /dev/null 2>&1; sleep 5
grep -E "ST ended $FX|AppEnds|process $FX pid" $L $O/broker.log | cut -c1-240 > $O/ends.txt
# 8. four large windows of hello (1100x700) fill Android's display, over each other there: (500,300), (500,0), (0,300), the
# last (0,0) active; on the desktop (KWin) a cascade (120, 60 apart), each caption seen. A fifth hello (300x200 dp) started by the shell (no
# token: not activated, the active task stays in front of it): no free place, behind the active task, its window at once;
# the covered inactive windows keep their captions (their layers; the third's caption all under the fourth on the display)
config put $P size 300x200 >> $O/config-bar.txt 2>&1
htask() { local n=$(wc -l < $L) v; sh activity start-activity -f 0x18000000 -n $P/.Main > /dev/null 2>&1
  for i in $(seq 300); do v=$(tail -n +$((n + 1)) $L | grep -oE "hwc3-wayland: task [0-9]+: app $P " | head -1 | awk '{print $3}' | tr -d :); [ -n "$v" ] && break; sleep 0.1; done; echo $v; }
HS=(); k=0
for xy in 500,300 500,0 0,300 0,0; do
  t=$(htask); HS+=($t); waitfor "hwc3-wayland: -> broker: shown $t( |\$)" 20
  sh activity task resize $t ${xy%,*} ${xy#*,} $((${xy%,*} + 1100)) $((${xy#*,} + 700)) > /dev/null 2>&1
  waitfor "hwc3-wayland: task $t at $xy 1100x700" 10
  [ $C = kwin ] && hdrive "move:$((k * 120)),$((k * 60))" >> $O/drive.txt 2>&1; k=$((k + 1))
done
[ $C = kwin ] && hdrive minimize:0 >> $O/drive.txt 2>&1   # the fourth activated (Mutter: the newest window has the focus)
waitfor "keyboard focus on task ${HS[3]}\$" 10
# Mutter: strict gives a window without a token no focus (as KWin's Medium, kwinrc), in the session's own configuration
[ $C = mutter ] && printf "[org/gnome/desktop/wm/preferences]\nfocus-new-windows='strict'\n" > $XDG_CONFIG_HOME/glib-2.0/settings/keyfile; sleep 2
NS5=$(wc -l < $L); NB5=$(wc -l < $O/broker.log); t0=$(date +%s%N)
TF5=$(htask); waitfor "hwc3-wayland: -> broker: shown $TF5( |\$)" 20; t1=$(date +%s%N)
[ $C = kwin ] && hdrive "move:0,770" >> $O/drive.txt 2>&1   # (on the desktop where it is seen)
sleep 2; shot five 2a7f62
read -r X8 Y8 W8 H8 < <(at $TF5); FF5=$(tail -n +$((NS5 + 1)) $L | grep -c "keyboard focus on task $TF5\$")   # (before the windows close)
SUBS=$(for t in ${HS[@]}; do echo "$t:$(grep -oE "hwc3-wayland: task $t: [0-9]+ subsurfaces" $L | tail -1 | awk '{print $4}')"; done | tr '\n' ' ')
if [ $C = kwin ]; then   # the third window's caption on the desktop (the cascade: its left, top 240, 120): not empty
  python3 -I - $O/shot-five.png 240 120 > $O/caption-3.txt 2>&1 <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB"); x, y = int(sys.argv[2]), int(sys.argv[3])
print("colours", len(set(im.getpixel((x + i, y + j)) for i in range(4, 1000, 2) for j in range(6, 40, 2))))
PY
fi
for t in ${HS[@]} $TF5; do sh ahl.desktop_tasks request $t close > /dev/null 2>&1; done; sleep 2

# 9. the shape of a window (owner's decisions 21.12.2026): the manifest's aspect ratios hold; the first window of a game has the
# screen's ratio in its orientation, then keeps it; an old size of the other orientation is turned; a resizable app of a fixed
# orientation keeps it; a fullscreen window ends what was remembered; no step of the window between its own size and a scaled one
CAP9=$(grep -oE "window bar: task $T1 \(bar back, decoration [a-z]+\): caption [0-9]+ px" $O/broker.log | tail -1 | grep -oE '[0-9]+ px' | cut -d' ' -f1)
begin() {   # ACTIVITY TAG: starts it, its task in $ST, its window (X Y W H) in $SX $SY $SW $SH, a screenshot shot-TAG.png
  config put $FX session > /dev/null 2>&1   # (KWin keeps the window's place and size of the app's session: not here)
  local n=$(wc -l < $L); sh activity start-activity -W -n $FX/.$1 > $O/start-$2.txt 2>&1
  ST=$(newtask $n); [ -n "$ST" ] && waitfor "hwc3-wayland: -> broker: shown $ST( |\$)" 30; [ $1 = Upright ] || grown $ST; sleep 2
  read -r SX SY SW SH < <(at ${ST:-0}); shot $2; bands $2; }
arat() { awk -v w="$1" -v h="$2" -v c="${CAP9:-0}" 'BEGIN {if (w > 0 && h > c) printf "%.3f", w / (h - c)}'; }   # the app's area: below the caption
# a drag of the window's corner by DX,DY: KWin sets the client area ($1 x $2), Mutter drags the picture's corner
wdrag() {
  if [ $C = kwin ]; then drive "resize:$1,$2" > /dev/null 2>&1
  else local PL PT PR PB; read -r PL PT PR PB < <(pic $3); [ -n "$PB" ] && mdrag $((PR + 5)) $((PB + 5)) $4 $5 > /dev/null 2>&1; fi
  sleep 2; read -r _ _ SW SH < <(at $ST); }
config put $FX size > /dev/null 2>&1; config put $FX fullscreen > /dev/null 2>&1
NR9=$(grep -c "hwc3-wayland: -> broker: resize" $L)
begin Tall tall; TW=$SW TH=$SH; gone $ST
config put $FX size 900x560 > /dev/null 2>&1   # (an old size of the other format)
begin Tall tallold; OW=$SW OH=$SH; gone $ST; config put $FX size > /dev/null 2>&1
begin Narrow narrow; NW1=$SW NH1=$SH; wdrag 1500 700 narrow 300 -200; shot narrowwide; NW2=$SW NH2=$SH; gone $ST
begin Upright upright; UW1=$SW UH1=$SH; wdrag 1000 500 upright 500 -100; shot uprightwide; UW2=$SW UH2=$SH; gone $ST
# a size remembered with another ratio (an older version's): kept while it is dragged and when it is started again
config put $FX size 800x800 > /dev/null 2>&1
begin Game square; QW1=$SW QH1=$SH; wdrag 600 900 square 150 100; shot squaredrag; QW2=$SW QH2=$SH; gone $ST
begin Game square2; QW3=$SW QH3=$SH; dump square2; GVQ=$(grep -oE "game view [0-9]+x[0-9]+ task $ST" $L | tail -1 | cut -d' ' -f3)
# fullscreen: the remembered size is gone, the next window has the screen's ratio again
click $((SX + SW / 2)) $((SY + SH / 2)) > /dev/null 2>&1
nf=$(grep -c "hwc3-wayland: -> broker: state $ST .*fullscreen" $L); key 87 > /dev/null 2>&1
waitfor "hwc3-wayland: -> broker: state $ST .*fullscreen" 10 $((nf + 1)); sleep 2; key 87 > /dev/null 2>&1; sleep 2; gone $ST
config get $FX > $O/config-9.txt 2>&1
begin Game screen; RW=$SW RH=$SH
# no step between its own size and a scaled one: larger, then smaller again, in steps (the sizes the window answers)
NR9=$(grep -c "hwc3-wayland: -> broker: resize $ST " $L); echo "$SW $SH" > $O/steps.txt
if [ $C = kwin ]; then
  for k in 1 2 3 4 5 6 7 8; do drive "resize:$((RW + 15 * k)),$((RH + 10 * k))" > /dev/null 2>&1; done
  for k in 1 2 3 4 5 6 7 8; do drive "resize:$((RW + 120 - 15 * k)),$((RH + 80 - 10 * k))" > /dev/null 2>&1; done
  for k in 1 2 3 4 5 6 7 8; do drive "resize:$((RW - 15 * k)),$((RH - 10 * k))" > /dev/null 2>&1; done
else
  read -r PL PT PR PB < <(pic screen)
  [ -n "$PB" ] && { mdrag $((PR + 5)) $((PB + 5)) 120 80; read -r PL PT PR PB < <(pic screen); mdrag $((PR + 5)) $((PB + 5)) -240 -160; } > /dev/null 2>&1
fi
sleep 2; shot steps
grep -E "hwc3-wayland: -> broker: resize $ST " $L | awk '{print $(NF-1), $NF}' >> $O/steps.txt
gone $ST
fi

# 10. the start: the app is made at the size its task has, with no remembered size (R68: a race between the desktop's placing of
# the new task and the activity's first visibility made the game with the screen's size, scaled into its window afterwards).
# Each start: the app's own size (its "game create" configuration) is the size the window was given (the broker's line)
gone() { sh ahl.desktop_tasks request $1 close > /dev/null 2>&1; waitfor "hwc3-wayland: -> broker: gone $1( |\$)" 10; sleep 1; }
: > $O/starts.txt; config put $FX size > /dev/null 2>&1; config put $FX fullscreen > /dev/null 2>&1
for k in $(seq ${AHL_START_REPEAT:-5}); do
  config put $FX session > /dev/null 2>&1; n=$(wc -l < $L); sh activity start-activity -W -n $FX/.Game > $O/start-r$k.txt 2>&1
  st=$(newtask $n); [ -n "$st" ] && waitfor "FIX +: game create task $st config" 20
  want=$(grep -oE "desktop tasks: task $st .*(launched maximized: a window of the desktop|placed:) .*" $O/broker.log | head -1 | grep -oE '\[[0-9]+,[0-9]+\]\[[0-9]+,[0-9]+\]' | tail -1 | awk -F'[][,]+' '{print $4 - $2 "x" $5 - $3}')
  have=$(grep -oE "game create task $st config [0-9]+x[0-9]+" $L | tail -1 | awk '{print $6}')
  echo "$k task $st window ${want:-?} app ${have:-?}" >> $O/starts.txt
  [ -n "$st" ] && gone $st
done
# 11. a resizable app's window with a remembered size (larger than the one WindowManager gives a new freeform task, 412x732) is
# made at that size from the start: the desktop places it by that size, within the screen (it was placed by the first size and
# grew out of the screen)
config put $P size 1100x800 > /dev/null 2>&1
n=$(wc -l < $L); RS=$(htask); waitfor "hwc3-wayland: -> broker: shown $RS( |\$)" 20; sleep 1
RT=$(tail -n +$((n + 1)) $L | grep -oE "hwc3-wayland: task $RS: xdg_toplevel .* for [0-9]+,[0-9]+ [0-9]+x[0-9]+" | head -1 | grep -oE '[0-9]+x[0-9]+' | tail -1)
RG=; [ $C = kwin ] && RG=$(hdrive geo 2> /dev/null | grep '^GEO' | tail -1)
echo "${RT:-?}|$RG" > $O/remembered.txt   # (the steps run in a shell of their own: the checks read it)
gone $RS
touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done
[ $C = mutter ] && { exec 7>&-; wait $MSP 2>/dev/null; kill $WPP $PWP 2>/dev/null; wait $WPP $PWP 2>/dev/null; }
kill $KP 2>/dev/null; wait $KP 2>/dev/null
grep -E 'hwc3-wayland|FIX|desktop tasks|ST ended' $L $O/broker.log | cut -c1-240 > $O/windowmode.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
near() { awk -v a="$1" -v b="$2" -v t="${3:-0.05}" 'BEGIN {exit !(a != "" && b != "" && b > 0 && (a / b - 1) ^ 2 <= t * t)}'; }
rat() { awk -v a="$1" -v b="$2" -v t="${3:-0.03}" 'BEGIN {exit !(a != "" && (a - b) ^ 2 <= t * t)}'; }
chk "each of ${AHL_START_REPEAT:-5} starts of the game is made at the size its window was given, none scaled afterwards ($(awk '$5 != $7 {n++} END {print n + 0}' $O/starts.txt) differ)" "[ -s $O/starts.txt ] && awk '\$5 == \"?\" || \$5 != \$7 {exit 1}' $O/starts.txt"
[ -n "$AHL_START_ONLY" ] && { mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; cat $O/summary.txt; exit $ok; }
echo "compositor $C; game $X1,$Y1 ${W1}x$H1 (picture ${AW}x$AH) -> resized ${W2}x$H2 (picture ${AW2}x$AH2); fullscreen ${FW}x$FH, back ${W3}x$H3; again ${W4}x$H4; phone ${W5}x$H5, tablet ${W6}x$H6; pip ${PW}x$PH (picture ${QW}x$QH)" >> $O/summary.txt
chk "the game (not resizable, landscape) is a freeform window of the desktop, not the whole display" "grep -qE '#$T1 .*mode=freeform' $O/activities-one.txt && [ -n '$W1' ] && [ '$W1' -lt 1600 ] && [ '$W1' -gt '$H1' ]"
chk "resized by the desktop: the task takes the size, the app keeps its own (size compatibility: scaled)" "[ -n '$W2' ] && [ '$W2' != '$W1' ] && grep -qE 'mSizeCompatScale=[0-9.]+ mSizeCompatBounds' $O/activities-two.txt"
GV1=$(grep -oE "game create task $T1 config [0-9]+x[0-9]+ dp" $L | head -1 | awk '{print $6}'); GVW=${GV1%x*} GVH=${GV1#*x}   # its own size (160 dpi)
CAP=$(grep -oE "window bar: task $T1 \(bar back, decoration [a-z]+\): caption [0-9]+ px" $O/broker.log | tail -1 | grep -oE '[0-9]+ px' | cut -d' ' -f1)
INV=$(awk -v w=$W2 -v h=$H2 -v gw=$GVW -v gh=$GVH -v c=${CAP:-0} 'BEGIN {s = w / gw; if ((h - c) / gh < s) s = (h - c) / gh; if (gw > 0 && s > 0) printf "%d %d", 1000 / s, gw * s}')   # 1/scale in 1000ths, the picture's width: the app scaled into the task below the caption
chk "... scaled, its configuration kept (no onConfigurationChanged: $NC2), the picture at its scale into the window below the caption (${AW2} px wide of ${INV#* })" "[ '$NC2' = 0 ] && [ -n '$AW2' ] && [ \$(( ${INV#* } - AW2 )) -le 8 ] && [ \$(( ${INV#* } - AW2 )) -ge -8 ]"
read -r _ _ ax ay _ _ _ _ ax2 ay2 _ <<< "$(head -2 $O/touches.txt | tr '\n' ' ')"
read -r _ sx sy sx2 sy2 <<< "$(sed -n 3p $O/touches.txt)"
chk "... a click lands where the app drew it, the window's scale in both axes ($(head -2 $O/touches.txt | tr '\n' ' '), $(sed -n 3p $O/touches.txt))" "[ -n '$ay2' ] && near \$(( (ax - ax2) * 1000 / (sx - sx2) )) ${INV% *} 0.04 && near \$(( (ay - ay2) * 1000 / (sy - sy2) )) ${INV% *} 0.04"
chk "F11 in the window: fullscreen (${FW}x$FH), F11 again: the window as before (${W3}x$H3)" "[ '$FW' = 1600 ] && [ '$FH' = 1000 ] && [ '$W3' = '$W2' ] && [ '$H3' = '$H2' ]"
[ $C = kwin ] && chk "the desktop's fullscreen (its window menu): the task fills the screen (${KFW}x$KFH)" "[ '$KFW' = 1600 ] && [ '$KFH' = 1000 ]"
chk "closing the window ends the game (its process ends itself): no crash told" "[ '$CLOSE_ENDED' = 0 ] && grep -qE 'FIX +: game destroy' $L"
# the scaled game between the bars: its bands at the top and the bottom seen whole (120 of its px x the scale); from the one
# to the other the app's scaled bounds (none of it covered or cut off, no band of insets within it); right below the caption
# (the rows above the picture the caption's: its height, not black); FULL: as high as the window between the bars lets it
fit() {   # NAME CAP NAV H FULL [W]: the values; status 0 if all hold (W: the picture as wide as the window, no band beside it)
  local s t b tb bb ab ac tg bg l r
  read -r s t b < <(grep -oE 'mSizeCompatScale=[0-9.]+ mSizeCompatBounds=Rect\(-?[0-9]+, -?[0-9]+ - -?[0-9]+, -?[0-9]+\)' $O/activities-$1.txt | head -1 \
    | sed -E 's/mSizeCompatScale=([0-9.]+) mSizeCompatBounds=Rect\(-?[0-9]+, (-?[0-9]+) - -?[0-9]+, (-?[0-9]+)\)/\1 \2 \3/')
  read -r _ _ tb bb ab ac < <(grep '^edges' $O/areas-$1-2f65d4.txt); read -r _ _ tg bg _ _ < <(grep '^edges' $O/areas-$1-2fd465.txt)
  read -r _ _ l r < <(grep '^hedges' $O/areas-$1-2fd465.txt)
  awk -v s="$s" -v t="$t" -v b="$b" -v tb="$tb" -v bb="$bb" -v ab="$ab" -v ac="$ac" -v tg="$tg" -v bg="$bg" -v cap=$2 -v nav=$3 -v h=$4 -v full=$5 -v w="$6" -v l="$l" -v r="$r" '
    function off(a, e) { return a - e > 2 || e - a > 2 }
    BEGIN { if (s == "" || bg == "" || tb == "") { print "scale " s ", bands " tb " " tg; exit 1 }
      band = 120 * s; pic = bg - tb + 1; f = off(bb - tb + 1, band) || off(bg - tg + 1, band) || off(pic, b - t)
      m = sprintf("scale %s: bands %d and %d px of %.0f, the picture %d px of the app'"'"'s %d", s, bb - tb + 1, bg - tg + 1, band, pic, b - t)
      if (full) { m = m sprintf(" (the window between the bars %d)", h - cap - nav); f = f || off(b - t, h - cap - nav) }
      if (cap > 0) { m = m sprintf(", above it %d px of #%s (the caption %d)", ab, ac, cap); f = f || off(ab, cap) || ac ~ /^0[0-9a-f]0[0-9a-f]0[0-9a-f]$/ }
      if (w != "") { m = m sprintf(", %d px wide of the window'"'"'s %d", r - l + 1, w); f = f || r == "" || off(r - l + 1, w) }
      print m; exit f }'; }
if [ $C = kwin ]; then FS=$(fit two ${CAP:-0} 0 $H2 1 $W2); RS=$?; FG=$(fit big ${CAP:-0} 0 $H7 1 $W7); RG=$?; SS=${W2}x$H2 SG=${W7}x$H7
else FS=$(fit small ${CAP:-0} 0 $H9 1 $W9); RS=$?; FG=$(fit two ${CAP:-0} 0 $H2 1 $W2); RG=$?; SS=${W9}x$H9 SG=${W2}x$H2; fi
NLN=$(grep -oE "window bar: task $T1 \(bar nav, decoration [a-z]+\): .*navigation bar [0-9]+ px" $O/broker.log | tail -1)
NAVH=$(grep -oE 'navigation bar [0-9]+' <<< "$NLN" | grep -oE '[0-9]+'); CAPN=$(grep -oE 'caption [0-9]+' <<< "$NLN" | grep -oE '[0-9]+')
FN=$(fit nav ${CAPN:-0} ${NAVH:-0} ${HN:-0} 1 ${WN:-0}); RN=$?
FU=$(fit port ${CAP:-0} 0 ${HU:-0} 1 ${WU:-0}); RU=$?; FM=$(fit max ${CAP:-0} 0 ${HM:-0} 0); RM=$?
read -r _ _ ML MR < <(grep '^hedges' $O/areas-max-2fd465.txt)
chk "scaled, the game lies between the world's bars: the task's app bounds without them, not their insets ($(grep -oE "window bar: task $T1: the app scaled between the bars, app bounds \[[0-9,]+\]\[[0-9,]+\]" $O/broker.log | head -1 | grep -oE '\[.*'))" "[ -n '$CAP' ] && grep -q 'window bar: task $T1: the app scaled between the bars, app bounds' $O/broker.log"
chk "... smaller ($SS, the game's aspect ratio): right below the caption, whole, as wide and high as the window ($FS; the app's own ${GVW}x$GVH)" "[ '$RS' = 0 ]"
chk "... larger ($SG, the game's aspect ratio): from the caption to the window's bottom, as wide as the window, whole ($FG)" "[ '$RG' = 0 ] && grep -qE 'mSizeCompatScale=1\.[0-9]+ mSizeCompatBounds' $O/activities-$([ $C = kwin ] && echo big || echo two).txt"
chk "... the bars changed (back, nav, back) without an exception of theirs" "! grep -qE '^D window bar: (task [0-9]+: )?java\.' $O/broker.log"
chk "... the bar nav (${WN}x$HN, a navigation bar of ${NAVH:-?} px, caption ${CAPN:-0} px): the game from the caption or the window's top to the navigation bar, whole ($FN)" "[ -n '$NAVH' ] && [ '$RN' = 0 ]"
chk "dragged upright (${WB}x$HB, the right edge $DX px to the left; $UP sizes asked upright, $(head -1 $O/aspect-port.txt | cut -d' ' -f4-6) first): the window stays across at the game's aspect ratio (${WU}x$HU), the game fills it below the caption, no band ($FU)" "[ -n '$HB' ] && [ \$(( WB - DX )) -lt '$HB' ] && [ -s $O/aspect-port.txt ] && [ -n '$HU' ] && [ '$WU' -gt '$HU' ] && [ '$RU' = 0 ] && near \$(( WU * 1000 / (HU - ${CAP:-0}) )) \$(( GVW * 1000 / GVH )) 0.015"
chk "started again, maximized (${WM}x$HM, the desktop's size): the game scaled into it, below the caption, a band beside it ($FM)" "[ '$WM' = 1600 ] && [ '$HM' = 1000 ] && [ '$RM' = 0 ] && grep -qE 'mSizeCompatScale=[0-9.]+ mSizeCompatBounds' $O/activities-max.txt && [ -n '$MR' ] && [ \$(( MR - ML + 1 )) -lt \$(( WM - 16 )) ]"
chk "started again after a fullscreen window: across at the screen's ratio (KWin's session restores its size: ${W4}x$H4, $(arat $W4 $H4) below the caption)" "rat '$(arat $W4 $H4)' 1.6 0.03 && [ '$W4' -gt '$H4' ]"
chk "a remembered size is the game's own size from the start, not scaled: its view ${GVQ} is the window below the caption (${QW3}x$QH3), no size compatibility scale" "[ '$GVQ' = '${QW3}x$((QH3 - ${CAP:-0}))' ] && ! grep -qE 'mSizeCompatScale=[0-9.]+ mSizeCompatBounds' $O/activities-square2.txt"
read -r PX1 PY1 _ _ < <(geo 1); read -r PX2 PY2 _ _ < <(geo 2)
# (KWin restored it: its session and the window told restored, not a place that happens to be the centre KWin places at)
[ $C = kwin ] && chk "under KDE its place as well (xdg-session-management, restored by KWin): closed at ${PX1:-?},${PY1:-?}, again at ${PX2:-?},${PY2:-?}" "grep -qE 'hwc3-wayland: task $T2: window \"main\" of .*session of the desktop' $L && grep -q 'hwc3-wayland: task $T2: the desktop puts its window where the app.s was' $L && [ -n '$PX2' ] && [ '$PX1' = '$PX2' ] && [ '$PY1' = '$PY2' ]"
[ $C = mutter ] && chk "under GNOME no session of the desktop is asked for (Mutter restores more than the place)" "! grep -q 'session of the desktop' $L && ! grep -q 'desktop tasks: session ' $O/broker.log"
chk "phone mode: a portrait window (${W5}x$H5), the app sees a phone's screen ($(tail -1 $O/phone-config.txt))" "[ -n '$H5' ] && [ '$H5' -gt '$W5' ] && grep -qE 'sw (3[0-9][0-9]|4[0-4][0-9]) ' $O/phone-config.txt"
chk "tablet mode: a landscape window (${W6}x$H6), the app sees a tablet's screen ($(tail -1 $O/tablet-config.txt))" "[ -n '$W6' ] && [ '$W6' -gt '$H6' ] && grep -qE 'sw ([6-9][0-9][0-9]) ' $O/tablet-config.txt"
chk "picture-in-picture: the video's task is pinned, a small window of 16:9 (${PW}x$PH; picture ${QW}x$QH)" "grep -qE 'FIX +: video pip true' $L && [ -n '$PH' ] && [ '$PW' -lt 800 ] && near \$(( PW * 1000 / PH )) 1778 0.03"
[ $C = kwin ] && chk "... above the other windows (KWin: a layer surface)" "grep -q 'hwc3-wayland: task $TP: .*layer surface' $L"
chk "... a click shows Android's controls of it, the app's action runs from them" "grep -q 'picture-in-picture controls shown' $O/broker.log && grep -qE 'FIX +: pip action' $L"
chk "... back to the full window from them: the activity leaves picture-in-picture, its window large again (${EW}x$EH)" "grep -qE 'FIX +: video pip false' $L && [ -n '$EH' ] && [ \$(( EW * EH )) -gt \$(( PW * PH )) ]"
chk "an exception the app does not catch: the starter is told (a crash)" "grep -q 'ST ended $FX .*crash' $O/ends.txt"
chk "SIGSEGV: the starter is told (a native crash)" "grep -qE 'ST ended $FX .*(native|signal 11)' $O/ends.txt"
chk "the app ends itself with SIGKILL (as Unity's quit): nothing told" "[ \$(grep -c 'ST ended $FX' $L) = '$NE3' ]"
chk "four large windows over each other on Android's display (${HS[*]}); a fifth app started by the shell (task $TF5, ${W8}x$H8 at $X8,$Y8): no free place, not activated (the active task stays in front of it, all over it), its window at once ($(( (t1 - t0) / 1000000 )) ms)" "[ -n '$TF5' ] && grep -qE 'desktop tasks: task $TF5 .*no free place on the display' $O/broker.log && grep -qE 'hwc3-wayland: task $TF5: xdg_toplevel' $L && [ \$(( (t1 - t0) / 1000000 )) -lt 10000 ] && [ '$X8' -ge 0 ] && [ \$(( X8 + W8 )) -le 1100 ] && [ \$(( Y8 + H8 )) -le 700 ] && [ '$FF5' = 0 ]"
chk "... the covered inactive windows keep their captions: each task's layers, the app's and the caption's (subsurfaces $SUBS)$([ $C = kwin ] && echo "; the third's caption on the desktop: $(cat $O/caption-3.txt)")" "[ -n '${HS[3]}' ] && ! echo '$SUBS' | grep -qE ':([01])? ' && { [ $C = mutter ] || [ \$(awk '/^colours/ {print \$2}' $O/caption-3.txt) -ge 6 ]; }"
MAXSTEP=$(awk 'NR > 1 {dw = $1 - pw; dh = $2 - ph; if (dw < 0) dw = -dw; if (dh < 0) dh = -dh; if (dw > m) m = dw; if (dh > m) m = dh} {pw = $1; ph = $2} END {print m + 0}' $O/steps.txt)
chk "the first window of the game (not resizable, across) has the screen's ratio, 1.6 (${W1}x$H1: $(arat $W1 $H1) below the caption)" "rat '$(arat $W1 $H1)' 1.6 0.03"
chk "an app of only upright (not resizable) starts upright, at the screen's ratio turned (${TW}x$TH: $(arat $TW $TH))" "[ -n '$TH' ] && [ '$TW' -lt '$TH' ] && rat '$(arat $TW $TH)' 0.625 0.03"
chk "an old size of the other format (900x560 across) is turned for an upright app (${OW}x$OH)" "[ -n '$OH' ] && [ '$OW' -lt '$OH' ] && rat '$(arat $OW $OH)' 0.622 0.03"
chk "the manifest's maxAspectRatio 1.3 holds at the start (screen 1.6; ${NW1}x$NH1: $(arat $NW1 $NH1)) and when the window is made wider (${NW2}x$NH2: $(arat $NW2 $NH2))" "rat '$(arat $NW1 $NH1)' 1.3 0.03 && [ -n '$NH2' ] && awk -v r='$(arat $NW2 $NH2)' 'BEGIN {exit !(r > 0 && r <= 1.32)}'"
chk "a resizable app of only upright starts upright (${UW1}x$UH1) and stays upright when the window is made wide (${UW2}x$UH2)" "[ -n '$UH1' ] && [ '$UW1' -lt '$UH1' ] && [ -n '$UH2' ] && [ '$UW2' -lt '$UH2' ]"
chk "a remembered size keeps its ratio, 1.0 (${QW1}x$QH1: $(arat $QW1 $QH1)), dragged (${QW2}x$QH2: $(arat $QW2 $QH2)), started again (${QW3}x$QH3: $(arat $QW3 $QH3))" "rat '$(arat $QW1 $QH1)' 1.0 0.03 && rat '$(arat $QW2 $QH2)' 1.0 0.03 && rat '$(arat $QW3 $QH3)' 1.0 0.03"
chk "after a fullscreen window the next one has the screen's ratio again (${RW}x$RH: $(arat $RW $RH); the size: $(grep -E '^ *size' $O/config-9.txt | head -1))" "rat '$(arat $RW $RH)' 1.6 0.03 && ! grep -qE '^ *size=[0-9]' $O/config-9.txt"
chk "no step between its own size and a scaled one: the window follows the pointer's sizes in steps of at most 40 px (the largest: $MAXSTEP px over $(wc -l < $O/steps.txt) sizes)" "[ \$(wc -l < $O/steps.txt) -gt 8 ] && [ '$MAXSTEP' -le 40 ]"
RT=$(cut -d'|' -f1 $O/remembered.txt); RG=$(cut -d'|' -f2 $O/remembered.txt)
read -r GX GY GW GH < <(echo "$RG" | awk '{print $(NF-6), $(NF-5), $(NF-4), $(NF-3)}')
chk "a window with a remembered size (1100x800 dp) is made at it from the start (its toplevel ${RT:-?}), not at WindowManager's first size" "[ '${RT%x*}' = 1100 ] && [ '${RT#*x}' -ge 800 ]"
[ $C = kwin ] && chk "the desktop places it within the screen (client ${GW:-?}x${GH:-?} at ${GX:-?},${GY:-?} of 1600x1000)" "[ -n '$GX' ] && [ $((${GX:-0} + ${GW:-9999})) -le 1600 ] && [ $((${GY:-0} + ${GH:-9999})) -le 1000 ] && [ ${GX:-0} -ge 0 ] && [ ${GY:-0} -ge 0 ]"
chk "every process ended with the test: the world's and the compositor" "! pgrep -s $BW > /dev/null && ! kill -0 $KP 2>/dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H
cat $O/summary.txt
exit $ok

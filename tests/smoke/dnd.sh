#!/bin/bash
# Smoke test "dnd": drag and drop between the desktop and the world's windows (AHL 8.3 §7: wl_data_device; owner's decision
# 17.12.2026, B: WindowManager's external drag, frameworks-base-0036, and ahl.DesktopDrag with the Wayland bridge), in a test
# session of its own as clipboard.sh (KWin, or Mutter with AHL_TEST_COMPOSITOR=mutter). A program of the desktop (testdnd: a
# drag source and a drop target for text, as a text editor or a file manager) and the app win (its window's drag listener):
#  - text of the desktop dragged onto the app's window: the window hears DRAG_STARTED (text/plain), the drag over it, the
#    drop with the text; the drop is taken: DRAG_ENDED with result true, the desktop's program hears it finished; no pointer
#    of Android's moved for it (the drag is WindowManager's external drag: no touch of the bridge);
#  - an app's global drag (View.DRAG_FLAG_GLOBAL) that leaves its window: the desktop's drag from there, the desktop's program
#    gets its text; the app hears DRAG_ENDED (result false: Android's drag ended without a drop) and takes clicks afterwards;
#  - an app's drag within its window (no DRAG_FLAG_GLOBAL) stays Android's: nothing of it reaches the desktop;
#  - a file of the desktop (file://, text/uri-list) dragged onto the app's window: a content URI (AhlDesktopFiles' provider),
#    not readable before the app takes its DragAndDropPermissions, readable after; the same file as a FileTransfer of the
#    document portal (application/vnd.portal.filetransfer: what a file manager offers a sandboxed program), retrieved by the
#    broker (the test session's document portal);
#  - copy, not move: the desktop's program offers copy and move and asks for move first (as a file manager with Shift), the
#    world leaves it copy both ways (Android's drags have no move);
#  - links: a link of the desktop (text/uri-list, https) onto the app's window is a URI of the drop's ClipData; the app's
#    global drag of a link reaches the desktop's program as text/uri-list;
#  - the app's global drag of its own file (a content URI it grants for reading, DRAG_FLAG_GLOBAL_URI_READ) reaches the
#    desktop's program through the test session's document portal: as a FileTransfer (a sandboxed program's way) and as a
#    link of the document's place in the portal's mount (text/uri-list), the file's content read there.
# usage: dnd.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; P=io.github.jimbambuli.ahl.win
C=${AHL_TEST_COMPOSITOR:-kwin}; case $C in kwin|mutter) ;; *) echo "dnd.sh: AHL_TEST_COMPOSITOR kwin or mutter" >&2; exit 2;; esac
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
  KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 kwin_wayland --virtual --no-lockscreen --socket ahlwin --width 1600 --height 1400 > $O/kwin.log 2>&1 & KP=$!
else
  MUTTER_DEBUG=focus GSETTINGS_BACKEND=keyfile mutter --headless --wayland --no-x11 --wayland-display ahlwin --virtual-monitor 1600x1400@60 > $O/kwin.log 2>&1 & KP=$!
fi
for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahlwin ] && break; sleep 0.2; done
export WAYLAND_DISPLAY=ahlwin
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind-try /dev/udmabuf /dev/udmabuf --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H
  --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk)   # as window.sh
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
# the test session's bus in the world's sandbox (its own /tmp): the broker asks the document portal there (as windowback.sh)
BUSP=$(sed -n 's/^unix:path=\([^,]*\).*/\1/p' <<< "$DBUS_SESSION_BUS_ADDRESS"); [ -S "$BUSP" ] && SB+=(--bind $BUSP $BUSP)
setsid nice -n 19 "${SB[@]}" bash -c 'bash /app/ahl/broker/device-world.sh & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > '$O'/logcat.txt 2>&1 &
  for i in $(seq '$(( ${AHL_PART_LIMIT:-180} * 10 ))'); do [ -e '$O'/done ] && break; kill -0 $w || break; sleep 0.1; done
  kill $w; wait $w' > $O/broker.log 2>&1 & BW=$!
for i in $(seq 1200); do grep -q 'broker: serving /' $O/broker.log && break; kill -0 $BW 2>/dev/null || break; sleep 0.1; done
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
sh() { timeout 120 bash $B/box.sh am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS
shell() { timeout 120 bash $B/box.sh am cmd "$@"; }    # the shell's own commands (config, start)
L=$O/logcat.txt; D=$O/testdnd.log
waitfor() { for i in $(seq $(( $2 * 10 ))); do [ $(grep -cE "$1" $L) -ge ${3:-1} ] && return 0; sleep 0.1; done; return 1; }
bwait() { for i in $(seq $(( $2 * 10 ))); do [ $(grep -cE "$1" $O/broker.log) -ge ${3:-1} ] && return 0; sleep 0.1; done; return 1; }
dwait() { for i in $(seq $(( $2 * 10 ))); do [ $(grep -cE "$1" $D) -ge ${3:-1} ] && return 0; sleep 0.1; done; return 1; }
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
# STEPS... of the pointer and the keyboard (abs X Y, btn CODE 1|0, key CODE 1|0, sleep MS; screenshot pixels = logical, scale 1)
input() { if [ $C = kwin ]; then $F "$@"; else local a=(); while [ $# -gt 0 ]; do case $1 in abs|btn|key) a+=("$1 $2 $3"); shift 3;; sleep) a+=("sleep $2"); shift 2;; esac; done; seat "${a[@]}"; fi; }
shot() { if [ $C = kwin ]; then spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; else seat "shot $O/shot-$1.png"; fi; }
area() { python3 -I $B/windowshot.py $O/shot-$1.png $2 > $O/areas-$1-$2.txt 2>&1   # SHOT RRGGBB: the largest area of that colour, X Y W H
  awk '$1 == "area" && $4 * $5 > m {m = $4 * $5; a = $2 " " $3 " " $4 " " $5} END {if (m) print a}' $O/areas-$1-$2.txt; }
click() { input abs $1 $2 sleep 80 btn 272 1 sleep 60 btn 272 0 sleep 300; }
middle() { read -r x y w h < <(area $1 $2); [ -n "$h" ] && click $((x + w / 2)) $((y + h / 2)); }   # SHOT RRGGBB: a click in that colour's middle
combo() { input key 29 1 sleep 40 key $1 1 sleep 40 key $1 0 sleep 40 key 29 0 sleep 300; }   # Ctrl+KEY (evdev codes)
type() { for k in "$@"; do input key $k 1 sleep 40 key $k 0 sleep 60; done; }
for a in win; do sh package install -S $(stat -c %s $B/$a.apk) < $B/$a.apk >> $O/install.txt 2>&1; done
shell start $P > $O/start.txt 2>&1
waitfor 'WINT resume Main' 60 && waitfor "hwc3-wayland: task [0-9]+: app $P " 20
T1=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | head -1 | awk '{print $3}' | tr -d :)
waitfor "hwc3-wayland: -> broker: shown $T1( |\$)" 20; sleep 2
# the desktop's program (#7f3f1f): the compositors place it over the app's middle; a drag on its right part moves it 600 px
# to the left, beside the app's window
desk() { local n=$1; shift; "$@" > /dev/null 2>> $D & DP=$!; dwait 'testdnd .* shown' 10 $n; sleep 1; shot d$n
  read -r x y w h < <(area d$n 7f3f1f)
  if [ -n "$h" ]; then a=(abs $((x + 80)) $((y + h / 2)) sleep 80 btn 272 1 sleep 60); for i in $(seq 30); do a+=(abs $((x + 80 - 20 * i)) $((y + h / 2)) sleep 16); done
    input "${a[@]}" btn 272 0 sleep 300; fi; sleep 1; }
: > $D; desk 1 $T/own/bin/testdnd --move dropped-text-R6c
shot one; read -r XD YD WD HD < <(area one 7f3f1f); read -r XW YW WW HW < <(area one 3366cc)
# (an external drag moves no pointer of Android's: the bridge's touches before and after)
TB=$(grep -c 'hwc3-wayland: pointer button' $L)
# STEPS from X0,Y0 to X1,Y1 with the left button held (N steps of 16 ms), released there after a pause
drag() { local a=(abs $1 $2 sleep 80 btn 272 1 sleep 80) i n=${5:-40}; for i in $(seq $n); do a+=(abs $(( $1 + ($3 - $1) * i / n )) $(( $2 + ($4 - $2) * i / n )) sleep 16); done
  input "${a[@]}" sleep 400 btn 272 0 sleep 400; }
# 1. text of the desktop onto the app's window (below its blocks, its ground)
X1=$((XW + WW / 2)); Y1=$((YW + HW * 3 / 4))
[ -n "$HD" ] && [ -n "$HW" ] && drag $((XD + 20)) $((YD + HD / 2)) $X1 $Y1
waitfor 'WINT drag ended Main result' 10; dwait 'testdnd .* (finished|cancelled)' 5
TA=$(grep -c 'hwc3-wayland: pointer button' $L)
# 2. the app's global drag (its block "fling", #cc3366) out of its window onto the desktop's program
shot two; read -r XF YF WF HF < <(area two cc3366); read -r XD YD WD HD < <(area two 7f3f1f)
NE=$(grep -c 'WINT drag ended Main result' $L)
if [ -n "$HF" ] && [ -n "$HD" ]; then
  a=(abs $((XF + 8)) $((YF + HF / 2)) sleep 80 btn 272 1 sleep 80); for i in 1 2 3 4; do a+=(abs $((XF + 8 + 3 * i)) $((YF + HF / 2)) sleep 30); done
  a+=(sleep 400); for i in $(seq 40); do a+=(abs $(( XF + 20 + (XD + 30 - XF - 20) * i / 40 )) $(( YF + HF / 2 + (YD + HD / 2 - YF - HF / 2) * i / 40 )) sleep 16); done
  # (held over the desktop's program: the drag's icon, the app's shadow of its block as Android showed it when the drag left
  # the window, is on the screen there once the bridge attached it)
  # the block's colour #cc3366 on the desktop's program (#7f3f1f), also at the alpha of Android's drag shadow (Mutter: its
  # screen cast has the pointer's layer; KWin's screenshot of a virtual session has neither the pointer nor the drag icon,
  # spectacle -p included: there the bridge's and the broker's lines only)
  input "${a[@]}" sleep 400
  waitfor "hwc3-wayland: an app's drag that went to the desktop: its shadow [0-9]+x[0-9]+ its drag icon" 10
  for i in $(seq 30); do   # until the compositor shows the icon (Mutter: its screen cast)
    shot held; python3 -I -c 'import sys; from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB"); x0, y0, w, h = map(int, sys.argv[2:6]); px = im.load()
print("icon pixels", sum(1 for x in range(x0, x0 + w) for y in range(y0, y0 + h) if px[x, y][0] > 150 and px[x, y][1] < 90 and px[x, y][2] > 60))' \
      $O/shot-held.png $XD $YD $WD $HD > $O/icon.txt 2>&1
    [ $C = kwin ] || [ "$(awk '{print $3}' $O/icon.txt)" -ge 200 ] 2>/dev/null && break; sleep 0.2; done
  input btn 272 0 sleep 400
fi
dwait 'testdnd .* received flung-R6c|testdnd .* received flung-W10' 5; waitfor 'WINT drag ended Main result' 10 $((NE + 1))
# ... it takes clicks afterwards (its block "icon", #996633: the task's icon)
shot three; middle three 996633; waitfor "WINT click icon" 5
# 3. the app's drag within its window (its block "carry", #447799, no DRAG_FLAG_GLOBAL) out of the window: Android's
shot four; read -r XC YC WC HC < <(area four 447799)
if [ -n "$HC" ] && [ -n "$HD" ]; then
  a=(abs $((XC + 8)) $((YC + HC / 2)) sleep 80 btn 272 1 sleep 80); for i in 1 2 3 4; do a+=(abs $((XC + 8 + 3 * i)) $((YC + HC / 2)) sleep 30); done
  a+=(sleep 400); for i in $(seq 40); do a+=(abs $(( XC + 20 + (XD + 30 - XC - 20) * i / 40 )) $(( YC + HC / 2 + (YD + HD / 2 - YC - HC / 2) * i / 40 )) sleep 16); done
  input "${a[@]}" sleep 400 btn 272 0 sleep 400
fi
waitfor 'WINT drag ended Main result' 10 $((NE + 2)); sleep 1
# the app's drag from its block of colour C (shot S) out of its window onto the desktop's program
appdrag() { local XF YF WF HF XD YD WD HD a i; read -r XF YF WF HF < <(area $2 $1); read -r XD YD WD HD < <(area $2 7f3f1f)
  [ -n "$HF" ] && [ -n "$HD" ] || return 0
  a=(abs $((XF + 8)) $((YF + HF / 2)) sleep 80 btn 272 1 sleep 80); for i in 1 2 3 4; do a+=(abs $((XF + 8 + 3 * i)) $((YF + HF / 2)) sleep 30); done
  a+=(sleep 400); for i in $(seq 40); do a+=(abs $(( XF + 20 + (XD + 30 - XF - 20) * i / 40 )) $(( YF + HF / 2 + (YD + HD / 2 - YF - HF / 2) * i / 40 )) sleep 16); done
  input "${a[@]}" sleep 400 btn 272 0 sleep 400; }
# 3b. the app's global drag of a link (its block "link", #7733aa) onto the desktop's program
shot link; NE=$(grep -c 'WINT drag ended Main result' $L); appdrag 7733aa link
dwait 'testdnd .* received links' 5; waitfor 'WINT drag ended Main result' 10 $((NE + 1))
# 4. a file of the desktop onto the app's window
kill $DP 2>/dev/null; wait $DP 2>/dev/null; sleep 1
mkdir -p $O/files; echo file-content-R6c > $O/files/dropped-R6c.txt
desk 2 $T/own/bin/testdnd file://$O/files/dropped-R6c.txt
shot five; read -r XD YD WD HD < <(area five 7f3f1f); read -r XW YW WW HW < <(area five 3366cc)
NF=$(grep -c 'WINT drag ended Main result' $L)
[ -n "$HD" ] && [ -n "$HW" ] && drag $((XD + 20)) $((YD + HD / 2)) $((XW + WW / 2)) $((YW + HW * 3 / 4))
waitfor 'WINT drag ended Main result' 10 $((NF + 1)); dwait 'testdnd .* (finished|cancelled)' 5 2
# 5. the file as a FileTransfer of the document portal (as a file manager offers it to a sandboxed program): the test session's
# permission store and document portal (FUSE in its runtime directory)
kill $DP 2>/dev/null; wait $DP 2>/dev/null; sleep 1
desk 3 bash $B/dndportal.sh $O/portal $T/own/bin/testdnd --ft file://$O/files/dropped-R6c.txt
shot six; read -r XD YD WD HD < <(area six 7f3f1f); read -r XW YW WW HW < <(area six 3366cc)
NF=$(grep -c 'WINT drag ended Main result' $L)
[ -n "$HD" ] && [ -n "$HW" ] && drag $((XD + 20)) $((YD + HD / 2)) $((XW + WW / 2)) $((YW + HW * 3 / 4))
waitfor 'WINT drag ended Main result' 10 $((NF + 1)); dwait 'testdnd .* (finished|cancelled)' 5 3
# 6. the app's global drag of its own file onto the desktop's program, which takes the document portal's transfer
shot seven; NE=$(grep -c 'WINT drag ended Main result' $L); appdrag 33aa77 seven
dwait 'testdnd .* received transfer' 5; waitfor 'WINT drag ended Main result' 10 $((NE + 1))
# 7. a link of the desktop onto the app's window; then the app's file onto that program, which takes links (the document's
# place in the portal's mount)
kill $DP 2>/dev/null; wait $DP 2>/dev/null; sleep 1
desk 4 bash $B/dndportal.sh $O/portal2 $T/own/bin/testdnd https://example.org/dropped-R6d
shot eight; read -r XD YD WD HD < <(area eight 7f3f1f); read -r XW YW WW HW < <(area eight 3366cc)
NF=$(grep -c 'WINT drag ended Main result' $L)
[ -n "$HD" ] && [ -n "$HW" ] && drag $((XD + 20)) $((YD + HD / 2)) $((XW + WW / 2)) $((YW + HW * 3 / 4))
waitfor 'WINT drag ended Main result' 10 $((NF + 1)); dwait 'testdnd .* (finished|cancelled)' 5 4
shot nine; NE=$(grep -c 'WINT drag ended Main result' $L); appdrag 33aa77 nine
dwait 'testdnd .* received file' 5; waitfor 'WINT drag ended Main result' 10 $((NE + 1))

touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done
kill $DP 2>/dev/null; wait $DP 2>/dev/null
[ $C = mutter ] && { exec 7>&-; wait $MS 2>/dev/null; kill $WPP $PWP 2>/dev/null; wait $WPP $PWP 2>/dev/null; }
kill $KP 2>/dev/null; wait $KP 2>/dev/null
grep -E 'hwc3-wayland: .*(drag|pointer button)|WINT (drag|drop|click)|desktop drag' $L $O/broker.log | cut -c1-240 > $O/dnd.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
echo "compositor $C" >> $O/summary.txt
chk "the desktop's program beside the app's window (${XD:-?} left of ${XW:-?})" "[ -n '$XD' ] && [ -n '$XW' ] && [ '$XD' -lt '$XW' ]"
chk "text of the desktop over the app's window: the bridge tells the drag, the broker starts WindowManager's external drag; the window hears DRAG_STARTED (text/plain) and the drag entering it" "grep -qE 'hwc3-wayland: -> broker: drag enter [0-9]+ -?[0-9]+ -?[0-9]+ .*text/plain' $L && grep -q 'desktop drag: the desktop.s drag [0-9]* over the world at .*: text/plain' $O/broker.log && grep -q 'WINT drag started Main text/plain' $L && grep -q 'WINT drag entered Main' $L"
chk "... the window takes it (the source hears the target's type), the drop brings the text; DRAG_ENDED with result true, the desktop's program hears it finished" "grep -q 'testdnd .* target accepts text/plain;charset=utf-8' $D && grep -q 'WINT drop Main text dropped-text-R6c' $L && grep -q 'WINT drag ended Main result true' $L && grep -q 'testdnd .* finished' $D"
chk "... no pointer of Android's moved for it (no button of the bridge's pointer: $TB before, $TA after)" "[ '$TB' = '$TA' ]"
chk "the app's global drag out of its window: the desktop's drag from there, the desktop's program gets its text" "grep -q 'WINT drag start true' $L && grep -q 'desktop drag: an app.s drag (uid [0-9]*) may leave its window' $O/broker.log && grep -q 'hwc3-wayland: an app.s drag left its window on task $T1' $L && grep -qE 'testdnd .* received flung-(R6c|W10)' $D"
chk "... its shadow as Android shows it when it leaves the window is the desktop's drag icon ($(cat $O/icon.txt 2>/dev/null) on the desktop's program while held; on the screen checked under Mutter)" "grep -qE 'desktop drag: an app.s drag \\(uid [0-9]*\\) may leave its window: .*its shadow as it is when it leaves' $O/broker.log && grep -qE 'desktop drag: an app.s drag.s shadow [0-9]+x[0-9]+ touched at [0-9]+,[0-9]+, [1-9][0-9]* pixels drawn: the desktop.s drag icon' $O/broker.log && grep -q 'hwc3-wayland: an app.s drag left its window on task $T1: the desktop.s drag (serial [0-9]*), its drag icon for its shadow' $L && grep -qE 'hwc3-wayland: an app.s drag that went to the desktop: its shadow [0-9]+x[0-9]+ its drag icon' $L && { [ $C = kwin ] || [ \$(awk '{print \$3}' $O/icon.txt 2>/dev/null || echo 0) -ge 200 ]; }"
chk "... the app hears DRAG_ENDED, result false (Android's drag ended without a drop), and takes clicks afterwards" "grep -q 'desktop drag: an app.s drag left its window: the desktop.s now, Android.s ended' $O/broker.log && [ \$(grep -c 'WINT drag ended Main result false' $L) -ge 1 ] && grep -q 'WINT click icon' $L"
chk "the app's drag within its window (no DRAG_FLAG_GLOBAL) out of the window stays Android's: nothing of it at the desktop" "grep -q 'desktop drag: an app.s drag (uid [0-9]*) within its window: Android.s' $O/broker.log && ! grep -q 'received carried' $D"
chk "a file of the desktop onto the app's window: DRAG_STARTED of its type (text/plain), a content URI not readable before the app takes its permissions" "grep -q 'desktop drag: the desktop.s drag [0-9]* over the world at .*: text/plain' $O/broker.log && grep -qE 'WINT drop Main file text/plain before take [A-Za-z]*Exception' $L"
chk "... readable after requestDragAndDropPermissions; the source hears it finished" "grep -q 'WINT drop Main file permissions true read file-content-R6c' $L && [ \$(grep -c 'testdnd .* finished' $D) -ge 2 ]"
chk "the file as the document portal's transfer (FileTransfer: a file manager's offer to a sandboxed program): the broker retrieves it, the app reads it after taking its permissions" "grep -q 'testdnd .* filetransfer key' $D && grep -q 'desktop drag: the desktop.s drag [0-9]*: 1 files of the document portal.s transfer' $O/broker.log && [ \$(grep -c 'WINT drop Main file permissions true read file-content-R6c' $L) -ge 2 ]"
chk "copy, not move: the desktop's program offers copy and move and asks for move first, the world leaves it copy (its drag onto the app, the app's onto it)" "grep -m1 'testdnd .* dropped, action' $D | grep -q 'action 1\$' && grep -q 'testdnd .* drop action 1\$' $D && ! grep -q 'testdnd .* drop action 2' $D"
chk "a link of the desktop (text/uri-list) onto the app's window: a URI of the drop's ClipData" "grep -q 'WINT drop Main link text/uri-list https://example.org/dropped-R6d' $L"
chk "the app's global drag of a link: the desktop's program gets it as text/uri-list" "grep -q 'testdnd .* received links https://example.org/linked-R6d' $D"
chk "the app's global drag of its own file (a content URI granted for reading): the broker gives it through the document portal" "grep -q 'desktop drag: an app.s drag (uid [0-9]*): 1 files as documents of the document portal and its transfer' $O/broker.log && grep -q 'desktop drag: an app.s drag (uid [0-9]*) may leave its window: .*, 1 files through the document portal' $O/broker.log"
chk "... a sandboxed program takes its FileTransfer and reads the file" "grep -q 'testdnd .* received transfer file-out-R6d (1 files' $D"
chk "... a program that takes links reads it at the document's place in the portal's mount" "grep -q 'testdnd .* received file file-out-R6d (file://$O/xdg/doc/[^/]*/out-R6d.txt)' $D"
chk "no crash, no protocol error of Wayland" "! grep -aqE 'FATAL EXCEPTION|Fatal signal' $L && ! grep -v 'libbinder' $L | grep -q 'protocol error'"
chk "every process ended with the test: the world's and the compositor" "! pgrep -s $BW > /dev/null && ! kill -0 $KP 2>/dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H
cat $O/summary.txt
exit $ok

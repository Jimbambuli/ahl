#!/bin/bash
# Smoke test "clipboard": the desktop's clipboard and ClipboardService's clip (AHL draft 7.3 §9, AHL 8.3 §7: wl_data_device;
# ahl.DesktopClipboard with the Wayland bridge), in a test session of its own as windowbar.sh (KWin, or Mutter with
# AHL_TEST_COMPOSITOR=mutter). A program of the desktop with the clipboard (testdnd --clip, as a text editor) and the apps
# hello (a text field) and st (Start test):
#  - the desktop's selection is not read while no window of the world has the keyboard (Wayland's rule; AOSP's: only the
#    focused app reads the clip): it reaches the broker only once hello's window has the keyboard;
#  - an app without the focus reads nothing (ClipboardService: null), and its clip set then does not become the desktop's
#    selection (no window of the world has the keyboard);
#  - Ctrl+V in hello's text field pastes the desktop's text; ClipboardService's notice "Hello pasted from your clipboard"
#    (the clip is the system's, not hello's: as for any clip of another uid);
#  - Ctrl+A, Ctrl+C in hello's text field: the desktop program gets the text as its selection; a clip of text and HTML that
#    hello sets: both types at the desktop program;
#  - between two apps: st's window focused reads hello's clip (and ClipboardService's notice for st), hello without the
#    focus reads nothing;
#  - images and files (R6e): a PNG the desktop program copies (image/png) is a document of AhlDesktopFiles in the clip that
#    hello reads (ClipboardService's grant of that package); a file it copies as a file manager does for a sandboxed program
#    (the test session's document portal: FileTransfer and text/uri-list, dndportal.sh) likewise; hello's own PNG and text
#    file in its clip (its provider) reach the desktop program as the image itself and as files of the document portal
#    (text/uri-list, FileTransfer).
# usage: clipboard.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; P=io.github.jimbambuli.ahl.hello; S=io.github.jimbambuli.ahl.st
C=${AHL_TEST_COMPOSITOR:-kwin}; case $C in kwin|mutter) ;; *) echo "clipboard.sh: AHL_TEST_COMPOSITOR kwin or mutter" >&2; exit 2;; esac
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
# the test session's bus in the world's sandbox (its own /tmp): the broker asks the document portal there (as dnd.sh)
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
clip() { sh activity broadcast -a io.github.jimbambuli.ahl.hello.CLIP -p $P "$@" >> $O/broadcast.txt 2>&1; }   # hello reads (or sets: --es set TEXT) the clip
stclip() { sh activity broadcast -a io.github.jimbambuli.ahl.st.CLIP -p $S >> $O/broadcast.txt 2>&1; }
for a in hello st; do sh package install -S $(stat -c %s $B/$a.apk) < $B/$a.apk >> $O/install.txt 2>&1; done
for a in $P $S; do shell config put $a bar back >> $O/config-bar.txt 2>&1; done   # the world's caption (the default bar is the desktop's)
shell start $P > $O/start.txt 2>&1
waitfor 'HELLO onResume' 60 && waitfor "hwc3-wayland: task [0-9]+: app $P " 20
T1=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | head -1 | awk '{print $3}' | tr -d :)
waitfor "hwc3-wayland: -> broker: shown $T1( |\$)" 20; waitfor "HELLO views .* task $T1" 10; sleep 2
# the desktop program with the clipboard: its window (#7f3f1f) takes the keyboard at a click, its text becomes the selection
$T/own/bin/testdnd --clip "desktop clip one" > /dev/null 2> $D & DP=$!
# (both compositors place it over hello's middle: a drag on it moves it 600 px to the left, the press gives it the keyboard)
dwait 'testdnd .* shown' 10; sleep 1; shot dnd0; read -r x y w h < <(area dnd0 7f3f1f)
if [ -n "$h" ]; then a=(abs $((x + w / 2)) $((y + h / 2)) sleep 80 btn 272 1 sleep 60); for i in $(seq 30); do a+=(abs $((x + w / 2 - 20 * i)) $((y + h / 2)) sleep 16); done
  input "${a[@]}" btn 272 0 sleep 300; fi
dwait 'selection set desktop clip one' 5; sleep 1; shot dnd
# 1. without the keyboard on a window of the world: hello reads nothing, its clip stays in the world
clip; waitfor 'HELLO clip read ' 10
clip --es set "background clip"; waitfor 'HELLO clip set "background clip"' 10; sleep 2
NB=$(grep -c 'desktop clipboard: the desktop.s selection [0-9]* is the clip' $O/broker.log); DR=$(grep -c 'selection replaced' $D)
# 2. a click in hello's text field (the window gets the keyboard): the desktop's selection becomes the clip; Ctrl+V pastes it
read -r X Y W Hh < <(area dnd 2a7f62); read -r XD _ < <(area dnd 7f3f1f)
read -r LY EX EY EW EH < <(grep -oE "HELLO views label [0-9]+,[0-9]+ [0-9]+x[0-9]+ edit [0-9]+,[0-9]+ [0-9]+x[0-9]+ .* task $T1" $L | tail -1 \
  | awk '{split($4, l, ","); split($7, e, ","); split($8, s, "x"); print l[2], e[1], e[2], s[1], s[2]}')
# (hello's colour: the largest area of it is below its views, down to the window's bottom: the window's top is that bottom less
# the task's height; the views' places are the window's, its caption included)
read -r TH < <(grep -oE "hwc3-wayland: task $T1 at [0-9]+,[0-9]+ [0-9]+x[0-9]+" $L | tail -1 | awk '{split($6, s, "x"); print s[2]}')
# (its lower part: hello's action bar lies over the top of its content, AOSP's edge-to-edge for its target SDK: a click there
# is the toolbar's and leaves the text field without the focus)
[ -n "$Hh" ] && [ -n "$EH" ] && [ -n "$TH" ] && click $((X + EX + 40)) $((Y + Hh - TH + EY + EH * 3 / 4))
waitfor "keyboard focus on task $T1\$" 5; bwait 'desktop clipboard: the desktop.s selection [0-9]+ is the clip: 16 chars of text and HTML' 10
waitfor 'HELLO edit focus true' 3; combo 47; waitfor 'HELLO text "desktop clip one"' 5
# 3. hello copies: " x" typed, Ctrl+A, Ctrl+C; a click on the desktop program: the text is its selection
type 57 45; waitfor 'HELLO text "desktop clip one x"' 5; combo 30; combo 46
bwait 'desktop clipboard: the clip to the desktop: 18 bytes of text' 5; waitfor 'hwc3-wayland: the world.s clip is the desktop.s selection: 18 bytes' 5
shot out; middle out 7f3f1f; dwait 'selection text desktop clip one x' 5
# 4. a clip of text and HTML hello sets with its window focused: both at the desktop program
middle out 2a7f62; waitfor "keyboard focus on task $T1\$" 5 2; clip --es set "android clip two"
waitfor 'hwc3-wayland: the world.s clip is the desktop.s selection: 16 bytes of text and HTML' 5
shot two; middle two 7f3f1f; dwait 'selection html <b>android clip two</b>' 5
# 5. between two apps: st's window (#6a2f8f) focused reads hello's clip, hello (no focus) nothing
sh activity start -n $S/.Main --es cmd clip > $O/st.txt 2>&1; waitfor "ST main task [0-9]+" 20
TS=$(grep -oE "ST main task [0-9]+" $L | tail -1 | awk '{print $4}')
waitfor "hwc3-wayland: -> broker: shown $TS( |\$)" 20; sleep 2; shot st; middle st 6a2f8f; waitfor "keyboard focus on task $TS\$" 5
stclip; waitfor 'ST clip read ' 10; clip; waitfor 'HELLO clip read ' 10 2
# 6. images and files: a new desktop program per selection, moved beside hello as the first one; the click on it gives it the
# keyboard (it sets its selection), the click on hello's colour gives hello the keyboard (the bridge tells the selection)
mkdir -p $O/files; echo desktop-file-R6e > $O/files/clip-R6e.txt
python3 -I -c 'import struct, sys, zlib
def ch(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
raw = b"".join(b"\0" + b"\x7f\x3f\x1f" * 16 for _ in range(12))
open(sys.argv[1], "wb").write(b"\x89PNG\r\n\x1a\n" + ch(b"IHDR", struct.pack(">IIBBBBB", 16, 12, 8, 2, 0, 0, 0)) + ch(b"IDAT", zlib.compress(raw)) + ch(b"IEND", b""))' $O/files/desk.png
desk() { kill $DP 2>/dev/null; wait $DP 2>/dev/null; local n=$(grep -c 'testdnd .* shown' $D); "$@" > /dev/null 2>> $D & DP=$!
  dwait 'testdnd .* shown' 10 $((n + 1)); sleep 1; shot c$n; read -r x y w h < <(area c$n 7f3f1f)
  if [ -n "$h" ]; then a=(abs $((x + w / 2)) $((y + h / 2)) sleep 80 btn 272 1 sleep 60); for i in $(seq 30); do a+=(abs $((x + w / 2 - 20 * i)) $((y + h / 2)) sleep 16); done
    input "${a[@]}" btn 272 0 sleep 300; fi; }
tohello() { shot h$1; middle h$1 2a7f62; waitfor "keyboard focus on task $T1\$" 5 $2; }
NK=$(grep -c "keyboard focus on task $T1\$" $L)
desk $T/own/bin/testdnd --clip --image $O/files/desk.png; dwait 'selection set .*desk.png' 5
tohello 6 $((NK + 1)); bwait 'desktop clipboard: the desktop.s selection [0-9]+ is the clip: 0 chars of text, an image image/png' 10; clip; waitfor 'HELLO clip read uri ' 10
desk bash $B/dndportal.sh $O/portal $T/own/bin/testdnd --ft --clip --file $O/files/clip-R6e.txt; dwait 'selection set .*clip-R6e.txt' 5
tohello 7 $((NK + 2)); bwait 'desktop clipboard: the desktop.s selection [0-9]+ is the clip: 0 chars of text, 1 links or files' 10; clip; waitfor 'HELLO clip read uri ' 10 2
# 7. hello's PNG, then its text file: the desktop program (the last one, with the document portal) reads them
NS=$(grep -c 'selection ' $D)
clip --es file hello.png; waitfor 'HELLO clip set file hello.png' 10; bwait 'desktop clipboard: the clip to the desktop: .*an image image/png' 10
shot i1; middle i1 7f3f1f; dwait 'selection image/png' 5
tohello 8 $((NK + 3)); clip --es file hello.txt; waitfor 'HELLO clip set file hello.txt' 10; bwait 'desktop clipboard: the clip to the desktop: .*1 files through the document portal$' 10
shot i2; middle i2 7f3f1f; dwait 'received transfer file-content-R6e' 5

touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done
kill $DP 2>/dev/null; wait $DP 2>/dev/null
[ $C = mutter ] && { exec 7>&-; wait $MS 2>/dev/null; kill $WPP $PWP 2>/dev/null; wait $WPP $PWP 2>/dev/null; }
kill $KP 2>/dev/null; wait $KP 2>/dev/null
grep -E 'hwc3-wayland: .*(clip|selection|keyboard focus|key [0-9])|HELLO (clip|text|touch|key)|ST clip|ClipboardService|desktop clipboard' $L $O/broker.log | cut -c1-240 > $O/clipboard.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
echo "compositor $C" >> $O/summary.txt
chk "the desktop program made its text the selection (it had the keyboard), its window beside hello's (${XD:-?} left of $X)" "grep -q 'selection set desktop clip one' $D && [ -n '$XD' ] && [ '$XD' -lt '${X:-0}' ]"
chk "hello without the focus reads nothing of the clip (ClipboardService: null)" "grep -q 'HELLO clip read null task $T1' $L"
chk "the desktop's selection is not read while no window of the world has the keyboard" "[ '$NB' = 0 ]"
chk "... hello's clip set then is not the desktop's selection: no window of the world has the keyboard, the desktop program keeps its own" "grep -q 'hwc3-wayland: the world.s clip (15 bytes of text) is not the desktop.s: no window of the world has the keyboard' $L && [ '$DR' = 0 ]"
chk "hello's window has the keyboard: the bridge tells the desktop's selection, the broker sets it as the clip (text and HTML)" "grep -qE 'hwc3-wayland: -> broker: clip offer [0-9]+ text/plain;charset=utf-8 .*text/html' $L && grep -qE 'desktop clipboard: the desktop.s selection [0-9]+ is the clip: 16 chars of text and HTML' $O/broker.log"
chk "a click of the desktop's pointer into hello's text field gives it the focus, Ctrl+V right after pastes the desktop's text (no key before it)" "grep -q 'HELLO edit focus true' $L && grep -q 'HELLO text \"desktop clip one\"' $L && ! grep -q 'HELLO text \"[^d]' $L"
chk "... ClipboardService's notice: Hello pasted from your clipboard" "grep -q 'ClipboardService: Hello pasted from your clipboard' $L"
chk "Ctrl+A, Ctrl+C in hello: the clip goes to the desktop (the bridge's selection), the desktop program reads its text" "grep -q 'desktop clipboard: the clip to the desktop: 18 bytes of text' $O/broker.log && grep -q 'selection text desktop clip one x' $D"
chk "... the broker does not take the world's own selection back" "grep -q 'hwc3-wayland: the desktop.s clipboard is the world.s clip' $L"
chk "a clip of text and HTML hello sets: both at the desktop program" "grep -q 'selection text android clip two' $D && grep -q 'selection html <b>android clip two</b>' $D"
chk "between two apps: st (focused) reads hello's clip" "grep -q 'ST clip read \"android clip two\" task $TS' $L"
chk "... ClipboardService's notice: Start test pasted from your clipboard" "grep -q 'ClipboardService: Start test pasted from your clipboard' $L"
chk "... hello without the focus reads nothing" "[ \$(grep -c 'HELLO clip read null task $T1' $L) -ge 2 ]"
chk "a PNG the desktop program copies: a document of AhlDesktopFiles in the clip, hello reads the image with its grant" "grep -qE 'desktop clipboard: the desktop.s selection [0-9]+ is the clip: 0 chars of text, an image image/png of [0-9]+ bytes \\(1 documents' $O/broker.log && grep -qE 'HELLO clip read uri image/png [0-9]+ bytes png task $T1' $L"
chk "a file the desktop program copies as its document portal's FileTransfer: hello reads it" "grep -q 'filetransfer key' $D && grep -qE 'desktop clipboard: the desktop.s selection [0-9]+ is the clip: 0 chars of text, 1 links or files' $O/broker.log && grep -q 'HELLO clip read uri text/plain 17 bytes desktop-file-R6e task $T1' $L"
chk "hello's PNG in its clip: the desktop program gets the image (image/png) and its file through the document portal" "grep -qE 'desktop clipboard: the clip to the desktop: .*1 files through the document portal, an image image/png of [0-9]+ bytes' $O/broker.log && grep -qE 'testdnd .* selection image/png [0-9]+ bytes png' $D && grep -qE 'testdnd .* selection uris file://.*/hello.png' $D"
chk "hello's text file in its clip: the desktop program reads it as its document portal's file (text/uri-list) and FileTransfer" "grep -qE 'testdnd .* selection uris file://.*/hello.txt \\(file-content-R6e\\)' $D && grep -q 'testdnd .* received transfer file-content-R6e' $D"
chk "every process ended with the test: the world's and the compositor" "! pgrep -s $BW > /dev/null && ! kill -0 $KP 2>/dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H
cat $O/summary.txt
exit $ok

#!/bin/bash
# Smoke test "windowback": Back besides the window bar's button and the bars in the desktop's style (AHL 8.3 §7, decision
# 13.12.2026; pendencies 3u, 3ak, 3al), in a test session of its own as windowbar.sh (KWin, or Mutter with
# AHL_TEST_COMPOSITOR=mutter), with a Settings portal of the test (portalfake.py):
#  - the world's caption in the desktop's style (ahl.DesktopLook, WindowBar): KDE's Breeze under KWin, libadwaita's header
#    bar under Mutter: its height, the buttons in the order of button-layout, its colour on the screen; its title in the
#    desktop's font (the family as fontconfig resolves it, the file mapped in the broker, which draws the bars); a change of the
#    desktop's look (dark) acts at once; GNOME's font-name with one of Pango's style words ("Adwaita Sans Bold 11": the family
#    Adwaita Sans); Plasma's accent colour on the active title bar (KWin); the navigation bar (bar "nav") as narrow as the
#    caption, hello's insets the same; libadwaita's symbols as Adwaita's measure (owner's decision 17.12.2026, G11);
#  - Back (ahl.DesktopBack): the mouse's back side buttons (AOSP's input reader); the starter's keyboard shortcut (AOSP's
#    custom input gesture Back with the desktop role's handler): Back at hello, the key not; another key arrives; a reserved
#    one is refused; without it the key arrives; the swipe from the window's edge (off by default; on: from both edges Back,
#    the pointer taken from hello; in the middle hello's own);
#  - pendency 3al (KWin): KWin's translucency effect while the window is resized holds in every screenshot (no frame shows
#    hello's content twice: more opaque).
# usage: windowback.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; P=io.github.jimbambuli.ahl.hello
C=${AHL_TEST_COMPOSITOR:-kwin}; case $C in kwin|mutter) ;; *) echo "windowback.sh: AHL_TEST_COMPOSITOR kwin or mutter" >&2; exit 2;; esac
C=${AHL_TEST_COMPOSITOR:-kwin}; case $C in kwin|mutter) ;; *) echo "windowbar.sh: AHL_TEST_COMPOSITOR kwin or mutter" >&2; exit 2;; esac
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
# KWin's translucency effect (as the owner's desktop: the window at 50 % while it is moved or resized)
printf '[Plugins]\ntranslucencyEnabled=true\n\n[Effect-translucency]\nMoveResize=50\n' > $XDG_CONFIG_HOME/kwinrc
# the desktop's look through the Settings portal (portalfake.py, a change of the file is SettingChanged): KDE's kdeglobals
# under KWin (Breeze light, the button order of button-layout), GNOME's interface under Mutter (light, button-layout). KDE's
# portal (xdg-desktop-portal-kde 6.8.4, measured in round R23) tells a new color scheme by color-scheme, accent-color and
# [General] ColorScheme alone, the colors of kdeglobals change without SettingChanged ("~ " lines of portalfake.py)
look() { if [ $C = kwin ]; then local b=${1:-222,224,226} f=${2:-35,38,41} b2=${3:-239,240,241} f2=${4:-112,125,138} s=${5:-2}
    printf '%s\n' "~ org.kde.kdeglobals.Colors:Header BackgroundNormal s $b" "~ org.kde.kdeglobals.Colors:Header ForegroundNormal s $f" \
      "~ org.kde.kdeglobals.Colors:Header][Inactive BackgroundNormal s $b2" "~ org.kde.kdeglobals.Colors:Header][Inactive ForegroundNormal s $f2" \
      "org.freedesktop.appearance color-scheme u $s" "org.kde.kdeglobals.General ColorScheme s Breeze$([ $s = 1 ] && echo Dark || echo Light)" \
      "org.kde.kdeglobals.WM activeFont s Noto Sans,10,-1,5,400,0,0,0,0,0,0,0,0,0,0,1" "org.gnome.desktop.wm.preferences button-layout s icon,close:minimize,maximize"
  else printf '%s\n' "org.freedesktop.appearance color-scheme u ${1:-0}" "org.gnome.desktop.interface font-name s ${2:-Adwaita Sans 11}" \
      "org.gnome.desktop.wm.preferences button-layout s appmenu:minimize,close"; fi > $O/look.new
  [ -n "$LOOKX" ] && printf '%s\n' "$LOOKX" >> $O/look.new; mv $O/look.new $O/look.txt; }   # LOOKX: lines more
# the compositor with the CPU time it needs, as a desktop's (a scope of the user's own with a high CPU weight, as window.sh)
UR=/run/user/$(id -u); MS=()
if env XDG_RUNTIME_DIR=$UR DBUS_SESSION_BUS_ADDRESS=unix:path=$UR/bus systemd-run --user --scope -q -p CPUWeight=1000 true > /dev/null 2>&1; then
  MS=(env XDG_RUNTIME_DIR=$UR DBUS_SESSION_BUS_ADDRESS=unix:path=$UR/bus systemd-run --user --scope -q -p CPUWeight=1000 -p CollectMode=inactive-or-failed
    env XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS); fi
if [ $C = kwin ]; then
  QT_LOGGING_RULES="kwin_core.debug=true" KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 "${MS[@]}" kwin_wayland --virtual --no-lockscreen --socket ahlwin --width 1600 --height 1400 > $O/kwin.log 2>&1 & KP=$!
else
  MUTTER_DEBUG=focus,prefs GSETTINGS_BACKEND=keyfile "${MS[@]}" mutter --headless --wayland --no-x11 --wayland-display ahlwin --virtual-monitor 1600x1400@60 > $O/kwin.log 2>&1 & KP=$!
fi
for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahlwin ] && break; sleep 0.2; done
echo "$C pid $KP nice $(ps -o ni= -p $KP) cgroup $(cat /proc/$KP/cgroup 2>/dev/null) cpu.weight $(cat /sys/fs/cgroup$(sed -n 's/^0:://p' /proc/$KP/cgroup 2>/dev/null)/cpu.weight 2>/dev/null)" > $O/compositor.txt
export WAYLAND_DISPLAY=ahlwin
look; AHL_FAKE_LOOK=$O/look.txt python3 -I $B/portalfake.py $O/none > $O/portal.log 2>&1 & PP=$!
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind-try /dev/udmabuf /dev/udmabuf --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H
  --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk)   # as window.sh
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
# the test session's bus in the world's sandbox (its own /tmp): the desktop bridge reads the Settings portal there
BUSP=$(sed -n 's/^unix:path=\([^,]*\).*/\1/p' <<< "$DBUS_SESSION_BUS_ADDRESS"); [ -S "$BUSP" ] && SB+=(--bind $BUSP $BUSP)
setsid nice -n 19 "${SB[@]}" bash -c 'bash /app/ahl/broker/device-world.sh & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > '$O'/logcat.txt 2>&1 &
  for i in $(seq '$(( ${AHL_PART_LIMIT:-180} * 10 ))'); do [ -e '$O'/done ] && break; kill -0 $w || break; sleep 0.1; done
  for p in /proc/[0-9]*; do [ "$(readlink $p/exe)" = /app/ahl/device/system/bin/app_process64 ] && tr "\0" " " < $p/cmdline | grep -q "ahl.D broker" \
    && grep -oE "/usr/[^ ]+[.](ttf|otf|ttc)$" $p/maps | LC_ALL=C sort -u > '$O'/broker-fonts.txt; done   # the host fonts the broker has mapped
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
shell start $P > $O/start.txt 2>&1
waitfor 'HELLO onResume' 60 && waitfor "hwc3-wayland: task [0-9]+: app $P " 20
T1=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | head -1 | awk '{print $3}' | tr -d :)
waitfor "hwc3-wayland: -> broker: shown $T1( |\$)" 20; sleep 2; shot one

read -r X Y W Hh < <(area one)
bwait() { for i in $(seq $(( $2 * 10 ))); do [ $(grep -cE "$1" $O/broker.log) -ge ${3:-1} ] && return 0; sleep 0.1; done; return 1; }
click() { input abs $1 $2 sleep 80 btn 272 1 sleep 60 btn 272 0 sleep 300; }
keys() { local a=(); for k in "$@"; do a+=(key $k 1 sleep 30); done; for k in $(printf '%s\n' "$@" | tac); do a+=(key $k 0 sleep 30); done; input "${a[@]}" sleep 300; }
px() { python3 -I -c 'import sys; from PIL import Image; print("%02x%02x%02x" % Image.open(sys.argv[1]).convert("RGB").getpixel((int(sys.argv[2]), int(sys.argv[3]))))' $O/shot-$1.png $2 $3 2>/dev/null; }
n() { grep -cE "$1" $L; }
S=io.github.jimbambuli.ahl.settings

# the caption in the desktop's style: its height, its buttons in the desktop's order, its colour; dark at run time
CAPL="window bar: task $T1 \(bar back, decoration client\): caption [0-9]+ px with Back in the desktop's style"
bwait "$CAPL" 10
CAP=$(grep -oE "$CAPL" $O/broker.log | tail -1 | grep -oE '[0-9]+ px' | cut -d' ' -f1)
read -r TW TH < <(at $T1); TOP=$((Y + Hh - TH))   # the window's top on the screen: hello's colour reaches its bottom
input abs $((X + W / 2)) $((Y + Hh / 2)) sleep 300; shot light   # (the pointer off the caption's buttons)
LIGHT=$(px light $((X + W / 2)) $((TOP + 2)))
# GNOME: libadwaita's symbols as Adwaita's 16 px symbolic icons measure (window-minimize, window-close, go-previous): the box
# of their ink (pixels darker than 220 of the header's 250: Adwaita's SVG at 16 px has the same boxes with alpha above 0.1;
# the buttons' own circle is 230) in the buttons, light
# SHOT X0 Y0 X1 Y1: "WxH" of the inked pixels there
glyph() { python3 -I -c 'import sys; from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB"); x0, y0, x1, y1 = (int(v) for v in sys.argv[2:6])
p = [(x, y) for x in range(x0, x1) for y in range(y0, y1) if sum(im.getpixel((x, y))) < 3 * 220]
print("%dx%d" % (max(x for x, y in p) - min(x for x, y in p) + 1, max(y for x, y in p) - min(y for x, y in p) + 1) if p else "none")' $O/shot-$1.png $2 $3 $4 $5 2>/dev/null; }
if [ $C = mutter ] && [ -n "$W" ]; then   # (46 px; buttons 34 px 3 apart, 7 from the edges; the app's icon in a button's place, Back 32 px)
  GC=$(glyph light $((X + W - 41)) $((TOP + 6)) $((X + W - 7)) $((TOP + 40))); GM=$(glyph light $((X + W - 78)) $((TOP + 6)) $((X + W - 44)) $((TOP + 40)))
  GB=$(glyph light $((X + 44)) $((TOP + 7)) $((X + 76)) $((TOP + 39)))
fi
# (GNOME: the font-name with one of Pango's style words, "Adwaita Sans Bold 11": the family is Adwaita Sans)
# the desktop's dark theme at run time, and back (owner 18.12.2026, round R23): the caption at once, the world's night mode
# (UiModeManager: hello relaunched in the night's configuration)
NL=$(n "HELLO night false task $T1")
if [ $C = kwin ]; then look 41,44,48 252,252,252 32,35,38 161,169,177 1; else look 1 "Adwaita Sans Bold 11"; fi
bwait "desktop look \(changed .*\): (kde|gnome) dark" 10; bwait "$CAPL (kde|gnome) \(dark" 10; waitfor "HELLO night true task $T1" 10; sleep 2; shot dark
DARK=$(px dark $((X + W / 2)) $((TOP + 2))); NIGHT=$(sh uimode night 2>&1 | grep -o 'Night mode: [a-z]*'); ND=$(n "HELLO night true task $T1")
look; bwait "desktop look \(changed .*\): (kde|gnome) light" 10; waitfor "HELLO night false task $T1" 10 $((NL + 1)); sleep 2; shot light2
LIGHT2=$(px light2 $((X + W / 2)) $((TOP + 2))); DAY=$(sh uimode night 2>&1 | grep -o 'Night mode: [a-z]*'); NL2=$(( $(n "HELLO night false task $T1") - NL ))
if [ $C = kwin ]; then   # Plasma's accent colour on the active title bar ([General] accentActiveTitlebar, AccentColor): the caption's
  LOOKX=$(printf '%s\n' "org.kde.kdeglobals.General accentActiveTitlebar s true" "org.kde.kdeglobals.General AccentColor s 61,174,233") look
  bwait "desktop look \(changed .*\): kde light, .* on #ff3daee9" 10; sleep 2; shot accent; ACCENT=$(px accent $((X + W / 2)) $((TOP + 2)))
  LOOKX= look; bwait "desktop look \(changed .*\): kde light, .* on #ffdee0e2" 10 2; sleep 2
fi

# the navigation bar as narrow as the caption
shell config put $P bar nav > $O/config-nav.txt 2>&1
bwait "window bar: task $T1 \(bar nav, decoration [a-z?]+\): .*navigation bar [0-9]+ px" 10; sleep 2
NAV=$(grep -oE "window bar: task $T1 \(bar nav, decoration [a-z?]+\): .*navigation bar [0-9]+ px" $O/broker.log | tail -1 | grep -oE '[0-9]+ px$' | cut -d' ' -f1)
NB=$(grep -E "HELLO insets .* task $T1" $L | tail -1 | grep -oE 'navigationBars Insets\{left=0, top=0, right=0, bottom=[0-9]+\}' | grep -oE 'bottom=[0-9]+' | cut -d= -f2)
shell config put $P bar back > $O/config-back.txt 2>&1; bwait "$CAPL" 10 2; sleep 2; shot back
read -r X Y W Hh < <(area back)
sh activity broadcast -a io.github.jimbambuli.ahl.hello.BACK_CALLBACK -p $P > $O/back-callback.txt 2>&1; waitfor "HELLO back callback registered" 10
B0=$(n "HELLO back invoked task $T1")

# the mouse's back side buttons (AOSP's input reader, no setting): BTN_SIDE, BTN_BACK
input abs $((X + W / 2)) $((Y + Hh / 2)) sleep 80 btn 275 1 sleep 60 btn 275 0 sleep 400 btn 278 1 sleep 60 btn 278 0 sleep 400
waitfor "HELLO back invoked task $T1" 5 $((B0 + 2)); B1=$(n "HELLO back invoked task $T1")

# the keyboard shortcut: AOSP's custom input gesture Back, handled by the desktop's role
click $((X + W / 2)) $((Y + Hh / 2))   # (the keyboard on hello's window)
shell config put $S backkey ALT+DPAD_LEFT > $O/key-1.txt 2>&1; bwait "desktop back: shortcut ALT\+DPAD_LEFT" 10
nl=$(n "HELLO key down KEYCODE_DPAD_LEFT"); keys 56 105; waitfor "HELLO back invoked task $T1" 5 $((B1 + 1)); B2=$(n "HELLO back invoked task $T1"); KL=$(( $(n "HELLO key down KEYCODE_DPAD_LEFT") - nl ))
keys 56 106; waitfor "HELLO key down KEYCODE_DPAD_RIGHT" 5
shell config put $S backkey META+ESCAPE > $O/key-2.txt 2>&1
shell config put $S backkey > $O/key-3.txt 2>&1; bwait "desktop back: shortcut none" 10
keys 56 105; waitfor "HELLO key down KEYCODE_DPAD_LEFT" 5 $((nl + 1)); B3=$(n "HELLO back invoked task $T1")

# the swipe from the window's edge (off by default): mouse with its primary button, 120 px inward in 20 steps
swipe() { local a=(abs $1 $2 sleep 80 btn 272 1 sleep 30); for i in $(seq 20); do a+=(abs $(($1 + $3 * 6 * i)) $2 sleep 16); done; input "${a[@]}" btn 272 0 sleep 400; }
swipe $((X + 4)) $((Y + Hh / 2)) 1; sleep 1; B4=$(n "HELLO back invoked task $T1")   # off: nothing
shell config put $S backswipe 1 > $O/swipe-1.txt 2>&1; bwait "desktop back: swipe on" 10
nc=$(n "HELLO touch ACTION_CANCEL"); swipe $((X + 4)) $((Y + Hh / 2)) 1; waitfor "HELLO back invoked task $T1" 5 $((B4 + 1)); B5=$(n "HELLO back invoked task $T1"); NC=$(( $(n "HELLO touch ACTION_CANCEL") - nc ))
swipe $((X + W - 4)) $((Y + Hh / 2)) -1; waitfor "HELLO back invoked task $T1" 5 $((B5 + 1)); B6=$(n "HELLO back invoked task $T1")
swipe $((X + W / 2 - 60)) $((Y + Hh / 2)) 1; sleep 1; B7=$(n "HELLO back invoked task $T1")   # in the middle: hello's
shell config put $S backswipe > $O/swipe-2.txt 2>&1; bwait "desktop back: swipe off" 10

# pendency 3al (KWin's translucency while resizing): a slow drag of the band, screenshots meanwhile; hello's colour at 50 %.
# The button stays down until the last screenshot is taken (fakein's until: under load 8 screenshots took longer than the
# drag's 3.5 s, and the last ones showed the window after the drag, opaque again: 19.12.); the first one after the effect's
# fade (250 ms) from the button's press (fakein's mark)
if [ $C = kwin ]; then
  rm -f $O/drag.down $O/drag.shot
  x=$((X + W + 6)); y=$((Y + Hh / 2)); a=(abs $x $y sleep 300 btn 272 1 sleep 100 mark $O/drag.down); for i in $(seq 70); do a+=(abs $((x + 2 * i)) $y sleep 50); done
  $F "${a[@]}" until $O/drag.shot 60000 sleep 300 btn 272 0 sleep 300 & FP=$!   # 3.5 s of drag, then held until the screenshots are done
  for i in $(seq 100); do [ -e $O/drag.down ] && break; sleep 0.1; done
  sleep 0.5; for i in $(seq 8); do spectacle -b -n -f -o $O/shot-drag$i.png > /dev/null 2>&1; date +%s.%N >> $O/drag.t; done; touch $O/drag.shot; wait $FP
  for i in $(seq 8); do echo "drag$i $(px drag$i $((X + W / 4)) $((Y + Hh / 2)))"; done > $O/drag.txt
fi

touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done
[ $C = mutter ] && { exec 7>&-; wait $MS 2>/dev/null; kill $WPP $PWP 2>/dev/null; wait $WPP $PWP 2>/dev/null; }
kill $PP $KP 2>/dev/null; wait $PP $KP 2>/dev/null
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
near() { python3 -I -c 'import sys; a, b = sys.argv[1], sys.argv[2]; sys.exit(0 if len(a) == 6 and all(abs(int(a[i:i+2], 16) - int(b[i:i+2], 16)) <= int(sys.argv[3]) for i in (0, 2, 4)) else 1)' "$1" "$2" "${3:-6}"; }
echo "compositor $C" >> $O/summary.txt
LOOK=$(grep -oE "desktop look \(read\): .*" $O/broker.log | head -1)
STYLE=$(grep -oE "$CAPL [a-z]+ \(light, buttons [0-9]+ px: [a-z]+(,[a-z]+)*" $O/broker.log | head -1 | sed 's/.*style //')
echo "info $LOOK" >> $O/summary.txt
if [ $C = kwin ]; then
  chk "the desktop's look from the Settings portal: KDE (Breeze), light, Noto Sans 10, the order of button-layout" "grep -qE 'desktop look \(read\): kde light, bar [0-9]+ dp, .* title Noto Sans 13.3 dp \\(/usr/[^)]+\\), colors #ff232629 on #ffdee0e2, inactive #ff232629 on #ffeff0f1, buttons icon,close:minimize,maximize' $O/broker.log"
  KH=$(grep -oE 'kde light, bar [0-9]+ dp' $O/broker.log | head -1 | grep -oE '[0-9]+')
  chk "... the caption in Breeze's style, as high as Breeze computes it ($CAP px, $KH dp): Back and close at the start, minimize and maximize at the end ($STYLE)" "[ -n '$CAP' ] && [ '$CAP' = '$KH' ] && grep -qE '^kde \(light, buttons [0-9]+ px: back,close,minimize,maximize\$' <<< '$STYLE'"
  chk "... its colour on the screen is the scheme's header: light #dee0e2 ($LIGHT), dark #292c30 at once after the change of the scheme as KDE's portal tells it ($DARK), light again ($LIGHT2)" "near '$LIGHT' dee0e2 && near '$DARK' 292c30 && near '$LIGHT2' dee0e2"
  chk "... Plasma's accent colour on the active title bar (accentActiveTitlebar, AccentColor 61,174,233): the caption #3daee9 ($ACCENT), the title dark on the light accent (ahl.DesktopLook)" "grep -qE 'desktop look \(changed .*\): kde light, .* colors #ff000000 on #ff3daee9' $O/broker.log && near '$ACCENT' 3daee9"
else
  chk "the desktop's look from the Settings portal: GNOME (libadwaita), light, Adwaita Sans 11 bold, the order of button-layout" "grep -qE 'desktop look \(read\): gnome light, bar 46 dp, buttons 34 dp 3 apart 7 from the edges, Back 32 dp, title Adwaita Sans 14.7 dp bold \\(/usr/[^)]+\\), colors #cc000006 on #fffafafb, inactive #66000006 on #fffafafb, buttons appmenu:minimize,close' $O/broker.log"
  chk "... the caption as libadwaita's header bar of a window: 46 px ($CAP), Back at the start, minimize and close at the end ($STYLE)" "[ '$CAP' = 46 ] && [ '$STYLE' = 'gnome (light, buttons 34 px: back,minimize,close' ]"
  chk "... its colour on the screen: light #fafafb ($LIGHT), dark #222226 at once after color-scheme 1 ($DARK), light again ($LIGHT2)" "near '$LIGHT' fafafb && near '$DARK' 222226 && near '$LIGHT2' fafafb"
  chk "... libadwaita's symbols as Adwaita's 16 px symbolic icons measure: minimize 8x2 ($GM), close 8x8 ($GC), Back 8x14 ($GB)" "[ '$GM' = 8x2 ] && [ '$GC' = 8x8 ] && [ '$GB' = 8x14 ]"
  chk "... a font-name with Pango's style word (Adwaita Sans Bold 11): the family Adwaita Sans, the title bold as libadwaita's" "grep -qE 'desktop look \(changed .*\): gnome dark, .* title Adwaita Sans 14.7 dp bold \\(/usr/' $O/broker.log"
fi
chk "the desktop's dark theme reaches the world at run time as Android's night mode (UiModeManager: $NIGHT, then $DAY): hello relaunched in the night's configuration ($ND), and back in the day's ($NL2)" "grep -q 'Night mode: yes' <<< '$NIGHT' && grep -q 'Night mode: no' <<< '$DAY' && [ '$ND' -ge 1 ] && [ '$NL2' -ge 1 ]"
# the title's font: the desktop's family as fontconfig matches it (the desktop's own fonts, /usr of the host here), loaded by the
# process that draws the bars (the broker: the file in its mappings)
FONTL=$(grep -oE "desktop look: font [^ ]+ .* is .* /usr/[^ ]+ \(index [0-9]+\)" $O/broker.log | head -1); FONTF=$(sed 's/.* \(\/usr\/[^ ]*\) (index.*/\1/' <<< "$FONTL")
echo "info $FONTL; the broker maps $(tr '\n' ' ' < $O/broker-fonts.txt 2>/dev/null)" >> $O/summary.txt
if [ $C = kwin ]; then FAM='Noto Sans:weight=regular is Noto Sans'; else FAM='Adwaita Sans:weight=bold is Adwaita Sans'; fi
chk "the title in the desktop's font: fontconfig matches the family ($FAM), the broker, which draws the bars, has that file mapped ($FONTF)" "grep -qF 'desktop look: font $FAM ' <<< '$FONTL' && [ -n '$FONTF' ] && grep -qxF '$FONTF' $O/broker-fonts.txt"
chk "the navigation bar as narrow as the caption ($NAV px, caption $CAP px), hello's navigationBars insets the same ($NB)" "[ -n '$NAV' ] && [ '$NAV' = '$CAP' ] && [ '$NB' = '$NAV' ]"
chk "the mouse's back side buttons (BTN_SIDE, BTN_BACK) are Back at hello (AOSP's input reader)" "[ $B1 -ge $((B0 + 2)) ]"
chk "the shortcut Alt+Left (AOSP's custom input gesture Back, the desktop role's handler): Back at hello, the key not at hello" "grep -q 'desktop back: key gesture Back' $O/broker.log && [ $B2 -gt $B1 ] && [ $KL = 0 ]"
chk "... another key (Alt+Right) arrives at hello" "grep -q 'HELLO key down KEYCODE_DPAD_RIGHT' $L"
chk "... a shortcut AOSP reserves (Meta+Escape) is refused, the one before stays" "grep -q 'backkey: META+ESCAPE is taken' $O/key-2.txt && ! grep -q 'desktop back: shortcut META+ESCAPE (' $O/broker.log"
chk "... none: Alt+Left arrives at hello as the key, no Back" "[ \$(n 'HELLO key down KEYCODE_DPAD_LEFT') -gt $nl ] && [ $B3 = $B2 ]"
chk "the swipe off (the default): a swipe from the edge is no Back" "[ $B4 = $B3 ]"
chk "the swipe on: from the left edge Back (the pointer taken from hello: ACTION_CANCEL), from the right edge Back" "grep -q 'desktop back: swipe Back of task $T1' $O/broker.log && [ $B5 -gt $B4 ] && [ $NC -ge 1 ] && [ $B6 -gt $B5 ]"
chk "... a swipe in the middle of the window is hello's, no Back" "[ $B7 = $B6 ]"
if [ $C = kwin ]; then
  echo "info drag with KWin's translucency (hello #2a7f62 on black, 50 %: #153f31): $(tr '\n' ' ' < $O/drag.txt)" >> $O/summary.txt
  chk "3al: while the window is resized KWin's translucency holds in every screenshot (#153f31, none more opaque)" "[ \$(grep -c . $O/drag.txt) = 8 ] && ! awk '{print \$2}' $O/drag.txt | while read c; do near \"\$c\" 153f31 4 || echo bad; done | grep -q bad"
fi
chk "every process ended with the test: the world's and the compositor" "! pgrep -s $BW > /dev/null && ! kill -0 $KP 2>/dev/null"
grep -E 'hwc3-wayland|HELLO (key|back|touch ACTION_CANCEL)|desktop (back|look|tasks: back)|window bar' $L $O/broker.log | cut -c1-240 > $O/windowback.txt
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H
cat $O/summary.txt
exit $ok

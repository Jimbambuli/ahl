#!/bin/bash
# Smoke test "windowbar": the desktop's side of a window's bar in the Wayland bridge (AHL 8.3 §7; the bar itself is drawn by
# the world's side), in a test session of its own as window.sh (KWin, or Mutter with AHL_TEST_COMPOSITOR=mutter):
#  - the decoration the user's window bar asks for (ahl.DesktopTasks "decoration ID client|server", AppConfig.bar): hello
#    with the window bar "back" (set before its start; the default is "system", the desktop's), drawn by the world: client
#    side; KWin agrees (xdg-decoration), Mutter has no xdg-decoration (the window decorates itself). The bridge tells the broker what the compositor does;
#  - a window that decorates itself has the bridge's shadow and a resize band around it (its toplevel's surface is larger than
#    the window, the window geometry is the window, as GTK's client-side decorations): a click in the window arrives at the
#    same place of hello's activity; a drag on the band to the right resizes the window (xdg_toplevel.resize) and the task;
#  - the requests of the window bar (DesktopTasks.request; here the shell's "cmd ahl.desktop_tasks request"): move and resize
#    from the user's held press, the desktop's window menu, maximize (the state comes back to the broker: "state ID
#    maximized", no shadow), unmaximize, minimize;
#  - the user changes the window bar while the app runs (KWin): "system" asks for the compositor's decoration (server side,
#    no shadow), "back" again for the world's; Mutter keeps the window's own;
#  - the window's icon (xdg-toplevel-icon-v1): the icon of the app's activity from the broker on each toplevel; KWin's title bar
#    (bar "system") shows it, not its own icon of an app id without a desktop entry; Mutter has no such protocol;
#  - the world's bars (ahl.WindowBar, overlays of the task): the caption with Back of the bar "back" (its height, hello's
#    captionBar insets; the app's icon at its start, Back right of it, none in the caption without Back; a click on Back is
#    KEYCODE_BACK at hello's OnBackInvokedCallback; the secondary button on the title opens the desktop's window menu;
#    a drag on the title moves the
#    window; its maximize button maximizes and restores; it follows the window's size), "system" (KWin: none; Mutter: the
#    caption without Back), "nav" (the navigation bar at the bottom: hello's navigationBars insets, none with the other
#    bars; Back, Home minimizes); one process of hello all along;
#  - resizing (pendency 3r): a drag of the window's edge, 60 steps of 16 ms (a pointer at 60 Hz) on the compositor's border
#    (KWin, bar "system") and on the bridge's band (bar "back", KWin and Mutter): the desktop's sizes, the sizes hello's
#    window showed, the sizes shown per second during the drag and the time from the last size asked for to it on the window
#    (summary "resize ..."; the check: the last size within 1.5 s, as window.sh).
#  - the bars' texts that the framework does not have (the buttons' accessibility texts, as WMShell's caption and SystemUI's
#    navigation bar) in the starter app's language: the world in German (the desktop's language de_CH), the stand-in
#    starter's German texts (owner's decision 17.12.2026, G11);
#  - the desktop's scale changed while the app runs (KWin, 1 -> 1.5): the density follows, the window keeps its logical size
#    (its task gets the pixels of it at the new scale).
# usage: windowbar.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; P=io.github.jimbambuli.ahl.hello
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
  --setenv LANG de_CH.UTF-8   # the world's language German (the bars' texts)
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
shell config put $P bar back > $O/config-0.txt 2>&1   # the world's caption (the default is the desktop's, system)
shell start $P > $O/start.txt 2>&1
waitfor 'HELLO onResume' 60 && waitfor "hwc3-wayland: task [0-9]+: app $P " 20
T1=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | head -1 | awk '{print $3}' | tr -d :)
waitfor "hwc3-wayland: -> broker: shown $T1( |\$)" 20; sleep 2; shot one
# a click in the middle of hello's pixels: the same place in hello's activity (the window lies at the shadow's margin)
read -r X Y W Hh < <(area one)
[ -n "$Hh" ] && input abs $((X + W / 2)) $((Y + Hh / 2)) sleep 80 btn 272 1 sleep 50 btn 272 0 sleep 300
waitfor "HELLO touch ACTION_UP at [0-9]+,[0-9]+ task $T1" 5
read -r TW TH < <(at $T1)
TX=$(grep -oE "HELLO touch ACTION_DOWN at [0-9]+,[0-9]+ task $T1" $L | tail -1 | awk '{split($5, p, ","); print p[1], p[2]}')

# the world's caption (ahl.WindowBar): its height from the broker; hello's insets; Back, a drag, maximize and restore on it
bwait() { for i in $(seq $(( $2 * 10 ))); do [ $(grep -cE "$1" $O/broker.log) -ge ${3:-1} ] && return 0; sleep 0.1; done; return 1; }
click() { input abs $1 $2 sleep 80 btn 272 1 sleep 60 btn 272 0 sleep 300; }
bwait "window bar: task $T1 \(bar back, decoration [a-z?]+\): caption [0-9]+ px with Back" 10
CAP=$(grep -oE "window bar: task $T1 \(bar back, decoration [a-z?]+\): caption [0-9]+ px with Back" $O/broker.log | head -1 | grep -oE '[0-9]+ px' | cut -d' ' -f1)
read -r X Y W Hh < <(area one); X0=$X Y0=$Y Hh0=$Hh
# the app's icon at the caption's start, Back right of it (their places in the caption, from the broker)
read -r IC IX BKW BKX < <(sed -n "s/.*window bar: task $T1: caption: the app's icon \([0-9]*\) px at \([0-9]*\), Back \([0-9]*\) px at \([0-9]*\)\$/\1 \2 \3 \4/p" $O/broker.log | head -1)
# SHOT [ROWS]: the pixels of the icon's square in the caption (ROWS: of its upper rows only, above a title's letters) that are not
# the caption's colour (its colour: 2 px below the window's top, in the middle)
iconpx() { python3 -I -c 'import sys; from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB"); x, y, n, bx, by, rows = [int(a) for a in sys.argv[2:8]]; bg = im.getpixel((bx, by))
print(sum(1 for i in range(n) for j in range(rows) if max(abs(a - b) for a, b in zip(im.getpixel((x + i, y + j)), bg)) > 24))' \
  $O/shot-$1.png $((X + IX)) $(( $(cy) - IC / 2 )) $IC $((X + W / 2)) $(( $(cy) - CAP / 2 + 2 )) ${2:-$IC} 2>/dev/null; }
# SHOT: the icon's main colour in the caption (RRGGBB, the median of its pixels that are neither the caption's colour nor white)
iconcol() { python3 -I -c 'import sys, statistics; from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB"); x, y, n, bx, by = [int(a) for a in sys.argv[2:7]]; bg = im.getpixel((bx, by))
p = [im.getpixel((x + i, y + j)) for i in range(n) for j in range(n)]
p = [c for c in p if max(abs(a - b) for a, b in zip(c, bg)) > 24 and sum(c) < 600]
print("%02x%02x%02x" % tuple(int(statistics.median(c[k] for c in p)) for k in range(3)))' \
  $O/shot-$1.png $((X + IX)) $(( $(cy) - IC / 2 )) $IC $((X + W / 2)) $(( $(cy) - CAP / 2 + 2 )) 2>/dev/null; }
# SHOT X Y W RRGGBB: the pixels of that colour (+-28 each) in the title bar KWin draws (bar "system"): left of the middle of
# hello's colour (X Y W), above it (hello's own bar and KWin's title bar there)
titlepx() { python3 -I -c 'import sys; from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB"); x, y, w, c = int(sys.argv[2]), int(sys.argv[3]), int(sys.argv[4]), sys.argv[5]
col = tuple(int(c[k:k + 2], 16) for k in (0, 2, 4))
print(sum(1 for i in range(max(x - 8, 0), x + w // 2) for j in range(max(y - 400, 0), y - 4) if max(abs(a - b) for a, b in zip(im.getpixel((i, j)), col)) <= 28))' \
  $O/shot-$1.png $2 $3 $4 $5 2>/dev/null; }
sh activity broadcast -a io.github.jimbambuli.ahl.hello.BACK_CALLBACK -p $P > $O/back-callback.txt 2>&1; waitfor "HELLO back callback registered" 10
# the caption's middle line on the screen: hello's colour spans the window's width and reaches its bottom (the task's height above it)
cy() { local tw th; read -r tw th < <(at $T1); echo $((Y + Hh - th + CAP / 2)); }
if [ -n "$CAP" ] && [ -n "$Hh" ] && [ -n "$BKX" ]; then
  input abs $((X + W / 2)) $((Y + Hh / 2)) sleep 300; shot cap; ICB=$(iconpx cap); ICT=$(iconpx cap $((IC / 4))); ICC=$(iconcol cap)
  click $((X + BKX + BKW / 2)) $(cy); waitfor "HELLO back invoked task $T1" 5   # Back
  # the secondary button on the title: the desktop's window menu there (Escape closes it)
  input abs $((X + W / 2)) $(cy) sleep 80 btn 273 1 sleep 60 btn 273 0 sleep 500 key 1 1 sleep 40 key 1 0 sleep 300
  bwait "window bar: task $T1: menu [0-9]+ [0-9]+" 5
  a=(abs $((X + W / 2)) $(cy) sleep 80 btn 272 1 sleep 60); for i in $(seq 25); do a+=(abs $((X + W / 2 - 4 * i)) $(( $(cy) - 2 * i)) sleep 16); done
  input "${a[@]}" btn 272 0 sleep 300; sleep 1; shot capmoved   # the title: a drag by -100,-50 moves the window
  read -r X Y W Hh < <(area capmoved)
  click $((X + W - 3 * CAP / 2)) $(cy)   # maximize
  waitfor "hwc3-wayland: -> broker: state $T1 maximized" 10; sleep 2; shot capmax
  read -r X Y W Hh < <(area capmax)
  click $((X + W - 3 * CAP / 2)) $(cy)   # restore
  waitfor "hwc3-wayland: -> broker: state $T1\$" 10; sleep 2
fi

# a resize of the window: NAME MODE: "edge" a drag of its right edge, 60 steps of 16 ms (+4 px each; KWin: 2 px right of its
# window geometry, by scripting; Mutter: 6 px right of hello's pixels in the screenshot, within the band); "keys" Mutter's
# key binding Alt+F8 and 30 presses of the arrow key right, 20 ms apart (as window.sh)
drive() { python3 -I $B/appdrive.py $O $L $O $F $P "$@"; }
drag() {
  wc -l < $L > $O/drag-$1.from
  if [ $2 = keys ]; then
    local a=("key 56 1" "key 66 1" "sleep 40" "key 66 0" "key 56 0" "sleep 300"); for i in $(seq 30); do a+=("key 106 1" "key 106 0" "sleep 20"); done
    seat "${a[@]}" "key 28 1" "key 28 0" "sleep 300"
  elif [ $C = kwin ]; then drive "edge:240,60,16" > $O/drive-$1.txt 2>&1
  else
    read -r X Y W Hh < <(area $1); [ -n "$Hh" ] || return
    local x=$((X + W + 6)) y=$((Y + Hh / 2)) a=(abs $((X + W + 6)) $((Y + Hh / 2)) sleep 200 btn 272 1 sleep 50)
    for i in $(seq 60); do a+=(abs $((x + 4 * i)) $y sleep 16); done
    input "${a[@]}" btn 272 0 sleep 300
  fi
  sleep 3
  python3 -I - $L $T1 $(cat $O/drag-$1.from) > $O/resize-$1.txt 2>&1 <<'PY'
import re, sys, statistics
t = lambda l: (lambda h, m, s: h * 3600 + m * 60 + s)(*[float(x) for x in re.match(r"\S+ (\d+):(\d+):([\d.]+)", l).groups()])
ls = [l for l in open(sys.argv[1], errors="replace")][int(sys.argv[3]):]
ls = [l for l in ls if re.match(r"\d\d-\d\d \d", l)]
task = sys.argv[2]
asked = [(t(l), m.group(1)) for l in ls for m in [re.search(r"hwc3-wayland: -> broker: resize %s (\d+ \d+)" % task, l)] if m]
shown = [(t(l), "%s %s" % (m.group(1), m.group(2))) for l in ls for m in [re.search(r"hwc3-wayland: task %s at \d+,\d+ (\d+)x(\d+)" % task, l)] if m]
if not asked: print("sizes 0 shown 0 fps 0 last never"); sys.exit(0)
t0, t1 = asked[0][0], asked[-1][0]
last = asked[-1][1]
at = next((s for s, size in shown if size == last and s >= t1 - 0.001), None)
during = [s for s, _ in shown if t0 <= s <= (at if at else t1)]
span = (at if at else t1) - t0
lat = []   # each size shown: the time since the desktop asked for it (its last ask before)
for s, size in shown:
    before = [a for a, sz in asked if sz == size and a <= s]
    if before: lat.append(s - before[-1])
print("sizes %d shown %d over %.2f s fps %.1f last %s after %s median-latency %s s" % (len(asked), len(during), span,
      len(during) / span if span > 0 else 0, last.replace(" ", "x"), "%.2f s" % (at - t1) if at else "never",
      "%.3f" % statistics.median(lat) if lat else "-"))
PY
}

if [ $C = kwin ]; then   # the compositor's border first (the bar "system": KWin decorates)
  shell config put $P bar system > $O/config-1.txt 2>&1
  waitfor "hwc3-wayland: task $T1: decoration server side" 10; sleep 1; shot sys
  read -r SX SY SW SH < <(area sys); [ -n "$SH" ] && [ -n "$ICC" ] && ICK=$(titlepx sys $SX $SY $SW $ICC)
  drag sys edge
  shell config put $P bar back > $O/config-2.txt 2>&1
  waitfor "hwc3-wayland: task $T1: decoration client side" 10 2; sleep 1
else   # Mutter "system": the world's caption without Back (no xdg-decoration)
  shell config put $P bar system > $O/config-1.txt 2>&1
  bwait "window bar: task $T1 \(bar system, decoration client\): caption [0-9]+ px without Back" 10
  sleep 1; shot nobk; read -r X Y W Hh < <(area nobk); [ -n "$IC" ] && ICS=$(iconpx nobk $((IC / 4)))
  shell config put $P bar back > $O/config-2.txt 2>&1
  bwait "window bar: task $T1 \(bar back, decoration client\): caption [0-9]+ px with Back" 10 2; sleep 1
fi
[ $C = mutter ] && { shot keys; drag keys keys; }   # Mutter's own resize (no band before FL1: the comparison)
shot band; drag band edge   # on the bridge's band, right of the window
read -r BW BH < <(at $T1); CW=$(grep -oE "window bar: task $T1: caption [0-9]+x" $O/broker.log | tail -1 | grep -oE '[0-9]+x' | tr -d x)
sleep 1; shot req
# the window bar's requests, from a press the user holds in the window (its serial): move by 100,50, resize by 100 to the right
read -r X Y W Hh < <(area req)
hold() {   # WHAT ARGS...: press in the window (the middle; edge: 3 px within its right edge, as a resize handle of a bar),
  # ask, then the pointer moves 100,50 in 25 steps of 16 ms and lets go
  local cx=$((X + W / 2)) cy=$((Y + Hh / 2)) a=()
  [ $1 = edge ] && cx=$((X + W - 3))
  for i in $(seq 25); do a+=(abs $((cx + 4 * i)) $((cy + 2 * i)) sleep 16); done
  if [ $C = kwin ]; then
    $F abs $cx $cy sleep 80 btn 272 1 sleep 4000 "${a[@]}" btn 272 0 sleep 300 & local fp=$!
    sleep 1; sh ahl.desktop_tasks request $T1 "$@" >> $O/requests.txt 2>&1; wait $fp
  else
    seat "abs $cx $cy" "sleep 80" "btn 272 1" "sleep 300"
    sh ahl.desktop_tasks request $T1 "$@" >> $O/requests.txt 2>&1; sleep 0.5
    input "${a[@]}" btn 272 0 sleep 300
  fi
}
hold move; sleep 1; shot moved
read -r X Y W Hh < <(area moved)
nr=$(grep -c "hwc3-wayland: -> broker: resize $T1 " $L)
hold edge 8; sleep 2; shot edged
read -r X Y W Hh < <(area edged)
# the desktop's window menu at 10,10 of the window, then Escape closes it
hold menu 10 10; sleep 1; shot menu; input key 1 1 sleep 40 key 1 0 sleep 300
sh ahl.desktop_tasks request $T1 maximize on >> $O/requests.txt 2>&1
waitfor "hwc3-wayland: -> broker: state $T1 maximized" 10; sleep 2; shot max
sh ahl.desktop_tasks request $T1 maximize off >> $O/requests.txt 2>&1
waitfor "hwc3-wayland: -> broker: state $T1\$" 10; sleep 2; shot unmax
# the navigation bar (the window bar "nav"): its height, hello's insets, Back and Home on it
NL=$(wc -l < $L)   # the log before the bar nav: the bars back and system
shell config put $P bar nav > $O/config-3.txt 2>&1
bwait "window bar: task $T1 \(bar nav, decoration [a-z?]+\): .*navigation bar [0-9]+ px" 10; sleep 2; shot nav
NAV=$(grep -oE "window bar: task $T1 \(bar nav, decoration [a-z?]+\): .*navigation bar [0-9]+ px" $O/broker.log | head -1 | grep -oE '[0-9]+ px$' | cut -d' ' -f1)
read -r X Y W Hh < <(area nav)
sh activity broadcast -a io.github.jimbambuli.ahl.hello.BACK_CALLBACK -p $P >> $O/back-callback.txt 2>&1   # (maximized: hello was made again)
waitfor "HELLO back callback registered" 10 2
# the keys: Back in the middle of the left part (weights .5, 1; Home 70 dp wide), Home in the middle; the bar lies below hello's
# colour (hello's content ends above it: its navigationBars insets)
if [ -n "$NAV" ] && [ -n "$Hh" ]; then
  click $((X + (W - 70) / 3)) $((Y + Hh + NAV / 2)); waitfor "HELLO back invoked task $T1" 5 2
  click $((X + W / 2)) $((Y + Hh + NAV / 2)); waitfor "HELLO onStop task $T1" 5
fi
sh ahl.desktop_tasks request $T1 minimize >> $O/requests.txt 2>&1; sleep 2; shot min
sh ahl.desktop_tasks request 99999 move >> $O/requests.txt 2>&1   # no such window
sh ahl.desktop_tasks request $T1 fly >> $O/requests.txt 2>&1      # no such request
if [ $C = kwin ]; then   # the desktop's scale changed while hello runs (KWin's display settings): 1 -> 1.5
  drive "minimize:0" > $O/drive-scale.txt 2>&1; sleep 2; shot sc1; read -r _ _ SW1 _ < <(area sc1); read -r SP1 SH1 < <(at $T1)
  NS=$(wc -l < $L); kscreen-doctor output.1.scale.1.5 > $O/scale.txt 2>&1
  waitfor "HELLO density 240 task $T1" 20; for i in $(seq 100); do read -r SP2 _ < <(at $T1); [ "$SP2" != "$SP1" ] && break; sleep 0.1; done
  sleep 2; shot sc2; read -r _ _ SW2 _ < <(area sc2); read -r SP2 SH2 < <(at $T1)
fi

touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done
[ $C = mutter ] && { exec 7>&-; wait $MS 2>/dev/null; kill $WPP $PWP 2>/dev/null; wait $WPP $PWP 2>/dev/null; }
kill $KP 2>/dev/null; wait $KP 2>/dev/null
grep -E 'hwc3-wayland|HELLO (touch|onResume|onDestroy|window)|desktop tasks' $L $O/broker.log | cut -c1-240 > $O/windowbar.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
echo "compositor $C" >> $O/summary.txt
if [ $C = kwin ]; then
  chk "hello's window bar (back, its setting) asks for client side; KWin agrees, the bridge tells the broker" "grep -q 'desktop tasks: task $T1 ($P) window bar back: decoration client' $O/broker.log && grep -q 'hwc3-wayland: task $T1: decoration client side (asked for client side)' $L && grep -q 'desktop tasks: decoration $T1 client' $O/broker.log"
else
  chk "hello's window decorates itself: Mutter has no xdg-decoration, the bridge tells the broker" "grep -q 'hwc3-wayland: connected; decoration no' $L && grep -q 'hwc3-wayland: task $T1: decoration client side (the compositor has no xdg-decoration)' $L && grep -q 'desktop tasks: decoration $T1 client' $O/broker.log"
fi
chk "... with the bridge's shadow and resize band around it" "grep -q 'hwc3-wayland: task $T1: decorates itself: a shadow and a resize band around it' $L"
read -r CX CY <<< "$TX"; read -r X Y W Hh < <(area one)
# hello's colour spans its window's width and reaches its bottom: the click's place in the window is X: W / 2, Y: TH - H / 2
chk "a click in the middle of hello's colour ($CX,$CY) arrives there in hello's activity (${TW}x$TH)" "[ -n '$CY' ] && [ -n '$TH' ] && [ -n '$Hh' ] && awk -v x=$CX -v y=$CY -v w=$TW -v h=$TH -v a=$Hh 'BEGIN {exit !(x > w / 2 - 6 && x < w / 2 + 6 && y > h - a / 2 - 6 && y < h - a / 2 + 6)}'"
RB=$(cat $O/resize-band.txt 2>/dev/null)
chk "a drag on the band right of the window resizes it from its right edge: $RB" "grep -q 'hwc3-wayland: task $T1: resize from the band, edges 8' $L && grep -qE 'last [0-9]+x[0-9]+ after [0-9.]+ s' <<< '$RB' && awk -v t=\$(sed -n 's/.* after \\([0-9.]*\\) s.*/\\1/p' <<< '$RB') 'BEGIN {exit !(t <= 1.5)}'"
[ $C = kwin ] && echo "info resize on KWin's border (bar system): $(cat $O/resize-sys.txt 2>/dev/null)" >> $O/summary.txt
[ $C = mutter ] && echo "info resize by Mutter's keys (Alt+F8): $(cat $O/resize-keys.txt 2>/dev/null)" >> $O/summary.txt
# Mutter takes the keyboard at Alt+F8 with Alt held (hello has its press, the release goes to Mutter): wl_keyboard.leave lets
# go of it for Android, no key repeats of a held Alt (then Escape would be Alt+Escape, HOME: Generic.kcm)
AR=$(grep -c "HELLO key down KEYCODE_ALT_LEFT task $T1" $L)
[ $C = mutter ] && chk "the desktop took the keyboard while Alt was held (Alt+F8): Android let go of it ($AR presses of Alt at hello, no repeats)" "[ $AR -ge 1 ] && [ $AR -le 2 ] && grep -q 'HELLO key up KEYCODE_ALT_LEFT task $T1' $L"
echo "info resize on the bridge's band: $RB" >> $O/summary.txt
read -r MX MY _ _ < <(area moved); read -r RX RY _ _ < <(area req)
chk "the bar's request move, from the held press: the window followed the pointer by 100,50 (from $RX,$RY to $MX,$MY)" "grep -q 'hwc3-wayland: task $T1: move 0 0 asked of the desktop' $L && [ -n '$MY' ] && [ -n '$RY' ] && awk -v d=\$(( MX - RX )) -v e=\$(( MY - RY )) 'BEGIN {exit !(d > 90 && d < 110 && e > 40 && e < 60)}'"
read -r _ _ EW _ < <(area edged); read -r _ _ MW _ < <(area moved)
LE=$(sed -n '/edge 8 0 asked of the desktop/,/menu 10 10 asked/p' $L | grep -oE "hwc3-wayland: -> broker: resize $T1 [0-9]+ [0-9]+" | tail -1 | awk '{print $6"x"$7}')
chk "the bar's request edge 8 (right), from the held press: the desktop resizes the window, the task follows to the desktop's last size $LE (hello's colour $MW -> $EW wide)" "grep -q 'hwc3-wayland: task $T1: edge 8 0 asked of the desktop' $L && [ \$(grep -c 'hwc3-wayland: -> broker: resize $T1 ' $L) -gt $nr ] && [ -n '$LE' ] && sed -n '/edge 8 0 asked of the desktop/,\$p' $L | grep -q 'hwc3-wayland: task $T1 at [0-9]*,[0-9]* $LE' && [ -n '$EW' ] && [ -n '$MW' ] && [ '$EW' -gt '$MW' ]"
echo "info the request edge: the pointer moved 100 px right; the window grew from $MW to $EW (hello's colour)" >> $O/summary.txt
chk "the bar's request menu: the desktop's window menu at 10,10, the connection holds" "grep -q 'hwc3-wayland: task $T1: menu 10 10 asked of the desktop' $L && ! sed -n '/menu 10 10 asked of the desktop/,/minimize 0 0 asked of the desktop/p' $L | grep -q 'the compositor.s connection broke'"
chk "the bar's request maximize on: the desktop maximizes, the state comes back to the broker, no shadow" "grep -q 'desktop tasks: state $T1 maximized' $O/broker.log && sed -n '/broker: state $T1 maximized/,\$p' $L | grep -q 'hwc3-wayland: task $T1: no shadow'"
chk "... maximize off: restored, the shadow again" "grep -qE 'desktop tasks: state $T1\$' $O/broker.log && sed -n '/broker: state $T1\$/,\$p' $L | grep -q 'hwc3-wayland: task $T1: decorates itself'"
chk "the bar's request minimize: the window is not shown any more" "grep -q 'hwc3-wayland: task $T1: minimize 0 0 asked of the desktop' $L && [ -s $O/areas-unmax.txt ] && grep -q '^area ' $O/areas-unmax.txt && ! grep -q '^area ' $O/areas-min.txt"
chk "requests for no window or of no kind fail (the shell's Failure)" "[ \$(grep -c '^Success' $O/requests.txt) = 6 ] && [ \$(grep -c '^Failure' $O/requests.txt) = 2 ]"
if [ $C = kwin ]; then
  chk "the user's change of the bar while hello runs: system asks KWin to decorate (server side, no shadow), back again for the world's (client side, the shadow)" "grep -q 'desktop tasks: task $T1 ($P) window bar system: decoration server' $O/broker.log && grep -q 'desktop tasks: decoration $T1 server' $O/broker.log && grep -q 'desktop tasks: task $T1 ($P) window bar back: decoration client' $O/broker.log && [ \$(grep -c 'desktop tasks: decoration $T1 client' $O/broker.log) -ge 2 ] && grep -q 'hwc3-wayland: task $T1: no shadow' $L"
fi
CAPL="window bar: task $T1 \\(bar back, decoration client\\): caption $CAP px with Back"
chk "the world's caption ($CAP px, AOSP's desktop header) with Back over hello's window: the bar back, the compositor's decoration client" "[ -n '$CAP' ] && grep -qE '$CAPL' $O/broker.log"
chk "... the app's icon at its start ($IC px at $IX: $ICB of its pixels are not the caption's colour), Back right of it (at $BKX)" "[ -n '$IC' ] && [ '${BKX:-0}' -ge \$(( IX + IC )) ] && [ '${ICB:-0}' -gt \$(( IC * IC / 4 )) ]"
[ $C = mutter ] && chk "the window's icon: Mutter has no xdg-toplevel-icon-v1, the bridge says so (the desktop's icon for the app id)" "grep -q 'the compositor has no xdg-toplevel-icon-v1' $L && ! grep -q 'hwc3-wayland: task $T1: icon ' $L"
[ $C = mutter ] && chk "... the caption without Back (the bar system) has no icon: the caption's colour in the upper rows of that square ($ICS other pixels; with Back $ICT)" "[ -n '$IC' ] && [ '${ICS:-999}' = 0 ] && [ '${ICT:-0}' -gt \$(( IC * (IC / 4) / 4 )) ]"
chk "... hello's insets: captionBar $CAP at the top (force-consumed: its content below)" "grep -q 'HELLO insets captionBar Insets{left=0, top=$CAP, right=0, bottom=0}' $L"
chk "... a click on its Back is KEYCODE_BACK at hello (OnBackInvokedCallback), not a touch of hello" "grep -q 'window bar: task $T1: Back (caption)' $O/broker.log && grep -q 'HELLO back invoked task $T1' $L && ! sed -n '/HELLO back callback registered/,/HELLO back invoked/p' $L | grep -q 'HELLO touch'"
read -r MX MY _ _ < <(area capmoved)
RM=$(grep -oE "window bar: task $T1: menu [0-9]+ [0-9]+" $O/broker.log | head -1 | awk '{print $6, $7}')
chk "... the secondary button on its title: the desktop's window menu at that point of the window (${RM:-none})" "[ -n '$RM' ] && grep -q 'hwc3-wayland: task $T1: menu $RM asked of the desktop' $L"
chk "... a drag on its title moves the window by -100,-50 (less the touch slop where the desktop takes the pointer later; from $X0,$Y0 to $MX,$MY)" "grep -q 'window bar: task $T1: move' $O/broker.log && [ -n '$MY' ] && [ -n '$Y0' ] && awk -v d=\$(( MX - X0 )) -v e=\$(( MY - Y0 )) 'BEGIN {exit !(d < -80 && d > -110 && e < -35 && e > -60)}'"
chk "... its maximize button maximizes the window, the same button restores it" "grep -q 'window bar: task $T1: maximize on' $O/broker.log && grep -q 'window bar: task $T1: maximize off' $O/broker.log && grep -q 'desktop tasks: state $T1 maximized' $O/broker.log"
chk "... it follows the window's size: its width the task's after the drag on the band ($CW, task $BW)" "[ -n '$CW' ] && [ '$CW' = '$BW' ]"
if [ $C = kwin ]; then
  chk "the window's icon (xdg-toplevel-icon-v1): the bridge sets the icon of hello's activity, the broker drew it (256 px)" "grep -q 'desktop tasks: task $T1 icon of $P/.Main 256 px' $O/broker.log && grep -q 'hwc3-wayland: task $T1: icon 256x256 (xdg-toplevel-icon-v1)' $L"
  chk "... KWin's title bar (bar system) shows it: ${ICK:-?} pixels of the icon's colour ${ICC:-?} (the world's caption) where KWin draws the window's icon" "[ '${ICK:-0}' -ge 60 ]"
  chk "the bar system on KWin: no caption of the world (KWin decorates), hello's captionBar 0; back: the caption again" "grep -q 'window bar: task $T1 (bar system, decoration server): no caption' $O/broker.log && grep -q 'HELLO insets captionBar Insets{left=0, top=0, right=0, bottom=0}' $L && [ \$(grep -cE '$CAPL' $O/broker.log) -ge 2 ]"
else
  chk "the bar system on Mutter (no xdg-decoration): the world's caption without Back; back: with Back again" "grep -qE 'window bar: task $T1 \\(bar system, decoration client\\): caption $CAP px without Back' $O/broker.log && [ \$(grep -cE '$CAPL' $O/broker.log) -ge 2 ]"
fi
chk "the bar nav: a navigation bar of $NAV px over the window's bottom" "[ -n '$NAV' ]"
chk "the bars' texts in the starter's language (the world German, the stand-in starter's texts): the caption's buttons «Hello minimieren», «Hello maximieren», «Hello schliessen», maximized «Hello wiederherstellen»; the navigation bar's Home «Startbildschirm», Overview «Übersicht»" \
  "grep -qF 'window bar: task $T1: caption texts back «' $O/broker.log && grep -qF 'minimize «Hello minimieren», maximize «Hello maximieren», close «Hello schliessen»' $O/broker.log && grep -qF 'maximize «Hello wiederherstellen»' $O/broker.log && grep -qF 'window bar: task $T1: navigation bar texts back «' $O/broker.log && grep -qF 'home «Startbildschirm», overview «Übersicht»' $O/broker.log"
# the task's navigation bar is the floating window's as its caption (frameworks-base-0024); the bars back and system have none
NB=$(sed -n "$((NL + 1)),\$p" $L | grep -oE "HELLO insets .* navigationBars Insets\{left=0, top=0, right=0, bottom=[0-9]+\} task $T1" | grep -oE 'bottom=[0-9]+' | cut -d= -f2 | sort -n | tail -1)
chk "... hello's insets: navigationBars ${NB:-?} at the bottom; with the bars back and system 0" "[ -n '$NB' ] && [ '$NB' -gt 0 ] && head -n $NL $L | grep -q 'HELLO insets .* task $T1' && ! head -n $NL $L | grep 'HELLO insets .* task $T1' | grep -qv 'navigationBars Insets{left=0, top=0, right=0, bottom=0}'"
chk "... its Back is KEYCODE_BACK at hello, its Home minimizes the window (hello onStop)" "grep -q 'window bar: task $T1: Back (navigation bar)' $O/broker.log && [ \$(grep -c 'HELLO back invoked task $T1' $L) -ge 2 ] && grep -q 'window bar: task $T1: Home (navigation bar): minimize' $O/broker.log && grep -q 'HELLO onStop task $T1' $L"
if [ $C = kwin ]; then
  chk "the desktop's scale 1 -> 1.5 while hello runs: the bridge tells it (180/120), the density 240 dpi, hello's activity at 240 dpi" "sed -n '$((NS + 1)),\$p' $L | grep -q 'hwc3-wayland: -> broker: scale 180' && grep -qE 'desktop tasks: the desktop.s scale 1.5: density 240 dpi' $O/broker.log && grep -q 'HELLO density 240 task $T1' $L"
  chk "... the window keeps its logical size: hello's task ${SP1:-?} -> ${SP2:-?} px wide (x 1.5), its colour on the screen ${SW1:-?} -> ${SW2:-?} px (x 1.5)" "[ -n '$SP2' ] && [ -n '$SW2' ] && awk -v a=$SP1 -v b=$SP2 -v c=$SW1 -v d=$SW2 'BEGIN {exit !(b / a > 1.47 && b / a < 1.53 && d / c > 1.44 && d / c < 1.56)}'"
  # the window's size is the task's (SurfaceFlinger's bounds of it), not that of the layers of a frame: while Android makes
  # hello's activity again at the new density, a frame has the navigation bar alone (it was 60 px high, AHL 8.3 §7)
  SZ=$(sed -n "$((NS + 1)),\$p" $L | grep -oE "hwc3-wayland: task $T1 at -?[0-9]+,-?[0-9]+ [0-9]+x[0-9]+" | awk '{print $6}' | tr '\n' ' ')
  chk "... the window has its task's size all along, none smaller than before (${SP1:-?}x${SH1:-?}): $SZ" "[ -n '$SH1' ] && [ -n '$SZ' ] && ! tr ' x' '\n ' <<< '$SZ' | awk -v w=$SP1 -v h=$SH1 'NF == 2 && (\$1 < w || \$2 < h) {f = 1} END {exit !f}'"
fi
chk "the bar changed while hello runs: one process of hello all along" "[ \$(grep -a 'HELLO ' $L | awk '{print \$3}' | sort -u | wc -l) = 1 ]"
chk "every process ended with the test: the world's and the compositor" "! pgrep -s $BW > /dev/null && ! kill -0 $KP 2>/dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H
cat $O/summary.txt
exit $ok

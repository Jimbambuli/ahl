#!/bin/bash
# Smoke test "window": the apps' windows on the desktop through the Wayland bridge (AHL draft 7.2 §8, §9), in a test session of
# its own: kwin_wayland --virtual with a private runtime directory on the test bus (data/bus.conf); KWin, the world and every
# process of the session end with the test.
#  - composer3 (ranchu) with its Wayland frame composer is the world's display (no other): hello, installed and started through
#    the unchanged PackageManagerService and ActivityManagerService, is an xdg_toplevel of the desktop named as the app (app id
#    = the package, ahl.DesktopTasks), and the screenshot shows hello's pixels (its background #2a7f62) there;
#  - no dialog of an inconsistent build at boot: the world's VINTF metadata are compatible (VintfObject.verifyBuildAtBoot);
#  - the home task (the starter app's home screen) is no window of the desktop (draft 7.2 §8: every task of an app is one);
#  - the task of a window comes from SurfaceFlinger's layers (the task id WMS sets, frameworks-native-0022). The device is a
#    desktop (the product's PC form factor and freeform window management): tasks are freeform with bounds of their own on a
#    display as large as the desktop's output (ahl.DesktopTasks places a new one at a free place), so a second app (gamepad)
#    is a second toplevel beside hello's;
#  - a click and a key of the desktop's seat arrive in hello (libahl_eventhub -> InputReader -> InputDispatcher -> the activity);
#    after a click on the other app's window (the desktop activates it) a key goes there, not to hello;
#  - the desktop resizes hello's window: the task gets that size (ahl.DesktopTasks -> resizeTask), hello's window too;
#  - closing a window on the desktop removes its task (ActivityTaskManagerService.removeTask): the activity ends, the other
#    app's window stays;
#  - the activation of windows (xdg-activation-v1, §9): the compositor protects the active window (KWin: focus stealing
#    prevention Medium; Mutter: focus-new-windows strict, in the session's own configuration). hello, started from a
#    launcher (testlaunch, with its activation token: what ahl gets as XDG_ACTIVATION_TOKEN), takes the focus from
#    the launcher; gamepad, started by the shell (no token) while the user clicks into hello, appears after that click and
#    does not take the focus: hello keeps the keyboard (Wayland's and Android's focus) and a key goes there; the user's key L
#    in hello starts another app (the start test app): its window takes the focus (a token for that key); hello, behind it,
#    starts a task of its own without the user's input (a broadcast): its window comes without the focus;
#  - a window under another task's on Android's display (that one maximized) keeps its layers, as a desktop program's
#    (owner's decision 20.12.2026, frameworks-native-0050): the desktop's activation of it brings the task to the front;
#    moved to the back by the app (moveTaskToBack), Android hides it and its window is minimized;
#  - the desktop activates a window that is not Android's (KWin: the launcher's): Android's window loses the focus as well
#    (onWindowFocusChanged(false), WindowManager has no focused window), as on a device when the focus goes elsewhere; the
#    desktop's activation of hello's window gives it back (true) (owner's decision 17.12.2026, G8a);
#  - a start by a timer of the active app after the user's key: within AOSP's grace period of 10 s
#    (ActivityTaskManagerService.ACTIVITY_BG_START_GRACE_PERIOD_MS) its window takes the focus with a token for the key,
#    after it the window comes without the focus (owner's decision 17.12.2026, G8b);
#  - HOME (the home key, then the intent HOME) minimizes every window of the world's apps on the desktop, as "show the
#    desktop"; their activities stop behind the home screen, as on a device (owner's decision 17.12.2026, G8c);
#  - a dialog of the system of no task (the crash dialog) is a window of its own: KWin decorates it; Mutter leaves it to the
#    window: the world's caption above the dialog (the system's name; a drag on it moves the window), owner's decision
#    17.12.2026 (G10 A);
#  - the time from the world's start (its first log line) to the first window shown.
# The default policies of both compositors give every new window the focus (KWin: Workspace::mayActivateOnMap at level Low;
# Mutter: window_state_on_map for a window without a user time); the test sets the protecting ones, which decide by the token.
#  - the desktop's wheel over hello's window scrolls there (ACTION_SCROLL, AXIS_VSCROLL at the pointer: the pointer is a mouse
#    tool on the touch screen, frameworks-native-0029); a drag of the window's size (a burst of the desktop's sizes) ends
#    with the task at the last size soon after the last step (ahl.DesktopTasks applies the latest size, not every step);
#  - the desktop's scale (AHL_TEST_SCALE, KWin): the display has the output's pixels, the density is 160 dpi times the scale.
# env AHL_TEST_SCALE=S (KWin only, default 1): the scale of KWin's virtual output (kscreen-doctor).
# env AHL_TEST_REFRESH=HZ (Mutter only, default 60): the rate of Mutter's virtual monitor; KWin's virtual output has its own.
# env AHL_TEST_COMPOSITOR=kwin (default) | mutter: the test session's compositor. Mutter's seat gets its keyboard from a
#   remote desktop session with a screen cast of its monitor (mutterseat.py, over a PipeWire of the session): keys, clicks
#   at points of the monitor, screenshots; Mutter has no scripting: the user's key bindings activate (Alt+Tab), resize
#   (Alt+F8, arrows) and close (Alt+F4) windows, and Mutter places the windows itself (KWin's test moves them side by side).
# usage: window.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; P=io.github.jimbambuli.ahl.hello; E=io.github.jimbambuli.ahl.gamepad
C=${AHL_TEST_COMPOSITOR:-kwin}; SC=${AHL_TEST_SCALE:-1}; case $C in kwin|mutter) ;; *) echo "window.sh: AHL_TEST_COMPOSITOR kwin or mutter" >&2; exit 2;; esac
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
# the compositor's policy that protects the active window (in this session's own configuration); its log tells its focus decisions
mkdir -p $XDG_CONFIG_HOME/glib-2.0/settings
printf '[Windows]\nFocusStealingPreventionLevel=2\n' > $XDG_CONFIG_HOME/kwinrc
# Mutter: strict gives no new window the focus, not even the first: the launcher's window comes up with smart (strict once it
# has its token)
policy() { printf "[org/gnome/desktop/wm/preferences]\nfocus-new-windows='%s'\n" $1 > $XDG_CONFIG_HOME/glib-2.0/settings/keyfile; }
policy smart
# the compositor gets its CPU share first, as a desktop's (user scope with a high CPU weight; without a user manager as before)
UR=/run/user/$(id -u); MS=()
if env XDG_RUNTIME_DIR=$UR DBUS_SESSION_BUS_ADDRESS=unix:path=$UR/bus systemd-run --user --scope -q -p CPUWeight=1000 true > /dev/null 2>&1; then
  MS=(env XDG_RUNTIME_DIR=$UR DBUS_SESSION_BUS_ADDRESS=unix:path=$UR/bus systemd-run --user --scope -q -p CPUWeight=1000 -p CollectMode=inactive-or-failed
    env XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS); fi
if [ $C = kwin ]; then
  QT_LOGGING_RULES="kwin_core.debug=true" KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 "${MS[@]}" kwin_wayland --virtual --no-lockscreen --socket ahlwin --width 1600 --height 1400 > $O/kwin.log 2>&1 & KP=$!
else
  MUTTER_DEBUG=focus,startup,prefs GSETTINGS_BACKEND=keyfile "${MS[@]}" mutter --headless --wayland --no-x11 --wayland-display ahlwin --virtual-monitor 1600x1400@${AHL_TEST_REFRESH:-60} > $O/kwin.log 2>&1 & KP=$!
fi
for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahlwin ] && break; sleep 0.2; done
echo "$C pid $KP nice $(ps -o ni= -p $KP) cgroup $(cat /proc/$KP/cgroup 2>/dev/null) cpu.weight $(cat /sys/fs/cgroup$(sed -n 's/^0:://p' /proc/$KP/cgroup 2>/dev/null)/cpu.weight 2>/dev/null)" > $O/compositor.txt
export WAYLAND_DISPLAY=ahlwin
# the output's scale (KWin: its output management, as the display settings set it), before the world starts
[ $C = kwin ] && [ "$SC" != 1 ] && kscreen-doctor output.1.scale.$SC > $O/scale.txt 2>&1
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind-try /dev/udmabuf /dev/udmabuf --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H
  --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk)   # as sysserv.sh (ahl's world_sandbox); the session's runtime directory is in OUTDIR
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
setsid nice -n 19 "${SB[@]}" bash -c 'bash /app/ahl/broker/device-world.sh & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > '$O'/logcat.txt 2>&1 &
  for i in $(seq '$(( ${AHL_PART_LIMIT:-180} * 10 ))'); do [ -e '$O'/done ] && break; kill -0 $w || break; sleep 0.1; done
  kill $w; wait $w' > $O/broker.log 2>&1 & BW=$!
for i in $(seq 1200); do grep -q 'broker: serving /' $O/broker.log && break; kill -0 $BW 2>/dev/null || break; sleep 0.1; done
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
sh() { timeout 120 bash $B/box.sh am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS
L=$O/logcat.txt
waitfor() { for i in $(seq $(( $2 * 10 ))); do [ $(grep -cE "$1" $L) -ge ${3:-1} ] && return 0; sleep 0.1; done; return 1; }
task() { grep -oE "hwc3-wayland: task [0-9]+: app $1 " $L | head -1 | awk '{print $3}' | tr -d :; }   # the task of PACKAGE's window
drive() { local p=$1; shift; python3 -I $B/appdrive.py $O $L $O $T/own/bin/fakein $p "$@"; }   # KWin script steps on PACKAGE's windows
F=$T/own/bin/fakein   # the desktop's seat: KWin's fake input
wide() { awk -v w=$1 '$1 == "area" && $4 > w - 16 && $4 <= w + 8 {f = 1} END {exit !f}' $2; }   # an area about W wide (8x8 cells, a cell counts when most of it has the colour)
if [ $C = mutter ]; then   # the seat: a remote desktop session of Mutter with a screen cast of its monitor (as KWin's fake input
  # and screenshot), over a PipeWire of the session; WirePlumber links the cast's stream and leaves the computer's devices alone
  mkdir -p $XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d
  printf 'wireplumber.profiles = {\n  main = {\n%s  }\n}\n' "$(for m in alsa alsa-midi bluez bluez-midi v4l2 libcamera; do echo "    monitor.$m = disabled"; done)" \
    > $XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d/no-devices.conf
  pipewire > $O/pipewire.log 2>&1 & PWP=$!
  for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/pipewire-0 ] && break; sleep 0.1; done
  wireplumber > $O/wireplumber.log 2>&1 & WPP=$!
  mkfifo $O/seat.in; AHL_SEAT_SCREEN=1 python3 -I $B/mutterseat.py < $O/seat.in > $O/seat.txt 2>&1 & MS=$!; exec 7> $O/seat.in
  for i in $(seq 100); do grep -q '^ready' $O/seat.txt && break; sleep 0.1; done
fi
seat() { local n=$(grep -c '^done' $O/seat.txt); printf '%s\n' "$@" >&7   # Mutter's seat: lines of mutterseat.py, back when done
  for i in $(seq 300); do [ $(grep -c '^done' $O/seat.txt) -ge $((n + $#)) ] && break; sleep 0.1; done; }
shot() {
  if [ $C = kwin ]; then spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; else seat "shot $O/shot-$1.png"; fi
  python3 -I $B/windowshot.py $O/shot-$1.png 2a7f62 > $O/areas-$1.txt 2>&1
}
key() { if [ $C = kwin ]; then $F key $1 1 sleep 40 key $1 0 sleep 300; else seat "key $1 1" "sleep 40" "key $1 0" "sleep 300"; fi; }
lg() { awk -v p=$1 -v s=$SC 'BEGIN {printf "%d", p / s}'; }   # a screenshot's pixel -> the desktop's logical pixel
click() {   # X Y: a click of the desktop's pointer there (screenshot pixels)
  if [ $C = kwin ]; then $F abs $(lg $1) $(lg $2) sleep 80 btn 272 1 sleep 50 btn 272 0 sleep 300
  else seat "abs $1 $2" "sleep 80" "btn 272 1" "sleep 50" "btn 272 0" "sleep 300"; fi
}
combo() { seat "key $1 1" "key $2 1" "sleep 40" "key $2 0" "key $1 0" "sleep 300"; }   # Mutter: MODIFIER KEY, a key binding
S=io.github.jimbambuli.ahl.st   # the start test app: started by hello
for a in hello gamepad st prov; do sh package install -S $(stat -c %s $B/$a.apk) < $B/$a.apk >> $O/install.txt 2>&1; done
# one task: a toplevel, hello's pixels; started from the launcher with its activation token (as ahl start with
# XDG_ACTIVATION_TOKEN: ahl.Shell.launch)
$T/own/bin/testlaunch $P > $O/launch.txt 2> $O/launch.log & LP=$!
for i in $(seq 100); do grep -q '^token ' $O/launch.txt && break; sleep 0.1; done
TOK=$(sed -n 's/^token //p' $O/launch.txt)
if [ $C = mutter ]; then policy strict; for i in $(seq 50); do grep -qi 'pref.*focus.new.windows' $O/kwin.log && break; sleep 0.1; done; fi
AHL_START_ACTIVATION=$TOK timeout 120 bash $B/box.sh am cmd start $P > $O/start-1.txt 2>&1
waitfor 'HELLO onResume' 60 && waitfor "hwc3-wayland: task [0-9]+: app $P " 20
T1=$(task $P); waitfor "hwc3-wayland: -> broker: shown $T1( |\$)" 20
waitfor "hwc3-wayland: keyboard focus on task $T1\$" 10
sleep 2; shot one
# the desktop activates a window that is not Android's (KWin: the launcher's, scripting as its task bar): hello's window loses
# Android's focus too, WindowManager has no focused window; a click on hello's window (the desktop activates it) gives it back
NWF=$(grep -c "HELLO window focus false task $T1" $L); NWT=$(grep -c "HELLO window focus true task $T1" $L)
if [ $C = kwin ]; then
  python3 -I $B/appdrive.py $O $L $O $F testlaunch minimize:0 >> $O/drive.txt 2>&1
  waitfor "HELLO window focus false task $T1" 10 $((NWF + 1)); sleep 0.5
  timeout 60 bash $B/box.sh am cmd dumpsys window displays > $O/window-away.txt 2>&1
  drive $P "tapxy:60,60" >> $O/drive.txt 2>&1
  waitfor "HELLO window focus true task $T1" 10 $((NWT + 1))
  timeout 60 bash $B/box.sh am cmd dumpsys window displays > $O/window-back.txt 2>&1
fi
GWF=$(grep -c "HELLO window focus false task $T1" $L); GWT=$(grep -c "HELLO window focus true task $T1" $L)
# hello's layers of their own over its window (G4): two surfaces with a buffer transform (Android's quarter turn clockwise; a
# horizontal flip, then the turn) and one at half its alpha are subsurfaces of hello's window (wl_surface.set_buffer_transform;
# the plane alpha with alpha-modifier-v1 where the compositor has it), shown as SurfaceFlinger shows them; asked again, they go
NLY=$(wc -l < $L)
sh activity broadcast -a io.github.jimbambuli.ahl.hello.LAYERS -p $P > $O/layers.txt 2>&1
waitfor "HELLO layer transform 0 alpha 0.5 drawn true" 10; waitfor "HELLO layer transform 4 alpha 1.0 drawn true" 5; waitfor "HELLO layer transform 5 alpha 1.0 drawn true" 5
sleep 1.5; shot layers; python3 -I $B/layershot.py $O/shot-layers.png > $O/layers-shot.txt 2>&1
tail -n +$((NLY + 1)) $L | grep -E 'hwc3-wayland: layer' > $O/layers-log.txt
sh activity broadcast -a io.github.jimbambuli.ahl.hello.LAYERS -p $P >> $O/layers.txt 2>&1
waitfor "HELLO layers removed task $T1" 10; sleep 0.5
# a layer of YCbCr pixels over hello's window (G17): a subsurface of the window with its matrix and range (color-representation-
# v1, from its dataspace: BT.601, limited), shown red as SurfaceFlinger shows it; asked again, it goes
NYV=$(wc -l < $L)
sh activity broadcast -a io.github.jimbambuli.ahl.hello.YUV -p $P > $O/yuv.txt 2>&1
waitfor "HELLO yuv drawn (true|false)" 10; sleep 1.5; shot yuv; python3 -I $B/windowshot.py $O/shot-yuv.png ff0000 > $O/areas-yuvred.txt 2>&1
tail -n +$((NYV + 1)) $L | grep -E 'hwc3-wayland: layer' > $O/yuv-log.txt
sh activity broadcast -a io.github.jimbambuli.ahl.hello.YUV -p $P >> $O/yuv.txt 2>&1
waitfor "HELLO yuv removed task $T1" 10; sleep 0.5
# a second app, started by the shell (no token) while the user clicks into hello: its own task and toplevel beside
# hello's, shown after the click, without the focus; a key goes to hello
sh activity start-activity -W -n $E/.Main > $O/start-2.txt 2>&1 & SP=$!
for i in $(seq 300); do grep -qE "desktop tasks: onTaskCreated [0-9]+ $E" $O/broker.log && break; sleep 0.1; done   # its start is under way
read -r _ x y w h < <(grep -m1 '^area' $O/areas-one.txt 2>/dev/null)
[ -n "$h" ] && click $((x + w / 2)) $((y + h / 2)) > $O/input-0.txt 2>&1
waitfor "hwc3-wayland: task [0-9]+: app $E " 30
T2=$(task $E); waitfor "hwc3-wayland: -> broker: shown $T2( |\$)" 30; wait $SP
for i in $(seq 100); do grep -q "desktop tasks: task $T2 started without the user" $O/broker.log && break; sleep 0.1; done; sleep 0.5
key 46 > $O/input-0k.txt 2>&1
waitfor 'HELLO key up KEYCODE_C' 5
# Mutter: the seat loses its keyboard and pointer (the remote desktop session with its virtual devices ends with its client)
# and gets them again (a new session): the bridge takes the new ones, a key goes to hello again
if [ $C = mutter ]; then
  nk=$(grep -c 'hwc3-wayland: the seat has no keyboard' $L); nf=$(grep -c "hwc3-wayland: keyboard focus on task $T1\$" $L); kill $MS; wait $MS 2> /dev/null; exec 7>&-   # (the fifo has other writers: testlaunch)
  waitfor 'hwc3-wayland: the seat has no keyboard' 5 $((nk + 1)); sleep 0.5
  AHL_SEAT_SCREEN=1 python3 -I $B/mutterseat.py < $O/seat.in >> $O/seat.txt 2>&1 & MS=$!; exec 7> $O/seat.in
  for i in $(seq 100); do [ $(grep -c '^ready' $O/seat.txt) -ge 2 ] && break; sleep 0.1; done
  waitfor "hwc3-wayland: keyboard focus on task $T1\$" 10 $((nf + 1)); key 46 > $O/input-0k2.txt 2>&1
  waitfor 'HELLO key up KEYCODE_C' 5 2
fi
# a start by the app of the active window from the user's input: the key L in hello starts the start test app, at an
# activity without a window that goes on to its main one (as PackageInstaller's InstallStart: a start within the new task
# by its own app, still the user's start); its window
# takes the focus with a token for that key (DesktopTasks "launched", the bridge's xdg_activation_token_v1 with its serial)
key 38 > $O/input-0l.txt 2>&1
waitfor "hwc3-wayland: task [0-9]+: app $S " 30
T3=$(task $S); waitfor "hwc3-wayland: -> broker: shown $T3( |\$)" 30
waitfor "hwc3-wayland: keyboard focus on task $T3\$" 10
for i in $(seq 100); do grep -q "desktop tasks: focus $T3\$" $O/broker.log && break; sleep 0.1; done
# a start without the user's input: hello, now behind the active window, starts a task of its own when the shell asks (a
# broadcast); its window comes without the focus, a key goes to the start test app's
sh activity broadcast -a io.github.jimbambuli.ahl.hello.START_HIDDEN -p $P > $O/start-3.txt 2>&1
waitfor 'HELLO Hidden onCreate' 30
for i in $(seq 300); do T4=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | awk '{print $3}' | tr -d : | grep -vx "$T1" | head -1); [ -n "$T4" ] && break; sleep 0.1; done
waitfor "hwc3-wayland: -> broker: shown $T4( |\$)" 30
for i in $(seq 100); do grep -q "desktop tasks: task $T4 started without the user" $O/broker.log && break; sleep 0.1; done
key 32 > $O/input-0d.txt 2>&1
waitfor 'hwc3-wayland: key 32 up' 5
sh activity stack remove $T4 > /dev/null 2>&1; sh activity stack remove $T3 > /dev/null 2>&1   # Android removes both tasks
waitfor "hwc3-wayland: -> broker: gone $T4( |\$)" 10; waitfor "hwc3-wayland: -> broker: gone $T3( |\$)" 10
# the user puts them side by side (KWin's scripting; Mutter places a window that does not get the focus beside the active one)
[ $C = kwin ] && { drive $P "move:20,20" > $O/drive.txt 2>&1; drive $E "move:800,20" >> $O/drive.txt 2>&1; }
sleep 2; shot two
timeout 60 bash $B/box.sh am cmd dumpsys activity activities > $O/activities.txt 2>&1
timeout 60 bash $B/box.sh am cmd dumpsys activity containers > $O/containers.txt 2>&1
at() { grep -oE -- "hwc3-wayland: task $1 at [0-9]+,[0-9]+ [0-9]+x[0-9]+" $L | tail -1 | awk '{split($5, p, ","); split($6, s, "x"); print p[1], p[2], s[1], s[2]}'; }
TH=$(grep -oE '#[0-9]+ type=home A=[0-9]+:io.github.jimbambuli.ahl.settings' $O/activities.txt | head -1 | cut -d' ' -f1 | tr -d '#')   # the starter app's
read -r X1 Y1 W1 H1 < <(at $T1); read -r X2 Y2 W2 H2 < <(at $T2)   # where the tasks are on the display (the bridge's view)
timeout 60 bash $B/box.sh am cmd dumpsys SurfaceFlinger > $O/sf.txt 2>&1
# input: a click in the middle of hello's pixels, then the key A; the desktop activates gamepad's window (KWin: a click on it;
# Mutter: its key binding Alt+Tab, switch-applications), then B
read -r _ x y w h < <(grep -m1 '^area' $O/areas-two.txt)
[ -n "$h" ] && { click $((x + w / 2)) $((y + h / 2)); key 30; } > $O/input-1.txt 2>&1
waitfor 'HELLO key up KEYCODE_A' 5
# a start by a timer of the active app after the user's key (hello: its key T starts the start test app 2 s later, its key U
# 12 s later): within AOSP's grace period of 10 s its window takes the focus with a token for the key; after it, the window
# comes without the focus (no token: the bridge gives none for an input older than 10 s), the next key (M) goes to hello
newst() { for i in $(seq ${2:-300}); do v=$(tail -n +$(($1 + 1)) $L | grep -oE "hwc3-wayland: task [0-9]+: app $S " | head -1 | awk '{print $3}' | tr -d :); [ -n "$v" ] && break; sleep 0.1; done; echo $v; }
NT=$(wc -l < $L); key 20 > $O/input-timer.txt 2>&1
T6=$(newst $NT); waitfor "hwc3-wayland: -> broker: shown $T6( |\$)" 30; waitfor "hwc3-wayland: keyboard focus on task $T6\$" 10
sh activity stack remove $T6 > /dev/null 2>&1; waitfor "hwc3-wayland: -> broker: gone $T6( |\$)" 10
nf=$(grep -c "keyboard focus on task $T1\$" $L)
[ -n "$h" ] && click $((x + w / 2)) $((y + h / 2)) >> $O/input-timer.txt 2>&1; waitfor "keyboard focus on task $T1\$" 5 $((nf + 1))
NT=$(wc -l < $L); key 22 >> $O/input-timer.txt 2>&1
T7=$(newst $NT 400); waitfor "hwc3-wayland: -> broker: shown $T7( |\$)" 30; sleep 1
key 50 >> $O/input-timer.txt 2>&1; waitfor 'HELLO key up KEYCODE_M' 5
F7=$(tail -n +$((NT + 1)) $L | grep -c "keyboard focus on task $T7\$")
sh activity stack remove $T7 > /dev/null 2>&1; waitfor "hwc3-wayland: -> broker: gone $T7( |\$)" 10
if [ $C = kwin ]; then drive $E "tapxy:60,60" >> $O/drive.txt 2>&1; else combo 56 15 >> $O/input-1.txt 2>&1; fi
waitfor "hwc3-wayland: keyboard focus on task $T2" 5; sleep 0.5
key 48 >> $O/input-1.txt 2>&1
# the desktop resizes hello's window: hello's task and window get that size (KWin: scripting to 600x700; Mutter: hello
# activated again, its key binding Alt+F8 and the arrow keys: wider and higher, Return)
nf=$(grep -c "keyboard focus on task $T1\$" $L); nr=$(grep -c "hwc3-wayland: -> broker: resize $T1 " $L)
if [ $C = kwin ]; then
  drive $P "resize:600,700=>HELLO window .* task $T1" >> $O/drive.txt 2>&1
else
  combo 56 15; waitfor "keyboard focus on task $T1\$" 5 $((nf + 1))
  combo 56 66; for i in 1 2 3 4 5 6; do key 106; done; for i in 1 2 3 4 5 6; do key 108; done; key 28
fi > /dev/null 2>&1
waitfor "hwc3-wayland: -> broker: resize $T1 " 10 $((nr + 1))
read -r RW RH < <(grep -oE "hwc3-wayland: -> broker: resize $T1 [0-9]+ [0-9]+" $L | tail -1 | awk '{print $6, $7}')
waitfor "hwc3-wayland: task $T1 at [0-9]+,[0-9]+ ${RW}x$RH" 10
# hello's task, at its place on the display, now lies partly over gamepad's (the tasks' places on the display are Android's,
# the windows' places the desktop's): each window shows the layers of its task only. KWin keeps a window's centre when
# scripting resizes it (hello's left edge left the screen): the user moves it back
[ $C = kwin ] && drive $P "move:20,20" >> $O/drive.txt 2>&1
sleep 1; shot three
read -r X1R Y1R W1R H1R < <(at $T1); read -r X2R Y2R W2R H2R < <(at $T2)
# a dialog and a popup window of hello (its keys G and P), while the tasks overlap: windows of hello's task, in hello's window
read -r _ x y w h < <(grep -m1 '^area' $O/areas-three.txt 2>/dev/null); HX=$x; HW=$w
colour() { python3 -I $B/windowshot.py $O/shot-$1.png $2 > $O/areas-$1.txt 2>&1; }   # the areas of that colour in the screenshot
if [ -n "$h" ]; then
  click $((x + w / 2)) $((y + h / 2)) > $O/input-2.txt 2>&1; waitfor "hwc3-wayland: keyboard focus on task $T1\$" 5 $((nf + 1))
  key 34 >> $O/input-2.txt 2>&1; waitfor "HELLO dialog shown task $T1" 5; sleep 1; shot dialog; colour dialog c2185b
  key 34 >> $O/input-2.txt 2>&1; waitfor "HELLO dialog dismissed task $T1" 5
  key 25 >> $O/input-2.txt 2>&1; waitfor "HELLO popup shown task $T1" 5; sleep 1; shot popup; colour popup f9a825
  key 25 >> $O/input-2.txt 2>&1; waitfor "HELLO popup dismissed task $T1" 5
  # hello's own toast view (G3, owner's decision 18.12.2026 B): a window of no task of hello's uid while hello's window is
  # shown: a popup of hello's window (xdg_popup, no grab) at Android's place on it (40,60 of hello's content), gone with the toast
  NTV=$(grep -c 'an xdg_popup of task' $L)
  sh activity broadcast -a io.github.jimbambuli.ahl.hello.TOAST_VIEW -p $P > $O/toast-view.txt 2>&1
  waitfor "HELLO toast view shown task $T1" 5; waitfor "hwc3-wayland: task -[0-9]+: an xdg_popup of task $T1 " 5 $((NTV + 1))
  TV=$(grep -oE "hwc3-wayland: task -[0-9]+: an xdg_popup of task $T1 " $L | tail -1 | awk '{print $3}' | tr -d :)
  [ -n "$TV" ] && waitfor "hwc3-wayland: task $TV: first frame" 5; sleep 1; shot toastview; colour toastview 6a1b9a
  python3 -I $B/windowshot.py $O/shot-toastview.png 2a7f62 > $O/areas-toastview-hello.txt 2>&1
  [ -n "$TV" ] && waitfor "hwc3-wayland: task $TV: xdg_popup destroyed" 10
fi
# closed on the desktop (KWin: scripting; Mutter: gamepad activated, its key binding Alt+F4): gamepad's task goes, hello's
# window stays; then hello's closed too
nf=$(grep -c "keyboard focus on task $T2\$" $L)
if [ $C = kwin ]; then drive $E "close:=>hwc3-wayland: -> broker: gone $T2" >> $O/drive.txt 2>&1
else combo 56 15 > /dev/null 2>&1; waitfor "keyboard focus on task $T2\$" 5 $((nf + 1)) && combo 56 62 > /dev/null 2>&1; fi
waitfor "hwc3-wayland: -> broker: gone $T2" 10
sleep 2; shot four
NL=$(wc -l < $L)   # the log before the wheel and the drag (the check of the resize above reads only that)
# the desktop's wheel over hello's window: down one detent, then up one (KWin: fake input's axis 15, Mutter: a discrete step)
read -r _ x y w h < <(grep -m1 '^area' $O/areas-four.txt 2>/dev/null)
if [ -n "$h" ]; then
  if [ $C = kwin ]; then $F abs $(lg $((x + w / 2))) $(lg $((y + h / 2))) sleep 200 axis 15 sleep 300 axis -15 sleep 300
  else seat "abs $((x + w / 2)) $((y + h / 2))" "sleep 200" "axis 1" "sleep 300" "axis -1" "sleep 300"; fi
fi > $O/input-wheel.txt 2>&1
waitfor "HELLO scroll v [0-9.]+ h 0.0 at [0-9]+,[0-9]+ task $T1" 5
# a drag of hello's window's size: a burst of sizes from the desktop (KWin: fake input drags its right edge in 60 steps of
# 16 ms, as a mouse at the monitor's rate; Mutter: Alt+F8 and 30 presses of the arrow key right, 20 ms apart); the task
# follows to the last one. KWin asks for a size with each step: the bridge tells each (the next once the broker applied the
# one before, pendency R4 2), not every second one (the next only after the app's frame, two of the desktop's frames later)
nr=$(grep -c "hwc3-wayland: -> broker: resize $T1 " $L)
if [ $C = kwin ]; then
  drive $P "edge:240,60,16" >> $O/drive.txt 2>&1
else
  combo 56 66; a=(); for i in $(seq 30); do a+=("key 106 1" "key 106 0" "sleep 20"); done; seat "${a[@]}"; key 28
fi > /dev/null 2>&1
sleep 3
python3 -I - $L $T1 $nr > $O/resize-drag.txt 2>&1 <<'PY'
import re, sys
t = lambda l: (lambda h, m, s: h * 3600 + m * 60 + s)(*[float(x) for x in re.match(r"\S+ (\d+):(\d+):([\d.]+)", l).groups()])
ls = [l for l in open(sys.argv[1], errors="replace") if re.match(r"\d\d-\d\d \d", l)]
asked = [(i, m.group(1)) for i, l in enumerate(ls) for m in [re.search(r"hwc3-wayland: -> broker: resize %s (\d+ \d+)" % sys.argv[2], l)] if m][int(sys.argv[3]):]
if not asked: print("sizes 0"); sys.exit(1)
last, size = asked[-1]; w, h = size.split()
at = next((l for l in ls[last:] if re.search(r"hwc3-wayland: task %s at \d+,\d+ %sx%s" % (sys.argv[2], w, h), l)), None)
# each size the bridge told: the time until the window showed it (the frame of the app at that size), the sizes shown per
# second while dragging
lat = sorted(t(s) - t(ls[i]) for i, z in asked for s in [next((l for l in ls[i:] if re.search(r"hwc3-wayland: task %s at \d+,\d+ %s\b" % (sys.argv[2], z.replace(" ", "x")), l)), None)] if s)
span = t(ls[asked[-1][0]]) - t(ls[asked[0][0]])
print("sizes %d last %sx%s after %s s; shown %d, median %.0f ms, max %.0f ms after told; %.1f sizes/s" % (len(asked), w, h, "%.2f" % (t(at) - t(ls[last])) if at else "never",
      len(lat), lat[len(lat) // 2] * 1000 if lat else -1, lat[-1] * 1000 if lat else -1, (len(asked) - 1) / span if span > 0 else 0))
PY
read -r _ RN _ RS _ RT _ _ _ _ RM _ _ RX _ _ _ RR _ < <(tr -d ';,' < $O/resize-drag.txt)
# the same size told to the broker again and again (pendency R4a 2: the broker kept it, the bridge told it anew until the app's frame came)
RP=$(grep -oE 'hwc3-wayland: -> broker: resize [0-9]+ [0-9]+ [0-9]+' $L | uniq -d -c | awk '{n += $1 - 1} END {print n + 0}')
nf=$(grep -c "keyboard focus on task $T1\$" $L)
if [ $C = kwin ]; then drive $P "close:=>HELLO onDestroy task $T1" >> $O/drive.txt 2>&1
else waitfor "keyboard focus on task $T1\$" 5 $((nf + 1)) || waitfor "keyboard focus on task $T1\$" 1; combo 56 62 > /dev/null 2>&1; fi
waitfor "hwc3-wayland: -> broker: gone $T1" 10; sleep 1
# a dialog of the system (no task), over the app the user works in: hello, started again and clicked into (active), crashes
# with its window shown (a broadcast asks it); the system's crash dialog (AppErrorDialog; AOSP's global setting
# show_first_crash_dialog shows it at the first crash, as at a repeated one) is a window of the desktop of its own, activated
# with a token for the click; the user clicks its button "Close app" (its place from WindowManager's view dump; KWin: on the
# window by scripting; Mutter: the window centred, its setting center-new-windows)
sh settings put global show_first_crash_dialog 1 > /dev/null 2>&1
[ $C = mutter ] && { printf "[org/gnome/mutter]\ncenter-new-windows=true\n" >> $XDG_CONFIG_HOME/glib-2.0/settings/keyfile; sleep 1; }
sh activity start-activity -n $P/.Main > $O/start-crash.txt 2>&1
for i in $(seq 300); do T5=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | awk '{print $3}' | tr -d : | grep -vxE "$T1|$T4" | head -1); [ -n "$T5" ] && break; sleep 0.1; done
waitfor "hwc3-wayland: -> broker: shown $T5( |\$)" 30; sleep 1; shot five
read -r _ x y w h < <(grep -m1 '^area' $O/areas-five.txt 2>/dev/null)
[ -n "$h" ] && click $((x + w / 2)) $((y + h / 2)) > $O/input-crash.txt 2>&1
waitfor "hwc3-wayland: keyboard focus on task $T5\$" 5
sh activity broadcast -a io.github.jimbambuli.ahl.hello.CRASH -p $P > $O/start-crash-2.txt 2>&1
waitfor "hwc3-wayland: task -[0-9]+: a system dialog of no task" 20
SW=$(grep -oE "hwc3-wayland: task -[0-9]+: a system dialog of no task" $L | tail -1 | awk '{print $3}' | tr -d :)
waitfor "hwc3-wayland: task $SW: first frame" 20; sleep 1; shot crash
# the dialog's caption (owner's decision 17.12.2026, G10 A): KWin decorates the dialog's window itself (server side), the world
# draws none; Mutter leaves the decoration to the window: the world's caption above the dialog's frame, the system's name and a
# drag that moves the window (the caption's "move": the desktop's move from the press), found in the screenshot by its colour
# (the broker's log) as about its width; the place of Close below follows from it
# SHOT RRGGBB W Y0 Y1: X Y W ROWS of the first run of rows from Y0 to Y1 that have at least 60 % of W pixels of that colour
# (+-3 each; hello's own caption, of the same colour, lies elsewhere)
capat() { python3 -I -c 'import sys; from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB"); c = sys.argv[2]; w, y0, y1 = (int(v) for v in sys.argv[3:6]); W, H = im.size; d = list(im.getdata())
col = tuple(int(c[k:k + 2], 16) for k in (0, 2, 4)); rows = []
for y in range(max(y0, 0), min(y1, H)):
    xs = [x for x in range(W) if max(abs(a - b) for a, b in zip(d[y * W + x], col)) <= 3]
    if len(xs) >= w * 0.6 and (not rows or rows[-1][0] == y - 1): rows.append((y, min(xs), max(xs)))
    elif rows: break
if rows: print(min(r[1] for r in rows), rows[0][0], max(r[2] for r in rows) - min(r[1] for r in rows) + 1, len(rows))' \
  $O/shot-$1.png $2 $3 $4 $5 2>/dev/null; }
CAPL=; CA1=; CA2=
if [ $C = mutter ] && [ -n "$SW" ]; then
  for i in $(seq 100); do CAPL=$(grep -oE "window bar: dialog $SW: caption [0-9]+x[0-9]+ above the dialog's frame at -?[0-9]+,-?[0-9]+ of its surface" $O/broker.log | tail -1)
    [ -n "$CAPL" ] && break; sleep 0.1; done
  read -r CW CH FL FT <<< "$(echo "$CAPL" | sed -E 's/.*caption ([0-9]+)x([0-9]+) .* at (-?[0-9]+),(-?[0-9]+) of.*/\1 \2 \3 \4/')"
  CBG=$(grep -oE "window bar: dialog $SW: caption [^,]*, [a-z]+, active, background #[0-9a-f]{8}" $O/broker.log | tail -1 | grep -oE '[0-9a-f]{6}$')
  read -r _ _ _ SWH0 < <(at "$SW")   # the window centred (center-new-windows): its caption about its top
  sleep 1; shot crashcap; CA1=$(capat crashcap "$CBG" "$CW" $(( (1400 - ${SWH0:-0}) / 2 - 60 )) $(( (1400 - ${SWH0:-0}) / 2 + 80 )))
  read -r KX KY KW KR <<< "$CA1"
  # the dialog stays where the desktop placed it (G10 b): Mutter centred the window as it came (its height H0 then), the
  # dialog's frame FT + CH below its top; the caption that grows the window at its top moves the window up by as much (the
  # bridge's attach offset with the new size). Android's animation moves the dialog on the display, the window only by what of
  # it falls into the frame where the caption grows it
  read -r Y0 H0 <<< "$(grep -oE "hwc3-wayland: task $SW: xdg_toplevel \"[^\"]*\" app id android for [0-9]+,[0-9]+ [0-9]+x[0-9]+" $L | head -1 | sed -E 's/.* [0-9]+,([0-9]+) [0-9]+x([0-9]+)$/\1 \2/')"
  FEXP=$(( (1400 - ${H0:-0}) / 2 + ${FT:-0} + ${CH:-0} ))   # the dialog's frame on the screen
  if [ -n "$KR" ]; then   # a drag on the caption by -100,-50 (25 steps of 16 ms)
    a=("abs $((KX + 24)) $((KY + CH / 2))" "sleep 80" "btn 272 1" "sleep 60")
    for i in $(seq 25); do a+=("abs $((KX + 24 - 4 * i)) $((KY + CH / 2 - 2 * i))" "sleep 16"); done
    seat "${a[@]}" "btn 272 0" "sleep 300"; sleep 1; shot crashmoved; CA2=$(capat crashmoved "$CBG" "$CW" $((KY - 110)) $((KY + 10)))
  fi
fi
read -r SX SY SWW SWH < <(at "$SW")
for i in $(seq 50); do sh window dump-visible-window-views > $O/views-crash.zip 2> /dev/null
  CB=$(python3 -I $B/viewdump.py $O/views-crash.zip 'Application Error' 2> /dev/null | tee $O/views-crash.txt | python3 -I $B/viewdump.py --pick id/aerr_close) && break; sleep 0.2; done
read -r BX BY <<< "$CB"
if [ -n "$BY" ] && [ -n "$SWH" ]; then
  if [ $C = kwin ]; then drive android "tapxy:$(lg $((BX - SX))),$(lg $((BY - SY)))" >> $O/drive.txt 2>&1   # (logical)
  elif [ -n "$CA2" ]; then read -r KX KY _ _ <<< "$CA2"; click $((KX + BX - SX - FL)) $((KY + BY - SY - (FT > 0 ? FT : 0))) >> $O/input-crash.txt 2>&1   # below the moved caption (the window's top: the caption's where it lies above the surface)
  else click $(( (1600 - SWW) / 2 + BX - SX )) $(( (1400 - SWH) / 2 + BY - SY )) >> $O/input-crash.txt 2>&1; fi
fi
waitfor "hwc3-wayland: task $SW: xdg_toplevel destroyed" 10
# a new task of PACKAGE/ACTIVITY (FLAG_ACTIVITY_NEW_TASK | MULTIPLE_TASK): its id once its window's app is told
newtask() { local n=$(wc -l < $L); sh activity start-activity -f 0x18000000 -n $1 > /dev/null 2>&1
  for i in $(seq 300); do v=$(tail -n +$((n + 1)) $L | grep -oE "hwc3-wayland: task [0-9]+: app ${1%%/*} " | head -1 | awk '{print $3}' | tr -d :); [ -n "$v" ] && break; sleep 0.1; done; echo $v; }
# the desktop closes a system dialog's window (G3): Back to it, as its Escape key (Dialog.cancel): the crash dialog of hello,
# started and crashed again, closes the app as its button does (KWin: the window closed by scripting; Mutter: Alt+F4). A crash
# again within AOSP's minimal crash interval (2 min) has no dialog: the test sets it to 1 s (Settings.Global
# activity_manager_constants min_crash_interval, ActivityManagerConstants)
sh settings put global activity_manager_constants min_crash_interval=1000 > /dev/null 2>&1
NKL=$(grep -cE "ActivityManager: Killing [0-9]+:$P/[a-z0-9]+ \(adj [0-9]+\): crash" $L)
T8=$(newtask $P/.Main); waitfor "hwc3-wayland: -> broker: shown $T8( |\$)" 30; sleep 1; shot eight
read -r _ x y w h < <(grep -m1 '^area' $O/areas-eight.txt 2>/dev/null)
[ -n "$h" ] && click $((x + w / 2)) $((y + h / 2)) >> $O/input-crash.txt 2>&1
waitfor "hwc3-wayland: keyboard focus on task $T8\$" 5
NSD=$(grep -c "hwc3-wayland: task -[0-9]*: a system dialog of no task" $L)
sh activity broadcast -a io.github.jimbambuli.ahl.hello.CRASH -p $P > $O/start-crash-3.txt 2>&1
waitfor "hwc3-wayland: task -[0-9]+: a system dialog of no task" 20 $((NSD + 1))
SW2=$(grep -oE "hwc3-wayland: task -[0-9]+: a system dialog of no task" $L | tail -1 | awk '{print $3}' | tr -d :)
waitfor "hwc3-wayland: task $SW2: first frame" 20; waitfor "hwc3-wayland: keyboard focus on task $SW2\$" 10; sleep 1
if [ $C = kwin ]; then drive android "close:" >> $O/drive.txt 2>&1; else combo 56 62 > /dev/null 2>&1; fi
waitfor "hwc3-wayland: task $SW2: xdg_toplevel destroyed" 10
# the display's rate is the test monitor's: an app's Choreographer on its window (ndktest's part vsync: a view that draws
# every frame, 300 frames each of Choreographer on the main thread, on a thread of its own and AChoreographer)
N=io.github.jimbambuli.ahl.ndktest
sh package install -S $(stat -c %s $B/ndktest.apk) < $B/ndktest.apk >> $O/install.txt 2>&1
LV0=$(grep -ac . $L)
sh activity start-activity -n $N/.Main --es url vsync > $O/start-vsync.txt 2>&1
waitfor 'NDKT (done|FAILED) vsync' 60
# the desktop's pace while each part counted: the bridge's mean presentation periods (weighted by their counts) of its lines
# before the part's result, after the previous one's
tail -n +$((LV0 + 1)) $L | awk '/hwc3-wayland: vsync: presented .* mean [0-9]+ ns over [0-9]+/ && $(NF - 3) > 0 {s += $(NF - 3) * $NF; c += $NF}
  match($0, /NDKT vsync (main|thread|native):/) {p = substr($0, RSTART + 11, RLENGTH - 12); printf "%s %d %d\n", p, c ? s / c : 0, c; s = c = 0}' > $O/vsync-desktop.txt
timeout 60 bash $B/box.sh am cmd dumpsys SurfaceFlinger > $O/sf-vsync.txt 2>&1
sh activity force-stop $N > /dev/null 2>&1
# windows over each other on Android's display (owner's decision 20.12.2026, frameworks-native-0050): every task is a window of
# its own, another task above it on the display covers nothing of it. hello (a new task, TA) and gamepad (TB) are started;
# gamepad's window is maximized (its bar's request: its task fills the display): hello's window keeps its layers and its
# frames, as a desktop program's under another window; gamepad's window minimized (its bar's request): hello's window shows
# hello; the desktop activates hello's window (KWin: scripting, as its task bar): hello's task comes to the front, the same
# window. gamepad's window closed. Covered again (gamepad anew, TC, maximized), then hello started from the launcher with its
# activation token (as ahl): the task comes to the front in its window, which takes the focus. Last, hello moves its task to
# the back (Activity.moveTaskToBack, as an app on Back at its root): Android hides it (no layers, "hidden"), its window is
# minimized on the desktop, as AOSP's desktop mode minimizes it
tops() { grep -c "hwc3-wayland: task $1: xdg_toplevel \"" $L; }
TA=$(newtask $P/.Main); waitfor "hwc3-wayland: -> broker: shown $TA( |\$)" 20
TB=$(newtask $E/.Main); waitfor "hwc3-wayland: -> broker: shown $TB( |\$)" 20
NC0=$(wc -l < $L)
sh ahl.desktop_tasks request $TB maximize on > $O/cover-1.txt 2>&1
waitfor "hwc3-wayland: -> broker: state $TB maximized" 10; sleep 2
NA1=$(tops $TA); NFA=$(grep -c "hwc3-wayland: -> broker: focus $TA\$" $L)
NH1=$(tail -n +$((NC0 + 1)) $L | grep -cE "hwc3-wayland: -> broker: hidden $TA\$|hwc3-wayland: task $TA: no layers for")
sh ahl.desktop_tasks request $TB minimize >> $O/cover-1.txt 2>&1; sleep 1.5; shot hidden
if [ $C = kwin ]; then   # the desktop activates hello's window (its task bar, Alt+Tab)
  drive $P minimize:0 >> $O/drive.txt 2>&1
  waitfor "hwc3-wayland: -> broker: focus $TA\$" 10 $((NFA + 1)) && waitfor "keyboard focus on task $TA\$" 10
fi
sh ahl.desktop_tasks request $TB close >> $O/cover-1.txt 2>&1
waitfor "hwc3-wayland: -> broker: gone $TB( |\$)" 10
# a start from the launcher with its activation token (as ahl start with XDG_ACTIVATION_TOKEN): PACKAGE OUTNAME
fromlauncher() {
  [ $C = mutter ] && { policy smart; sleep 1; }   # a new launcher window gets the focus (its token needs it)
  $T/own/bin/testlaunch $1 > $O/$2.txt 2> $O/$2.log & local lp=$!
  for i in $(seq 100); do grep -q '^token ' $O/$2.txt && break; sleep 0.1; done
  if [ $C = kwin ] && ! grep -q '^token ' $O/$2.txt; then   # KWin's policy: the desktop activates the launcher's window
    python3 -I $B/appdrive.py $O $L $O $F testlaunch minimize:0 >> $O/drive.txt 2>&1
    for i in $(seq 100); do grep -q '^token ' $O/$2.txt && break; sleep 0.1; done
  fi
  local tok=$(sed -n 's/^token //p' $O/$2.txt)
  [ $C = mutter ] && { policy strict; sleep 1; }
  local nl=$(grep -c 'started from the launcher' $O/broker.log)
  AHL_START_ACTIVATION=$tok timeout 120 bash $B/box.sh am cmd start $1 > $O/start-$2.txt 2>&1
  for i in $(seq 100); do [ $(grep -c 'started from the launcher' $O/broker.log) -gt $nl ] && break; sleep 0.1; done
  sleep 1; kill $lp 2>/dev/null; wait $lp 2>/dev/null; echo "$tok"
}
# gamepad anew from the launcher (its window takes the focus: its task in front), maximized over hello's task again
NTC=$(wc -l < $L); fromlauncher $E launch-c > /dev/null
for i in $(seq 300); do TC=$(tail -n +$((NTC + 1)) $L | grep -oE "hwc3-wayland: task [0-9]+: app $E " | head -1 | awk '{print $3}' | tr -d :); [ -n "$TC" ] && break; sleep 0.1; done
waitfor "hwc3-wayland: -> broker: shown $TC( |\$)" 20; waitfor "keyboard focus on task $TC\$" 10
sh ahl.desktop_tasks request $TC maximize on > $O/cover-2.txt 2>&1
waitfor "hwc3-wayland: -> broker: state $TC maximized" 10; sleep 1
NA2=$(tops $TA); NF2=$(grep -c "keyboard focus on task $TA\$" $L)
TOK2=$(fromlauncher $P launch-2)
waitfor "keyboard focus on task $TA\$" 10 $((NF2 + 1))
TL=$(grep -oE "desktop tasks: task [0-9]+ started from the launcher" $O/broker.log | tail -1 | awk '{print $4}')
NH3=$(grep -c "hwc3-wayland: -> broker: hidden $TA\$" $L)
sh activity broadcast -a io.github.jimbambuli.ahl.hello.TO_BACK -p $P > $O/to-back.txt 2>&1
waitfor "HELLO moveTaskToBack true task $TA" 10 && waitfor "hwc3-wayland: -> broker: hidden $TA\$" 10 $((NH3 + 1))
NAE=$(tops $TA); NDE=$(grep -c "hwc3-wayland: task $TA: xdg_toplevel destroyed" $L)
sh ahl.desktop_tasks request $TC close > /dev/null 2>&1; sh ahl.desktop_tasks request $TA close > /dev/null 2>&1
# HOME on the desktop: the home key (as a device's: PhoneWindowManager starts the home screen) with hello (TD) and gamepad (TE)
# shown, then the intent HOME (as an app or the shell starts it) with hello anew (TF): every window of the world's apps is
# minimized (as "show the desktop"), their activities stop behind the home screen, as on a device
waitfor "hwc3-wayland: -> broker: gone $TC( |\$)" 10; waitfor "hwc3-wayland: -> broker: gone $TA( |\$)" 10
TD=$(newtask $P/.Main); waitfor "hwc3-wayland: -> broker: shown $TD( |\$)" 20
TE=$(newtask $E/.Main); waitfor "hwc3-wayland: -> broker: shown $TE( |\$)" 20; sleep 1
NHK=$(wc -l < $L); NBK=$(wc -l < $O/broker.log)
sh input keyevent KEYCODE_HOME > $O/home-key.txt 2>&1
waitfor "HELLO onStop task $TD" 10; sleep 1; NBH=$(wc -l < $O/broker.log)
TF=$(newtask $P/.Main); waitfor "hwc3-wayland: -> broker: shown $TF( |\$)" 20; sleep 1
NHI=$(wc -l < $L); NBI=$(wc -l < $O/broker.log)
sh activity start-activity -a android.intent.action.MAIN -c android.intent.category.HOME > $O/home-intent.txt 2>&1
waitfor "HELLO onStop task $TF" 10; sleep 1
for t in $TD $TE $TF; do sh ahl.desktop_tasks request $t close > /dev/null 2>&1; done
# an overlay of an app without a window (G3, owner's decision 18.12.2026 A): prov (no activity; its user allowed it
# SYSTEM_ALERT_WINDOW) shows one: a toplevel of its own named as prov (the broker names the app of its uid), not activated
# (the compositor's policy); gone when the app removes it
sh appops set io.github.jimbambuli.ahl.prov SYSTEM_ALERT_WINDOW allow > $O/overlay.txt 2>&1
NOV=$(grep -c 'a window of no task of uid' $L)
sh activity broadcast -a io.github.jimbambuli.ahl.OVERLAY -n io.github.jimbambuli.ahl.prov/io.github.jimbambuli.ahl.hello.Rcv >> $O/overlay.txt 2>&1
waitfor "RCV io.github.jimbambuli.ahl.prov overlay shown" 10; waitfor "hwc3-wayland: task -[0-9]+: a window of no task of uid" 10 $((NOV + 1))
OV=$(grep -oE "hwc3-wayland: task -[0-9]+: a window of no task of uid [0-9]+" $L | tail -1 | awk '{print $3, $11}' | tr -d :)
read -r OVT OVU <<< "$OV"
[ -n "$OVT" ] && waitfor "hwc3-wayland: task $OVT: first frame" 10; sleep 1; shot overlay; colour overlay 00838f
# ... its caption as a system dialog's (G3 with G10 A): KWin decorates it; Mutter leaves it to the window: the world's caption
# above it, the app's name, a drag on it moves the window (found in the screenshot by its colour, as the crash dialog's)
OCAP=; OC1=; OC2=; OA1=; OA2=
if [ $C = mutter ] && [ -n "$OVT" ]; then
  for i in $(seq 100); do OCAP=$(grep -oE "window bar: dialog $OVT: caption [0-9]+x[0-9]+ above the dialog's frame at -?[0-9]+,-?[0-9]+ of its surface" $O/broker.log | tail -1)
    [ -n "$OCAP" ] && break; sleep 0.1; done
  read -r OCW OCH <<< "$(echo "$OCAP" | sed -E 's/.*caption ([0-9]+)x([0-9]+) .*/\1 \2/')"
  OBG=$(grep -oE "window bar: dialog $OVT: caption [^,]*, [a-z]+, active, background #[0-9a-f]{8}" $O/broker.log | tail -1 | grep -oE '[0-9a-f]{6}$')
  # (the overlay's teal: its window's place, 8 px cells; the caption in the rows right above it)
  bigarea() { awk '$1 == "area" && $4 * $5 > m {m = $4 * $5; a = $2 " " $3} END {if (m) print a}' $O/areas-$1.txt; }
  sleep 1; shot overlaycap; colour overlaycap 00838f; OA1=$(bigarea overlaycap); read -r _ PY <<< "$OA1"
  [ -n "$PY" ] && OC1=$(capat overlaycap "$OBG" "$OCW" $((PY - ${OCH:-0} - 20)) $((PY + 4)))
  read -r QX QY QW QR <<< "$OC1"
  if [ -n "$QR" ]; then   # a drag on the caption by -100,-50 (25 steps of 16 ms)
    a=("abs $((QX + 24)) $((QY + ${OCH:-0} / 2))" "sleep 80" "btn 272 1" "sleep 60")
    for i in $(seq 25); do a+=("abs $((QX + 24 - 4 * i)) $((QY + ${OCH:-0} / 2 - 2 * i))" "sleep 16"); done
    seat "${a[@]}" "btn 272 0" "sleep 300"; sleep 1; shot overlaymoved; colour overlaymoved 00838f; OA2=$(bigarea overlaymoved); read -r _ PY <<< "$OA2"
    [ -n "$PY" ] && OC2=$(capat overlaymoved "$OBG" "$OCW" $((PY - ${OCH:-0} - 20)) $((PY + 4)))
  fi
fi
sh activity broadcast -a io.github.jimbambuli.ahl.OVERLAY -n io.github.jimbambuli.ahl.prov/io.github.jimbambuli.ahl.hello.Rcv --ez remove true >> $O/overlay.txt 2>&1
[ -n "$OVT" ] && waitfor "hwc3-wayland: task $OVT: xdg_toplevel destroyed" 10
# overlays of prov over hello's window, which has the focus, NOT_FOCUSABLE and NOT_TOUCHABLE: invisible (Waydroid #2426) at
# window alpha 0 (alpha0), 0x0 (zero): no window of the desktop, the screen as before, a click and a key still go to hello.
# The whole display in transparent pixels (clear) and in translucent red (filter, a screen filter): a toplevel of its own
# (G3 A) without decoration and with an empty input region, never activated (D2 a, owner's decision of 20.12.2026): the
# click goes through it to hello's window on the desktop, the key to hello; clear leaves the screen as before, filter shows
NBG=$(wc -l < $O/broker.log)
TG=$(newtask $P/.Main); waitfor "hwc3-wayland: -> broker: shown $TG( |\$)" 20; sleep 1; shot inv0
read -r _ GX GY GW GH < <(grep -m1 '^area' $O/areas-inv0.txt 2>/dev/null); nf=$(grep -c "keyboard focus on task $TG\$" $L)
[ -n "$GH" ] && { click $((GX + GW / 2)) $((GY + GH / 2)); waitfor "keyboard focus on task $TG\$" 5 $((nf + 1)); sleep 0.5; shot inv0; } > $O/input-inv.txt 2>&1
NIV=$(wc -l < $L); : > $O/inv.txt
# KWin's default focus policy (Low, which activates a new window when it maps it) for the overlays, the test's again after them
kwinlevel() { printf '[Windows]\nFocusStealingPreventionLevel=%s\n' $1 > $XDG_CONFIG_HOME/kwinrc
  dbus-send --session --print-reply --dest=org.kde.KWin /KWin org.kde.KWin.reconfigure > /dev/null 2>&1; sleep 0.5; }
[ $C = kwin ] && kwinlevel 1
for k in alpha0 zero clear filter; do
  [ $k = clear ] && NCL=$(wc -l < $L)
  nd=$(grep -c "HELLO touch ACTION_DOWN at [0-9]*,[0-9]* task $TG" $L); nk=$(grep -c "HELLO key up KEYCODE_A task $TG" $L); nl=$(wc -l < $L)
  sh activity broadcast -a io.github.jimbambuli.ahl.OVERLAY -n io.github.jimbambuli.ahl.prov/io.github.jimbambuli.ahl.hello.Rcv --es kind $k >> $O/overlay.txt 2>&1
  waitfor "RCV io.github.jimbambuli.ahl.prov overlay shown $k" 10; sleep 1.5; shot inv-$k
  [ -n "$GH" ] && { click $((GX + GW / 2)) $((GY + GH / 2)); key 30; } >> $O/input-inv.txt 2>&1
  waitfor "HELLO key up KEYCODE_A task $TG" 5 $((nk + 1))
  # the windows the desktop gave the click (the bridge's pointer lines) and the overlay's window of no task, if any
  VIA=$(tail -n +$((nl + 1)) $L | grep -oE 'pointer (button 272|touch) down on task -?[0-9]+' | awk '{print $NF}' | sort -u | tr '\n' ',')
  WIN=$(tail -n +$((nl + 1)) $L | grep -oE 'hwc3-wayland: task -[0-9]+: a window of no task' | awk '{print $3}' | tr -d : | head -1)
  echo "$k touch $(( $(grep -c "HELLO touch ACTION_DOWN at [0-9]*,[0-9]* task $TG" $L) - nd )) key $(( $(grep -c "HELLO key up KEYCODE_A task $TG" $L) - nk )) changed $(python3 -I -c "
import sys, numpy as np; from PIL import Image
a, b = (np.asarray(Image.open(f).convert('RGB')).astype(int) for f in sys.argv[1:3])
print('%.4f' % (np.abs(a - b).max(axis=2) > 24).mean())" $O/shot-inv0.png $O/shot-inv-$k.png 2>&1) via ${VIA:-none} window ${WIN:-none}" >> $O/inv.txt
  sh activity broadcast -a io.github.jimbambuli.ahl.OVERLAY -n io.github.jimbambuli.ahl.prov/io.github.jimbambuli.ahl.hello.Rcv --ez remove true >> $O/overlay.txt 2>&1
  waitfor "RCV io.github.jimbambuli.ahl.prov overlay removed" 10 $(( $(grep -c 'RCV io.github.jimbambuli.ahl.prov overlay removed' $L) + 1 )); sleep 0.5
done
[ $C = kwin ] && kwinlevel 2
sed -n "$((NIV + 1)),${NCL:-\$}p" $L | grep -E 'hwc3-wayland: (task -|keyboard focus)' > $O/inv-log.txt
tail -n +$((${NCL:-0} + 1)) $L | grep -E 'hwc3-wayland: (task -|keyboard focus)' > $O/inv-clear.txt
touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done
kill $LP 2>/dev/null; wait $LP 2>/dev/null
[ $C = mutter ] && { exec 7>&-; wait $MS 2>/dev/null; kill $WPP $PWP 2>/dev/null; wait $WPP $PWP 2>/dev/null; }
kill $KP 2>/dev/null; wait $KP 2>/dev/null
grep -E 'hwc3-wayland|HELLO (touch|key|onResume|onDestroy)|desktop tasks' $L $O/broker.log | cut -c1-240 > $O/window.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
echo "compositor $C" >> $O/summary.txt
ln1() { grep -nE "$1" $L | head -1 | cut -d: -f1; }   # the first line in logcat with ERE
chk "no dialog of an inconsistent build: VINTF's check at boot holds (Build.isBuildConsistent)" "grep -q 'ActivityTaskManager' $L && ! grep -qE 'Vendor interface is incompatible|Build fingerprint is not consistent|verifyBuildAtBoot' $L"
DEC=yes; [ $C = mutter ] && DEC=no   # Mutter has no xdg-decoration (the client decorates)
chk "composer3 with the Wayland bridge is the display: connected to the test session's $C, as large as its output" "grep -q 'hwc3-wayland: connected; decoration $DEC, activation yes.*: display 1600x1400' $L && grep -q 'hwc3-wayland: display 1600x1400' $L"
chk "hello's task is an xdg_toplevel of the desktop, configured (the default window bar system: KWin decorates it, server side)" "grep -qE 'hwc3-wayland: task $T1: xdg_toplevel' $L && grep -qE 'hwc3-wayland: task $T1: toplevel configured' $L && { [ $C = mutter ] || grep -q 'decoration $T1 server' $L; }"
chk "hello, started from the launcher with its activation token (as ahl with XDG_ACTIVATION_TOKEN), takes the focus from the launcher" "[ -n '$TOK' ] && grep -q 'desktop tasks: task $T1 started from the launcher' $O/broker.log && grep -q 'hwc3-wayland: task $T1: activation with the launcher.s token $TOK' $L && grep -q 'hwc3-wayland: keyboard focus on task $T1\$' $L && grep -q 'keyboard focus lost' $O/launch.log"
F2=$(ln1 "keyboard focus on task $T2\$"); KC=$(ln1 'hwc3-wayland: key 46 up'); PD=$(ln1 "hwc3-wayland: pointer button 272 down on task $T1 "); TL2=$(ln1 "hwc3-wayland: task $T2: xdg_toplevel")
KEPT="[ -n '$KC' ] && { [ -z '$F2' ] || [ '$F2' -gt '$KC' ]; }"   # until the desktop activates it
chk "gamepad, started by the shell (no token) while hello is active, does not take the focus: hello keeps the desktop's and Android's (DesktopTasks at the start)" "[ -n '$TL2' ] && grep -q 'desktop tasks: task $T2 started without the user: the focus stays with task $T1' $O/broker.log && $KEPT"
F3=$(ln1 "keyboard focus on task $T3\$"); F4=$(ln1 "keyboard focus on task $T4\$"); KD=$(ln1 'hwc3-wayland: key 32 up')
chk "an app started by the app of the active window from the user's key (hello, key L): its window takes the focus with a token for that key" "[ -n '$T3' ] && grep -q 'desktop tasks: task $T3 ($S) started by uid' $O/broker.log && grep -q 'hwc3-wayland: task $T3: started by task $T1: a token for its input' $L && [ -n '$F3' ]"
if [ $C = kwin ]; then KEPT4="[ -n '$KD' ] && { [ -z '$F4' ] || [ '$F4' -gt '$KD' ]; }"; else KEPT4="[ -z '$F4' ]"; fi
chk "... its start activity goes on to its main one in the new task before the window is active: still the user's start, the focus is not taken back" "[ -n '$T3' ] && grep -aq 'ST create' $L && ! grep -q 'desktop tasks: task $T3 started without the user' $O/broker.log"
chk "a start without the user's input (hello behind the active window, asked by a broadcast): its window comes without the focus, a key goes to the active window" "[ -n '$T4' ] && grep -q 'desktop tasks: task $T4 started without the user: the focus stays with task $T3' $O/broker.log && grep -q 'hwc3-wayland: -> broker: shown $T4' $L && ! grep -q 'hwc3-wayland: task $T4: started by task' $L && $KEPT4"
chk "... its window appears after the user's click into hello (the staggered start)" "[ -n '$PD' ] && [ -n '$TL2' ] && [ '$PD' -lt '$TL2' ]"
chk "... a key then goes to hello (C), not to gamepad" "grep -q 'HELLO key up KEYCODE_C task $T1' $L"
[ $C = mutter ] && chk "... the seat loses its keyboard and pointer and gets them again (Mutter: a remote desktop session ends, a new one): the bridge takes the new ones, a key goes to hello again (the pointer's clicks: the checks below)" "grep -q 'hwc3-wayland: the seat has no keyboard' $L && grep -q 'hwc3-wayland: the seat has no pointer' $L && [ \$(grep -c 'HELLO key up KEYCODE_C task $T1' $L) -ge 2 ]"
chk "... named as the app (ahl.DesktopTasks: app id = the package, the label) when it is made, after the broker's answer" "grep -q 'hwc3-wayland: task $T1: app $P \"Hello\"' $L && grep -q 'hwc3-wayland: task $T1: xdg_toplevel \"Hello\" app id $P ' $L && ! grep -q 'no answer from the broker' $L"
chk "the home task (the starter app's) is no window of the desktop: no toplevel, never shown, never focused (draft 7.2 §8)" "[ -n '$TH' ] && grep -q 'desktop tasks: task $TH is the home task' $O/broker.log && grep -qE 'hwc3-wayland: task $TH: home $TH(, no window| before its first layers)' $L && ! grep -q 'hwc3-wayland: task $TH: xdg_toplevel' $L && ! grep -qE 'broker: shown $TH( |\$)' $L && ! grep -qE 'desktop tasks: focus $TH\$' $O/broker.log"
chk "the screenshot shows hello's pixels (#2a7f62) across its task's width ($W1)" "[ -n '$W1' ] && wide $W1 $O/areas-one.txt"
chk "the tasks are freeform, side by side on the display: $X1,$Y1 ${W1}x$H1 and $X2,$Y2 ${W2}x$H2 (PC form factor, freeform window management)" "grep -qE '#$T1 .*mode=freeform' $O/activities.txt && grep -qE '#$T2 .*mode=freeform' $O/activities.txt && [ -n '$W2' ] && [ \$(( $X1 + $W1 <= $X2 || $X2 + $W2 <= $X1 || $Y1 + $H1 <= $Y2 || $Y2 + $H2 <= $Y1 )) = 1 ]"
chk "a click of the desktop's pointer arrives in hello's activity" "grep -q 'HELLO touch ACTION_DOWN at [0-9]*,[0-9]* task $T1' $L && grep -q 'HELLO touch ACTION_UP at [0-9]*,[0-9]* task $T1' $L"
chk "a key of the desktop's keyboard arrives in hello's activity" "grep -q 'HELLO key down KEYCODE_A task $T1' $L && grep -q 'HELLO key up KEYCODE_A task $T1' $L"
chk "a second app (gamepad): its own task and toplevel, named as the app, while hello's window stays" "[ -n '$T2' ] && [ '$T1' != '$T2' ] && grep -q 'hwc3-wayland: task $T2: xdg_toplevel \"Gamepad\" app id $E ' $L && ! sed -n '/broker: shown $T2/,/broker: close $T2/p' $L | grep -q 'broker: gone $T1'"
chk "... the screenshot shows hello's pixels beside it, as wide as hello's task" "wide '$W1' $O/areas-two.txt"
chk "the desktop activates gamepad's window (KWin: a click on it; Mutter: Alt+Tab): it has the keyboard: the key B does not reach hello" "grep -q 'hwc3-wayland: keyboard focus on task $T2' $L && grep -q 'desktop tasks: focus $T2' $O/broker.log && grep -q 'hwc3-wayland: key 48 up' $L && ! grep -q 'HELLO key .* KEYCODE_B' $L"
chk "the desktop resizes hello's window to ${RW}x$RH: its task (resizeTask) and its window in the app get that size" "[ -n '$RH' ] && { [ $C = mutter ] || [ ${RW}x$RH = $(awk -v s=$SC 'BEGIN {printf "%dx%d", 600 * s, 700 * s}') ]; } && grep -qE 'desktop tasks: task $T1 .* resized: ' $O/broker.log && grep -qE 'hwc3-wayland: task $T1 at [0-9]+,[0-9]+ ${RW}x$RH' $L && head -n $NL $L | grep -E 'HELLO window \\[[0-9]+,[0-9]+\\]\\[[0-9]+,[0-9]+\\] task $T1' | tail -1 | awk -F'[][,]' '{exit !(\$5-\$2==$RW && \$6-\$3==$RH)}'"
onewindow() { awk 'function near(a, b) {return a - b <= 16 && b - a <= 16} $1 == "area" {if (!n++) {x = $2; w = $4} else if (!near($2, x) || !near($4, w)) bad = 1} END {exit !(n && !bad)}' $1; }   # every area spans the same window
near2() { [ $(( $1 - $2 )) -ge -12 ] && [ $(( $1 - $2 )) -le 12 ]; }   # two lengths within 12 px (8 px cells)
within() { awk -v x="$HX" -v w="$HW" '$1 == "area" {n++; if ($2 < x - 8 || $2 + $4 > x + w + 8) bad = 1} END {exit !(n == 1 && !bad)}' $1; }   # one area, within hello's window
chk "the tasks overlap on the display (hello $X1R,$Y1R ${W1R}x$H1R over gamepad $X2R,$Y2R ${W2R}x$H2R): hello's window shows hello's pixels across its whole width, no other window shows them" "[ -n '$W2R' ] && [ \$(( ${X1R:-0} + ${W1R:-0} )) -gt '${X2R:-99999}' ] && wide '$RW' $O/areas-three.txt && onewindow $O/areas-three.txt"
chk "... the desktop composes: hello's and gamepad's layers are subsurfaces of their windows" "grep -q 'hwc3-wayland: layer [0-9]* of task $T1: a subsurface of its window' $L && grep -q 'hwc3-wayland: layer [0-9]* of task $T2: a subsurface of its window' $L"
# (at a fractional scale a layer off the desktop's logical pixels stays in the client target: there the pixels only)
[ "$SC" = 1 ] && chk "hello's layer of YCbCr pixels (YUV_420_888, BT.601 limited) is a subsurface of its window with that matrix and range (color-representation-v1): none in the client target for a YCbCr buffer" "grep -q 'HELLO yuv drawn true' $L && grep -qE 'layer [0-9]+: YCbCr matrix 4 range 2 \\(color-representation-v1' $O/yuv-log.txt && ! grep -q 'in the client target: a YCbCr buffer' $O/yuv-log.txt"
chk "... shown red as Android shows it (Y 81, Cb 90, Cr 240): about 128 px wide on the screen" "wide 128 $O/areas-yuvred.txt"
LQ=$(sed -n 's/^quarters //p' $O/layers-shot.txt); LH=$(sed -n 's/^half //p' $O/layers-shot.txt)
[ "$SC" = 1 ] && chk "hello's layers with a buffer transform are subsurfaces of its window (wl_surface.set_buffer_transform): a quarter turn (Android's 4, Wayland's 1) and a flip with it (5, Wayland's 7); no layer in the client target for a buffer transform" "grep -q \"buffer transform 4 (Wayland's 1)\" $O/layers-log.txt && grep -q \"buffer transform 5 (Wayland's 7)\" $O/layers-log.txt && ! grep -q 'in the client target: a buffer transform' $L"
chk "... shown as Android shows them: their quarters (top left, top right, bottom left, bottom right) BRYG and YGBR: ${LQ:-none}" "[ '$LQ' = 'BRYG YGBR' ]"
if [ "$SC" != 1 ]; then
  chk "hello's layer at half its alpha: green at half its alpha over hello on the screen (${LH:-0} areas; at scale $SC off the desktop's logical pixels, in the client target)" "[ '${LH:-0}' -ge 1 ]"
elif [ $C = kwin ]; then
  chk "hello's layer at half its alpha is a subsurface with that alpha (alpha-modifier-v1): no layer in the client target for a plane alpha; green at half its alpha over hello on the screen (${LH:-0} areas)" "grep -qE 'layer [0-9]+: plane alpha 0.50 \\(alpha-modifier-v1\\)' $O/layers-log.txt && ! grep -q 'in the client target: a plane alpha' $L && [ '${LH:-0}' -ge 1 ]"
else
  chk "hello's layer at half its alpha: Mutter has no alpha-modifier-v1, it stays in the client target (a named limit), shown with that alpha (${LH:-0} areas)" "grep -q 'in the client target: a plane alpha (the compositor has no alpha-modifier-v1)' $O/layers-log.txt && [ '${LH:-0}' -ge 1 ]"
fi
echo "info layers in the client target, by reason: $(grep -oE 'hwc3-wayland: layer [0-9]+ of task [0-9]+: in the client target: .*' $L | sed 's/.*client target: //' | sort | uniq -c | tr -s ' \n' ' '); $(grep -oE 'hwc3-wayland: frames [0-9]+ \([0-9]+ with layers of a task in the client target\)' $L | tail -1 | sed 's/hwc3-wayland: //')" >> $O/summary.txt
chk "a dialog of hello (its dim layer and its window) is in hello's window, in no other" "grep -q 'HELLO dialog shown task $T1' $L && within $O/areas-dialog.txt"
chk "a popup window of hello is in hello's window, in no other: a window of hello's task (its layers carry the task), no window of its own (G3 C)" "grep -q 'HELLO popup shown task $T1' $L && within $O/areas-popup.txt && ! sed -n '/HELLO popup shown task $T1/,/HELLO popup dismissed task $T1/p' $L | grep -q 'a window of no task of uid'"
# hello's toast view: its place on the screen relative to hello's window as Android has it on hello's task (the bridge's DX,DY;
# the task's height H): left edge DX from the window's (hello's content reaches its left edge), top edge DY - H from the
# window's bottom (and its bottom); the areas of hello's colour: the leftmost and lowest edges (its views and the toast
# view cut it; 8 px cells)
read -r _ TVX TVY TVW TVH < <(grep -m1 '^area' $O/areas-toastview.txt 2>/dev/null)
read -r HVL HVB < <(awk '$1 == "area" {if (l == "" || $2 < l) l = $2; if ($3 + $5 > b) b = $3 + $5} END {print l, b}' $O/areas-toastview-hello.txt 2>/dev/null)
read -r TVDX TVDY < <(grep -oE "hwc3-wayland: task ${TV:-x}: an xdg_popup of task $T1 \(.*\) at -?[0-9]+,-?[0-9]+ on it" $L | tail -1 | sed 's/.* at \(-*[0-9]*\),\(-*[0-9]*\) on it/\1 \2/')
TVTH=$(sed -n "/hwc3-wayland: task ${TV:-x}: an xdg_popup of task/q; s/.*hwc3-wayland: task $T1 at [0-9]*,[0-9]* [0-9]*x\([0-9]*\)\$/\1/p" $L | tail -1)
chk "hello's own toast view (TYPE_TOAST, a window of no task of hello's uid) while hello's window is shown: a popup of hello's window, no window of its own (G3 B)" "[ -n '$TV' ] && grep -qE 'hwc3-wayland: task $TV: a window of no task of uid [0-9]+' $L && ! grep -qE 'hwc3-wayland: task $TV: xdg_toplevel' $L && grep -q 'hwc3-wayland: task $TV: first frame' $L"
chk "... on the screen purple 160x96 at Android's place on hello's window (${TVDX:-?},${TVDY:-?} on its task of height ${TVTH:-?}: at ${TVX:-?},${TVY:-?} on the screen, hello's window's left edge ${HVL:-?}, bottom ${HVB:-?})" "[ -n '$TVH' ] && [ -n '$HVB' ] && [ -n '$TVDY' ] && [ -n '$TVTH' ] && near2 \$(( $TVX - $HVL )) $TVDX && near2 \$(( $TVY - $HVB )) \$(( $TVDY - $TVTH )) && near2 $TVW 160 && near2 $TVH 96"
chk "... gone with the toast (its popup destroyed)" "[ -n '$TV' ] && grep -q 'hwc3-wayland: task $TV: xdg_popup destroyed' $L"
chk "an overlay of an app without a window (prov, TYPE_APPLICATION_OVERLAY): a toplevel of its own named as the app (the broker's owner $OVU: Provider, app id the package), not as the system (G3 A)" "[ -n '$OVU' ] && grep -q 'desktop tasks: owner $OVU\$' $O/broker.log && grep -qE 'hwc3-wayland: task $OVT: xdg_toplevel \"Provider\" app id io.github.jimbambuli.ahl.prov ' $L"
chk "... on the screen teal 200x120" "wide 200 $O/areas-overlay.txt"
if [ $C = kwin ]; then
  chk "... KWin decorates it (server side): no caption of the world" "[ -n '$OVT' ] && grep -q 'hwc3-wayland: task $OVT: decoration server side' $L && ! grep -qE 'window bar: dialog $OVT: caption [0-9]+x' $O/broker.log"
else
  read -r PX1 PY1 <<< "$OA1"; read -r PX2 PY2 <<< "$OA2"; read -r QX1 QY1 QW1 QR1 <<< "$OC1"; read -r QX2 QY2 _ QR2 <<< "$OC2"
  chk "... Mutter leaves its decoration to it: the world's caption above it ($OCW x $OCH px), the app's name (Provider), no buttons; on the screen ${QW1:-0} x ${QR1:-0} px at ${QX1:-?},${QY1:-?}, right above the overlay (${PX1:-?},${PY1:-?})" \
    "grep -q 'hwc3-wayland: task $OVT: decoration client side (the compositor has no xdg-decoration): the broker.s caption' $L && [ -n \"\$OCAP\" ] && grep -qE 'window bar: dialog $OVT: caption [^,]*, [a-z]+, active, .*, Provider\$' $O/broker.log && ! grep -q 'window bar: task $OVT: caption texts' $O/broker.log && [ -n '$QR1' ] && [ -n '$PY1' ] && [ \$(( ${PY1:-0} - ${QY1:-0} - ${OCH:-0} )) -ge -4 ] && [ \$(( ${PY1:-0} - ${QY1:-0} - ${OCH:-0} )) -le 12 ]"
  chk "... a drag on the caption moves the window (its request, the desktop's move): caption ${QX1:-?},${QY1:-?} -> ${QX2:-?},${QY2:-?}, overlay ${PX1:-?},${PY1:-?} -> ${PX2:-?},${PY2:-?} (by -100,-50)" \
    "grep -q 'window bar: dialog $OVT: move' $O/broker.log && grep -q 'hwc3-wayland: task $OVT: move 0 0 asked of the desktop' $L && [ -n '$QR2' ] && [ -n '$PY2' ] && [ \$(( ${PX2:-0} - ${PX1:-0} + 100 )) -ge -12 ] && [ \$(( ${PX2:-0} - ${PX1:-0} + 100 )) -le 12 ] && [ \$(( ${PY2:-0} - ${PY1:-0} + 50 )) -ge -12 ] && [ \$(( ${PY2:-0} - ${PY1:-0} + 50 )) -le 12 ] && [ \$(( ${QX2:-0} - ${QX1:-0} + 100 )) -ge -12 ] && [ \$(( ${QX2:-0} - ${QX1:-0} + 100 )) -le 12 ]"
fi
chk "... gone when the app removes it" "[ -n '$OVT' ] && grep -q 'RCV io.github.jimbambuli.ahl.prov overlay removed' $L && grep -q 'hwc3-wayland: task $OVT: xdg_toplevel destroyed' $L"
chk "... its caption with it: the broker's gone (KWin and Mutter)" "[ -n '$OVT' ] && grep -q 'desktop tasks: gone $OVT\$' $O/broker.log"
for k in alpha0 zero; do
  chk "an invisible overlay ($k: NOT_FOCUSABLE, NOT_TOUCHABLE) over hello: no window of the desktop, the screen as before ($(grep "^$k " $O/inv.txt)), a click and a key go to hello" \
    "grep -q 'overlay shown $k' $L && grep -qE '^$k touch [1-9][0-9]* key [1-9][0-9]* changed 0\.00[0-4]' $O/inv.txt"
done
chk "... none takes the keyboard focus or becomes a window of no task" "[ -n '$GH' ] && ! grep -qE 'task -|keyboard focus on task (-|[0-9]+\$)' <(grep -v 'keyboard focus on task $TG\$' $O/inv-log.txt)"
for k in clear filter; do
  read -r _ _ _ _ _ _ KC _ KV _ KW <<< "$(grep "^$k " $O/inv.txt)"; [ "$KW" = none ] && KW=
  [ $k = clear ] && SEEN="the screen as before ($KC)" SC2="awk -v c='$KC' 'BEGIN {exit !(c != \"\" && c < 0.005)}'" || SEEN="shown: the screen tinted ($KC)" SC2="awk -v c='$KC' 'BEGIN {exit !(c != \"\" && c > 0.5)}'"
  if [ $C = kwin ]; then   # KWin has layers: one above everything, no keyboard focus (owner's decision of 20.12.2026)
    chk "an overlay over the whole display ($k: NOT_FOCUSABLE, NOT_TOUCHABLE): a layer surface of its own (${KW:-none}, overlay), no toplevel, no task bar entry, $SEEN" \
      "[ -n '$KW' ] && grep -qE 'hwc3-wayland: task $KW: a layer surface \(overlay, [a-z.]+\) for .*not touchable \(no decoration, an empty input region\), not focusable' $L && ! grep -qE 'hwc3-wayland: task $KW: xdg_toplevel' $L && ! grep -q 'desktop tasks: dialog $KW ' $O/broker.log && $SC2"
  else
    chk "an overlay over the whole display ($k: NOT_FOCUSABLE, NOT_TOUCHABLE): a toplevel of its own (${KW:-none}) without decoration (Mutter has no layers), $SEEN" \
      "[ -n '$KW' ] && grep -qE 'hwc3-wayland: task $KW: xdg_toplevel \"Provider\" ' $L && grep -q 'hwc3-wayland: task $KW: not touchable (no decoration, an empty input region), not focusable' $L && ! grep -q 'desktop tasks: dialog $KW ' $O/broker.log && $SC2"
  fi
  chk "... the click goes through it to hello's window on the desktop (pointer on task ${KV%,}), the key to hello, the desktop does not activate it (KWin: under its default rule Low)" \
    "grep -qE '^$k touch [1-9][0-9]* key [1-9][0-9]* ' $O/inv.txt && [ '${KV}' = '$TG,' ] && [ -n '$KW' ] && ! grep -qE 'hwc3-wayland: (task $KW: activated|keyboard focus on task $KW\$)' $L"
done
chk "the desktop's wheel scrolls in hello's window where the pointer is: down (AXIS_VSCROLL < 0), then up" "grep -qE 'HELLO scroll v -[0-9.]+ h 0.0 at [0-9]+,[0-9]+ task $T1' $L && grep -qE 'HELLO scroll v [1-9][0-9.]* h 0.0 at [0-9]+,[0-9]+ task $T1' $L"
chk "a drag of the window's size: $RN sizes from the desktop, the task at the last ($RS) $RT s after it (at most 1.5 s)" "[ '${RN:-0}' -ge 5 ] && awk -v t='$RT' 'BEGIN {exit !(t != \"never\" && t <= 1.5)}'"
chk "... each size shown in the window (the app's frame) $RM ms after it was told (median, at most 100 ms; max $RX ms), $RR sizes/s" "awk -v m='$RM' 'BEGIN {exit !(m != \"\" && m >= 0 && m <= 100)}'"
chk "no size told to the broker twice in a row: $RP repeats (the whole test)" "[ '$RP' = 0 ]"
[ $C = kwin ] && chk "... KWin's sizes of the drag's 60 steps: $RN told to the broker (at least 48: one a step, the next once the size before is applied)" "[ '${RN:-0}' -ge 48 ]"
DPI=$(awk -v s=$SC 'BEGIN {printf "%d", 160 * s + 0.5}'); SCF=$(awk -v s=$SC 'BEGIN {printf "%.3f", s}')
chk "the desktop's scale $SCF: the display has the output's pixels, the density is $DPI dpi (160 per logical pixel)" "grep -qE 'hwc3-wayland: connected; .*: display [0-9]+x[0-9]+, logical [0-9]+x[0-9]+, scale $SCF' $L && grep -qE 'desktop tasks: the desktop.s scale .*: density $DPI dpi' $O/broker.log && grep -q 'HELLO density $DPI task $T1' $L"
chk "closing gamepad's window removes its task; hello's window stays and shows hello" "grep -q 'desktop tasks: task $T2 removed: true' $O/broker.log && grep -q 'hwc3-wayland: -> broker: gone $T2' $L && ! sed -n '/broker: gone $T2/,/broker: close $T1/p' $L | grep -q 'broker: gone $T1' && wide '$RW' $O/areas-four.txt"
chk "closing hello's window removes its task: its activity ends, its window goes" "grep -q 'desktop tasks: task $T1 removed: true' $O/broker.log && grep -q 'HELLO onDestroy task $T1' $L && grep -q 'hwc3-wayland: -> broker: gone $T1' $L"
PC=$(ln1 "hwc3-wayland: pointer button 272 down on task $SW "); GONE=$(ln1 "hwc3-wayland: task $SW: xdg_toplevel destroyed")
KL=$(ln1 "ActivityManager: Killing [0-9]+:$P/[a-z0-9]+ \\(adj [0-9]+\\): crash")   # the dialog's answer: the crashed app ends
chk "a dialog of the system of no task (hello's crash dialog, AppErrorDialog) is a window of the desktop of its own: named as the system, with its pixels as a subsurface" "[ -n '$SW' ] && grep -q 'HELLO crash asked task $T5' $L && grep -qE 'hwc3-wayland: task $SW: xdg_toplevel \"[^\"]*\" app id android ' $L && grep -qE 'hwc3-wayland: layer [0-9]+ of task $SW: a subsurface of its window' $L && grep -q 'hwc3-wayland: task $SW: first frame' $L"
read -r KX1 KY1 KW1 KR1 <<< "$CA1"; read -r KX2 KY2 _ KR2 <<< "$CA2"
if [ $C = kwin ]; then
  chk "... KWin decorates it (server side): no caption of the world" "grep -q 'hwc3-wayland: task $SW: decoration server side' $L && grep -qE 'window bar: dialog $SW \\(decoration server\\): no caption' $O/broker.log && ! grep -qE 'window bar: dialog $SW: caption [0-9]+x' $O/broker.log"
else
  chk "... Mutter leaves its decoration to it: the world's caption above the dialog's frame ($CW x $CH px at $FL,$FT of its surface), the system's name, no buttons; on the screen ${KW1:-0} x ${KR1:-0} px at ${KX1:-?},${KY1:-?}" "grep -q 'hwc3-wayland: task $SW: decoration client side (the compositor has no xdg-decoration): the broker.s caption' $L && [ -n \"\$CAPL\" ] && grep -qE 'window bar: dialog $SW: caption .*, active, background #[0-9a-f]{8}, foreground #[0-9a-f]{8}, maximize, Android System' $O/broker.log && [ '${KR1:-0}' -ge \$(( ${CH:-99} - 2 )) ] && [ '${KW1:-0}' -ge \$(( ${CW:-9999} * 9 / 10 )) ] && ! grep -qE 'window bar: dialog $SW: (menu|maximize|minimize|close)' $O/broker.log"
  chk "... the dialog stays where the desktop placed it: its frame on the screen at y $(( ${KY1:-0} + ${CH:-0} )), where Mutter centred the window (its height ${H0:-?}) and the frame lay in it: y ${FEXP:-?} (+-6: Android's animation)" "[ -n '$KR1' ] && [ -n '$H0' ] && [ \$(( ${KY1:-0} + ${CH:-0} - ${FEXP:-0} )) -ge -6 ] && [ \$(( ${KY1:-0} + ${CH:-0} - ${FEXP:-0} )) -le 6 ]"
  chk "... a drag on the caption moves the window (its request, the desktop's move from the press): ${KX1:-?},${KY1:-?} -> ${KX2:-?},${KY2:-?} (by -100,-50)" "grep -q 'window bar: dialog $SW: move' $O/broker.log && grep -q 'hwc3-wayland: task $SW: move 0 0 asked of the desktop' $L && [ -n '$KR2' ] && [ \$(( ${KX2:-0} - ${KX1:-0} + 100 )) -ge -12 ] && [ \$(( ${KX2:-0} - ${KX1:-0} + 100 )) -le 12 ] && [ \$(( ${KY2:-0} - ${KY1:-0} + 50 )) -ge -12 ] && [ \$(( ${KY2:-0} - ${KY1:-0} + 50 )) -le 12 ]"
fi
chk "... activated over hello, the active window, with a token for the user's click there; it has the keyboard" "grep -q 'hwc3-wayland: task $SW: started by task $T5: a token for its input' $L && grep -q 'hwc3-wayland: keyboard focus on task $SW\$' $L"
chk "... the user's click on its button Close app ($CB) closes it: hello's process ends, the dialog's window goes" "[ -n '$PC' ] && [ -n '$KL' ] && [ -n '$GONE' ] && [ '$PC' -lt '$KL' ] && [ '$KL' -lt '$GONE' ]"
KL2=$(grep -cE "ActivityManager: Killing [0-9]+:$P/[a-z0-9]+ \\(adj [0-9]+\\): crash" $L)
chk "the desktop closes a system dialog's window (hello's crash dialog anew, $SW2): Back to it (the bridge's close, the broker's Back), the dialog cancelled closes the crashed app (Dialog.cancel), its window goes" "[ -n '$SW2' ] && grep -q 'hwc3-wayland: task $SW2: the desktop.s close of a system dialog: Back to it' $L && grep -q 'desktop tasks: dialog $SW2 closed on the desktop: Back to it' $O/broker.log && [ '$KL2' -gt '$NKL' ] && grep -q 'hwc3-wayland: task $SW2: xdg_toplevel destroyed' $L"
# (an event for the window of an app that crashed, while its dialog waits for the answer, times out as on a device: AOSP's
# ActivityManager reports no ANR of a crashing app, "Crashing app skipping ANR"; 17.12.: the pointer's HOVER_EXIT of
# hello's window when it went to the dialog, the click on Close more than 5 s later under load)
chk "no window timed out waiting for input but the crashed app's (no ANR: the system dialog did not hold the focus unseen)" \
  "! grep -q 'ActivityManager: ANR in ' $L && [ \$(grep -c 'WindowManager: ANR in .*Input dispatching timed out' $L) = \$(grep -c 'ActivityManager: Crashing app skipping ANR: .*Input dispatching timed out' $L) ]"
:
MHZ=$(grep -oE 'hwc3-wayland: connected; .* [0-9]+ mHz: display' $L | head -1 | awk '{print $(NF-2)}')
HZ=$(awk -v m="$MHZ" 'BEGIN {printf "%.2f", m / 1000}')
grep -aoE 'NDKT vsync .*' $L | sed 's/^NDKT //' > $O/vsync.txt
near() { awk -v x="$1" -v y="$2" 'BEGIN {exit !(x != "" && y > 0 && x > y * 0.995 && x < y * 1.005)}'; }   # within 0.5 %
chk "the display's rate is the test monitor's: ${MHZ:-?} mHz (Mutter: ${AHL_TEST_REFRESH:-60} Hz asked), SurfaceFlinger's mode ${HZ} Hz" "[ -n '$MHZ' ] && { [ $C = kwin ] || near $MHZ $(( ${AHL_TEST_REFRESH:-60} * 1000 )); } && grep -q 'hwc3-wayland: display 1600x1400, vsync period [0-9]* ns (the output.s mode)' $L && grep -q 'activeMode=.*vsyncRate=$HZ Hz' $O/sf-vsync.txt && grep -q 'renderRate=$HZ Hz' $O/sf-vsync.txt"
chk "the display's vsyncs are the desktop's: on the grid of wp_presentation's times of the window's output, mapped to CLOCK_MONOTONIC" "grep -qE 'hwc3-wayland: vsync from the desktop: presentation clock [0-9]+, refresh [0-9]+ ns' $L && grep -qE 'hwc3-wayland: vsync: presented [0-9]+ .*anchored [1-9]' $L && ! grep -q 'the display.s vsyncs keep its mode' $L"
P1=$(awk '/^vsync main:/ {print $6}' $O/vsync.txt); P2=$(awk '/^vsync thread:/ {print $6}' $O/vsync.txt); P3=$(awk '/^vsync native:/ {print $6}' $O/vsync.txt)
PER=$(( 1000000000000 / ${MHZ:-1} ))   # the monitor's period (ns)
R=$(awk '/^vsync display/ {print $3}' $O/vsync.txt); FPS=$(awk '/^vsync drawing/ {print $3}' $O/vsync.txt)
echo "vsync  $(tr '\n' '|' < $O/vsync.txt)" >> $O/summary.txt
echo "compositor $(cat $O/compositor.txt)" >> $O/summary.txt
# the app's period is the display's: the monitor's, or as slow as the desktop presented meanwhile (a test compositor under load
# is slower than its monitor; the bridge follows it), not outside
paced() { local d n; read -r _ d n < <(grep "^$1 " $O/vsync-desktop.txt); awk -v x="$2" -v p=$PER -v d="${d:-0}" -v n="${n:-0}" \
  'BEGIN {lo = p; hi = p; if (n >= 120 && d > hi) hi = d; if (n >= 120 && d > 0 && d < lo) lo = d; exit !(x != "" && x > lo * 0.995 && x < hi * 1.01)}'; }
chk "an app sees it: Display.getRefreshRate $R Hz; Choreographer's frame period (median of 300) main $P1, thread $P2, AChoreographer $P3 ns, the monitor's $PER ns or the desktop's pace meanwhile ($(tr '\n' ' ' < $O/vsync-desktop.txt)); drawing $FPS frames/s" "grep -q '^done vsync' <(grep -aoE 'NDKT .*' $L | sed 's/^NDKT //') && near '$R' $HZ && paced main '$P1' && paced thread '$P2' && paced native '$P3'"
chk "a window under another one on Android's display (hello, $TA; gamepad's window maximized over it, $TB: its task fills the display) keeps its layers, as a desktop program's: not hidden, the same toplevel" "[ -n '$TA' ] && [ -n '$TB' ] && grep -q 'desktop tasks: state $TB maximized' $O/broker.log && [ '$NH1' = 0 ] && [ '$NA1' = 1 ]"
chk "... gamepad's window minimized (its bar's request): hello's window shows hello (#2a7f62)" "grep -q 'hwc3-wayland: task $TB: minimize 0 0 asked of the desktop' $L && grep -q '^area ' $O/areas-hidden.txt"
[ $C = kwin ] && chk "... the desktop activates hello's window (KWin scripting, as its task bar): the task comes to the front (setFocusedTask), the same window" "[ \$(grep -c 'hwc3-wayland: -> broker: focus $TA\$' $L) -gt '${NFA:-99}' ] && grep -q 'keyboard focus on task $TA\$' $L && [ '$NA2' = 1 ]"
chk "... covered again (gamepad anew from the launcher, $TC, maximized), hello started from the launcher with its activation token (task $TL): the same window, activated with the token, takes the focus" "[ -n '$TOK2' ] && [ '$TL' = '$TA' ] && [ '$NA2' = 1 ] && [ \$(grep -c 'keyboard focus on task $TA\$' $L) -gt '${NF2:-99}' ] && grep -q 'hwc3-wayland: task $TA: activation with the launcher.s token $TOK2' $L"
chk "... hello moves its task to the back (Activity.moveTaskToBack): Android hides it (\"hidden\"), its window is minimized on the desktop, not destroyed ($NAE toplevels of hello's task in all)" "[ \$(grep -c 'hwc3-wayland: -> broker: hidden $TA\$' $L) -gt '${NH3:-99}' ] && grep -q 'desktop tasks: task $TA moved to the back: its window minimized' $O/broker.log && grep -q 'hwc3-wayland: task $TA: minimize 0 0 asked of the desktop' $L && [ '$NAE' = 1 ] && [ '$NDE' = 0 ]"
[ $C = kwin ] && chk "the desktop activates a window that is not Android's (the launcher's): hello's window loses Android's focus (onWindowFocusChanged(false)), WindowManager has no focused window; the desktop's activation of hello's window gives it back (true)" "grep -q 'hwc3-wayland: -> broker: outside' $L && [ '$GWF' -gt '$NWF' ] && grep -q 'mCurrentFocus=null' $O/window-away.txt && [ '$GWT' -gt '$NWT' ] && grep -qE 'mCurrentFocus=Window\{.* $P/' $O/window-back.txt"
chk "a start by the active app's timer 2 s after the user's key (hello, T: within AOSP's grace period of 10 s): its window takes the focus with a token for the key" "[ -n '$T6' ] && grep -q 'HELLO start of io.github.jimbambuli.ahl.st after 2000 ms' $L && grep -q 'hwc3-wayland: task $T6: started by task $T1: a token for its input' $L && grep -q 'keyboard focus on task $T6\$' $L"
chk "... 12 s after the key (U: after the grace period): its window comes without the focus (no token), the next key goes to hello" "[ -n '$T7' ] && grep -q 'HELLO start of io.github.jimbambuli.ahl.st after 12000 ms' $L && grep -q 'hwc3-wayland: task $T7: started by task $T1, no input of the user within 10 s' $L && [ '$F7' = 0 ] && grep -q 'HELLO key up KEYCODE_M task $T1' $L"
chk "the home key (KEYCODE_HOME): every window of the world's apps is minimized on the desktop (hello $TD, gamepad $TE), hello's activity stops behind the home screen" "[ -n '$TE' ] && tail -n +$NHK $L | grep -q 'hwc3-wayland: task $TD: minimize 0 0 asked of the desktop' && tail -n +$NHK $L | grep -q 'hwc3-wayland: task $TE: minimize 0 0 asked of the desktop' && grep -q 'HELLO onStop task $TD' $L && ! sed -n '$NBK,${NBH}p' $O/broker.log | grep -q 'started without the user: the focus stays'"
chk "... the intent HOME as well (hello $TF): its window minimized, its activity stops" "[ -n '$TF' ] && tail -n +$NHI $L | grep -q 'hwc3-wayland: task $TF: minimize 0 0 asked of the desktop' && grep -q 'HELLO onStop task $TF' $L && ! sed -n '$NBI,${NBG}p' $O/broker.log | grep -q 'started without the user: the focus stays'"
chk "every process ended with the test: the world's and KWin" "! pgrep -s $BW > /dev/null && ! kill -0 $KP 2>/dev/null"
# the time from the world's first log line to the first window shown (orientation, no bound)
python3 -I - $L >> $O/summary.txt 2>/dev/null <<'PY'
import re, sys
t = lambda l: (lambda h, m, s: h * 3600 + m * 60 + s)(*[float(x) for x in re.match(r"\S+ (\d+):(\d+):([\d.]+)", l).groups()])
ls = [l for l in open(sys.argv[1], errors="replace") if re.match(r"\d\d-\d\d \d", l)]
shown = [l for l in ls if "hwc3-wayland: -> broker: shown" in l]
if ls and shown: print("time   world start to the first window shown: %.2f s" % (t(shown[0]) - t(ls[0])))
PY
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H
cat $O/summary.txt
exit $ok

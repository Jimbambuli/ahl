#!/bin/bash
# Smoke test "pausehidden": AHL Settings' "Pause hidden apps" (ahl.HiddenApps, ahl.Handheld). Off, an app whose window is minimized or on another workspace goes on; on, it is
# stopped after a moment, draws nothing, its music service plays on, and shown again it runs at once with the desktop's windows and focus as they were. Not stopped: a short
# look elsewhere, picture-in-picture (while the screen is recorded: cast.sh). Without a choice: on for a phone (staged in /sys), off for this computer and for a laptop with a touchscreen.
# The device world with a test desktop session (world.sh; AHL_TEST_COMPOSITOR=mutter: GNOME's).
# usage: pausehidden.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.perftest E=io.github.jimbambuli.ahl.hello FX=io.github.jimbambuli.ahl.fix S=io.github.jimbambuli.ahl.settings
M=; [ "$AHL_TEST_COMPOSITOR" != mutter ] || M=yes
R=$O/steps.txt; : > $R
if [ -n "$M" ]; then mkdir -p $XDG_CONFIG_HOME/glib-2.0/settings; printf '%s\n' '[org/gnome/mutter]' 'dynamic-workspaces=false' '[org/gnome/desktop/wm/preferences]' 'num-workspaces=2' \
  '[org/gnome/desktop/wm/keybindings]' "switch-to-workspace-1=['<Super>1']" "switch-to-workspace-2=['<Super>2']" > $XDG_CONFIG_HOME/glib-2.0/settings/keyfile; fi
config() { timeout 60 $T/own/bin/ahl sandbox am config put $S pausehidden $1 > /dev/null 2>&1; }
setting() { timeout 60 $T/own/bin/ahl sandbox am config get $S 2> /dev/null | sed -n 's/^pausehidden=//p'; }
log() { applog $P | grep -ac "perftest: $1"; }
more() { [ $(log "$1") -gt $2 ]; }
task() { grep -oE "hwc3-wayland: task [0-9]+: app $1 " $L | tail -1 | awk '{print $3}' | tr -d :; }
drawn() { local a=$(frames $P); sleep 2; echo $(( $(frames $P) - a )); }   # frames within 2 s
js() {   # KWin runs SCRIPT; w: perftest's window
  local n=r$RANDOM$RANDOM id; echo "const w = workspace.windowList().filter(w => String(w.resourceClass).includes('$P'))[0]; $1" > $O/$n.js
  id=$(dbus-send --session --print-reply --dest=org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript string:$O/$n.js string:$n | awk '/int32/ {print $2}')
  dbus-send --session --print-reply --dest=org.kde.KWin /Scripting/Script$id org.kde.kwin.Script.run > /dev/null; }
combo() { input key $1 1 sleep 60 key $2 1 sleep 60 key $2 0 sleep 60 key $1 0 sleep 200; }
minimize() { sh ahl.desktop_tasks request $TP minimize > /dev/null 2>&1; }
restore() { if [ -n "$M" ]; then combo 56 15; else js 'w.minimized = false; workspace.activeWindow = w;'; fi; }
elsewhere() { if [ -n "$M" ]; then combo 125 3; else js 'if (workspace.desktops.length < 2) workspace.createDesktop(1, "two"); w.desktops = [workspace.desktops[1]];'; fi; }
here() { if [ -n "$M" ]; then combo 125 2; else js 'w.desktops = [workspace.desktops[0]];'; fi; }
focused() { grep -oE "hwc3-wayland: -> broker: focus [0-9]+" $L | tail -1; }
bars() { python3 -I - $1 <<'PY'
import sys
from PIL import Image
c = Image.open(sys.argv[1]).convert("RGB").getcolors(1 << 24)
near = lambda r, g, b: sum(n for n, p in c if abs(p[0] - r) + abs(p[1] - g) + abs(p[2] - b) < 24)
print(near(0x20, 0x20, 0x20), near(0x40, 0xa0, 0xff))
PY
}
stopped() { local n=$1; await ${2:-12} more stop $n; }
[ -n "$M" ] || world_pipewire
SOUND=(); [ -n "$M" ] || SOUND=(--setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0)
WORLD_MAX_S=240 world_start "${SOUND[@]}"
install_apks $B/hello.apk $B/perftest.apk $B/fix.apk
echo "computer $(setting)" >> $R
start hello $E/.Main; start perf $P/.Main --ez music true; TP=$(task $P); await 20 more start 0; sleep 3
echo "shown $(drawn)" >> $R
config off; N=$(log stop); minimize; sleep 6; echo "off $(drawn) stops $(( $(log stop) - N ))" >> $R
# on while the window is hidden: at once
config on; T0=$(date +%s%N); stopped $N 5; echo "on stops $(( $(log stop) - N )) after $(( ($(date +%s%N) - T0) / 1000000 ))" >> $R
sleep 1; A=$(log tone); echo "on $(drawn)" >> $R; sleep 2; echo "tone $(( $(log tone) - A ))" >> $R
[ -n "$M" ] || { timeout 3 parec -d out.monitor --format=s16le --rate=48000 --channels=1 --raw > $O/tone.raw
  echo "peak $(python3 -I -c 'import array,sys; a = array.array("h", open(sys.argv[1], "rb").read()[:192000]); print(max(a, default=0))' $O/tone.raw)" >> $R; }
N=$(log start); T0=$(date +%s%N); restore; await 10 more start $N && echo "back after $(( ($(date +%s%N) - T0) / 1000000 ))" >> $R
screenshot $O/shot-back.png; echo "picture $(bars $O/shot-back.png)" >> $R; echo "back $(drawn)" >> $R
K=$(log 'key KEYCODE_J'); input key 36 1 sleep 60 key 36 0 sleep 200; await 5 more 'key KEYCODE_J' $K && echo "key there" >> $R
# shown again while the app cannot answer: the window has its last frame
N=$(log stop); minimize; stopped $N; sleep 1; A=$(world_pids "^$P\$"); kill -STOP $A; restore; sleep 1.5; screenshot $O/shot-last.png; kill -CONT $A; echo "last $(bars $O/shot-last.png)" >> $R; sleep 1
# another workspace; back without the focus (KWin: hello has it)
N=$(log stop); T0=$(date +%s%N); elsewhere; stopped $N; echo "workspace stops $(( $(log stop) - N )) after $(( ($(date +%s%N) - T0) / 1000000 ))" >> $R; sleep 3; echo "workspace $(drawn)" >> $R
[ -n "$M" ] || { js "workspace.activeWindow = workspace.windowList().filter(w => String(w.resourceClass).includes('$E'))[0];"; sleep 1; }
F=$(focused); W=$(grep -c "desktop tasks: task .* minimize" $O/broker.log); N=$(log start); here; await 10 more start $N; sleep 1; echo "here $(drawn)" >> $R
[ -n "$M" ] || { [ "$(focused)" = "$F" ] && echo "focus kept" >> $R; }
echo "minimized $(( $(grep -c "desktop tasks: task .* minimize" $O/broker.log) - W ))" >> $R
# a short look elsewhere
restore; sleep 1; N=$(log stop); if [ -n "$M" ]; then elsewhere; sleep 0.4; here; else js 'w.minimized = true;'; sleep 0.4; restore; fi; sleep 4; echo "short stops $(( $(log stop) - N ))" >> $R
# picture-in-picture
sh activity start-activity -W -n $FX/.Video --ez pip true > /dev/null 2>&1; waitfor "FIX +: video pip true" 20; TV=$(sh activity stack list 2> /dev/null | sed -n "s/^ *taskId=\([0-9]*\): .*$FX.*/\1/p" | head -1)
sleep 6; echo "pip ${TV:-?} paused $(grep -c "desktop tasks: task ${TV:-?} hidden: paused" $O/broker.log)" >> $R
grep -a 'desktop tasks: .*\(hidden\|runs again\|suspended\)' $O/broker.log > $O/paused.txt
world_stop; cp $O/broker.log $O/broker1.log; cp $L $O/logcat1.txt
# staged devices: /sys without this computer's chassis, batteries and input devices
stage() {   # NAME CHASSIS BATTERY TOUCH KEYBOARD, then a USB mouse and keyboard on each
  local d=$O/sys-$1; rm -rf $d; mkdir -p $d/dmi $d/power/bat $d/input; [ -z "$2" ] || echo $2 > $d/dmi/chassis_type
  [ $3 = no ] || echo Battery > $d/power/bat/type
  dev() { mkdir -p $d/input/$1/device/id $d/input/$1/device/capabilities; echo $2 > $d/input/$1/device/id/bustype; echo $3 > $d/input/$1/device/properties
    echo $4 > $d/input/$1/device/capabilities/abs; echo $5 > $d/input/$1/device/capabilities/key; }
  [ $4 = no ] || dev event0 0018 2 260800000000000 "400 0 0 0 0 0"
  [ $5 = no ] || dev event1 0011 0 0 "402000000 3803078f800d001 feffffdfffefffff fffffffffffffffe"
  dev event2 0003 0 0 "1f0000 0 0 0 0"; dev event3 0003 0 0 "1000000000007 ff9f207ac14057ff febeffdfffefffff fffffffffffffffe"
  STAGE=(--ro-bind $d/dmi /sys/devices/virtual/dmi/id --ro-bind $d/power /sys/class/power_supply --ro-bind $d/input /sys/class/input); }
said() { sed -n 's/^.*\(device: .*\)$/\1/p' $O/broker.log | tail -1 >> $O/devices.txt; echo "$1 $(setting)" >> $R; }
: > $O/devices.txt
stage phone "" yes yes no; WORLD_MAX_S=60 world_start "${STAGE[@]}"; said phone; config off; said chosen; WKEEP=1 world_stop
WORLD_MAX_S=60 WH=$H world_start "${STAGE[@]}"; said again; world_stop
stage tablet 30 yes yes no; WORLD_MAX_S=60 world_start "${STAGE[@]}"; said tablet; world_stop
stage laptop 10 yes yes yes; WORLD_MAX_S=60 world_start "${STAGE[@]}"; said laptop; world_stop
v() { awk -v k="$1" -v n="${2:-2}" '$1 == k {print $n; exit}' $R; }
vs() { sed -n "s/^$1 \([0-9]* \)*stops \([0-9]*\).*/\2/p" $R; }
va() { sed -n "s/^$1 .*after \([0-9]*\)$/\1/p" $R; }
chk "the app draws ($(v shown) frames in 2 s)" "[ $(v shown) -gt 60 ]"
chk "off, minimized: it goes on ($(sed -n 's/^off //p' $R))" "[ $(v off) -gt 10 ] && [ '$(vs off)' = 0 ]"
chk "turned on: stopped once, $(va on) ms later" "[ '$(vs on)' = 1 ] && [ $(va on) -lt 3000 ]"
chk "... it draws nothing ($(sed -n 's/^on \([0-9]*\)$/\1/p' $R) frames in 2 s)" "grep -qx 'on 0' $R"
chk "... its music service plays on ($(v tone) s of tone in 4 s${M:+, sound not recorded here}$([ -n "$M" ] || echo ", peak $(v peak)"))" "[ $(v tone) -ge 3 ] && { [ -n '$M' ] || [ '$(v peak)' -gt 500 ]; }"
chk "the window restored: it runs again after $(va back) ms, its picture is there ($(sed -n 's/^picture //p' $R) px), it draws ($(sed -n 's/^back \([0-9]*\)$/\1/p' $R))" \
  "[ '$(va back)' -lt 2000 ] && [ $(v picture) -gt 100000 ] && [ $(v picture 3) -gt 2000 ] && [ $(sed -n 's/^back \([0-9]*\)$/\1/p' $R) -gt 60 ]"
chk "... until the app draws, the window shows its last frame ($(sed -n 's/^last //p' $R) px)" "[ $(v last) -gt 100000 ] && [ $(v last 3) -gt 2000 ]"
chk "... it has the keyboard" "grep -qx 'key there' $R"
chk "on another workspace: stopped $(va workspace) ms later, it draws nothing ($(sed -n 's/^workspace \([0-9]*\)$/\1/p' $R))" "[ '$(vs workspace)' = 1 ] && [ $(va workspace) -ge 1000 ] && grep -qx 'workspace 0' $R"
chk "... shown again it draws ($(v here)), no window was minimized$([ -n "$M" ] || echo ', the focus stays with the other window')" "[ $(v here) -gt 60 ] && grep -qx 'minimized 0' $R && { [ -n '$M' ] || grep -qx 'focus kept' $R; }"
chk "a short look elsewhere stops nothing" "[ '$(vs short)' = 0 ]"
chk "picture-in-picture goes on" "grep -qE '^pip [0-9]+ paused 0$' $R"
chk "without a choice: off on this computer, on for a phone and a tablet with a USB mouse and keyboard, off for a laptop with a touchscreen" \
  "grep -qx 'computer off' $R && grep -qx 'phone on' $R && grep -qx 'tablet on' $R && grep -qx 'laptop off' $R"
chk "... the user's choice holds, also after a restart" "grep -qx 'chosen off' $R && grep -qx 'again off' $R"
chk "... the log says why" "grep -q 'device: a phone or tablet (chassis type 0, built in: battery true, touchscreen true, keyboard false)' $O/devices.txt && grep -q 'device: no phone or tablet (chassis type 10' $O/devices.txt"
world_end

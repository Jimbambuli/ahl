#!/bin/bash
# Smoke test "rate": a running app has the frame rate of the output its window is on: moved to another output, the output's mode changed. VSync Fast (AppConfig vsync):
# the app draws more often than the desktop shows frames, only while its window is active and draws; another app beside it keeps the desktop's rate. KWin with two outputs.
# usage: rate.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
WORLD_OUTPUT=1600x1200 WORLD_OUTPUTS=2; . $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.perftest; rm -f $O/rates.txt $XDG_CONFIG_HOME/kwinoutputconfig.json   # (KWin keeps an earlier run's modes)
modes() { kscreen-doctor -o | sed 's/\x1b\[[0-9;]*m//g' | grep -E 'Output|Modes:'; }
mode() {   # OUTPUT MILLIHERTZ: a mode of its own, the last in the list
  kscreen-doctor output.$1.addCustomMode.1600.1200.$2.full >> $O/drive.txt 2>&1; sleep 1
  kscreen-doctor output.$1.mode.$(modes | grep -A1 " $1 " | grep -oE '[0-9]+:' | tr -d : | sort -n | tail -1) >> $O/drive.txt 2>&1
}
second() { mode Virtual-1 144000; }
to() {   # OUTPUT: the app's window there, by KWin's scripting
  echo "for (const w of workspace.windowList()) if (w.resourceClass.toString().includes('perftest')) workspace.sendClientToScreen(w, workspace.screens.find(s => s.name == '$1'));" > $O/to.js
  local i=$(gdbus call --session -d org.kde.KWin -o /Scripting -m org.kde.kwin.Scripting.loadScript $O/to.js to$RANDOM | grep -oE '[0-9]+')
  gdbus call --session -d org.kde.KWin -o /Scripting/Script$i -m org.kde.kwin.Script.run >> $O/drive.txt 2>&1
}
conf() { timeout 60 $T/own/bin/ahl sandbox am config put $P "$@" >> $O/drive.txt 2>&1; }
display() { dumpsys display | grep -m1 -oE 'renderFrameRate [0-9.]+' | grep -oE '[0-9]+' | head -1; }
drawn() { local a=$(frames $P) t=$(date +%s%N) b; sleep 4; b=$(frames $P); echo $(( (b - a) * 1000000000 / ($(date +%s%N) - t) )); }   # frames a second the app draws
note() { echo "$1 display $(display) drawn $(drawn)" >> $O/rates.txt; }   # NAME
is() { awk -v n="$1" -v d="$2" -v least="$3" '$1 == n {f = $3 >= d - 2 && $3 <= d + 2 && $5 >= least && $5 <= d * 1.05 + 2} END {exit !f}' $O/rates.txt; }   # NAME HZ LEAST-DRAWN
shows() { sed -n "s/^$1 //p" $O/rates.txt; }

world_pipewire
WORLD_AFTER_KWIN=second WORLD_MAX_S=280 world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0
install_apks $B/perftest.apk $B/hello.apk
start app $P/.Main; sleep 2; to Virtual-0; sleep 4; note first
to Virtual-1; sleep 4; note moved
to Virtual-0; sleep 4; note back
mode Virtual-0 100000; sleep 4; note changed
conf vsync fast; sleep 3; note fast
conf vsync; sleep 3; note on
conf vsync fast; sleep 3; H=$(sh package resolve-activity --brief $(sh package list packages | grep -oE '[a-z.]*hello[a-z0-9.]*' | head -1) | tail -1)
start other $H; sleep 4; echo "beside display $(display)" >> $O/rates.txt
world_stop
chk "the display starts with the first window's output, 60 Hz ($(shows first))" "is first 60 50"
chk "on an output of 144 Hz the running app draws 144 frames a second ($(shows moved))" "is moved 144 115"
chk "back on the first output it draws 60 ($(shows back))" "is back 60 50"
chk "the output's new rate of 100 Hz is the running app's ($(shows changed))" "is changed 100 80"
chk "VSync Fast: the app draws at least twice as often as the desktop shows frames ($(shows fast))" "is fast 300 200"
chk "without it the desktop's rate again ($(shows on))" "is on 100 80"
chk "the display has the desktop's rate while another app is active ($(shows beside))" "grep -qE '^beside display (99|100)$' $O/rates.txt"
chk "no crash" "! grep -qE 'FATAL EXCEPTION|Fatal signal' $L"
world_end

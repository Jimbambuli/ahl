#!/bin/bash
# Smoke test "vsyncidle": a display without new frames wakes nothing. With a still window, a hidden one, none and an asleep display the composer's vsync thread has at most
# a few wakeups a second and SurfaceFlinger's hardware vsync is off at 60 Hz; at 144 Hz it stays on, a vsync a second; an app that draws has the output's whole rate at once.
# usage: vsyncidle.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
WORLD_OUTPUT=1600x1200 WORLD_OUTPUTS=2; . $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.perftest E=io.github.jimbambuli.ahl.hello; R=$O/wakeups.txt; : > $R; rm -f $XDG_CONFIG_HOME/kwinoutputconfig.json
second() {   # the second output has 144 Hz
  kscreen-doctor output.Virtual-1.addCustomMode.1600.1200.144000.full >> $O/drive.txt 2>&1; sleep 1
  kscreen-doctor output.Virtual-1.mode.$(kscreen-doctor -o | sed 's/\x1b\[[0-9;]*m//g' | grep -E 'Output|Modes:' | grep -A1 ' Virtual-1 ' | grep -oE '[0-9]+:' | tr -d : | sort -n | tail -1) >> $O/drive.txt 2>&1
}
to() {   # OUTPUT: perftest's window there
  echo "for (const w of workspace.windowList()) if (w.resourceClass.toString().includes('perftest')) workspace.sendClientToScreen(w, workspace.screens.find(s => s.name == '$1'));" > $O/to.js
  local i=$(gdbus call --session -d org.kde.KWin -o /Scripting -m org.kde.kwin.Scripting.loadScript $O/to.js to$RANDOM | grep -oE '[0-9]+')
  gdbus call --session -d org.kde.KWin -o /Scripting/Script$i -m org.kde.kwin.Script.run >> $O/drive.txt 2>&1
}
switches() {   # of the composer's vsync thread
  local p q t; for p in $(pgrep -x android.hardwar); do q=$p; grep -qaz 'composer3-service' /proc/$p/cmdline || continue
    while [ "${q:-0}" -gt 1 ] && [ $q != $BW ]; do q=$(sed -n 's/^PPid:[[:space:]]*//p' /proc/$q/status 2> /dev/null); done; [ "$q" != $BW ] || break; done
  for t in /proc/$p/task/*; do [ "$(cat $t/comm)" != _thread ] || awk '/^voluntary/ {print $2}' $t/status; done
}
note() {   # NAME: wakeups of the vsync thread a second over 5 s, SurfaceFlinger's hardware vsync
  sleep 4; local a=$(switches) b; sleep 5; b=$(switches); [ -n "$a" ] && [ -n "$b" ] || { echo "$1 no thread" >> $R; return; }
  echo "$1 $(( (b - a) / 5 )) $(dumpsys SurfaceFlinger | sed -n 's/^ *hwVsyncState=\([A-Za-z]*\).*/\1/p' | head -1)" >> $R
}
drawn() { local a=$(frames $P) t=$(date +%s%N) b; sleep 4; b=$(frames $P); echo "$1 $(( (b - a) * 1000000000 / ($(date +%s%N) - t) ))" >> $R; }
quiet() { awk -v n="$1" '$1 == n && $2 ~ /^[0-9]+$/ && $2 <= 3 {f = 1} END {exit !f}' $R; }
state() { grep -qE "^$1 [0-9]+ $2\$" $R; }
least() { awk -v n="$1" -v m="$2" '$1 == n && $2 >= m {f = 1} END {exit !f}' $R; }
shows() { sed -n "s/^$1 //p" $R; }
WORLD_AFTER_KWIN=second WORLD_MAX_S=200 world_start
install_apks $B/perftest.apk $B/hello.apk
start hello $E/.Main; note still
sh ahl.desktop_tasks request $(grep -oE "hwc3-wayland: task [0-9]+: app $E " $L | tail -1 | awk '{print $3}' | tr -d :) minimize > /dev/null 2>&1; note hidden
start perf $P/.Main; sleep 1; to Virtual-0; sleep 2; drawn draws
to Virtual-1; sleep 4; drawn draws144
sh activity force-stop $P; note hidden144
start again $P/.Main; sleep 1; to Virtual-1; sleep 3; drawn again144; sh activity force-stop $P
sh activity force-stop $E; note none
key SLEEP; note asleep
key WAKEUP; start wake $P/.Main; sleep 2; drawn woken
world_stop
chk "a still window: the vsync thread sleeps, hardware vsync is off ($(shows still))" "quiet still && state still Disabled"
chk "a minimized window: the same ($(shows hidden))" "quiet hidden && state hidden Disabled"
chk "an app that draws then has 60 frames a second ($(shows draws))" "least draws 50"
chk "on an output of 144 Hz 144 ($(shows draws144))" "least draws144 115"
chk "a minimized window alone, the display at 144 Hz: a vsync a second ($(shows hidden144))" "quiet hidden144"
chk "after it an app draws 144 frames a second again ($(shows again144))" "least again144 115"
chk "no app at all: the vsync thread sleeps ($(shows none))" "quiet none"
chk "the display asleep: the vsync thread sleeps ($(shows asleep))" "quiet asleep && state asleep Disallowed"
chk "awake again an app draws ($(shows woken))" "least woken 50"
chk "no crash" "! grep -qE 'FATAL EXCEPTION|Fatal signal' $L"
world_end

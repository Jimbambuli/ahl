#!/bin/bash
# Smoke test "perf": AHL Settings' page Performance: the machine's values against /sys, frames of a Vulkan (hwui) and a GLES app, a recording that goes on behind
# the app's window, its picture saved, Android's game mode (frame rate limit, resolution); wide and narrow, light and dark.
# Needs AHL_SETTINGS_APK.  usage: perf.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
WORLD_OUTPUT=2400x1800; . $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.settings; S=${AHL_SETTINGS_APK:-}; PF=io.github.jimbambuli.ahl.perftest
rm -f $O/rates.txt $O/steps.txt $O/shot-*.png $O/texts-*.txt
if [ ! -f "$S" ]; then echo "FAIL AHL Settings' APK (AHL_SETTINGS_APK) missing" >> $O/summary.txt; ok=1; world_end; fi
. $(dirname $(readlink -f $0))/settingsdrive.sh
note() { echo "$*" >> $O/steps.txt; }
SB_ARGS=(--ro-bind $(readlink -f $S) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0)
rm -f $XDG_CONFIG_HOME/kwinoutputconfig.json   # (KWin keeps an earlier run's modes)
world_pipewire; testbus
WH=$(mktemp -d /tmp/ahl-world.XXXXXX)
WORLD_MAX_S=700 world_start "${SB_ARGS[@]}"
install_apks $B/perftest.apk
keep() { texts; cp $O/texts.txt $O/texts-$1.txt; shot $1; }   # NAME
num() { tr -dc '0-9.' <<< "$1"; }
until_txt() { local i; for i in $(seq ${3:-30}); do txt $1 | grep -qE "$2" && return 0; sleep 0.5; done; return 1; }   # ID REGEX [N]
settled() { local i v; for i in $(seq 60); do v=$(txt perf_now); [[ $v =~ ^[0-9]+$ ]] && [ $v -ge $(( $1 - 4 )) ] && [ $v -le $(( $1 + 2 )) ] && break; sleep 0.5; done; echo "$v average $(txt perf_average)"; }   # FPS: the rate once it is reached (a busy machine stutters), and the average, which no limit lets above it
size() { applog $PF | grep -a 'perftest: size ' | tail -1 | grep -oE '[0-9]+x[0-9]+'; }

# without an app: the machine's values, the choice of an app
window none 1300x1100; open_page performance; until_txt ring_cpu '^[0-9]'; sleep 3; keep none

# a GLES app under load, wide
start gl $PF/.Main --ez gl true --ei work 60; sleep 2
window wide 1300x1250; open_page performance; until_txt perf_now '^[0-9]{2}'; sleep 20
python3 -I $B/appdrive.py $O $L $O $T/own/bin/fakein $PF move:1950,100 wait:1 fake:at,200,300,sleep,100,btn,272,1,sleep,40,btn,272,0,sleep,900,btn,272,1,sleep,40,btn,272,0,sleep,900,btn,272,1,sleep,40,btn,272,0 >> $O/drive.txt 2>&1; sleep 3   # clicks of the desktop's mouse, on the window beside AHL Settings
keep gl
for f in gpu_busy_percent mem_info_vram_total mem_info_vram_used; do for c in /sys/class/drm/renderD*/device/$f; do [ -r $c ] && echo "$f $(cat $c)"; done; done > $O/sys.txt
sh uimode night yes >> $O/drive.txt 2>&1; sleep 4; keep gl-dark
# a recording: on while the app's window lies over AHL Settings, then its card and its picture
taprow perf_record; sleep 2; start over $PF/.Main; sleep 12
start back $P/.MainActivity; sleep 2; until_txt perf_record 'Stop' && note "recording"
taprow perf_record; waitview shown_recording 10 && note "recorded"; sleep 1; keep recording
mkdir -p $O/saved; python3 -I $B/saveportal.py $O/saved > $O/saveportal.txt 2>&1 & SP=$!
for i in $(seq 50); do grep -q ready $O/saveportal.txt && break; sleep 0.1; done
taprow recording_save; for i in $(seq 50); do ls $O/saved/*.png > /dev/null 2>&1 && break; sleep 0.2; done; sleep 1; kill $SP 2> /dev/null; wait $SP 2> /dev/null
taprow back; waitview shown_performance 5; sleep 1; keep history

# Android's game mode: half the display's frames, then half the resolution from the next start
hz=$(dumpsys display | grep -m1 -oE 'renderFrameRate [0-9.]+' | cut -d' ' -f2); note "display $hz"
pick() { taprow $1 && waitany select_dialog_listview 10; sleep 0.5; views . | awk -v n=$2 '$2 ~ /CheckedTextView/ {if (++i == n) print $4 + $6 / 2, $5 + $7 / 2}' > $O/pick.txt; sh input tap $(cat $O/pick.txt) >> $O/drive.txt 2>&1; sleep 2; }   # ROW N: the N-th choice
until_txt perf_now "^[1-9]"; sleep 3; note "uncapped $(txt perf_now)"   # (the first number is of a second that had begun)
pick perf_rate 2; sleep 10; keep capped; note "capped $(txt perf_now)"
pick perf_rate 1; sleep 3; texts; note "row $(awk '$1 == "perf_rate" {t = $0} END {print t}' $O/texts.txt | cut -d' ' -f3-)"
taprow MaterialButton#2; sleep 8; note "economical $(txt perf_now)"; pick perf_rate 2; sleep 2   # (the buttons before it: Record, then the modes)
note "size before $(size)"; pick perf_scale 6; sh activity force-stop $PF >> $O/drive.txt 2>&1; sleep 2
dumpsys game > $O/game.txt 2>&1
start scaled $PF/.Main --ez gl true; sleep 4; note "size after $(size)"; shot scaled

# the app drawn with hwui (Vulkan), narrow, light and dark
sh activity force-stop $PF >> $O/drive.txt 2>&1; start vk $PF/.Main; sleep 2
window narrow 430x1300; open_page performance; until_txt perf_now '^[0-9]'; sleep 12; keep narrow-dark
sh uimode night no >> $O/drive.txt 2>&1; sleep 4; keep narrow
applog $P | grep -a -A3 'FATAL EXCEPTION' > $O/fatal.txt
# the desktop at another rate, first beside the running app, then at the world's next start: the limit stays the same part of the rate
rate() {   # MILLIHERTZ: a mode of its own, the last in the list
  kscreen-doctor output.1.addCustomMode.${WORLD_OUTPUT%x*}.${WORLD_OUTPUT#*x}.$1.full >> $O/drive.txt 2>&1; sleep 1
  kscreen-doctor output.1.mode.$(kscreen-doctor -o | sed 's/\x1b\[[0-9;]*m//g' | sed -n 's/^.*Modes://p' | grep -oE '[0-9]+:' | tr -d : | sort -n | tail -1) >> $O/drive.txt 2>&1; sleep 1
  kscreen-doctor -o | sed 's/\x1b\[[0-9;]*m//g' | grep 'Modes:' >> $O/rates.txt
}
rate 100000; sleep 10; texts; note "live $(txt perf_now)"
grep -a 'game modes:' $L $O/broker.log | sed 's/.*game modes: //' > $O/limits.txt
WKEEP=1 world_stop; world_pipewire; testbus
WORLD_AFTER_KWIN="rate 100000" world_start "${SB_ARGS[@]}"; start again $PF/.Main; sleep 2; window again 1300x1250; open_page performance; until_txt perf_now '^[1-9]' 40; sleep 8; note "at 100 $(settled 50)"; keep rate100
pick perf_rate 1; sleep 8; note "whole 100 $(settled 100)"; pick perf_rate 2; sleep 2
WKEEP=1 world_stop; world_pipewire; testbus
WORLD_AFTER_KWIN="rate 59951" world_start "${SB_ARGS[@]}"; start odd $PF/.Main; sleep 2; window odd 1300x1250; open_page performance; until_txt perf_now '^[1-9]' 40; sleep 8; note "at 59.951 $(settled 30)"; keep rate5995
grep -a 'game modes:' $L $O/broker.log | sed 's/.*game modes: //' >> $O/limits.txt
world_stop

val() { awk -v id="$1" '$1 == id {sub(/^[^ ]+ [^ ]+ /, ""); print; exit}' $O/texts-$2.txt; }
share() { awk -v id="$1" '$1 == id {f = NR} f && NR == f + 3' $O/texts-gl.txt | grep -oE 'app [0-9.]+ [%GMB]+'; }   # RING: the app's part in the line below its name
sys() { sed -n "s/^$1 //p" $O/sys.txt | sort -n | tail -1; }
chk "without an app the page has the processor's and the memory's load" "val ring_cpu none | grep -qE '^[0-9]' && val ring_ram none | grep -qE '^[0-9]'"
chk "GLES: frames, average, 1 % low" "[ $(num "$(val perf_now gl)" | cut -d. -f1) -gt 20 ] && val perf_average gl | grep -qE '^[0-9]+$' && val perf_low gl | grep -qE '^[0-9]+$'"
if [ -n "$(sys gpu_busy_percent)" ]; then
  chk "the graphics card's load is shown ($(val ring_gpu gl) %)" "val ring_gpu gl | grep -qE '^[0-9]'"
  chk "the app's part of the graphics card and its memory is told ($(share ring_gpu)$(share ring_vram))" "share ring_gpu | grep -qE 'app [0-9.]+ %' && share ring_vram | grep -qE 'app [0-9.]+ [GM]B'"
  chk "the graphics memory is the kernel's ($(val ring_vram gl) GB, /sys $(sys mem_info_vram_used))" "awk -v a=$(num "$(val ring_vram gl)") -v b=$(sys mem_info_vram_used) 'BEGIN {b /= 2^30; exit !(a - b < 0.6 && b - a < 0.6)}'"
fi
chk "the latency of the clicks is told ($(val perf_latency gl))" "val perf_latency gl | grep -qE '^[0-9]+ ms$'"
chk "the recording goes on behind the app's window, its card follows" "grep -qx recording $O/steps.txt && grep -qx recorded $O/steps.txt"
chk "its picture is saved where the desktop says" "file $O/saved/*.png | grep -q 'PNG image'"
chk "it stands in the history" "awk 'f && / · / {ok = 1} /TextView History/ {f = 1} END {exit !ok}' $O/texts-history.txt"
chk "Android's frame rate limit holds ($(grep -E '^(un)?capped' $O/steps.txt | tr '\n' ' '))" "awk '/^uncapped/ {a = \$2} /^capped/ {b = \$2} END {exit !(b > 0 && b < 0.6 * a)}' $O/steps.txt"
chk "Android's resolution holds from the next start ($(grep '^size' $O/steps.txt | tr '\n' ' '))" "awk '/^size before/ {split(\$3, a, \"x\")} /^size after/ {split(\$3, b, \"x\")} END {exit !(b[1] > 0 && b[1] < 0.6 * a[1])}' $O/steps.txt"
near() { awk -v n="$1 " -v w=$2 'index($0, n) == 1 {split(substr($0, length(n) + 1), f, " "); ok = f[1] >= w - 4 && f[1] <= w + 2 && (f[2] != "average" || f[3] <= w + 2)} END {exit !ok}' $O/steps.txt; }   # NOTE FPS
chk "the limit's row names the desktop's rate ($(grep '^row' $O/steps.txt))" "grep -q '^row as the desktop (60 FPS)' $O/steps.txt"
chk "«Economical» is half the desktop's rate ($(grep '^economical' $O/steps.txt))" "near economical 30"
chk "the limit follows the desktop's change to 100 Hz beside the running game ($(grep '^live' $O/steps.txt))" "near live 50"
chk "a limited game's lower composition rate is not taken for the display's" "! grep -vqE ' of (60|100|99|59)[.0-9]* Hz' $O/limits.txt && [ \$(wc -l < $O/limits.txt) -lt 30 ]"
chk "the limit follows a desktop of 100 Hz at the next start ($(grep '^at 100' $O/steps.txt))" "near 'at 100' 50"
chk "as the desktop: a game draws at its whole rate, not at 60 ($(grep '^whole' $O/steps.txt))" "near 'whole 100' 100"
chk "the limit holds at a rate that is no whole number ($(grep '^at 59' $O/steps.txt))" "near 'at 59.951' 30"
chk "narrow: the same values one below the other" "val perf_now narrow | grep -qE '^[0-9]' && val ring_cpu narrow | grep -qE '^[0-9]'"
chk "AHL Settings did not crash" "[ ! -s $O/fatal.txt ]"
world_end

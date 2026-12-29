#!/bin/bash
# Smoke test "aboutlogo": the logo on AHL Settings' page About AHL moves for a few seconds when the page opens and at a tap, draws nothing while it rests, and stands still where animations are off.
# Needs AHL_SETTINGS_APK.
# usage: aboutlogo.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $0)/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.settings; A=$(readlink -f "$AHL_SETTINGS_APK")
[ -f "$A" ] || { echo "FAIL no AHL_SETTINGS_APK" | tee $O/summary.txt; exit 1; }
. $(dirname $(readlink -f $0))/settingsdrive.sh
frames() { dumpsys gfxinfo $P | sed -n 's/^Total frames rendered: //p' | head -1; }
drawn() { local a=$(frames) b; sleep 1.5; b=$(frames); D=$((b - a)); echo "$1 $D" >> $O/frames.txt; }   # NAME: the frames of 1.5 s
WORLD_MAX_S=260 world_start --ro-bind $A /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk
window wide 1200x900; open_page apps; open_page about
drawn opened; chk "the page opens: the logo moves ($D frames in 1.5 s)" "[ $D -ge 20 ]"; shot moving1; sleep 0.4; shot moving2
sleep 6; shot still1; drawn still; chk "a few seconds later it rests: nothing is drawn ($D)" "[ $D -le 2 ]"; shot still2
chk "... the same picture (shot-still*.png), another one while it moved" "cmp -s $O/shot-still1.png $O/shot-still2.png && ! cmp -s $O/shot-still1.png $O/shot-moving1.png"
taprow about_logo; drawn tapped; chk "a tap: it moves again ($D)" "[ $D -ge 20 ]"; sleep 7
sh settings put global animator_duration_scale 0 >> $O/drive.txt 2>&1; sleep 1
taprow about_logo; drawn tapped-off; chk "animations off: a tap moves nothing ($D)" "[ $D -le 2 ]"
open_page apps; open_page about; sleep 1; drawn opened-off; chk "... nor does the page's opening ($D)" "[ $D -le 2 ]"; shot off
sh settings delete global animator_duration_scale >> $O/drive.txt 2>&1
sh uimode night yes >> $O/drive.txt 2>&1; sleep 3; open_page apps; open_page about; sleep 1; shot dark
world_stop
grep -a "FATAL EXCEPTION" -A3 $L | grep -a "$P" > $O/fatal.txt; chk "AHL Settings did not crash" "[ ! -s $O/fatal.txt ]"
world_end

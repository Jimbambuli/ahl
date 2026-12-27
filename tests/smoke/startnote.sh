#!/bin/bash
# Smoke test "startnote": what the world runs without is said by AHL Settings at the start, the first time on its page First steps, then as a note until the user's OK, then no more (a world without a sound server, KWin test session).
# Needs AHL_SETTINGS_APK.  usage: startnote.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
WORLD_OUTPUT=1600x1400; . $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.settings; S=${AHL_SETTINGS_APK:-}; rm -f $O/steps.txt $O/drive.txt $O/shot-*.png
if [ ! -f "$S" ]; then echo "FAIL AHL Settings' APK (AHL_SETTINGS_APK) missing" >> $O/summary.txt; ok=1; world_end; fi
. $(dirname $(readlink -f $0))/settingsdrive.sh
testbus; world_start --ro-bind $(readlink -f $S) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk --setenv AHL_PIPEWIRE ""
for n in first again ok-a ok-b; do
  window $n 1200x900; [ $n = first ] || [ $n = again ] || sleep 5
  if [ $n = first ]; then waitview first_limits 20 && echo "page first $(txt first_limits)" >> $O/steps.txt; sleep 1; shot $n; continue; fi   # the window ends with the page open: not read
  if waitany snackbar_text 10; then echo "note $n shown"; else echo "note $n none"; fi >> $O/steps.txt; shot $n
  [ $n = again ] && { tap id/snackbar_action; sleep 1; }
done
applog $P | grep -a 'self-test: ' > $O/limits.txt; grep -a 'self-test: ' $L >> $O/limits.txt; world_stop
chk "a world without a sound server says so at its first start, on the page First steps ($(head -1 $O/limits.txt | sed 's/.*self-test: //'))" "grep -q sound $O/limits.txt && grep -q '^page first .*sound' $O/steps.txt"
chk "... as a note at the next start without the user's OK, no more after it ($(grep '^note' $O/steps.txt | cut -d' ' -f2- | tr '\n' ' '))" "grep -qx 'note again shown' $O/steps.txt && grep -qx 'note ok-a none' $O/steps.txt && grep -qx 'note ok-b none' $O/steps.txt"
world_end

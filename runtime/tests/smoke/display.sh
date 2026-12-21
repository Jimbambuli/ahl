#!/bin/bash
# Smoke test "display" (R72): the dark theme and the display size follow the desktop (the Settings portal's color-scheme, the
# output's scale), and what the user sets on Android's own pages stays (AHL 8.3 §4: the desktop is the user here, the later change
# of the two wins): the desktop's value is taken when it differs from the last one the world took, at the start or live.
# Android's settings as Settings sets them: `cmd uimode night` (UiModeManager: Dark theme), `cmd window density` (WindowManager's
# forced density: Display size), `settings put system font_scale` (Font size, not the desktop's: always the user's). hello
# logs what an app sees of them; AHL Settings' page Display shows the state (a screenshot; its rows by their ids).
#  - world 1 (dark desktop, scale 1): night yes, 160 dpi; the user sets light, 200 dpi, font 1.3: hello sees them;
#  - world 2 (the same desktop, the data of world 1): the user's three stay; then the user sets dark;
#  - world 3 (light desktop, scale 1.5): the desktop's changes win: light, 240 dpi; the font stays; the desktop goes dark while
#    the world runs: dark at once (live); then the user sets light and 300 dpi;
#  - world 4 (dark desktop again, scale 1.5, the last the world took): the user's light and 300 dpi stay.
# Needs AHL_SETTINGS_APK (the page's screenshot).
# usage: display.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.hello SP=io.github.jimbambuli.ahl.settings S=${AHL_SETTINGS_APK:-}
rm -f $O/w[1-4]-* $O/shot-*.png $O/steps.txt
if [ ! -f "$S" ]; then echo "FAIL AHL Settings' APK (AHL_SETTINGS_APK) missing" >> $O/summary.txt; ok=1; world_end; fi
export WKEEP=1 WH=$(mktemp -d /tmp/ahl-world.XXXXXX)   # one data directory for all worlds
shot() { spectacle -b -n -f -o $O/full-$1.png > /dev/null 2>&1
  python3 -I -c "import sys; from PIL import Image; im = Image.open(sys.argv[1]).convert('RGB'); im.crop(im.getbbox()).save(sys.argv[2])" $O/full-$1.png $O/shot-$1.png 2>> $O/drive.txt && rm -f $O/full-$1.png; }
look() { printf 'org.freedesktop.appearance color-scheme u %s\n' $1 > $O/look.new; mv $O/look.new $O/look.txt; }   # 1 dark, 2 light
bus() {   # the Settings portal's fake on a session bus of its own for the next world (world_stop ends them)
  [ -z "$PF" ] || { kill $PF 2>/dev/null; wait $PF 2>/dev/null; }
  rm -f $O/bus; world_bus; AHL_FAKE_LOOK=$O/look.txt python3 -I $B/portalfake.py $O/none >> $O/portal.log 2>&1 & PF=$!
  await 30 eval "dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.portal.Desktop 2>/dev/null | grep -q true"
}
# what hello sees: its last lines of its start
see() { applog $P | grep -a "HELLO $1 " | tail -1 | sed "s/^.*HELLO $1 //; s/ task .*//"; }
hello() {   # N: hello (re)started; its density, night mode and font scale in $O/N.txt
  sh activity force-stop $P >> $O/drive.txt 2>&1; local n=$(applog $P | grep -ac 'HELLO fontscale ')
  start hello-$1 $P/.Main; await 30 eval "[ \$(applog $P | grep -ac 'HELLO fontscale ') -gt $n ]"
  { echo "density $(see density)"; echo "night $(see night)"; echo "font $(see fontscale)"; } > $O/$1.txt
}
world() {   # NAME SCALE
  bus
  WORLD_SCALE=$2 world_start --ro-bind $(readlink -f $S) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk
  [ -e $WH/installed ] || { install_apks $B/hello.apk; touch $WH/installed; }
  # the desktop's two values are told at the start (taken or left): the log says which
  await 60 eval "grep -aq 'desktop state: .*dark theme' $O/broker.log && grep -aq \"desktop tasks: the desktop's scale\" $O/broker.log"
}
val() { sed -n "s/^$2 //p" $O/$1.txt; }
page() {   # NAME: AHL Settings' page Display
  start $1-settings $SP/.MainActivity --es page DISPLAY; sleep 4
  views "$SP/" | grep -q ' id/aosp_dark_theme ' && echo "$1 rows" >> $O/steps.txt
  shot $1-display
}
density() { sh window density 2> /dev/null | sed -n 's/^Override density: //p; s/^Physical density: //p' | tail -1; }

# world 1
look 1; world w1 1; hello w1-a; page w1
sh uimode night no > $O/w1-night.txt 2>&1; sh window density 200 > $O/w1-density.txt 2>&1; sh settings put system font_scale 1.3 >> $O/drive.txt 2>&1
sleep 2; hello w1-b; cp $O/broker.log $O/w1-broker.log; cp $WH/broker/system/ahl_desktop_display $O/w1-state.txt 2>/dev/null; world_stop
# world 2: the same desktop
look 1; world w2 1; hello w2-a; page w2
cp $O/broker.log $O/w2-broker.log; cp $WH/broker/system/ahl_desktop_display $O/w2-state.txt 2>/dev/null
sh uimode night yes > $O/w2-night.txt 2>&1; sleep 2; hello w2-b; world_stop
# world 3: the desktop changed: light, scale 1.5
look 2; world w3 1.5; hello w3-a; page w3
look 1; await 30 eval "grep -aq 'desktop state: dark theme true' $O/broker.log"; sleep 2; hello w3-b   # the desktop goes dark while it runs
look 2; await 30 eval "grep -aq 'desktop state: dark theme false' $O/broker.log"; look 1; await 30 eval "[ \$(grep -ac 'desktop state: dark theme true' $O/broker.log) -ge 2 ]"
sh uimode night no > $O/w3-night.txt 2>&1; sh window density 300 > $O/w3-density.txt 2>&1; sleep 2; hello w3-c
cp $O/broker.log $O/w3-broker.log; cp $WH/broker/system/ahl_desktop_display $O/w3-state.txt 2>/dev/null; world_stop
# world 4: the desktop as the world 3 left it (dark, 1.5)
look 1; world w4 1.5; hello w4-a; page w4
cp $O/broker.log $O/w4-broker.log; world_stop
[ -z "$PF" ] || { kill $PF 2>/dev/null; wait $PF 2>/dev/null; }
rm -rf $WH

chk "world 1: the dark desktop at 1: the app has night mode and 160 dpi (the display's density is the desktop's scale)" "[ \"\$(val w1-a night)\" = true ] && [ \"\$(val w1-a density)\" = 160 ] && [ \"\$(val w1-a font)\" = 1.0 ]"
chk "world 1: what the user sets on Android's pages is what an app sees: light, 200 dpi, text size 1.3" "[ \"\$(val w1-b night)\" = false ] && [ \"\$(val w1-b density)\" = 200 ] && [ \"\$(val w1-b font)\" = 1.3 ]"
chk "world 2: the same desktop at the next start: the user's light, 200 dpi and text size stay (the broker took nothing)" "[ \"\$(val w2-a night)\" = false ] && [ \"\$(val w2-a density)\" = 200 ] && [ \"\$(val w2-a font)\" = 1.3 ] && ! grep -qE 'desktop state: dark theme (true|false)' $O/w2-broker.log && ! grep -q 'dpi (was' $O/w2-broker.log"
chk "world 2: the desktop's last values are kept (dark 1, scale 120)" "grep -qx 'dark=1' $O/w2-state.txt && grep -qx 'scale=120' $O/w2-state.txt"
chk "world 2: the user's dark theme stays at the app too" "[ \"\$(val w2-b night)\" = true ]"
chk "world 3: the desktop changed (light, scale 1.5): its values win at the start: light, 240 dpi; the text size is the user's" "[ \"\$(val w3-a night)\" = false ] && [ \"\$(val w3-a density)\" = 240 ] && [ \"\$(val w3-a font)\" = 1.3 ]"
chk "world 3: the desktop goes dark while the world runs: the app has it at once (live)" "[ \"\$(val w3-b night)\" = true ]"
chk "world 3: the user's light and 300 dpi again: the app has them" "[ \"\$(val w3-c night)\" = false ] && [ \"\$(val w3-c density)\" = 300 ]"
chk "world 4: the desktop as before (dark, 1.5): the user's light and 300 dpi stay at the next start" "[ \"\$(val w4-a night)\" = false ] && [ \"\$(val w4-a density)\" = 300 ] && ! grep -qE 'desktop state: dark theme (true|false)' $O/w4-broker.log && ! grep -q 'dpi (was' $O/w4-broker.log"
for w in w1 w2 w3 w4; do chk "$w: AHL Settings' page Display has the rows for Android's dark theme and display size" "grep -qx '$w rows' $O/steps.txt"; done
chk "a screenshot of the page Display in each world" "[ \$(ls $O/shot-w*-display.png 2>/dev/null | wc -l) -ge 4 ]"
world_end

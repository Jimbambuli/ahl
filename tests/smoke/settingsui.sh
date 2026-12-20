#!/bin/bash
# Smoke test "settingsui": the pages of AHL Settings (R32, part A of its new structure) in the device world, on the driver
# world.sh in a desktop session of the test's own (KWin), with AHL Settings to test (AHL_SETTINGS_APK, the starter app's
# repository). AHL Settings' window first wide (1200x900 dp: the list of pages and the page side by side, from 720 dp as
# AOSP Settings' two panes), then narrow (480x900 dp: one after the other):
#  - every page of the list opens (its view shown_PAGE), an app's details over the page Apps (hello installed); wide and
#    narrow a screenshot of each (OUTDIR/shot-wide-PAGE.png, shot-narrow-PAGE.png, cut to the window), dark theme too;
#  - narrow: the page lies over the list, Back shows the list again;
#  - wide: every row that opens one of Android's own pages starts that page (the package of the resumed activity:
#    Settings, PermissionController) and Back comes back to AHL Settings;
#  - the keyboard alone: arrows and Enter in the list open a page;
#  - AHL Settings never crashed (no FATAL EXCEPTION in its log).
# SETTINGSUI_OSM=1 (a probe on a machine with network, not the smoke part): the detailed map with OpenStreetMap's tiles,
# screenshots shot-wide-location-osm*.png.
# Without microG in the world the page Google services shows its setup (microG's own pages are not part of this test).
# usage: settingsui.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.settings; S=${AHL_SETTINGS_APK:-}; H0=io.github.jimbambuli.ahl.hello
rm -f $O/steps.txt $O/links.txt $O/shot-*.png
if [ ! -f "$S" ]; then echo "FAIL AHL Settings' APK (AHL_SETTINGS_APK) missing" >> $O/summary.txt; ok=1; world_end; fi
# PAGE:MARKER of the list, in its order (MainActivity.Section); the marker is the page's view (Page.id)
PAGES="apps location input devices display privacy google desktop about"
# the rows of Android's pages on each page (wide) and the package whose activity they start (an extended regex)
LINKS="input:aosp_physical_keyboard:com.android.settings input:aosp_onscreen_keyboard:com.android.settings
  devices:aosp_bluetooth:com.android.settings
  display:aosp_dark_theme:com.android.settings display:aosp_text_size:com.android.settings display:aosp_display:com.android.settings
  privacy:aosp_privacy:com.android.(settings|permissioncontroller) privacy:aosp_autofill:com.android.settings
  desktop:aosp_links:com.android.settings desktop:aosp_notifications:com.android.settings
  app:app_info:com.android.settings app:change_permissions:com.android.permissioncontroller app:notifications:com.android.settings"

seen() { views "$P/" | grep -q " id/$1 "; }   # VIEW: shown in AHL Settings' window now
waitview() { local i; for i in $(seq $(( ${2:-10} * 5 ))); do seen $1 && return 0; sleep 0.2; done; return 1; }   # VIEW [S]
frame() { dumpsys window windows | awk -v p="$P/" 'index($0, "Window #") {f = index($0, p) > 0} f && match($0, / frame=\[-?[0-9]+,-?[0-9]+\]\[-?[0-9]+,-?[0-9]+\]/) {s = substr($0, RSTART + 8, RLENGTH - 9); gsub(/[^-0-9]+/, " ", s); print s; exit}'; }
top() { dumpsys activity activities 2> /dev/null | grep -m1 -E 'topResumedActivity|ResumedActivity' | grep -oE 'u0 [^ /]+' | cut -c4-; }   # the resumed activity's package
shot() {   # NAME: the test session's screen, cut to AHL Settings' window (the desktop around it is black; KWin places the
  # window, its place on the screen is not Android's frame)
  spectacle -b -n -f -o $O/full-$1.png > /dev/null 2>&1
  python3 -I -c "import sys; from PIL import Image; im = Image.open(sys.argv[1]).convert('RGB'); im.crop(im.getbbox()).save(sys.argv[2])" \
    $O/full-$1.png $O/shot-$1.png 2>> $O/drive.txt && rm -f $O/full-$1.png
}
# tap a row that may lie below the window's lower edge: the page is scrolled up first (a drag within it)
taprow() {   # VIEW
  local v f; v=$(views "$P/" | python3 -I $B/viewdump.py --pick id/$1) || { echo "tap $1: no such view" >> $O/drive.txt; return 1; }
  f=($(frame)); set -- $1 $v
  for i in 1 2 3 4 5 6; do [ $3 -lt $(( ${f[3]} - 40 )) ] && break
    sh input swipe $2 $(( ${f[3]} - 60 )) $2 $(( ${f[1]} + 200 )) 400 >> $O/drive.txt 2>&1; sleep 0.8
    v=$(views "$P/" | python3 -I $B/viewdump.py --pick id/$1) || return 1; set -- $1 $v; done
  echo "tap $1 at $2 $3" >> $O/drive.txt; sh input tap $2 $3 >> $O/drive.txt 2>&1
}
xof() { views "$P/" | awk -v id="id/$1" '$3 == id {print $4; exit}'; }   # VIEW: its left edge on the display (px)
# narrow: a page lies over the list (the list's views stay in the dump, under the page: their places tell)
covered() { local p=$(xof page_pane) l=$(xof list_pane); [ -n "$p" ] && [ -n "$l" ] && [ $p -le $(( l + 8 )) ]; }
open_page() {   # PAGE: its row in the list (narrow: Back first while a page lies over the list), then its view
  covered && { key 4; sleep 1; }
  taprow page_$1 && waitview shown_$1 10
}
window() {   # NAME WxH: AHL Settings anew in a window of that size (the app's AppConfig size, as ahl --size)
  # a force stop ends the home screen too (AHL Settings' HomeActivity), which ActivityManager starts again: AHL Settings
  # is started after that, else the home task's start comes after it and puts its window behind
  local n=$(grep -ac 'ahl.settings.HomeActivity,RESUME_ACTIVITY' $L)
  sh activity force-stop $P >> $O/drive.txt 2>&1
  timeout 60 bash $B/box.sh am config put $P size $2 >> $O/drive.txt 2>&1
  for i in $(seq 100); do [ $(grep -ac 'ahl.settings.HomeActivity,RESUME_ACTIVITY' $L) -gt $n ] && break; sleep 0.1; done; sleep 1
  start $1 $P/.MainActivity; waitview page_apps 30 || waitview shown_apps 5
  echo "$1 window $(frame)" >> $O/steps.txt
}

WORLD_MAX_S=900 world_start --ro-bind $(readlink -f $S) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk
install_apks $B/hello.apk

link() {   # VIEW PACKAGE-REGEX: the row opens Android's page (the package of the resumed activity, its first frame drawn:
  # ActivityTaskManager's "Displayed"), Back comes back
  local t= b= i n=$(grep -ac 'ActivityTaskManager: Displayed ' $L)
  if ! taprow $1; then echo "$1: no row" >> $O/links.txt; return; fi
  for i in $(seq 100); do t=$(top); echo "$t" | grep -qxE "$2" && break; sleep 0.2; done
  for i in $(seq 100); do tail -n +$((n + 1)) <(grep -a 'ActivityTaskManager: Displayed ' $L) | grep -qE "Displayed $2/" && break; sleep 0.2; done
  sleep 0.5; shot link-$1; key 4; for i in $(seq 50); do b=$(top); [ "$b" = $P ] && break; sleep 0.2; done
  tail -n +$((n + 1)) <(grep -a 'ActivityTaskManager: Displayed ' $L) | grep -qE "Displayed $2/" && t="$t drawn"
  echo "$1: started $t, back $b" >> $O/links.txt
  [ "$b" = $P ] || { key 4; sleep 1; }
}
links() { local l lp id pkg; for l in $LINKS; do IFS=: read lp id pkg <<< "$l"; [ $lp = $1 ] && link $id "$pkg"; done; }   # PAGE

# wide: each page, a screenshot, Android's pages from it
window wide 1200x900
for p in $PAGES; do
  if open_page $p; then echo "wide $p ok" >> $O/steps.txt; else echo "wide $p missing" >> $O/steps.txt; fi
  sleep 1.5; shot wide-$p; links $p
  if [ $p = location ] && [ "$SETTINGSUI_OSM" = 1 ]; then   # a probe, not part of the smoke part: OpenStreetMap's tiles online
    taprow location_detailed_map; sleep 8; shot wide-location-osm
    for i in 1 2 3 4 5 6; do taprow location_zoom_in; sleep 0.5; done; sleep 8; shot wide-location-osm-zoom
  fi
  if [ $p = apps ]; then   # an app's details over the page Apps
    if taprow label && waitview shown_app 10; then echo "wide app ok" >> $O/steps.txt; else echo "wide app missing" >> $O/steps.txt; fi
    sleep 1; shot wide-app; links app; key 4; waitview shown_apps 5
  fi
done
# the dark theme (as Settings' switch: UiModeManager), the pages Location and About
sh uimode night yes >> $O/drive.txt 2>&1; sleep 3
for p in location about; do open_page $p; sleep 1.5; shot dark-$p; done
sh uimode night no >> $O/drive.txt 2>&1; sleep 3

# narrow: the page over the list, Back to the list
window narrow 480x900
shot narrow-list
for p in $PAGES; do
  if open_page $p && sleep 1 && covered; then echo "narrow $p ok" >> $O/steps.txt; else echo "narrow $p missing" >> $O/steps.txt; fi
  sleep 0.5; shot narrow-$p
  key 4; sleep 1; if ! covered && seen page_$p; then echo "narrow back $p ok" >> $O/steps.txt; else echo "narrow back $p missing" >> $O/steps.txt; fi
done
# the keyboard alone: in the list (shown), the arrow down twice (Apps, then Location) and Enter
key 20; key 20; key 66
if waitview shown_location 10 || waitview shown_input 2; then echo "keyboard ok" >> $O/steps.txt; else echo "keyboard missing" >> $O/steps.txt; fi
shot narrow-keyboard

applog $P | grep -a -A3 'FATAL EXCEPTION' > $O/fatal.txt
world_stop

for p in $PAGES; do
  chk "wide: the page $p opens" "grep -qx 'wide $p ok' $O/steps.txt"
  chk "narrow: the page $p opens over the list, Back shows the list" "grep -qx 'narrow $p ok' $O/steps.txt && grep -qx 'narrow back $p ok' $O/steps.txt"
done
chk "wide: an app's details over the page Apps" "grep -qx 'wide app ok' $O/steps.txt"
for l in $LINKS; do IFS=: read lp id pkg <<< "$l"
  chk "page $lp: «$id» starts Android's page ($pkg, drawn), Back comes back" "grep -qE '^$id: started $pkg drawn, back $P\$' $O/links.txt"; done
chk "the keyboard alone opens a page (arrows, Enter)" "grep -qx 'keyboard ok' $O/steps.txt"
chk "a screenshot of each page, wide and narrow" "[ \$(ls $O/shot-wide-*.png $O/shot-narrow-*.png 2>/dev/null | wc -l) -ge 19 ]"
chk "AHL Settings did not crash" "[ ! -s $O/fatal.txt ]"
world_end

#!/bin/bash
# Smoke test "settingsui" (R32): AHL Settings' pages wide and narrow, Android's pages from them, the keyboard, screenshots.
# Needs AHL_SETTINGS_APK. SETTINGSUI_OSM=1: probe of the online map (needs network, not part of the smoke part).
# usage: settingsui.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.settings; S=${AHL_SETTINGS_APK:-}; H0=io.github.jimbambuli.ahl.hello
rm -f $O/steps.txt $O/links.txt $O/shot-*.png
if [ ! -f "$S" ]; then echo "FAIL AHL Settings' APK (AHL_SETTINGS_APK) missing" >> $O/summary.txt; ok=1; world_end; fi
# the list's pages in order; each page's root view is id/shown_PAGE
PAGES="apps location input devices display privacy google desktop about"
# PAGE:ROW:PACKAGE-REGEX of the rows that open Android's pages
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
shot() {   # NAME: the screen cut to the window (KWin's place differs from Android's frame)
  spectacle -b -n -f -o $O/full-$1.png > /dev/null 2>&1
  python3 -I -c "import sys; from PIL import Image; im = Image.open(sys.argv[1]).convert('RGB'); im.crop(im.getbbox()).save(sys.argv[2])" \
    $O/full-$1.png $O/shot-$1.png 2>> $O/drive.txt && rm -f $O/full-$1.png
}
# tap a row, scrolling the page first if it lies below the window
taprow() {   # VIEW
  local v f; v=$(views "$P/" | python3 -I $B/viewdump.py --pick id/$1) || { echo "tap $1: no such view" >> $O/drive.txt; return 1; }
  f=($(frame)); set -- $1 $v
  for i in 1 2 3 4 5 6; do [ $3 -lt $(( ${f[3]} - 40 )) ] && break
    sh input swipe $2 $(( ${f[3]} - 60 )) $2 $(( ${f[1]} + 200 )) 400 >> $O/drive.txt 2>&1; sleep 0.8
    v=$(views "$P/" | python3 -I $B/viewdump.py --pick id/$1) || return 1; set -- $1 $v; done
  echo "tap $1 at $2 $3" >> $O/drive.txt; sh input tap $2 $3 >> $O/drive.txt 2>&1
}
xof() { views "$P/" | awk -v id="id/$1" '$3 == id {print $4; exit}'; }   # VIEW: its left edge on the display (px)
# narrow: the page lies over the list (covered views stay in the dump, so compare places)
covered() { local p=$(xof page_pane) l=$(xof list_pane); [ -n "$p" ] && [ -n "$l" ] && [ $p -le $(( l + 8 )) ]; }
open_page() {   # PAGE: its row in the list (narrow: Back first while a page lies over the list), then its view
  covered && { key 4; sleep 1; }
  taprow page_$1 && waitview shown_$1 10
}
window() {   # NAME WxH: AHL Settings anew in a window of that size (the app's AppConfig size, as ahl --size)
  # wait for the home screen's restart after the force stop, else it starts after us and hides our window
  local n=$(grep -ac 'ahl.settings.HomeActivity,RESUME_ACTIVITY' $L)
  sh activity force-stop $P >> $O/drive.txt 2>&1
  timeout 60 bash $B/box.sh am config put $P size $2 >> $O/drive.txt 2>&1
  for i in $(seq 100); do [ $(grep -ac 'ahl.settings.HomeActivity,RESUME_ACTIVITY' $L) -gt $n ] && break; sleep 0.1; done; sleep 1
  start $1 $P/.MainActivity; waitview page_apps 30 || waitview shown_apps 5
  echo "$1 window $(frame)" >> $O/steps.txt
}

mkdir -p $O/home/Downloads; export XDG_DOWNLOAD_DIR=$O/home/Downloads   # a folder Download of the test's desktop, none Documents
WORLD_MAX_S=900 world_start --ro-bind $(readlink -f $S) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk
install_apks $B/hello.apk

link() {   # VIEW PACKAGE-REGEX: the row's page starts and draws, Back returns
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
  [ $p = desktop ] && waitview folder_downloads 10 && seen folder_documents && echo "wide folders ok" >> $O/steps.txt
  if [ $p = location ] && [ "$SETTINGSUI_OSM" = 1 ]; then   # probe only
    taprow location_detailed_map; sleep 8; shot wide-location-osm
    for i in 1 2 3 4 5 6; do taprow location_zoom_in; sleep 0.5; done; sleep 8; shot wide-location-osm-zoom
  fi
  if [ $p = apps ]; then   # an app's details over the page Apps
    if taprow label && waitview shown_app 10; then echo "wide app ok" >> $O/steps.txt; else echo "wide app missing" >> $O/steps.txt; fi
    sleep 1; shot wide-app; links app; key 4; waitview shown_apps 5
  fi
done
# dark theme screenshots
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
chk "page desktop: the shared folders' rows Downloads and Documents" "grep -qx 'wide folders ok' $O/steps.txt"
chk "wide: an app's details over the page Apps" "grep -qx 'wide app ok' $O/steps.txt"
for l in $LINKS; do IFS=: read lp id pkg <<< "$l"
  chk "page $lp: «$id» starts Android's page ($pkg, drawn), Back comes back" "grep -qE '^$id: started $pkg drawn, back $P\$' $O/links.txt"; done
chk "the keyboard alone opens a page (arrows, Enter)" "grep -qx 'keyboard ok' $O/steps.txt"
chk "a screenshot of each page, wide and narrow" "[ \$(ls $O/shot-wide-*.png $O/shot-narrow-*.png 2>/dev/null | wc -l) -ge 19 ]"
chk "AHL Settings did not crash" "[ ! -s $O/fatal.txt ]"
world_end

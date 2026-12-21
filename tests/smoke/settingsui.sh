#!/bin/bash
# Smoke test "settingsui" (R32, R36): AHL Settings' pages wide and narrow, Android's pages from them, the keyboard, screenshots,
# an app's details with the key mapping's switch (R71);
# the pages Performance and Troubleshooting with an app that draws and plays (perftest): their values, a crash with its
# stack, the error report saved through the desktop's file dialog (a fake FileChooser portal, saveportal.py) without
# personal data, Android's developer options switched on and off from the page (Settings sets their properties), restarting the
# world and clearing its cache from the page (the world anew on the same data, as ahl does).
# Needs AHL_SETTINGS_APK. SETTINGSUI_OSM=1: probe of the online map (needs network, not part of the smoke part).
# usage: settingsui.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.settings; S=${AHL_SETTINGS_APK:-}; H0=io.github.jimbambuli.ahl.hello
rm -f $O/steps.txt $O/links.txt $O/shot-*.png
if [ ! -f "$S" ]; then echo "FAIL AHL Settings' APK (AHL_SETTINGS_APK) missing" >> $O/summary.txt; ok=1; world_end; fi
# the list's pages in order; each page's root view is id/shown_PAGE
PAGES="apps location input devices display privacy google desktop performance troubleshooting storage updates about"
# PAGE:ROW:PACKAGE-REGEX of the rows that open Android's pages
LINKS="input:aosp_physical_keyboard:com.android.settings input:aosp_onscreen_keyboard:com.android.settings
  devices:aosp_bluetooth:com.android.settings
  display:aosp_dark_theme:com.android.settings display:aosp_text_size:com.android.settings display:aosp_display:com.android.settings
  privacy:aosp_privacy:com.android.(settings|permissioncontroller) privacy:aosp_autofill:com.android.settings
  desktop:aosp_links:com.android.settings desktop:aosp_notifications:com.android.settings
  app:app_info:com.android.settings app:change_permissions:com.android.permissioncontroller app:notifications:com.android.settings
  app:app_locale:com.android.settings
  troubleshooting:aosp_device_info:com.android.settings"

# a session bus of the test's own in OUTDIR, which the world sees, without service activation (data/bus.conf: no desktop
# portal is started on it, saveportal.py is the only one); it ends in world_stop
testbus() {
  rm -f $O/bus.txt; dbus-daemon --config-file=$T/data/bus.conf --nofork --print-address=1 --address=unix:path=$O/bus > $O/bus.txt 2>&1 & WBD=$!
  await 30 test -s $O/bus.txt
  export DBUS_SESSION_BUS_ADDRESS=$(head -1 $O/bus.txt)
}
seen() { views "$P/" | grep -q " id/$1 "; }   # VIEW: shown in AHL Settings' window now
waitany() { local i; for i in $(seq $(( ${2:-10} * 5 ))); do views . | grep -qE " (android:)?id/$1 " && return 0; sleep 0.2; done; return 1; }   # VIEW [S]: in any window (a dialog's)
waitview() { local i; for i in $(seq $(( ${2:-10} * 5 ))); do seen $1 && return 0; sleep 0.2; done; return 1; }   # VIEW [S]
frame() { dumpsys window windows | awk -v p="$P/" 'index($0, "Window #") {f = index($0, p) > 0} f && match($0, / frame=\[-?[0-9]+,-?[0-9]+\]\[-?[0-9]+,-?[0-9]+\]/) {s = substr($0, RSTART + 8, RLENGTH - 9); gsub(/[^-0-9]+/, " ", s); print s; exit}'; }
focused() { dumpsys window 2> /dev/null | grep -m1 'mCurrentFocus='; }   # the window with Android's focus
top() { dumpsys activity activities 2> /dev/null | grep -m1 -E 'topResumedActivity|ResumedActivity' | grep -oE 'u0 [^ /]+' | cut -c4-; }   # the resumed activity's package
shot() {   # NAME: the screen cut to the window (KWin's place differs from Android's frame)
  spectacle -b -n -f -o $O/full-$1.png > /dev/null 2>&1
  python3 -I -c "import sys; from PIL import Image; im = Image.open(sys.argv[1]).convert('RGB'); im.crop(im.getbbox()).save(sys.argv[2])" \
    $O/full-$1.png $O/shot-$1.png 2>> $O/drive.txt && rm -f $O/full-$1.png
}
# tap a row, scrolling the page first if it lies below or above the window
taprow() {   # VIEW
  local v f; v=$(views "$P/" | python3 -I $B/viewdump.py --pick id/$1) || { echo "tap $1: no such view" >> $O/drive.txt; views "$P/" > $O/views-missing-$1.txt 2>&1; cp $O/views.zip $O/views-missing-$1.zip; return 1; }
  f=($(frame)); set -- $1 $v
  for i in 1 2 3 4 5 6; do [ $3 -lt $(( ${f[3]} - 40 )) ] && [ $3 -gt $(( ${f[1]} + 120 )) ] && break
    if [ $3 -le $(( ${f[1]} + 120 )) ]; then local x=$(( $(xof page_pane) + 10 ))   # above: up, on the page's margin (not in a box that scrolls)
      sh input swipe $x $(( ${f[1]} + 200 )) $x $(( ${f[3]} - 60 )) 300 >> $O/drive.txt 2>&1
    else local x=$(( $(xof page_pane) + 10 )); sh input swipe $x $(( ${f[3]} - 60 )) $x $(( ${f[1]} + 200 )) 400 >> $O/drive.txt 2>&1; fi; sleep 0.8
    v=$(views "$P/" | python3 -I $B/viewdump.py --pick id/$1) || return 1; set -- $1 $v; done
  # the row at rest (a page still loading or sliding in moves it; a busy app lays out late): the same place twice
  local w; for i in $(seq 20); do sleep 0.3; w=$(views "$P/" | python3 -I $B/viewdump.py --pick id/$1) || return 1; [ "$w" = "$2 $3" ] && break; set -- $1 $w; done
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
SB_ARGS=(--ro-bind $(readlink -f $S) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0)
world_pipewire; testbus   # (the desktop's file dialog: saveportal.py on it)
WH=$(mktemp -d /tmp/ahl-world.XXXXXX)   # one data directory for the restarts
WORLD_MAX_S=900 world_start "${SB_ARGS[@]}"
install_apks $B/hello.apk $B/perftest.apk
PF=io.github.jimbambuli.ahl.perftest
# a file in each app's cache (the pages Storage and the app's details clear them: installd's clearAppData with the cache flag)
for pk in $H0 $PF; do mkdir -p $H/apps/$pk/ce/cache; head -c 3000000 /dev/zero > $H/apps/$pk/ce/cache/blob; done
blobs() { ls $H/apps/$H0/ce/cache/blob $H/apps/$PF/ce/cache/blob 2> /dev/null | wc -l; }
# a place set by hand and the mode gps: the altitude's field and its lookup (OpenTopoData, when the machine has a network)
for a in "latitude 46.948 longitude 7.4474 accuracy 1000 altitude 1" "mode gps"; do timeout 60 bash $B/box.sh am config location put $a >> $O/drive.txt 2>&1; done

link() {   # VIEW PACKAGE-REGEX: the row's page starts and draws, Back returns
  local t= b= i n=$(grep -ac 'ActivityTaskManager: Displayed ' $L)
  if ! taprow $1; then echo "$1: no row" >> $O/links.txt; return; fi
  for i in $(seq 100); do t=$(top); echo "$t" | grep -qxE "$2" && break; sleep 0.2; done
  for i in $(seq 100); do tail -n +$((n + 1)) <(grep -a 'ActivityTaskManager: Displayed ' $L) | grep -qE "Displayed $2/" && break; sleep 0.2; done
  sleep 0.5; shot link-$1; key 4; for i in $(seq 50); do b=$(top); [ "$b" = $P ] && break; sleep 0.2; done
  # the next tap only once AHL Settings' window has the focus again (Android's page's window may still be closing: R38)
  for i in $(seq 50); do focused | grep -q "$P/" && break; sleep 0.2; done
  tail -n +$((n + 1)) <(grep -a 'ActivityTaskManager: Displayed ' $L) | grep -qE "Displayed $2/" && t="$t drawn"
  echo "$1: started $t, back $b" >> $O/links.txt
  [ "$b" = $P ] || { key 4; sleep 1; }
}
links() { local l lp id pkg; for l in $LINKS; do IFS=: read lp id pkg <<< "$l"; [ $lp = $1 ] && link $id "$pkg"; done; }   # PAGE

# wide: each page, a screenshot, Android's pages from it
window wide 1200x1300   # tall: the rows of a page are all in the window (nothing to scroll to)
for p in $PAGES; do
  if open_page $p; then echo "wide $p ok" >> $O/steps.txt; else echo "wide $p missing" >> $O/steps.txt; fi
  [ $p = storage ] && { waitview storage_total 20; sleep 1; }
  sleep 1.5; shot wide-$p; links $p
  if [ $p = location ]; then   # the altitude on the button: a value of the service where the world has a network (the test world has none: no DNS), else the field stays and the page says so
    if waitview location_altitude_lookup 10 && taprow location_altitude_lookup; then
      sleep 4; shot wide-location-altitude
      echo "altitude lookup value $(timeout 60 bash $B/box.sh am config location get 2> /dev/null | sed -n 's/^altitude=//p' | cut -d. -f1)" >> $O/steps.txt
    fi
  fi
  [ $p = display ] && waitview language_region 10 && echo "display language row" >> $O/steps.txt
  if [ $p = updates ]; then waitview update_ahl 10 && seen update_runtime && seen update_command && seen update_aurora && echo "updates page" >> $O/steps.txt; fi
  if [ $p = storage ]; then   # the sizes, where the data lies, Android's backup; the cache of all apps goes
    waitview storage_total 20 && seen storage_data_dir && seen storage_android_backup && seen storage_world_cache && seen storage_app_first && echo "storage page" >> $O/steps.txt
    n0=$(blobs); taprow clear_cache_all; for i in $(seq 60); do [ $(blobs) = 0 ] && break; sleep 0.5; done
    echo "storage clear all $n0 $(blobs)" >> $O/steps.txt; sleep 2; shot wide-storage-cleared
  fi
  [ $p = desktop ] && waitview folder_downloads 10 && seen folder_documents && echo "wide folders ok" >> $O/steps.txt
  # the splash screen's switch: the starter's setting, which ahl reads before the world starts (app-config)
  [ $p = desktop ] && waitview splash_screen 10 && taprow splash_screen && sleep 1.5 && grep -qx "$P splash off" $H/broker/system/app-config \
    && taprow splash_screen && sleep 1.5 && ! grep -q "^$P splash " $H/broker/system/app-config && echo "wide splash ok" >> $O/steps.txt
  if [ $p = location ] && [ "$SETTINGSUI_OSM" = 1 ]; then   # probe only
    taprow location_detailed_map; sleep 8; shot wide-location-osm
    for i in 1 2 3 4 5 6; do taprow location_zoom_in; sleep 0.5; done; sleep 8; shot wide-location-osm-zoom
  fi
  if [ $p = apps ]; then   # «Get apps (Aurora Store)» only while Aurora Store is not installed (a package of its name: fakeaurora)
    waitview get_apps 10 && echo "get apps shown" >> $O/steps.txt
    install_apks $B/fakeaurora.apk; for i in $(seq 50); do seen get_apps || break; sleep 0.2; done
    seen get_apps || echo "get apps gone with aurora" >> $O/steps.txt
    shot wide-apps-aurora
    sh package uninstall com.aurora.store >> $O/drive.txt 2>&1; waitview get_apps 10 && echo "get apps back" >> $O/steps.txt
  fi
  if [ $p = apps ]; then   # an app's details over the page Apps
    if taprow label && waitview shown_app 10; then echo "wide app ok" >> $O/steps.txt; else echo "wide app missing" >> $O/steps.txt; fi
    sleep 1; shot wide-app; links app
    # the storage of the app shown and its cache: one of the two files goes
    n0=$(blobs); waitview app_storage_values 10
    for t in 1 2 3; do   # (the page is made again when AHL Settings has the focus again after Android's pages; a tap into that is lost)
      sleep 2; taprow clear_cache; for i in $(seq 20); do [ $(blobs) -lt $n0 ] && break; sleep 0.5; done; [ $(blobs) -lt $n0 ] && break
    done
    echo "app clear cache $n0 $(blobs)" >> $O/steps.txt; sleep 2; shot wide-app-cleared
    # the key mapping's switch (R71): on, then off again (the app's keymap in app-config; the app shown is hello or perftest)
    kmap() { for a in $H0 $PF; do timeout 60 bash $B/box.sh am config get $a 2> /dev/null | sed -n 's/^keymap=//p'; done | tr '\n' ' '; }
    taprow keymap; for i in $(seq 20); do grep -qw 1 <<< "$(kmap)" && break; sleep 0.5; done; echo "app keymap on $(kmap)" >> $O/steps.txt; shot wide-app-keymap
    taprow keymap; for i in $(seq 20); do grep -qw 1 <<< "$(kmap)" || break; sleep 0.5; done; echo "app keymap off $(kmap)" >> $O/steps.txt
    key 4; waitview shown_apps 5
  fi
done
# dark theme screenshots
sh uimode night yes >> $O/drive.txt 2>&1; sleep 3
for p in location about; do open_page $p; sleep 1.5; shot dark-$p; done
sh uimode night no >> $O/drive.txt 2>&1; sleep 3

# Performance and Troubleshooting with perftest running (its window beside AHL Settings'): the values appear
VALUES="fps frame_times discarded android_frames pss cpu architecture sound start_cold graphics window storage crashes background"
start perf $PF/.Main; sleep 2
window perf 1200x900
open_page performance; for i in $(seq 30); do n=0; for v in $VALUES; do seen value_$v && n=$((n + 1)); done; [ $n = $(wc -w <<< "$VALUES") ] && break; sleep 0.5; done
for v in $VALUES; do seen value_$v && echo "value $v" >> $O/values.txt; done
shot perf-performance
# a crash with its stack: perftest crashes (its main thread throws), the page lists it, its row shows the stack
sh activity force-stop $PF >> $O/drive.txt 2>&1; sh activity start-activity -n $PF/.Main --ez crash true >> $O/drive.txt 2>&1; waitfor 'perftest: the crash asked for' 20; sleep 2
# personal data in the app's log, for the report: the user's name, a home path, an e-mail address
echo "12-20 00:00:00.000  1  1 I perftest: personal $USER /home/$USER/Documents $HOME/private someone.private@example.org" >> $WL/$PF.log
sleep 3   # (the crash's dialog and record; AHL Settings starts anew after it)
window trouble 1200x900
open_page troubleshooting
waitview crash_first 15 && echo "crash listed" >> $O/steps.txt; views "$P/" > $O/views-troubleshooting.txt
taprow crash_first && waitany crash_stack 10 && { echo "crash stack" >> $O/steps.txt; shot wide-crash; key 4; sleep 1; }
seen log_text && echo "log shown" >> $O/steps.txt
mkdir -p $O/saved; python3 -I $B/saveportal.py $O/saved > $O/saveportal.txt 2>&1 & SP=$!
for i in $(seq 50); do grep -q ready $O/saveportal.txt && break; sleep 0.1; done
taprow report_app && waitany button1 15 && { sleep 1; shot wide-report; tap id/button1; }
for i in $(seq 100); do ls $O/saved/*.zip > /dev/null 2>&1 && break; sleep 0.2; done; sleep 1
kill $SP 2> /dev/null; wait $SP 2> /dev/null
Z=$(ls $O/saved/*.zip 2> /dev/null | head -1)
if [ -n "$Z" ]; then rm -rf $O/report; mkdir -p $O/report; python3 -I -c "import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" $Z $O/report; fi
# Android's developer options on (as seven taps on the build number do): the row opens them, they show and are switched off
# with their main switch; Settings (uid system) sets their properties as on a device (persist.logd.logpersistd.buffer ...)
sh settings put global development_settings_enabled 1 >> $O/drive.txt 2>&1
window dev 1200x900; open_page troubleshooting
n=$(grep -ac 'ActivityTaskManager: Displayed ' $L)
if taprow aosp_developer; then
  for i in $(seq 100); do tail -n +$((n + 1)) <(grep -a 'ActivityTaskManager: Displayed ' $L) | grep -q 'Displayed com.android.settings/' && break; sleep 0.2; done
  tail -n +$((n + 1)) <(grep -a 'ActivityTaskManager: Displayed ' $L) | grep -q 'Displayed com.android.settings/' && echo "developer options shown" >> $O/steps.txt
  sleep 2; shot developer
  # the main switch: the first switch of the page (SettingsLib's MainSwitchBar, android:id/switch_widget)
  for i in $(seq 20); do   # (a busy machine draws the page late)
    v=$(views com.android.settings | tee $O/views-developer.txt | awk '$3 ~ /switch_widget$/ && $6 > 0 {print $4 + int($6 / 2), $5 + int($7 / 2); exit}')
    [ -n "$v" ] && break; sleep 0.5
  done
  [ -n "$v" ] && { echo "tap the main switch at $v" >> $O/drive.txt; sh input tap $v >> $O/drive.txt 2>&1; }
  for i in $(seq 10); do [ "$(sh settings get global development_settings_enabled 2> /dev/null)" = 0 ] && break; sleep 0.5; done
  sh settings get global development_settings_enabled > $O/dev-after.txt 2>&1; sleep 2; shot developer-off
  [ "$(top)" = com.android.settings ] && echo "developer options still there" >> $O/steps.txt
  grep -a 'Process: com.android.settings' $L > $O/dev-crash.txt; grep -a 'permission denied to set .* from uid 1000 ' $WL/device.log > $O/dev-denied.txt
  key 4; sleep 1
fi
# «Verbose logs» (the tests run with it, AHL_LOGS): the switch on the page sets the starter's setting at once; off, the broker
# logs no step (an app's start: the zygote's fork), `ahl config logs verbose` (the shell's config put) sets it on again
window logs 1200x900; open_page troubleshooting
forks() { grep -ac "forked by AOSP's zygote" $O/broker.log; }
logs() { timeout 60 bash $B/box.sh am config get $P 2> /dev/null | sed -n 's/^logs=//p'; }
fork() { sh activity force-stop $PF >> $O/drive.txt 2>&1; local f0=$(forks); start logs-$1 $PF/.Main; sleep 1; echo "forks $1 $(( $(forks) - f0 ))" >> $O/steps.txt; }
if waitview verbose_logs 15; then
  taprow verbose_logs; for i in $(seq 10); do [ "$(logs)" = verbose ] && break; sleep 0.5; done; echo "logs on $(logs)" >> $O/steps.txt
  taprow verbose_logs; for i in $(seq 10); do [ "$(logs)" = null ] && break; sleep 0.5; done; echo "logs off $(logs)" >> $O/steps.txt
  fork off
  timeout 60 bash $B/box.sh am config put $P logs verbose >> $O/drive.txt 2>&1; echo "logs again $(logs)" >> $O/steps.txt
  fork on
fi
window restart 1200x900; open_page troubleshooting   # (perftest's window lay over it)
# the world restarts from the page (the same data directory anew, as ahl does), then clears its cache
taprow world_restart && waitany button1 10 && tap id/button1
for i in $(seq 600); do [ -e $H/run/restart ] && break; sleep 0.1; done; cat $H/run/restart > $O/restart1.txt 2> /dev/null; rm -f $H/run/restart   # (as ahl takes it)
cp $O/broker.log $O/broker-world1.log 2> /dev/null
WKEEP=1 world_stop
world_pipewire; testbus; world_start "${SB_ARGS[@]}"
start again $P/.MainActivity && echo "restarted" >> $O/steps.txt
ls $H/apps/$PF > /dev/null 2>&1 && echo "data kept" >> $O/steps.txt
open_page troubleshooting
taprow world_clear_cache && waitany button1 10 && tap id/button1
for i in $(seq 600); do [ -e $H/run/restart ] && break; sleep 0.1; done; cat $H/run/restart > $O/restart2.txt 2> /dev/null; rm -f $H/run/restart
cp $O/broker.log $O/broker-world2.log 2> /dev/null
WKEEP=1 world_stop
echo "dalvik-cache before $(find $H/dalvik-cache -type f | wc -l) files" >> $O/steps.txt
ahl_layout $H; ahl_clear_caches   # (layout.sh: what ahl does between the worlds)
echo "dalvik-cache after $(find $H/dalvik-cache -type f | wc -l) files" >> $O/steps.txt
ls $H/apps/$PF > /dev/null 2>&1 && echo "data kept after clearing" >> $O/steps.txt
world_pipewire; testbus; world_start "${SB_ARGS[@]}"
start cleared $PF/.Main && echo "perftest starts after clearing" >> $O/steps.txt
start cleared2 $P/.MainActivity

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
dumpsys package $P 2> /dev/null | grep -m1 -o 'versionName=.*' | cut -d= -f2 > $O/settings-version.txt
world_stop

for p in $PAGES; do
  chk "wide: the page $p opens" "grep -qx 'wide $p ok' $O/steps.txt"
  chk "narrow: the page $p opens over the list, Back shows the list" "grep -qx 'narrow $p ok' $O/steps.txt && grep -qx 'narrow back $p ok' $O/steps.txt"
done
chk "page desktop: the shared folders' rows Downloads and Documents" "grep -qx 'wide folders ok' $O/steps.txt"
chk "page desktop: the splash screen's switch, off and on again (the starter's setting splash in app-config)" "grep -qx 'wide splash ok' $O/steps.txt"
chk "wide: an app's details over the page Apps" "grep -qx 'wide app ok' $O/steps.txt"
chk "page apps: «Get apps (Aurora Store)» while Aurora Store is not installed, gone once it is, back after it is removed" "grep -qx 'get apps shown' $O/steps.txt && grep -qx 'get apps gone with aurora' $O/steps.txt && grep -qx 'get apps back' $O/steps.txt"
for l in $LINKS; do IFS=: read lp id pkg <<< "$l"
  chk "page $lp: «$id» starts Android's page ($pkg, drawn), Back comes back" "grep -qE '^$id: started $pkg drawn, back $P\$' $O/links.txt"; done
chk "page display: the language and region of the desktop (a row)" "grep -qx 'display language row' $O/steps.txt"
chk "page location: the altitude's lookup on the button (the service's value with a network, here none: the field stays, no crash)" \
  "grep -qE '^altitude lookup value (5[0-9][0-9]|1)\$' $O/steps.txt"
chk "page storage: the sizes, where the data lies, Android's backup, the world's cache, the apps" "grep -qx 'storage page' $O/steps.txt"
chk "page storage: «Clear the cache of all apps» empties the apps' caches (installd's clearAppData), the file of the last app goes" "grep -qE '^storage clear all [01] 0\$' $O/steps.txt"
chk "an app's details: its storage, «Clear the cache» empties its cache (one of the two files goes)" "grep -qE '^app clear cache 2 1\$' $O/steps.txt"
chk "an app's details: the key mapping's switch on and off (its keymap in app-config: $(grep '^app keymap' $O/steps.txt | tr '\n' ' '))" \
  "grep -qE '^app keymap on .*\\b1\\b' $O/steps.txt && grep -q '^app keymap off ' $O/steps.txt && ! grep -qE '^app keymap off .*\\b1\\b' $O/steps.txt"
chk "page updates: AHL's version, the runtime, the command, the apps' row" "grep -qx 'updates page' $O/steps.txt"
chk "the keyboard alone opens a page (arrows, Enter)" "grep -qx 'keyboard ok' $O/steps.txt"
chk "a screenshot of each page, wide and narrow" "[ \$(ls $O/shot-wide-*.png $O/shot-narrow-*.png 2>/dev/null | wc -l) -ge 28 ]"
for v in $VALUES; do chk "Performance: the value $v of perftest appears" "grep -qx 'value $v' $O/values.txt"; done
chk "Troubleshooting: perftest's crash is listed, its row shows the stack" "grep -qx 'crash listed' $O/steps.txt && grep -qx 'crash stack' $O/steps.txt"
chk "Troubleshooting: the app's log is shown" "grep -qx 'log shown' $O/steps.txt"
chk "the error report is saved through the desktop's file dialog, a zip of the recordings' format" "[ -n '$Z' ] && grep -q '\"format\": \"apk-starter-debug/1\"' $O/report/*/manifest.json"
chk "the report holds the app's log and its crash with the stack" "grep -q 'personal' $O/report/*/log.txt && grep -q 'perftest: the crash asked for' $O/report/*/crashes.txt"
chk "the report holds no user name ($USER), home path, e-mail address" "! grep -rqE '(^|[^A-Za-z0-9_.-])$USER([^A-Za-z0-9_-]|\$)|/home/[^/~<]|$HOME|[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+\\.[A-Za-z]{2,}' $O/report"
chk "restart from the page: the world ends for a restart (sys.powerctl reboot,ahl-restart)" "grep -qx restart $O/restart1.txt"
chk "the world anew on its data: AHL Settings starts, the app's data is there" "grep -qx restarted $O/steps.txt && grep -qx 'data kept' $O/steps.txt"
chk "clear the cache from the page: the world ends for it (reboot,ahl-clear-cache)" "grep -qx clear-cache $O/restart2.txt"
chk "ahl_clear_caches empties the dalvik-cache, the app's data stays, it starts again" "grep -q 'dalvik-cache after 0 files' $O/steps.txt && grep -qx 'data kept after clearing' $O/steps.txt && grep -qx 'perftest starts after clearing' $O/steps.txt"
chk "AHL Settings did not crash" "[ ! -s $O/fatal.txt ]"
V=$(cat $T/data/version)
chk "AHL Settings' version is AHL's ($V; up to its build's +COMMIT; build: VERSION)" "[ \"\$(cut -d+ -f1 $O/settings-version.txt)\" = '${V%%+*}' ]"
chk "«Verbose logs»: the switch sets it on and off at once" "grep -qx 'logs on verbose' $O/steps.txt && grep -qx 'logs off null' $O/steps.txt"
chk "... off: no step in broker.log (an app's fork); ahl config logs verbose: on again, the steps logged" "grep -qx 'forks off 0' $O/steps.txt && grep -qx 'logs again verbose' $O/steps.txt && grep -qE '^forks on [1-9]' $O/steps.txt"
chk "developer options on: the row opens Android's options, they show" "grep -qx 'developer options shown' $O/steps.txt"
chk "... their main switch turns them off, Settings did not crash, it set their properties (none refused to uid 1000)" \
  "grep -qx 0 $O/dev-after.txt && grep -qx 'developer options still there' $O/steps.txt && [ -e $O/dev-crash.txt ] && [ ! -s $O/dev-crash.txt ] && [ ! -s $O/dev-denied.txt ]"
world_end

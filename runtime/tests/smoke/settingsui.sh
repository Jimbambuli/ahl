#!/bin/bash
# Smoke test "settingsui": AHL Settings' pages wide and narrow, Android's pages from them, the keyboard, screenshots; Performance and Troubleshooting with perftest (values, crash stack, error report saved through a fake FileChooser portal without personal data), the subpages of About AHL, developer options on/off, world restart and cache clear from the page.
# Needs AHL_SETTINGS_APK. SETTINGSUI_OSM=1: probe of the online map (needs network, not in the smoke part).
# usage: settingsui.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.settings; S=${AHL_SETTINGS_APK:-}; H0=io.github.jimbambuli.ahl.hello
rm -f $O/steps.txt $O/links.txt $O/tab.txt $O/shot-*.png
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
  troubleshooting:aosp_device_info:com.android.settings licence:aosp_licences:com.android.htmlviewer"

. $(dirname $(readlink -f $0))/settingsdrive.sh

mkdir -p $O/home/Downloads; export XDG_DOWNLOAD_DIR=$O/home/Downloads   # a folder Download of the test's desktop, none Documents
SB_ARGS=(--ro-bind $(readlink -f $S) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0)
world_pipewire; testbus   # (the desktop's file dialog: saveportal.py on it)
WH=$(mktemp -d /tmp/ahl-world.XXXXXX)   # one data directory for the restarts
mkdir -p $WH.outside
AHL_HOME=$WH $T/own/bin/ahl check serve > $O/check.txt 2>&1 & CS=$!   # beside the world, as `ahl broker` has it: what AHL itself takes
WORLD_MAX_S=900 world_start "${SB_ARGS[@]}" --setenv AHL_BEGUN $(awk '{printf "%d", $1 * 1000}' /proc/uptime)
install_apks $B/hello.apk $B/perftest.apk
PF=io.github.jimbambuli.ahl.perftest
# a file in each app's cache (the pages Storage and the app's details clear them)
for pk in $H0 $PF; do mkdir -p $H/apps/$pk/ce/cache; head -c 3000000 /dev/zero > $H/apps/$pk/ce/cache/blob; done
blobs() { ls $H/apps/$H0/ce/cache/blob $H/apps/$PF/ce/cache/blob 2> /dev/null | wc -l; }
# a place set by hand and the mode gps: the altitude's field and its lookup (when the machine has a network)
for a in "latitude 55.676 longitude 12.5683 accuracy 1000 altitude 1" "mode gps"; do timeout 60 $T/own/bin/ahl sandbox am config location put $a >> $O/drive.txt 2>&1; done

link() {   # VIEW PACKAGE-REGEX: the row's page starts and draws, Back returns
  local t= b= i n=$(grep -ac 'ActivityTaskManager: Displayed ' $L)
  if ! taprow $1; then echo "$1: no row" >> $O/links.txt; return; fi
  for i in $(seq 100); do t=$(top); echo "$t" | grep -qxE "$2" && break; sleep 0.2; done
  for i in $(seq 100); do tail -n +$((n + 1)) <(grep -a 'ActivityTaskManager: Displayed ' $L) | grep -qE "Displayed $2/" && break; sleep 0.2; done
  sleep 0.5; shot link-$1; key 4; for i in $(seq 50); do b=$(top); [ "$b" = $P ] && break; sleep 0.2; done
  # the next tap only once AHL Settings' window has the focus again (Android's page's window may still be closing)
  for i in $(seq 50); do focused | grep -q "$P/" && break; sleep 0.2; done
  tail -n +$((n + 1)) <(grep -a 'ActivityTaskManager: Displayed ' $L) | grep -qE "Displayed $2/" && t="$t drawn"
  [ "$b" = $P ] || { dumpsys input > $O/stays-$1-input.txt; dumpsys window > $O/stays-$1-window.txt; dumpsys activity activities > $O/stays-$1-activities.txt; }
  echo "$1: started $t, back $b" >> $O/links.txt
  [ "$b" = $P ] || { key 4; sleep 1; }
}
# the subpages of About AHL. Contributors: a row opens the GitHub profile, the button the page on helping, both in the desktop's browser (portalfake.py's OpenURI); Tab goes through them in order
subpage() { taprow $1 && waitview shown_$2 10 && echo "sub $2 ok" >> $O/steps.txt; sleep 1; shot wide-$2; }   # ROW PAGE
back() { key 4; waitview shown_about 10 && echo "back $1 ok" >> $O/steps.txt; }   # PAGE: Back from it to About AHL
about() {
  local n PF1; texts; cp $O/texts.txt $O/texts-about.txt
  subpage about_contributors contributors; txt contributor_group > $O/contributor-groups.txt
  for n in $(seq 40); do key 61; sleep 0.3
    dumpsys activity top | grep -aE '[{][0-9a-f]+ [^ ]+ .F[^ ]* .*#' | grep -oE 'app:id/[a-z_]+' | tail -1 >> $O/tab.txt; tail -1 $O/tab.txt | grep -q 'id/contribute$' && break; done
  python3 -I $B/portalfake.py $O/portal > $O/portal.log 2>&1 & PF1=$!; await 10 gdbus introspect --session --dest org.freedesktop.portal.Desktop --object-path /org/freedesktop/portal/desktop > /dev/null 2>&1
  taprow contributor; opened 1; taprow contribute; opened 2
  kill $PF1 2> /dev/null; wait $PF1 2> /dev/null
  back contributors; subpage about_licence licence; links licence; back licence
}
opened() { local i; for i in $(seq 50); do [ $(grep -c '^OpenURI ' $O/portal.log) -ge $1 ] && break; sleep 0.2; done; for i in $(seq 50); do focused | grep -q "$P/" && break; sleep 0.2; done; }   # N: so many addresses, the focus back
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
      echo "altitude lookup value $(timeout 60 $T/own/bin/ahl sandbox am config location get 2> /dev/null | sed -n 's/^altitude=//p' | cut -d. -f1)" >> $O/steps.txt
    fi
  fi
  [ $p = about ] && about
  [ $p = troubleshooting ] && texts && cp $O/texts.txt $O/texts-troubleshooting.txt
  [ $p = display ] && waitview language_region 10 && echo "display language row" >> $O/steps.txt
  if [ $p = updates ]; then waitview update_ahl 10 && seen update_state && seen update_aurora && echo "updates page" >> $O/steps.txt; fi
  if [ $p = storage ]; then   # the sizes, where the data lies; the cache of all apps goes
    waitview storage_total 20 && seen storage_data_dir && seen storage_world_cache && seen storage_app_first && echo "storage page" >> $O/steps.txt
    n0=$(blobs); taprow clear_cache_all; for i in $(seq 60); do [ $(blobs) = 0 ] && break; sleep 0.5; done
    echo "storage clear all $n0 $(blobs)" >> $O/steps.txt; sleep 2; shot wide-storage-cleared
  fi
  [ $p = desktop ] && waitview folder_downloads 10 && seen folder_documents && seen folder_pictures && seen folder_music && seen folder_videos && echo "wide folders ok" >> $O/steps.txt
  # the splash screen's switch: the starter's setting, which ahl reads before the world starts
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
open_page performance; taprow perf_details; sleep 1; for i in $(seq 30); do n=0; for v in $VALUES; do seen value_$v && n=$((n + 1)); done; [ $n = $(wc -w <<< "$VALUES") ] && break; sleep 0.5; done
for v in $VALUES; do seen value_$v && echo "value $v" >> $O/values.txt; done
shot perf-performance
# the choice of an app: the search has the focus and filters, Enter takes the first found, a search without one says so
picker() { texts; awk '($1 == "label" || $1 == "list" || $1 == "empty") {sub(/^[^ ]+ [^ ]+ /, ""); printf "%s|", $0}' $O/texts.txt; }
note() { echo "$*" >> $O/steps.txt; }
sh activity force-stop $H0 >> $O/drive.txt 2>&1; sleep 1
pick() { taprow perf_app && waitany app_picker 10; sleep 1; }
search() { sh input text "$1" >> $O/drive.txt 2>&1; sleep 1; }
pick; note "picker all $(picker)"; views . | grep -q ' id/chosen ' && note "picker marks one"; shot perf-picker
search HELL; note "picker hell $(picker)"; key 66; sleep 1.5; note "picker took $(txt perf_app | head -1)"
pick; search zzz; note "picker none $(picker)"; shot perf-picker-none; key 66; sleep 1; waitany app_picker 1 && note "picker stays"; key 4; sleep 1
# AHL itself without the apps; the reference: the same processes counted from here
pick; search "ahl%ssys"; key 66; sleep 3
for i in $(seq 20); do txt ring_ram | grep -q '^[0-9]' && txt ring_cpu | grep -q '^[0-9]' && break; sleep 0.5; done; sleep 9
python3 -I - $BW $PF $P $(texts; awk '/^ring_ram /{f = 1} /^ring_cpu /{f = 0} f {sub(/^[^ ]+ [^ ]+ /, ""); print}' $O/texts.txt | sed 's/\\n/ /' | tr '\n' ' ') > $O/system.txt 2>&1 <<'P'
import os, re, sys
root, shown = int(sys.argv[1]), " ".join(sys.argv[4:]); above = {}; name = {}; pss = {}
for p in map(int, filter(str.isdigit, os.listdir("/proc"))):
    try: s = open(f"/proc/{p}/stat").read(); above[p] = int(s[s.rindex(")") + 2:].split()[1]); name[p] = open(f"/proc/{p}/cmdline").read().split("\0")[0]
    except OSError: pass
def line(p): return [p] + line(above[p]) if p in above and p != root else [p]
world = {p: l for p in above for l in [line(p)] if l[-1] == root}
app, other = (next(l for p, l in world.items() if name[p] == n) for n in sys.argv[2:4])
sandbox = [p for p in app if p not in other][-1]   # the app's first process below what both have above them
for p in world:
    try: pss[p] = int(re.search(r"^Pss:\s+(\d+)", open(f"/proc/{p}/smaps_rollup").read(), re.M)[1])
    except (OSError, TypeError): pass
want = {"with apps: ": sum(pss.values()) / 1024, "": sum(v for p, v in pss.items() if sandbox not in world[p]) / 1024}
for k, n, u in re.findall(r"(^|with apps: )([0-9.]+) (MB|GB)", shown):
    v, half = (float(n) * 1024, 51) if u == "GB" else (float(n), 0)   # (what the page rounds)
    print(k + n, u, "counted", round(want[k]), "MB off", round(max(0, abs(v - want[k]) - half) / want[k] * 100, 1))
P
note "system head $(txt perf_app | tr '\n' '|')"; note "system start $(txt ring_start | tr '\n' '|')"; note "system cpu $(txt ring_cpu | tr '\n' '|')"
for v in perf_now perf_latency perf_record ring_vram ring_gpu; do seen $v && note "system has $v"; done; shot perf-system
pick; search perf; key 66; sleep 2; note "picker back $(txt perf_app | head -1)"
# a crash with its stack: perftest crashes, the page lists it, its row shows the stack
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
# Android's developer options on (as seven taps on the build number do): the row opens them, the main switch turns them off; Settings (uid system) sets their properties
sh settings put global development_settings_enabled 1 >> $O/drive.txt 2>&1
window dev 1200x900; open_page troubleshooting
n=$(grep -ac 'ActivityTaskManager: Displayed ' $L)
if taprow aosp_developer; then
  for i in $(seq 100); do tail -n +$((n + 1)) <(grep -a 'ActivityTaskManager: Displayed ' $L) | grep -q 'Displayed com.android.settings/' && break; sleep 0.2; done
  tail -n +$((n + 1)) <(grep -a 'ActivityTaskManager: Displayed ' $L) | grep -q 'Displayed com.android.settings/' && echo "developer options shown" >> $O/steps.txt
  sleep 2; shot developer
  # the main switch: the first switch of the page (SettingsLib's MainSwitchBar)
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
# «Verbose logs» (the tests run with it): the switch sets the starter's setting at once; off, the broker logs no step, `ahl config logs verbose` sets it on again
window logs 1200x900; open_page troubleshooting
forks() { grep -ac "forked by AOSP's zygote" $O/broker.log; }
logs() { timeout 60 $T/own/bin/ahl sandbox am config get $P 2> /dev/null | sed -n 's/^logs=//p'; }
fork() { sh activity force-stop $PF >> $O/drive.txt 2>&1; local f0=$(forks); start logs-$1 $PF/.Main; sleep 1; echo "forks $1 $(( $(forks) - f0 ))" >> $O/steps.txt; }
if waitview verbose_logs 15; then
  taprow verbose_logs; for i in $(seq 10); do [ "$(logs)" = verbose ] && break; sleep 0.5; done; echo "logs on $(logs)" >> $O/steps.txt
  taprow verbose_logs; for i in $(seq 10); do [ "$(logs)" = null ] && break; sleep 0.5; done; echo "logs off $(logs)" >> $O/steps.txt
  fork off
  timeout 60 $T/own/bin/ahl sandbox am config put $P logs verbose >> $O/drive.txt 2>&1; echo "logs again $(logs)" >> $O/steps.txt
  fork on
fi
window restart 1200x900; open_page troubleshooting   # (perftest's window lay over it)
# the world restarts from the page (same data directory, as ahl does), then clears its cache
taprow world_restart && waitany button1 10 && tap id/button1
for i in $(seq 600); do [ -e $H/run/restart ] && break; sleep 0.1; done; cat $H/run/restart > $O/restart1.txt 2> /dev/null; rm -f $H/run/restart   # (as ahl takes it)
cp $O/broker.log $O/broker-world1.log; cp $L $O/logcat-world1.txt 2> /dev/null
kill $CS 2> /dev/null
WKEEP=1 world_stop
world_pipewire; testbus; world_start "${SB_ARGS[@]}"
start again $P/.MainActivity && echo "restarted" >> $O/steps.txt
ls $H/apps/$PF > /dev/null 2>&1 && echo "data kept" >> $O/steps.txt
open_page troubleshooting
taprow world_clear_cache && waitany button1 10 && tap id/button1
for i in $(seq 600); do [ -e $H/run/restart ] && break; sleep 0.1; done; cat $H/run/restart > $O/restart2.txt 2> /dev/null; rm -f $H/run/restart
cp $O/broker.log $O/broker-world2.log; cp $L $O/logcat-world2.txt 2> /dev/null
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
  [ $p = about ] && views "$P/" | awk -v b="$(frame | awk '{print $2 + 732}')" '$3 == "id/about_licence" && $7 > 0 && $5 + $7 <= b {print "narrow about fits"}' >> $O/steps.txt
  key 4; sleep 1; if ! covered && seen page_$p; then echo "narrow back $p ok" >> $O/steps.txt; else echo "narrow back $p missing" >> $O/steps.txt; fi
done
# the keyboard alone: in the list (shown), the arrow down twice (Apps, then Google services) and Enter
key 20; key 20; key 66
if waitview shown_google 10 || waitview shown_updates 2; then echo "keyboard ok" >> $O/steps.txt; else echo "keyboard missing" >> $O/steps.txt; fi
shot narrow-keyboard

applog $P | grep -a -A3 'FATAL EXCEPTION' > $O/fatal.txt
dumpsys package $P 2> /dev/null | grep -m1 -o 'versionName=.*' | cut -d= -f2 > $O/settings-version.txt
world_stop

for p in $PAGES; do
  chk "wide: the page $p opens" "grep -qx 'wide $p ok' $O/steps.txt"
  chk "narrow: the page $p opens over the list, Back shows the list" "grep -qx 'narrow $p ok' $O/steps.txt && grep -qx 'narrow back $p ok' $O/steps.txt"
done
chk "page desktop: the shared folders' rows Downloads, Documents, Pictures, Music and Videos" "grep -qx 'wide folders ok' $O/steps.txt"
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
chk "page updates: AHL's version, the command, the apps' row" "grep -qx 'updates page' $O/steps.txt"
for s in contributors licence; do chk "page about: its row opens the page $s, Back comes back" "grep -qx 'sub $s ok' $O/steps.txt && grep -qx 'back $s ok' $O/steps.txt"; done
chk "page about: its last row is within the 732 dp of the window AHL Settings has at first, nothing to scroll" "grep -qx 'narrow about fits' $O/steps.txt"
chk "page contributors: the groups that have people, Development first" "[ \"\$(head -1 $O/contributor-groups.txt)\" = Development ] && ! grep -qvxE 'Development|Testing|Bug reports|Translations|Documentation and design' $O/contributor-groups.txt"
chk "page contributors: a person's row opens the GitHub profile, the button CONTRIBUTING.md, in the desktop's browser" "grep -qE '^OpenURI https://github.com/[A-Za-z0-9-]+ ' $O/portal.log && grep -q '^OpenURI https://github.com/Jimbambuli/ahl/blob/main/CONTRIBUTING.md ' $O/portal.log"
chk "page contributors: Tab goes from the people to the button" "uniq $O/tab.txt | grep -A1 'id/contributor\$' | grep -q 'id/contribute\$'"
chk "the keyboard alone opens a page (arrows, Enter)" "grep -qx 'keyboard ok' $O/steps.txt"
chk "a screenshot of each page, wide and narrow" "[ \$(ls $O/shot-wide-*.png $O/shot-narrow-*.png 2>/dev/null | wc -l) -ge 28 ]"
for v in $VALUES; do chk "Performance: the value $v of perftest appears" "grep -qx 'value $v' $O/values.txt"; done
chk "the choice of an app: AHL System, then the running apps and the others, each by name ($(sed -n 's/^picker all //p' $O/steps.txt)), the app shown marked" \
  "grep -qE '^picker all AHL System\|Running\|AHL Settings\|[^|]*\|Other apps\|.*[Hh]ello' $O/steps.txt && grep -qx 'picker marks one' $O/steps.txt"
chk "... the search filters without case, Enter takes the first ($(sed -n 's/^picker took //p' $O/steps.txt))" "grep -qiE '^picker hell Other apps\|[^|]*hello[^|]*\|\$' $O/steps.txt && grep -qiE '^picker took .*hello' $O/steps.txt"
chk "... without a match it says so, Enter does nothing" "grep -qx 'picker none No app matches.|' $O/steps.txt && grep -qx 'picker stays' $O/steps.txt"
chk "AHL System: its memory without and with the apps is what its processes have, counted from outside, 5 % off at most ($(tr '\n' ' ' < $O/system.txt))" \
  "awk '\$NF <= 5 && /MB off/ {n++} END {exit !(n == 2 && NR == 2)}' $O/system.txt"
chk "... its start, its processor time ($(sed -n 's/^system \(start\|cpu\) //p' $O/steps.txt | tr '\n' ' '))" "grep -qE '^system start [0-9.]+' $O/steps.txt && grep -qE '^system cpu [0-9.]+' $O/steps.txt"
chk "... nothing that only an app has; then an app again" "! grep -q '^system has' $O/steps.txt && grep -q '^system head AHL System|running for ' $O/steps.txt && grep -qi '^picker back .*perf' $O/steps.txt"
chk "Troubleshooting: perftest's crash is listed, its row shows the stack" "grep -qx 'crash listed' $O/steps.txt && grep -qx 'crash stack' $O/steps.txt"
chk "Troubleshooting: the app's log is shown" "grep -qx 'log shown' $O/steps.txt"
chk "the error report is saved through the desktop's file dialog, a zip of the recordings' format" "[ -n '$Z' ] && grep -q '\"target\": \"ahl\"' $O/report/*/manifest.json"
chk "the report holds the app's log and its crash with the stack" "grep -q 'personal' $O/report/*/log.txt && grep -q 'perftest: the crash asked for' $O/report/*/crashes.txt"
chk "the report holds no user name ($USER), home path, e-mail address" "! grep -rqE '(^|[^A-Za-z0-9_.-])$USER([^A-Za-z0-9_-]|\$)|/home/[^/~<]|$HOME|[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+\\.[A-Za-z]{2,}' $O/report"
IDS="$(sed -n 's/^ro\.ahl\.build\.\(runtime\|digitalis\|art\)=//p' $T/data/build.prop) fs_verity"   # the build's commits, a value of the self-test
chk "what AHL is built from and the self-test ($(echo $IDS)): on Troubleshooting, not on About, in the error report" \
  "[ \$(wc -w <<< '$IDS') = 4 ] && for i in $(echo $IDS); do grep -q \$i $O/texts-troubleshooting.txt && ! grep -q \$i $O/texts-about.txt && grep -q \$i $O/report/*/versions.txt || { false; break; }; done"
chk "page about: the versions of AHL, Android, its security update and the WebView" "for v in AHL Android 'Android security update' WebView; do grep -qE \" \$v\\$\" $O/texts-about.txt || { false; break; }; done"
chk "restart from the page: the world ends for a restart (sys.powerctl reboot,ahl-restart)" "grep -qx restart $O/restart1.txt"
chk "the world anew on its data: AHL Settings starts, the app's data is there" "grep -qx restarted $O/steps.txt && grep -qx 'data kept' $O/steps.txt"
chk "clear the cache from the page: the world ends for it (reboot,ahl-clear-cache)" "grep -qx clear-cache $O/restart2.txt"
chk "ahl_clear_caches empties the dalvik-cache, the app's data stays, it starts again" "grep -q 'dalvik-cache after 0 files' $O/steps.txt && grep -qx 'data kept after clearing' $O/steps.txt && grep -qx 'perftest starts after clearing' $O/steps.txt"
chk "every process asked for started, the WebView's of a system package (the licences) too: one that fails keeps all others waiting" "! grep -a 'ActivityManager: Failure starting process' $L"
chk "AHL Settings did not crash" "[ ! -s $O/fatal.txt ]"
V=$(cat $T/data/version)
# (its APK is built apart from the tree here, maybe as a release: the day; that both are of one build, make-ahl package looks at)
chk "AHL Settings' version is AHL's (the tree's $V, the app's $(cat $O/settings-version.txt))" "[ \"\$(cut -d- -f1 $O/settings-version.txt)\" = '${V%%-*}' ]"
chk "«Verbose logs»: the switch sets it on and off at once" "grep -qx 'logs on verbose' $O/steps.txt && grep -qx 'logs off null' $O/steps.txt"
chk "... off: no step in broker.log (an app's fork); ahl config logs verbose: on again, the steps logged" "grep -qx 'forks off 0' $O/steps.txt && grep -qx 'logs again verbose' $O/steps.txt && grep -qE '^forks on [1-9]' $O/steps.txt"
chk "developer options on: the row opens Android's options, they show" "grep -qx 'developer options shown' $O/steps.txt"
chk "... their main switch turns them off, Settings did not crash, it set their properties (none refused to uid 1000)" \
  "grep -qx 0 $O/dev-after.txt && grep -qx 'developer options still there' $O/steps.txt && [ -e $O/dev-crash.txt ] && [ ! -s $O/dev-crash.txt ] && [ ! -s $O/dev-denied.txt ]"
world_end

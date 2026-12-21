#!/bin/bash
# Smoke test "settingsvals" (R60): what each setting, value and button of AHL Settings does, beside settingsui (its pages, Android's
# pages from them, the error report, restart and cache). Its texts from its own dump (settingsdrive.sh: texts), the values the
# world has from the world (AppConfig through the shell's `config get`, dumpsys, the package manager, the tree's build.prop):
#  - an app's details: its facts against the package manager's, Start, the window bar, the window's size, fullscreen,
#    remember size and place, mouse as touch, the gestures, the debug app (each to AppConfig or Android's setting and back),
#    Uninstall through Android's dialog;
#  - the pages Apps (search, sort, Install APK: Android's file picker, Get apps: the question), Input (an app's gestures, Back
#    with a swipe, Back's shortcut), Display (theme, density, language as the world has them, the bar of all apps), Devices
#    (network, Bluetooth, cameras, audio inputs, features against the world's), Privacy, Google services, Desktop integration
#    (a shared folder, the background, Add widget), Location (the modes, accuracy, altitude, remove, a click on the map, the
#    search without a network), Performance, Troubleshooting (versions, HALs, sound, features, the log's filter, the error
#    report of AHL, starting for a debugger), Storage, Updates, About (the versions against the tree's);
#  - the settings stay when AHL Settings starts again and when the world starts again on its data;
#  - the pages in German and Japanese (screenshots; the texts are the language's).
# Needs AHL_SETTINGS_APK.  usage: settingsvals.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
WORLD_OUTPUT=2400x1800; . $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"   # (KWin places the window where its first size had it: all of it on the output)
P=io.github.jimbambuli.ahl.settings; S=${AHL_SETTINGS_APK:-}; H0=io.github.jimbambuli.ahl.hello PF=io.github.jimbambuli.ahl.perftest
rm -f $O/steps.txt $O/shot-*.png $O/texts-*.txt
if [ ! -f "$S" ]; then echo "FAIL AHL Settings' APK (AHL_SETTINGS_APK) missing" >> $O/summary.txt; ok=1; world_end; fi
PAGES="apps location input devices display privacy google desktop performance troubleshooting storage updates about"
. $(dirname $(readlink -f $0))/settingsdrive.sh
note() { echo "$*" >> $O/steps.txt; }
cfg() { timeout 60 bash $B/box.sh am config get $1 2> /dev/null | sed -n "s/^$2=//p"; }   # PACKAGE KEY: AppConfig's value
loc() { timeout 60 bash $B/box.sh am config location get 2> /dev/null | sed -n "s/^$1=//p"; }   # KEY: the place's
prop() { sed -n "s/^$1=//p" $T/data/build.prop $T/device/product/etc/build.prop $T/device/system/build.prop 2> /dev/null | head -1; }
gset() { sh settings get global $1 2> /dev/null; }
awaitv() { local i; for i in $(seq ${3:-20}); do [ "$($1)" = "$2" ] && return 0; sleep 0.5; done; return 1; }   # CMD VALUE [N]: CMD prints VALUE
page() { open_page $1 && sleep 1.5 && texts && cp $O/texts.txt $O/texts-$2$1.txt; shot $2$1; }   # PAGE [PREFIX]: open, its texts and a shot
gone() { for i in $(seq 30); do views . | grep -qE " (android:)?id/$1 " || return 0; sleep 0.3; done; return 1; }   # VIEW: no window shows it

mkdir -p $O/home/Downloads $O/home/Pictures; export XDG_DOWNLOAD_DIR=$O/home/Downloads XDG_PICTURES_DIR=$O/home/Pictures
SB_ARGS=(--ro-bind $(readlink -f $S) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0)
world_pipewire; testbus
WH=$(mktemp -d /tmp/ahl-world.XXXXXX)
WORLD_MAX_S=900 world_start "${SB_ARGS[@]}"
install_apks $B/hello.apk $B/perftest.apk $B/fakeaurora.apk
timeout 60 bash $B/box.sh am config location put latitude 46.948 longitude 7.4474 accuracy 1000 altitude 1 >> $O/drive.txt 2>&1

# the world's own values
dumpsys package $H0 > $O/pkg-hello.txt 2>&1; dumpsys package $PF > $O/pkg-perftest.txt 2>&1
sh package list features > $O/features.txt 2>&1
dumpsys media.camera > $O/camera.txt 2>&1; dumpsys audio > $O/audio.txt 2>&1; dumpsys connectivity > $O/connectivity.txt 2>&1
sh wifi status > $O/wifi.txt 2>&1; dumpsys bluetooth_manager > $O/bluetooth.txt 2>&1; sh uimode night > $O/night.txt 2>&1
sh window density > $O/density.txt 2>&1

window wide 1200x1300
texts; cp $O/texts.txt $O/texts-head.txt
for p in $PAGES; do page $p; done

# --- the page Apps: search, sort, Install APK, Get apps
open_page apps; taprow search && text hello && sleep 1.5 && texts && cp $O/texts.txt $O/texts-apps-search.txt
labels() { texts; awk '$1 == "label" {sub(/^[^ ]+ [^ ]+ /, ""); print}' $O/texts.txt | tr '\n' ,; }
note "search hello: $(labels)"
key 67 67 67 67 67; sleep 1; note "search none: $(labels)"
sortby() { taprow sort_button && sleep 1 && tap ListMenuItemView#$1 && sleep 1.5; }   # N: the menu's N-th item (name, started, installed, size)
sortby 4; note "sort size: $(labels)"; sortby 1; note "sort name: $(labels)"
n=$(grep -ac 'ActivityTaskManager: Displayed ' $L)
taprow fab; for i in $(seq 50); do tail -n +$((n + 1)) <(grep -a 'ActivityTaskManager: Displayed ' $L) | grep -q 'Displayed com.android.documentsui/' && break; sleep 0.2; done
note "install apk: $(top)"; sleep 1; shot apps-picker; key 4; awaitv top $P 20
sh package uninstall com.aurora.store >> $O/drive.txt 2>&1; sleep 2
taprow get_apps && waitany button2 10 && { shot apps-getapps; note "get apps asks"; tap id/button2; gone button2 && note "get apps not now"; }
install_apks $B/fakeaurora.apk; sleep 2

# --- an app's details (Hello): facts, Start, each setting to AppConfig and back
details() { open_page apps; taprow search; text $1; sleep 1.5; taprow label && waitview shown_app 10; sleep 1.5; }   # QUERY: the details of the app found
details hello; texts; cp $O/texts.txt $O/texts-app.txt; shot app
fact() { awk -v t="$1" 'f {sub(/^[^ ]+ [^ ]+ /, ""); print; exit} {x = $0; sub(/^[^ ]+ [^ ]+ /, "", x)} x == t {f = 1}' ${2:-$O/texts.txt}; }   # NAME [FILE]: the value under a fact's name
note "app version $(fact Version $O/texts-app.txt)|target $(fact 'Target SDK' $O/texts-app.txt)|arch $(fact Architecture $O/texts-app.txt)|status $(fact Status $O/texts-app.txt)|last $(fact 'Last started' $O/texts-app.txt)"
n=$(grep -ac "START u0 .*cmp=$H0/" $L); for t in 1 2; do texts; taprow Button#1 && break; done
for i in $(seq 50); do [ "$(top)" = $H0 ] && break; sleep 0.2; done; note "start: $(top)"
start back $P/.MainActivity; sleep 2; waitview shown_app 5 || details hello; sleep 1; texts; note "after start status $(fact Status)|last $(fact 'Last started')"
setting() {   # NAME TAP-KIND LABEL PACKAGE KEY ON-VALUE: the choice, AppConfig's value, then back
  local r; $2 "$3"; awaitv "cfg $4 $5" "$6" 20 && r=set || r="not set ($(cfg $4 $5))"; note "$1 $r"
}
setting bar radio 'With back button' $H0 bar back
setting window radio 'Phone, upright' $H0 window phone
setting fullscreen tapswitch 'Fullscreen at the start' $H0 fullscreen 1
setting remember tapswitch 'Remember the size' $H0 remember off
setting place tapswitch 'Remember the place (KDE)' $H0 place off
setting mouse tapswitch 'Mouse as touch' $H0 mouse 1
setting gestures tapswitch 'Mouse shortcuts as touch gestures' $H0 gestures 0
tapswitch 'Debug app'; awaitv "gset debug_app" $H0 20; note "debug app $(gset debug_app)"
sleep 1; shot app-set
# AHL Settings anew: the choices are shown as they were made
window again 1200x1300; details hello; texts; cp $O/texts.txt $O/texts-app-again.txt
note "again: bar $(radioon 'With back button') window $(radioon 'Phone, upright') fullscreen $(switch 'Fullscreen at the start') remember $(switch 'Remember the size') place $(switch 'Remember the place (KDE)') mouse $(switch 'Mouse as touch') gestures $(switch 'Mouse shortcuts as touch gestures') debug $(switch 'Debug app')"
setting bar-default radio 'As for all apps' $H0 bar ''
setting window-default radio 'A window of the desktop, any size' $H0 window ''
setting fullscreen-off tapswitch 'Fullscreen at the start' $H0 fullscreen ''
setting mouse-off tapswitch 'Mouse as touch' $H0 mouse ''
tapswitch 'Debug app'; awaitv "gset debug_app" null 20; note "debug app off $(gset debug_app)"
# Uninstall: Android's question, OK: the app is gone, its details close
details aurora; n=$(grep -ac 'ActivityTaskManager: Displayed ' $L)
taprow uninstall; for i in $(seq 50); do views . | grep -q 'com.android.packageinstaller' && break; sleep 0.2; done; sleep 1; shot uninstall
note "uninstall asks: $(views . | grep -c 'com.android.packageinstaller')"
tap id/button1 com.android.packageinstaller; for i in $(seq 50); do sh package list packages com.aurora.store | grep -q . || break; sleep 0.3; done
note "uninstalled: $(sh package list packages com.aurora.store | grep -c .)"; waitview shown_apps 10 && note "details closed"

# --- the page Input and gestures
page input in-; tapswitch Hello; awaitv "cfg $H0 gestures" 0 20 && note "input gestures off"; tapswitch Hello; awaitv "cfg $H0 gestures" '' 20 && note "input gestures on"
taprow back_swipe; awaitv "cfg $P backswipe" 1 20 && note "back swipe on"; taprow back_swipe; awaitv "cfg $P backswipe" '' 20 && note "back swipe off"
taprow back_key && waitany button1 10 && { key 139; sleep 0.5; shot back-key; tap id/button1; }
awaitv "cfg $P backkey" F9 20 && note "back key F9"; sleep 1; note "back key shown $(txt back_key | tr '\n' '|')"
taprow back_key && waitany button3 10 && tap id/button3; awaitv "cfg $P backkey" '' 20 && note "back key removed"

# --- the page Display: the bar of all apps
page display di-; radio 'With back button'; awaitv "cfg $P bar" back 20 && note "bar all back"
radio 'From the system'; awaitv "cfg $P bar" system 20 && note "bar all system"

# --- Devices: All features
page devices de-; taprow all_features && waitany button1 10 && { shot features; tap id/button1; gone button1 && note "all features shown"; }

# --- Google services: the question to set up microG, Not now
page google go-; taprow microg_setup && waitany button2 10 && { shot microg; tap id/button2; gone button2 && note "microg not now"; }

# --- Desktop integration: a folder, the background, Add widget
page desktop dk-; note "downloads before $(txt folder_downloads | tr '\n' '|')"
taprow folder_downloads; awaitv "cfg $P downloads" off 20 && note "downloads off"; sleep 1; note "downloads after $(txt folder_downloads | tr '\n' '|')"
taprow folder_downloads; awaitv "cfg $P downloads" '' 20 && note "downloads on"
note "documents $(txt folder_documents | tr '\n' '|')"
taprow background_services; awaitv "cfg $P background" 1 20 && note "background on"; taprow background_services; awaitv "cfg $P background" '' 20 && note "background off"
taprow add_widget; sleep 2; note "add widget $(dumpsys activity activities 2> /dev/null | grep -m1 -oE 'ResumedActivity.*' | grep -oE '[a-z.]+/[A-Za-z.]+')"; shot widget; key 4; awaitv top $P 20

# --- Location: the modes, accuracy, altitude, removing the place, a click on the map, the search
page location lo-
radio 'Place set by hand'; awaitv "loc mode" manual 20 && note "mode manual"
radio 'Place set by hand, also as GPS position'; awaitv "loc mode" gps 20 && note "mode gps"
radio 'Desktop location'; awaitv "loc mode" desktop 20 && note "mode desktop"
field() { taprow $1 && sleep 0.5; sh input keyevent 123 >> $O/drive.txt 2>&1; for i in $(seq 12); do key 67; done; text "$2"; key 66; sleep 1; }   # VIEW VALUE: typed in
field location_accuracy 500; awaitv "loc accuracy" 500.0 20 && note "accuracy 500"
radio 'Place set by hand, also as GPS position'; field location_altitude 1234; awaitv "loc altitude" 1234.0 20 && note "altitude 1234"
taprow location_remove; awaitv "loc latitude" '' 20 && note "place removed"; sleep 1; note "removed mode $(loc mode)"
taprow location_map; sleep 2; note "map click $(loc latitude) $(loc longitude)"
taprow location_query && text Bern && taprow location_search; sleep 6; texts; note "search $(txt location_search_message | tr '\n' '|')"
shot location-after

# --- Performance and Troubleshooting with perftest running
start perf $PF/.Main; sleep 2; window perf 1200x1300; page performance pf-
sleep 4; page troubleshooting tr-
taprow log_filter && text perftest && sleep 3 && texts && note "log filtered $(awk '$1 == "log_text"' $O/texts.txt | sed 's/^[^ ]* [^ ]* //' | tr '\\' '\n' | grep -c . ) lines, $(awk '$1 == "log_text"' $O/texts.txt | sed 's/^[^ ]* [^ ]* //; s/\\n/\n/g' | grep -vic perftest) without"
mkdir -p $O/saved; python3 -I $B/saveportal.py $O/saved > $O/saveportal.txt 2>&1 & SP=$!
for i in $(seq 50); do grep -q ready $O/saveportal.txt && break; sleep 0.1; done
taprow report_world && waitany button1 15 && { sleep 1; tap id/button1; }
for i in $(seq 100); do ls $O/saved/*.zip > /dev/null 2>&1 && break; sleep 0.2; done; sleep 1; kill $SP 2> /dev/null; wait $SP 2> /dev/null
Z=$(ls $O/saved/*.zip 2> /dev/null | head -1); [ -n "$Z" ] && { rm -rf $O/report; mkdir -p $O/report; python3 -I -c "import sys, zipfile; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" $Z $O/report; }
if seen debug_start; then taprow debug_start; sleep 3; note "debug start $(dumpsys activity 2> /dev/null | grep -m1 -oE 'mDebugApp=[^ ]+ mWaitForDebugger=[a-z]+')"; fi
window back 1200x1300; page storage st-; page updates up-; page about ab-

# --- the world anew on its data: the settings stay
timeout 60 bash $B/box.sh am config put $H0 bar back >> $O/drive.txt 2>&1
cp $H/broker/system/app-config $O/app-config-before.txt 2> /dev/null
WKEEP=1 world_stop; world_pipewire; testbus; world_start "${SB_ARGS[@]}"
note "after restart bar $(cfg $H0 bar) remember $(cfg $H0 remember) gestures $(cfg $H0 gestures)"
window anew 1200x1300; details hello; texts; note "anew: bar $(radioon 'With back button') remember $(switch 'Remember the size')"

# --- German and Japanese: the world anew in the desktop's language
for lg in de_CH ja_JP; do
  WKEEP=1 world_stop; world_pipewire; testbus; LANG=$lg.UTF-8 LC_ALL=$lg.UTF-8 world_start "${SB_ARGS[@]}"
  window $lg 1200x1300; for p in $PAGES; do page $p $lg-; done
done

applog $P | grep -a -A3 'FATAL EXCEPTION' > $O/fatal.txt
world_stop

chk "AHL Settings did not crash" "[ ! -s $O/fatal.txt ]"
world_end

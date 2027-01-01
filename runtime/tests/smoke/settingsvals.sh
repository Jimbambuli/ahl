#!/bin/bash
# Smoke test "settingsvals": what each setting, value and button of AHL Settings does (beside settingsui), texts from its own dump, values checked against the world (AppConfig via `config get`, dumpsys, package manager, build.prop).
# Covers app details, all pages (Apps, Input, Display, Devices, Privacy, Google services, Desktop integration, Location, Performance, Troubleshooting, Storage, Updates, About), persistence across restarts, and German/Japanese texts.
# Needs AHL_SETTINGS_APK.  usage: settingsvals.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
WORLD_OUTPUT=2400x1800; . $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"   # (KWin places the window where its first size had it: all of it on the output)
P=io.github.jimbambuli.ahl.settings; S=${AHL_SETTINGS_APK:-}; H0=io.github.jimbambuli.ahl.hello PF=io.github.jimbambuli.ahl.perftest
rm -f $O/steps.txt $O/shot-*.png $O/texts-*.txt
if [ ! -f "$S" ]; then echo "FAIL AHL Settings' APK (AHL_SETTINGS_APK) missing" >> $O/summary.txt; ok=1; world_end; fi
PAGES="apps location input devices display privacy google desktop performance troubleshooting storage updates about"
. $(dirname $(readlink -f $0))/settingsdrive.sh
note() { echo "$*" >> $O/steps.txt; }
cfg() { timeout 60 $T/own/bin/ahl sandbox am config get $1 2> /dev/null | sed -n "s/^$2=//p"; }   # PACKAGE KEY: AppConfig's value
loc() { timeout 60 $T/own/bin/ahl sandbox am config location get 2> /dev/null | sed -n "s/^$1=//p"; }   # KEY: the place's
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
timeout 60 $T/own/bin/ahl sandbox am config location put latitude 55.676 longitude 12.5683 accuracy 1000 altitude 1 >> $O/drive.txt 2>&1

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
clearfield() { key 123; for i in $(seq 20); do key 67; done; }   # the focused field emptied (to its end, then backspace)
details() { open_page apps; taprow search; clearfield; text $1; sleep 1.5; taprow label && waitview shown_app 10; sleep 1.5; }   # QUERY: the details of the app found
details hello; texts; cp $O/texts.txt $O/texts-app.txt; shot app
swtok() { texts; awk -v t="$1" 'f && $2 ~ /Switch$/ {print $3; exit} {x = $0; sub(/^[^ ]+ [^ ]+ (\[[^]]*\] )?/, "", x)} x == t {f = 1}' $O/texts.txt; }   # TITLE: its switch's [x] [o] [x-] [o-]
fact() { awk -v t="$1" 'f {sub(/^[^ ]+ [^ ]+ /, ""); print; exit} {x = $0; sub(/^[^ ]+ [^ ]+ /, "", x)} x == t {f = 1}' ${2:-$O/texts.txt}; }   # NAME [FILE]: the value under a fact's name
note "app version $(fact Version $O/texts-app.txt)|target $(fact 'Target SDK' $O/texts-app.txt)|arch $(fact Architecture $O/texts-app.txt)|status $(fact Status $O/texts-app.txt)|last $(fact 'Last started' $O/texts-app.txt)"
taprow app_start
for i in $(seq 50); do [ "$(top)" = $H0 ] && break; sleep 0.2; done; note "start: $(top)"
start back $P/.MainActivity; sleep 2; waitview shown_app 5 || details hello; sleep 1; texts; note "after start status $(fact Status)|last $(fact 'Last started')"
setting() {   # NAME TAP-KIND LABEL PACKAGE KEY ON-VALUE: the choice, AppConfig's value, then back
  local r; $2 "$3"; awaitv "cfg $4 $5" "$6" 20 && r=set || r="not set ($(cfg $4 $5))"; note "$1 $r"
}
sh activity force-stop $H0 >> $O/drive.txt 2>&1; sleep 1   # (its window lies beside AHL Settings' where the desktop had put that; the desktop moved it later, over the switches)
setting bar radio 'With back button' $H0 bar back
logical() { timeout 60 $T/own/bin/ahl sandbox am config get $H0 2> /dev/null | sed -n 's/^ *start=//p'; }   # the next window's size as AHL Settings shows it
taprow window_width_field && clearfield && text 700 && key 66; for i in $(seq 100); do case $(logical) in *700,*) note "window set"; break;; esac; sleep 0.2; done
note "window size $(logical) kept as $(cfg $H0 size)"
taprow window_width_field && clearfield && text 99999 && key 66; sleep 2; note "window beyond $(logical) most $(timeout 60 $T/own/bin/ahl sandbox am config get $H0 2> /dev/null | sed -n 's/^ *most=//p')"
taprow window_width_field && clearfield && text 55; timeout 60 $T/own/bin/ahl sandbox am config put $H0 size 650x490 >> $O/drive.txt 2>&1; sleep 1; texts; note "window typing $(txt window_width_field)"   # (a change meanwhile leaves what is being typed)
taprow window_width_field && clearfield && text 700 && key 66; sleep 2
timeout 60 $T/own/bin/ahl sandbox am config put $H0 size 640x480 >> $O/drive.txt 2>&1; sleep 1; texts; note "window told $(txt window_width_field) $(logical)"   # (changed outside the page: shown at once)
tapratio() { texts; taprow MaterialSwitch#$(awk '/Keep the aspect ratio/ {print n; exit} $2 ~ /Switch$/ {n++}' $O/texts.txt); }   # (its switch stands before its text)
# the aspect ratio kept: the other side follows; free again: it does not
tapratio; sleep 0.5; taprow window_width_field && clearfield && text 800 && key 66; sleep 2; note "window ratio $(logical)"
tapratio; sleep 0.5; taprow window_width_field && clearfield && text 700 && key 66; sleep 2; note "window free $(logical)"
# the desktop resizes the app's window and closes it: its size is the next start's, and the open page shows it
hdrive() { python3 -I $B/appdrive.py $O $L $O $T/own/bin/fakein $H0 "$@" >> $O/drive.txt 2>&1; }
ng=$(grep -c 'hwc3-wayland: -> broker: gone ' $L)
start sized $H0/.Main; sleep 2; hdrive resize:560,420; sleep 3; hdrive close:; waitfor 'hwc3-wayland: -> broker: gone ' 10 $((ng + 1)); sleep 2
texts; note "window closed $(txt window_width_field) $(txt window_height_field) $(logical) kept as $(cfg $H0 size)"
start sizedagain $H0/.Main; sleep 3; hdrive geo:; note "window reopened $(awk '/^GEO / {print $(NF-4) "x" $(NF-3)}' $O/drive.txt | tail -1)"
sh activity force-stop $H0 >> $O/drive.txt 2>&1; sleep 1
setting fullscreen tapswitch 'Start in fullscreen' $H0 fullscreen 1
setting remember tapswitch 'Remember the size' $H0 remember off
sleep 2; note "fullscreen without remembering $(swtok 'Start in fullscreen') $(cfg $H0 fullscreen)"   # (they stay)
setting place tapswitch 'Remember the place' $H0 place off
setting mouse tapswitch 'Mouse as touch' $H0 mouse 1
setting gestures tapswitch 'Mouse shortcuts as touch gestures' $H0 gestures 0
tapswitch 'Debug app'; awaitv "gset debug_app" $H0 20; note "debug app $(gset debug_app)"
sleep 1; shot app-set
# AHL Settings anew: the choices are shown as they were made
window again 1200x1300; details hello; texts; cp $O/texts.txt $O/texts-app-again.txt
note "again: bar $(radioon 'With back button') fullscreen $(switch 'Start in fullscreen') remember $(switch 'Remember the size') place $(switch 'Remember the place') mouse $(switch 'Mouse as touch') gestures $(switch 'Mouse shortcuts as touch gestures') debug $(switch 'Debug app')"
setting bar-default radio 'As for all apps' $H0 bar null
setting remember-on tapswitch 'Remember the size' $H0 remember null
sleep 2; note "fullscreen remembering $(swtok 'Start in fullscreen')"
setting fullscreen-off tapswitch 'Start in fullscreen' $H0 fullscreen null
setting place-on tapswitch 'Remember the place' $H0 place null
setting mouse-off tapswitch 'Mouse as touch' $H0 mouse 0
setting gestures-on tapswitch 'Mouse shortcuts as touch gestures' $H0 gestures null
tapswitch 'Debug app'; awaitv "gset debug_app" null 20; note "debug app off $(gset debug_app)"
# Uninstall: Android's question, OK: the app is gone, its details close
details aurora; n=$(grep -ac 'ActivityTaskManager: Displayed ' $L)
taprow uninstall; for i in $(seq 50); do views . | grep -q 'com.android.packageinstaller' && break; sleep 0.2; done; sleep 1; shot uninstall
note "uninstall asks: $(views . | grep -c 'com.android.packageinstaller')"
tap id/button1 com.android.packageinstaller; for i in $(seq 50); do sh package list packages com.aurora.store | grep -q . || break; sleep 0.3; done
note "uninstalled: $(sh package list packages com.aurora.store | grep -c .)"; waitview shown_apps 10 && note "details closed"

# --- the page Input and gestures
page input in-; tapswitch Hello; awaitv "cfg $H0 gestures" 0 20 && note "input gestures off"; tapswitch Hello; awaitv "cfg $H0 gestures" null 20 && note "input gestures on"
taprow back_swipe; awaitv "cfg $P backswipe" 1 20 && note "back swipe on"; taprow back_swipe; awaitv "cfg $P backswipe" null 20 && note "back swipe off"
taprow back_key && waitany button1 10 && { key 139; sleep 0.5; shot back-key; tap id/button1; }
awaitv "cfg $P backkey" F9 20 && note "back key F9"; sleep 1; note "back key shown $(txt back_key | tr '\n' '|')"
taprow back_key && waitany button3 10 && tap id/button3; awaitv "cfg $P backkey" null 20 && note "back key removed"

# --- the page Display: the bar of all apps
page display di-; radio 'With back button'; awaitv "cfg $P bar" back 20 && note "bar all back"
radio 'From the system'; awaitv "cfg $P bar" system 20 && note "bar all system"

# --- Devices: All features
page devices de-; taprow all_features && waitany button1 10 && { shot features; tap id/button1; gone button1 && note "all features shown"; }

# --- Privacy: the list of certificate logs off and on: its service's receiver for the daily alarm (what is asked of the network: ctlist.sh)
ctjob() { dumpsys activity broadcasts 2> /dev/null | grep -q 'Action: "android.intent.action.UPDATE_CT_LOGS"' && echo there || echo gone; }
page privacy pr-; note "ct at first $(cfg $P ctlist) $(ctjob)"
taprow certificate_list; awaitv "cfg $P ctlist" off 20; awaitv ctjob gone 10; note "ct off $(cfg $P ctlist) $(ctjob)"; shot privacy
taprow certificate_list; awaitv "cfg $P ctlist" null 20; awaitv ctjob there 10; note "ct on $(cfg $P ctlist) $(ctjob)"

# --- Google services: the question to set up microG, Not now
page google go-; taprow microg_setup && waitany button2 10 && { shot microg; tap id/button2; gone button2 && note "microg not now"; }

# --- Desktop integration: a folder, the background
page desktop dk-; note "downloads before $(txt folder_downloads | tr '\n' '|')"
taprow folder_downloads; awaitv "cfg $P downloads" off 20 && note "downloads off"; sleep 1; note "downloads after $(txt folder_downloads | tr '\n' '|')"
taprow folder_downloads; awaitv "cfg $P downloads" null 20 && note "downloads on"
note "documents $(txt folder_documents | tr '\n' '|')"
note "background at first $(cfg $P background) $(txt background_value)"
slide() { local v=($(views "$P/" | python3 -I $B/viewdump.py --pick id/background_time)) l=$(xof background_time); sh input tap $(( ${v[0]} + (2 * $1 - 11) * (${v[0]} - l) * 19 / 220 )) ${v[1]} >> $O/drive.txt 2>&1; }   # 0 to 11: a tap at that one of its twelve choices
slide 6; awaitv "cfg $P background" 1800 20; sleep 1; note "background middle $(txt background_value)|$(txt background_hint)"; shot background
slide 11; awaitv "cfg $P background" always 20; sleep 1; note "background right $(txt background_value)|$(txt background_hint)"; shot background-always
slide 0; awaitv "cfg $P background" 0 20; sleep 1; note "background left $(txt background_value)|$(txt background_hint)"
boot() { echo "$(cfg $P boot) $(cfg $P background) $(txt start_boot | tr '\n' '|') $(txt background_value)"; }
note "boot at first $(boot)"; taprow start_boot; awaitv "cfg $P boot" 1 20; sleep 1; note "boot on $(boot)"; shot start-boot
slide 6; awaitv "cfg $P boot" 0 20; sleep 1; note "boot with a time $(boot)"
timeout 60 $T/own/bin/ahl sandbox am config put $P background 300 >> $O/drive.txt 2>&1
was=$(cfg $P reserve); case $was in on) other=off;; *) other=on;; esac; note "reserve at first $was"   # (by the machine's memory)
taprow reserve; awaitv "cfg $P reserve" $other 20 && note "reserve switched"; taprow reserve; awaitv "cfg $P reserve" $was 20 && note "reserve back"
was=$(cfg $P pausehidden); case $was in on) other=off;; *) other=on;; esac; note "pause hidden at first $was"   # (by the device)
taprow pause_hidden; awaitv "cfg $P pausehidden" $other 20 && note "pause hidden switched"; taprow pause_hidden; awaitv "cfg $P pausehidden" $was 20 && note "pause hidden back"
for w in SHORTCUT APPWIDGET; do note "pin $w $(dumpsys package $P 2> /dev/null | grep -c "^ *android.content.pm.action.CONFIRM_PIN_$w:")"; done

# --- Location: the modes, accuracy, altitude, removing the place, a click on the map, the search
page location lo-
radio 'Place set by hand'; awaitv "loc mode" manual 20 && note "mode manual"
radio 'Place set by hand, also as GPS position'; awaitv "loc mode" gps 20 && note "mode gps"
radio 'Desktop location'; awaitv "loc mode" desktop 20 && note "mode desktop"
field() { taprow $1 && sleep 0.5; sh input keyevent 123 >> $O/drive.txt 2>&1; for i in $(seq 12); do key 67; done; text "$2"; key 66; sleep 1; }   # VIEW VALUE: typed in
field location_accuracy 500; awaitv "loc accuracy" 500.0 20 && note "accuracy 500"
radio 'Place set by hand, also as GPS position'; field location_altitude 1234; awaitv "loc altitude" 1234.0 20 && note "altitude 1234"
taprow location_remove; awaitv "loc latitude" '' 20 && note "place removed"; sleep 1; note "removed mode $(loc mode)"
taprow location_map; sleep 2; v=($(views "$P/" | python3 -I $B/viewdump.py --pick id/location_map)); sh input tap $((v[0] + 120)) $((v[1] + 60)) >> $O/drive.txt 2>&1
sleep 2; note "map click $(loc latitude) $(loc longitude)"   # (beside the middle: the middle is the place before)
taprow location_query && text Copenhagen && taprow location_search; sleep 6; texts; note "search $(txt location_search_message | tr '\n' '|')"
shot location-after

# --- Performance and Troubleshooting with perftest running
start perf $PF/.Main; sleep 2; window perf 1200x1300; open_page performance && sleep 1 && taprow perf_details; sleep 7; page performance pf-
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
timeout 60 $T/own/bin/ahl sandbox am config put $H0 bar back >> $O/drive.txt 2>&1
cp $H/broker/system/app-config $O/app-config-before.txt 2> /dev/null
WKEEP=1 world_stop; cp $L $O/logcat-first.txt; printf '%s window phone\n%s window tablet-port\n%s window desktop\n' $PF $H0 com.example.none >> $H/broker/system/app-config   # an older version's choice of a screen
world_pipewire; testbus; world_start "${SB_ARGS[@]}"
note "old screens $(cfg $PF size) $(cfg $H0 size) $(cfg $PF window)|"; cp $H/broker/system/app-config $O/app-config-after.txt
note "after restart bar $(cfg $H0 bar) remember $(cfg $H0 remember) gestures $(cfg $H0 gestures)"
window anew 1200x1300; details hello; texts; note "anew: bar $(radioon 'With back button') remember $(switch 'Remember the size')"

# --- German and Japanese: the world anew in the desktop's language
for lg in de_DE ja_JP; do
  WKEEP=1 world_stop; world_pipewire; testbus; LANG=$lg.UTF-8 LC_ALL=$lg.UTF-8 world_start "${SB_ARGS[@]}"
  window $lg 1200x1300; for p in $PAGES; do page $p $lg-; done
done
# languages with regional texts of their own (values-LANG-rREGION): the page Display
for lg in de_CH de_AT pt_BR; do
  WKEEP=1 world_stop; world_pipewire; testbus; LANG=$lg.UTF-8 LC_ALL=$lg.UTF-8 world_start "${SB_ARGS[@]}"
  window $lg 1200x1300; page display $lg-
done

applog $P | grep -a -A3 'FATAL EXCEPTION' > $O/fatal.txt
dumpsys package $P 2> /dev/null | grep -m1 -o 'versionName=.*' | cut -d= -f2 > $O/settings-version.txt
world_stop

st() { grep -qxF -- "$1" $O/steps.txt; }   # LINE: noted
fv() { grep -vE '^(page_[a-z]+|list_pane|head_version|page_title) ' $O/texts-$2.txt > $O/fv.txt; fact "$1" $O/fv.txt; }   # NAME PAGE: a fact's value on a page (not the list of pages)
stperf() { fact Perftest $O/texts-st-storage.txt | sed 's/App //; s/Data //; s/Cache //'; }   # Perftest's row on the page Storage as Performance writes it
SV=$(cat $O/settings-version.txt); RT=$(prop ro.ahl.build.runtime); RT=${RT:-unknown}
AV=$(cat $T/data/version); chk "the head: AHL's version ($AV)" "grep -qxF 'head_version MaterialTextView Version $AV' $O/texts-head.txt"
chk "Apps: the search finds by name, emptied it lists all again" "st 'search hello: Hello,' && st 'search none: AHL Settings,Hello,Not Aurora Store,Perftest,'"
chk "Apps: sorted by size (the largest first), then by name" "grep '^sort size: ' $O/steps.txt | sed 's/AHL Settings,//' | grep -qx 'sort size: Hello,Perftest,Not Aurora Store,' && st 'sort name: AHL Settings,Hello,Not Aurora Store,Perftest,'"
chk "Apps: «Install APK» opens Android's file picker (DocumentsUI)" "st 'install apk: com.android.documentsui'"
chk "Apps: «Get apps (Aurora Store)» asks first, «Not now» sets nothing up" "st 'get apps asks' && st 'get apps not now'"
VN=$(sed -n 's/^ *versionName=//p' $O/pkg-hello.txt | head -1); VC=$(grep -o 'versionCode=[0-9]*' $O/pkg-hello.txt | head -1 | cut -d= -f2); TS=$(grep -o 'targetSdk=[0-9]*' $O/pkg-hello.txt | head -1 | cut -d= -f2)
chk "an app's details: version ($VN ($VC)) and target SDK ($TS) as the package manager has them, never started yet: stopped" "st 'app version $VN ($VC)|target $TS|arch x86_64|status Enabled, stopped (not started since installation or force stop)|last never'"
chk "... «Start» starts it; then its status is no more «stopped» and it has a last start" "st 'start: $H0' && grep -q '^after start status Enabled|last [A-Z][a-z]* [0-9]' $O/steps.txt"
for k in bar window fullscreen remember place mouse gestures; do chk "... its setting $k: chosen, it is the app's in AppConfig" "st '$k set'"; done
chk "... the debug app: Android's setting debug_app is the app" "st 'debug app $H0'"
chk "... «Remember the size» off: the size and fullscreen stay as they are set" "st 'fullscreen without remembering [x] 1' && st 'fullscreen remembering [x]'"
WM=$(sed -n 's/^window beyond \[*\([0-9]*\),.*most \[*\([0-9]*\),.*/\1 \2/p' $O/steps.txt)
chk "... a width beyond the desktop's area is the area's ($WM)" "[ -n '$WM' ] && [ '${WM% *}' = '${WM#* }' ]"
chk "... a size changed meanwhile does not replace the number being typed ($(grep '^window typing' $O/steps.txt))" "st 'window typing 55'"
TW=$(sed -n 's/^window told \([0-9]*\) \[*\([0-9]*\),.*/\1 \2/p' $O/steps.txt)
chk "... a size changed outside the open page is shown at once ($TW)" "[ -n '$TW' ] && [ '${TW% *}' = '${TW#* }' ]"
chk "... «Keep the aspect ratio»: a new width takes the height along (640x480 to 800x600), without it the height stays ($(grep -E '^window (ratio|free)' $O/steps.txt | tr '\n' ' '))" "grep -qE '^window ratio \\[?800, ?600' $O/steps.txt && grep -qE '^window free \\[?700, ?600' $O/steps.txt"
chk "... the desktop resizes the app's window and closes it: that is the next start's size, shown on the open page ($(grep '^window closed' $O/steps.txt)), and the next window has it ($(grep '^window reopened' $O/steps.txt))" \
  "grep -qE '^window closed 560 [0-9]+ \\[?560,' $O/steps.txt && st 'window reopened 560x420'"
chk "... the choices shown again after AHL Settings starts anew" "st 'again: bar on fullscreen on remember off place off mouse on gestures off debug on'"
for k in bar-default remember-on fullscreen-off place-on mouse-off gestures-on; do chk "... back: $k" "st '$k set'"; done
chk "an older version's choice of a phone's or tablet's screen (key window) is the window's size now ($(grep '^old screens' $O/steps.txt)), the key is gone" "st 'old screens 412x732 800x1280 |' && ! grep -q ' window ' $O/app-config-after.txt"
chk "... the debug app off: debug_app none" "st 'debug app off null'"
chk "... «Uninstall…» asks in Android's dialog (PackageInstaller), OK: the app is gone, its details close" "grep -q '^uninstall asks: [1-9]' $O/steps.txt && st 'uninstalled: 0' && st 'details closed'"
chk "Input: an app's mouse shortcuts off and on (AppConfig gestures)" "st 'input gestures off' && st 'input gestures on'"
chk "Input: Back with a swipe on and off (the starter's backswipe)" "st 'back swipe on' && st 'back swipe off'"
chk "Input: Back's shortcut: a key pressed in the question is the shortcut, shown on the row; Remove: none" "st 'back key F9' && st 'back key shown Keyboard shortcut for Back|F9|' && st 'back key removed'"
chk "Display: the dark theme as the world has it ($(head -c 40 $O/night.txt))" "grep -q 'Night mode: no' $O/night.txt && [ \"\$(fv 'Dark theme' display)\" = Light ]"
DPI=$(sed -n 's/^Override density: //p; s/^Physical density: //p' $O/density.txt | tail -1)   # (none but the physical one at the desktop's scale 1)
chk "Display: the density as the world has it ($DPI)" "[ -n '$DPI' ] && fv 'Text and display size' display | grep -q '^$DPI dpi, from the desktop'"
chk "Display: the language and region (C.UTF-8: English, United States)" "grep -q '^language_region TextView From the desktop (English, United States)' $O/texts-display.txt"
chk "Display: the window bar of all apps (the starter's bar)" "st 'bar all back' && st 'bar all system'"
wifi=; ! grep -q 'Wifi is enabled' $O/wifi.txt || wifi=On; ! grep -q 'Wifi is disabled' $O/wifi.txt || wifi=Off   # (off on a computer without one)
chk "Devices: Wi-Fi, the connection and Bluetooth as the world has them" "[ \"\$(fv Wi‑Fi devices)\" = $wifi ] && grep -q 'ni{ETHERNET CONNECTED' $O/connectivity.txt && [ \"\$(fv Connection devices)\" = \"Ethernet (the desktop's connection)\" ] && grep -qE '^ +State: +OFF$' $O/bluetooth.txt && grep -qx 'shown_devices TextView Off (no adapter, or switched off)' $O/texts-devices.txt"
NC=$(sed -n 's/^Number of camera devices: //p' $O/camera.txt)
chk "Devices: the cameras as the camera service has them ($NC)" "[ \$(fv Cameras devices | grep -o 'Camera [0-9]*: ' | wc -l) = '$NC' ]"
chk "Devices: the audio inputs are the desktop's, none of Android's own (remote submix: the model's name)" "fv 'Audio inputs' devices | grep -qx 'Audio input of the desktop'"
for f in wifi bluetooth bluetooth_le camera.any camera camera.front microphone location location.network location.gps touchscreen faketouch telephony nfc usb.host type.pc; do
  e=No; grep -qE "^feature:android.(hardware|software).$f\$" $O/features.txt && e=Yes
  chk "Devices: the feature $f ($e) as the package manager has it" "[ \"\$(fv $f devices)\" = $e ]"; done
chk "Devices: «All features» shows them" "st 'all features shown'"
chk "Privacy: the location's answer (not asked: no desktop's location service in the test), autostart (none), screen lock (not set)" "[ \"\$(fv Location privacy)\" = 'Not asked yet' ] && [ \"\$(fv 'Start with the desktop session' privacy)\" = No ] && grep -qx 'screen_lock_state TextView Not set yet' $O/texts-privacy.txt"
chk "Privacy: the switch for the list of certificate logs: on at first, off, on again, at once" "st 'ct at first null there' && st 'ct off off gone' && st 'ct on null there'"
chk "Google services: microG not installed (none in the world), «Set up microG…» asks, «Not now»" "[ \"\$(fv 'microG Services' google)\" = 'Not installed' ] && [ \"\$(fv 'microG Companion' google)\" = 'Not installed' ] && st 'microg not now'"
chk "Desktop: Downloads off and on (the starter's downloads), the row tells the change from Android's next start" "st 'downloads off' && st 'downloads on' && grep -q '^downloads after .*From the next start of Android: Android.s own folder' $O/steps.txt"
chk "Desktop: Documents: the desktop has none (the test sets no XDG_DOCUMENTS_DIR)" "grep -q '^documents Documents|Now Android.s own folder.nThe desktop has no such folder.' $O/steps.txt"
chk "Desktop: how long AHL goes on without an open app: 5 minutes, then the slider's middle, right and left, and what it says" \
  "st 'background at first 300 5 minutes' && grep -q '^background middle 30 minutes|.*After that, no messages' $O/steps.txt && grep -q '^background right Always|AHL keeps running' $O/steps.txt && grep -qE '^background left 0 seconds\|.+' $O/steps.txt"
chk "Desktop: «Start AHL when you log in» is off at first, switched on it sets «Always», a shorter time switches it off" \
  "grep -qE '^boot at first 0 0 .* 0 seconds' $O/steps.txt && grep -qE '^boot on 1 always .* Always' $O/steps.txt && grep -qE '^boot with a time 0 1800 .* 30 minutes' $O/steps.txt"
chk "a sandbox kept ready for the next app: switched and back, whatever the machine's memory chose" \
  "grep -qE '^reserve at first (on|off)$' $O/steps.txt && grep -q '^reserve switched' $O/steps.txt && grep -q '^reserve back' $O/steps.txt"
chk "Desktop integration: the switch \"Pause hidden apps\" (at first $(sed -n 's/^pause hidden at first //p' $O/steps.txt), as the device has it) is the broker's setting" \
  "grep -qE '^pause hidden at first (on|off)$' $O/steps.txt && grep -q '^pause hidden switched' $O/steps.txt && grep -q '^pause hidden back' $O/steps.txt"
chk "it confirms pinned shortcuts, not widgets" "st 'pin SHORTCUT 1' && st 'pin APPWIDGET 0'"
chk "Desktop: the menu entries need the desktop's portal (none in the test: the page says so)" "grep -q \"The desktop's application menu is not reachable\" $O/texts-desktop.txt"
chk "Location: the three modes (the place's mode)" "st 'mode manual' && st 'mode gps' && st 'mode desktop'"
chk "Location: accuracy and altitude typed in (the place's)" "st 'accuracy 500' && st 'altitude 1234'"
chk "Location: «Remove place»: none, the mode the desktop's" "st 'place removed' && st 'removed mode desktop'"
chk "Location: a click on the map sets the place there" "grep -qE '^map click -?[0-9]+\.[0-9]+ -?[0-9]+\.[0-9]+\$' $O/steps.txt && ! grep -q '^map click 55.67599' $O/steps.txt"
chk "Location: the search without a network says so" "st 'search Search failed: no connection to the server.|'"
chk "Performance: perftest's values in their form (frames, memory, processor, start, window)" "fv 'Frames per second (now, average, 1 % low)' pf-performance | grep -qE '^[0-9]+ · [0-9.]+ · [0-9.]+\$' && fv 'Memory (PSS)' pf-performance | grep -qF ' (processes: ' && grep -qE '^value_cpu .*% of a core' $O/texts-pf-performance.txt && fv 'Cold start (to the first frame)' pf-performance | grep -qE '^[0-9.]+ ms\$' && fv 'Window, scale, refresh rate' pf-performance | grep -qE '^[0-9]+ × [0-9]+ px · [0-9.]+× · [0-9.]+ Hz\$'"
chk "Performance: the app's storage as the page Storage has it ($(fv 'Storage (app, data, cache)' pf-performance); $(stperf))" "[ \"\$(fv 'Storage (app, data, cache)' pf-performance)\" = \"\$(stperf)\" ]"
chk "Troubleshooting: AHL's runtime ($RT) and Android's version as the tree's build has them" "[ \"\$(fv Runtime tr-troubleshooting)\" = '$RT' ] && fv AOSP tr-troubleshooting | grep -q \"^Android $(prop ro.build.version.release) (API $(prop ro.build.version.sdk)), \""
chk "Troubleshooting: the HALs as the system lists them (audio, camera), the sound's modules (default)" "fv 'Active HALs' tr-troubleshooting | grep -q 'android.hardware.audio.core.IModule.*android.hardware.camera.provider.ICameraProvider' && fv 'Graphics and sound' tr-troubleshooting | grep -q 'Sound: default'"
NF=$(grep -c '^feature:android' $O/features.txt)
chk "Troubleshooting: the features ($NF) as the package manager has them" "fv Features tr-troubleshooting | grep -q '^$NF: '"
chk "Troubleshooting: the log's filter (perftest): only lines with it" "grep -qE '^log filtered [1-9][0-9]* lines, 0 without\$' $O/steps.txt"
chk "Troubleshooting: the error report of AHL saved through the desktop's file dialog (the world without an app)" "[ -n '$Z' ] && grep -q '\"target\": \"ahl\"' $O/report/*/manifest.json"
chk "Storage: free space as df of the world's data, its folder, the apps' sum" "[ \"\$(fv 'Where AHL keeps the data' st-storage)\" = '$WH' ] && fv 'Free space on the disk' st-storage | grep -qE '^[0-9.]+ [kMGT]B free of [0-9.]+ [kMGT]B\$'"
chk "Updates: AHL's version ($AV), no commit; Troubleshooting: AHL Settings' version ($SV), the runtime ($RT), ART as the tree's build" "[ \"\$(fv AHL up-updates)\" = '$AV' ] && ! grep -qF '$RT' $O/texts-up-updates.txt && ! grep -qF '$SV (' $O/texts-up-updates.txt && fv 'AHL Settings' tr-troubleshooting | grep -qF '$SV (' && [ \"\$(fv Runtime tr-troubleshooting)\" = '$RT' ] && fv ART tr-troubleshooting | grep -q \"^$(prop ro.ahl.build.art)\\$\""
DG=$(prop ro.ahl.build.digitalis); chk "Troubleshooting: Digitalis, the arm64 translator, as the tree's build ($DG)" "echo '$DG' | grep -qxE '[0-9a-f]{12}|none' && fv Digitalis tr-troubleshooting | grep -qF '$DG'"
chk "the world anew on its data: the settings stay (AppConfig, the details show them)" "st 'after restart bar back remember null gestures null' && st 'anew: bar on remember on'"
for lg in de_DE:Anzeige:Geräte:Datenschutz ja_JP:ディスプレイ:デバイス:プライバシー; do IFS=: read l a b c <<< "$lg"
  chk "the pages in the desktop's language $l (the page names: $a, $b, $c)" "grep -qx 'page_display TextView $a' $O/texts-$l-display.txt && grep -qx 'page_devices TextView $b' $O/texts-$l-display.txt && grep -qx 'page_privacy TextView $c' $O/texts-$l-display.txt"; done
for l in "de_DE Text- und Anzeigegröße" "de_CH Text- und Anzeigegrösse" "de_AT Text- und Anzeigegröße" "pt_BR Tamanho do texto e da tela"; do
  chk "the page Display in the language as its region has it: $l" "grep -qF '${l#* }' $O/texts-${l%% *}-display.txt"; done
chk "a screenshot of each page in English, German and Japanese" "[ \$(ls $O/shot-*.png | wc -l) -ge 39 ]"
chk "AHL Settings did not crash" "[ ! -s $O/fatal.txt ]"
world_end

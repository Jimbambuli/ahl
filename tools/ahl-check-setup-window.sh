#!/bin/bash
# AHL check: a setup and a question belong to AHL Settings, not to its window. In a world of the runtime's tests/smoke/world.sh: microG's setup goes on and
# ends while no window is there, an error meanwhile waits for the next window and ends nothing, a question and the app that waits for microG outlast a new
# theme. Never the network: the source is 127.0.0.1 (ahl-check-first-steps-source.py), the app a test build (ahl-check-first-steps-build.sh).
# env: AHL_SETTINGS_APK (the test build), AURORA AURORA_VERSION GMS GMS_CODE VENDING VENDING_CODE (APKs and what they are), SRC_PORT (the source's port)
# usage: ahl-check-setup-window.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
HERE=$(dirname $(readlink -f $0))
. $1/broker/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.settings GP=com.google.android.gms VP=com.android.vending A=io.github.jimbambuli.ahl.gmstest S=${AHL_SETTINGS_APK:?}
. $B/settingsdrive.sh
rm -f $O/steps.txt $O/shot-*.png $O/break
there() { sh package list packages $1 | grep -qx "package:$1"; }
ended() { [ $(grep -acE 'AhlSettings: setup microG: (done|failed)' $L) -ge $1 ]; }   # N: so many setups of microG ended
shut() { local i; for i in 1 2 3 4 5; do [ "$(top)" = $P ] && views "$P/" | grep -q ' id/panes ' || break; key 4; sleep 1.5; done; ! views "$P/" | grep -q ' id/panes '; }
crashes() { grep -a -A3 'FATAL EXCEPTION' $L | grep -c "Process: $P"; }
night() { sh uimode night $1 >> $O/drive.txt 2>&1; sleep 4; }
remove() { for p in $GP $VP $A; do sh package uninstall $p >> $O/drive.txt 2>&1; done; }
offer() { timeout 60 bash $B/box.sh am start $P file:///$1 < $B/$1 >> $O/drive.txt 2>&1; waitany alertTitle 20; }   # an APK of the tree opened from the desktop
world_pipewire; testbus
WORLD_MAX_S=900 world_start --ro-bind $(readlink -f $S) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0
python3 -I $HERE/ahl-check-first-steps-source.py ${SRC_PORT:-18204} $O ${AURORA:?} ${AURORA_VERSION:?} ${GMS:?} ${GMS_CODE:?} ${VENDING:?} ${VENDING_CODE:?} > $O/source.txt 2>&1 & SP=$!
await 20 curl -sfo /dev/null http://127.0.0.1:${SRC_PORT:-18204}/index.json; kill -0 $SP || { echo "FAIL the source did not start ($O/source.txt)" | tee -a $O/summary.txt; world_stop; exit 1; }
echo 10 > $O/seconds
window one 1200x900; waitview shown_first_steps 20

taprow first_microg_button; sleep 4
chk "the window closed during the download" "shut && ! there $GP"
chk "microG's two packages are installed without a window" "await 60 there $GP && there $VP"
chk "the setup ended" "await 10 ended 1"
start two $P/.MainActivity; waitview shown_apps 20; open_page about; taprow about_first_steps; waitview shown_first_steps 10; texts
chk "another setup can start" "grep -E '^first_aurora_button ' $O/texts.txt; dumpsys activity top | grep -E 'V.E[^ ]* .*first_aurora_button'"

remove; touch $O/break; echo 24 > $O/seconds; sleep 2; taprow first_microg_button; sleep 2; chk "the window closed again" "shut && ! ended 2"
chk "a download that breaks off without a window ends the setup" "await 60 ended 2"; sleep 2
chk "... and not AHL Settings" "[ $(crashes) = 0 ]"
start three $P/.MainActivity; chk "... the next window tells it" "waitany alertTitle 10"; shot told; tap id/button1 >> $O/drive.txt 2>&1; sleep 1
rm $O/break; echo 6 > $O/seconds

chk "an APK opened from the desktop is asked about" "offer hello.apk"
night yes; chk "the question outlasts a new theme" "waitany alertTitle 10"; shot asked
tap id/button1 >> $O/drive.txt 2>&1; chk "... and its answer counts" "await 30 there io.github.jimbambuli.ahl.hello"; waitany alertTitle 10; tap id/button2 >> $O/drive.txt 2>&1; night no

offer gmstest.apk; tap id/button1 >> $O/drive.txt 2>&1; sleep 2; chk "an app that uses Google services: microG is offered first" "waitany alertTitle 10"
tap id/button1 >> $O/drive.txt 2>&1; sleep 3; night yes
chk "microG and then the app that waited are installed over a new theme" "await 90 there $A && there $GP"; night no
cache() { sh package list packages > /dev/null; ls $(readlink -f $H/apps/$P/ce)/cache 2> /dev/null; }
taken=$(for p in $GP $VP; do sh package uninstall $p; done 2>&1); open_page google; taprow microg_setup; waitany button1 10; tap id/button1 >> $O/drive.txt 2>&1
chk "a download lies in the cache" "await 20 eval 'cache | grep -q ^setup-'"; sh activity force-stop $P; sleep 1
chk "... and still after its process was ended" "cache | grep -q ^setup-"
start four $P/.MainActivity; chk "... the next one removes it" "await 20 eval '! cache | grep -q ^setup-'"
timeout 200 bash $B/box.sh am setup microg > $O/asked.txt 2>&1 & C=$!; await 20 eval 'cache | grep -q ^setup-'; echo > $WL/$P.log   # its log begins anew meanwhile
wait $C; chk "the command line is told the outcome, whatever becomes of the log" "[ $? = 0 ] && tail -1 $O/asked.txt | grep -qx 'setup microG: done' && there $GP"
sleep 2; cp $L $O/logcat-end.txt; cache > $O/cache.txt
chk "nothing is left in the cache" "! grep -qE '^(setup|install)-' $O/cache.txt"
chk "no crash of AHL Settings" "[ $(crashes) = 0 ]"
kill $SP; wait $SP 2> /dev/null
world_stop
world_end

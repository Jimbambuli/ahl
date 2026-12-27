#!/bin/bash
# AHL check of microG's update with the real source, once (needs the network: microg.org): a world with microG as installed before (older
# version codes), a setting changed, an app that uses Play Services; then «Check for microG updates», the update and what stays.
# env: AHL_SETTINGS_APK (the release build), MG (the directory with the older microG APKs), SHOTS (a directory for the pictures)
# usage: ahl-check-microg-update-real.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $1/broker/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.settings VEN=com.android.vending GMS=com.google.android.gms GT=io.github.jimbambuli.ahl.gmstest S=${AHL_SETTINGS_APK:?}
. $B/settingsdrive.sh
rm -f $O/steps.txt $O/shot-*.png; SHOTS=${SHOTS:-$O}; mkdir -p $SHOTS; copy() { cp $O/shot-$1.png $SHOTS/$1.png 2> /dev/null; }
SB_ARGS=(--ro-bind $(readlink -f $S) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0)
# the machine's network for the world (a fake NetworkManager: the desktop's network state), else the world has no DNS
python3 -I $T/broker/nmfake.py $O/nm.ctl host > $O/nmfake.log 2>&1 & NM=$!
for i in $(seq 50); do grep -q '^bus ' $O/nmfake.log && break; sleep 0.1; done
export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^bus //p' $O/nmfake.log)
world_pipewire; testbus; WH=$(mktemp -d /tmp/ahl-world.XXXXXX)
WORLD_MAX_S=1200 world_start "${SB_ARGS[@]}"
code() { sh package dump $1 2> /dev/null | sed -n 's/^ *versionCode=\([0-9]*\).*/\1/p' | head -1; }
gv() { sh window dump-visible-window-views > $O/v.zip 2>/dev/null; python3 -I $B/viewdump.py $O/v.zip "${1:-$GMS/}"; }
sw() { sh window dump-visible-window-views > $O/v.zip 2>/dev/null; python3 -I $B/viewdump.py --prop checked $O/v.zip "$GMS/" | awk '$2 ~ /MaterialSwitch/ {print $4}'; }
gt() { applog $GT | sed -n 's/^.* GT /GT /p'; }
gtrun() {   # FILE: the app anew; the lines of its run (after the previous run's "GT done microg"), waited for its end
  local n=$(gt | grep -c 'GT done microg'); sh activity force-stop $GT >> $O/drive.txt 2>&1
  sh activity start-activity -W -n $GT/.Main > $O/start-gt.txt 2>&1
  for i in $(seq 300); do [ $(gt | grep -c 'GT done microg') -gt $n ] && break; sleep 0.2; done
  gt | awk -v n=$n '/GT done microg/ {d++; if (d > n) {print; exit}} d >= n' > $1; }
# a window drawn: the picture only after a first frame of a fresh window
shotw() { sleep 6; shot $1; copy $1; }
install_apks $MG/com.android.vending-84022636.apk $MG/com.google.android.gms-252432036.apk $B/gmstest.apk
for m in ACCESS_COARSE_LOCATION ACCESS_FINE_LOCATION; do sh package grant $GT android.permission.$m >> $O/drive.txt 2>&1; done
echo "before: gms $(code $GMS) vending $(code $VEN)" >> $O/steps.txt
chk "microG 252432036 and 84022636 installed" "[ \"\$(code $GMS)\" = 252432036 ] && [ \"\$(code $VEN)\" = 84022636 ]"
gtrun $O/gt-before.txt
chk "an app with Play Services runs against microG before the update" "grep -q '^GT package $GMS version 252432036 .*spoofing GRANTED' $O/gt-before.txt && grep -q '^GT register answer ' $O/gt-before.txt && ! grep -q 'register answer none' $O/gt-before.txt"
# the settings page, its entry Play Store services (licence and purchase requests): the first switch there, answer licence requests, turned on
playstore() { sh activity start-activity -W -n $GMS/org.microg.gms.ui.MainSettingsActivity > /dev/null 2>&1; sleep 7; tap MaterialTextView#12 "$GMS/"; sleep 6; }
sh activity start-activity -W -n $GMS/org.microg.gms.ui.MainSettingsActivity > /dev/null 2>&1; shotw microg-settings
playstore; S0=$(sw | tr '\n' ' '); shotw microg-playstore-services; gv > $O/views-playstore.txt 2>&1; cp $O/v.zip $O/v-ps.zip
tap MaterialSwitch#1 "$GMS/"; sleep 3; S1=$(sw | tr '\n' ' '); echo "Play Store services switches: $S0-> $S1" >> $O/steps.txt; shotw microg-playstore-services-set; key 4; sleep 1; key 4; sleep 1
chk "a microG setting changed (Play Store services: answer licence requests)" "[ -n \"$S0\" ] && [ \"$S0\" != \"$S1\" ]"
# DRY=1: only the steps before the first access to the network
[ -z "$DRY" ] || { dumpsys connectivity | grep -iE "dnsAddresses|Validated|NetworkAgentInfo" | head -6 > $O/net.txt; cat $O/net.txt; cat $O/steps.txt; cat $O/summary.txt; world_stop; world_end; }
# AHL Settings: check, the real source
window wide 1200x900
open_page google; sleep 1.5; shot google-before; copy google-before
taprow microg_check; for i in $(seq 120); do seen microg_update && break; sleep 1; done; sleep 1; texts; cp $O/texts.txt $O/texts-found.txt; shot google-found; copy google-found
chk "the real source lists newer versions of both packages" "seen microg_update && grep -q '(85222538)' $O/texts-found.txt && grep -q '(252432038)' $O/texts-found.txt"
taprow microg_update; waitany alertTitle 10; sleep 1; shot update-question; copy update-question
chk "AHL's question" "views . | grep -qE ' (android:)?id/alertTitle '"
tap id/button1 > /dev/null 2>&1
# Androids own question (a window of another package with a button), the order of the installations
t0=$SECONDS; : > $O/order.txt; asked=0
for i in $(seq 240); do
  v=$(code $VEN); g=$(code $GMS)
  grep -q "^vending $v" $O/order.txt || echo "vending $v at $((SECONDS - t0)) s" >> $O/order.txt
  grep -q "^gms $g" $O/order.txt || echo "gms $g at $((SECONDS - t0)) s" >> $O/order.txt
  [ "$v" = 85222538 ] && [ "$g" = 252432038 ] && break
  if views . | grep -vE "^$P/" | grep -qE ' (android:)?id/button1 '; then asked=$((asked + 1)); shot android-question-$asked; copy android-question-$asked; echo "android's question $asked: $(views . | grep -E ' (android:)?id/(alertTitle|permission_message|button1)' | cut -c1-100 | tr '\n' '|')" >> $O/steps.txt; tap id/button1 > /dev/null 2>&1; sleep 2; fi
done
sleep 5; echo "after: gms $(code $GMS) vending $(code $VEN), android asked $asked times" >> $O/steps.txt
chk "both packages updated to 252432038 and 85222538" "[ \"\$(code $GMS)\" = 252432038 ] && [ \"\$(code $VEN)\" = 85222538 ]"
chk "the companion's new version was seen before GmsCore's" "[ \"\$(grep -n '^vending 85222538' $O/order.txt | cut -d: -f1)\" -lt \"\$(grep -n '^gms 252432038' $O/order.txt | cut -d: -f1)\" ]"
sleep 3; shot google-after; copy google-after; texts; cp $O/texts.txt $O/texts-after.txt
chk "the page: the check row again, no update row" "! seen microg_update && seen microg_check"
playstore; S2=$(sw | tr '\n' ' '); echo "Play Store services switches after the update: $S2" >> $O/steps.txt; shotw microg-playstore-services-after; key 4; sleep 1; key 4; sleep 1
chk "the microG setting stayed" "[ \"$S2\" = \"$S1\" ]"
gtrun $O/gt-after.txt; cp $O/gt-after.txt $O/steps-gt-after.txt
chk "the app with Play Services runs against the new microG" "grep -q '^GT package $GMS version 252432038 .*spoofing GRANTED' $O/gt-after.txt && grep -q '^GT register answer ' $O/gt-after.txt && ! grep -q 'register answer none' $O/gt-after.txt"
grep -a -E "FATAL EXCEPTION|has died" $L | grep -E "gms|vending" | head -3 > $O/crashes.txt; chk "no crash of microG in the world's log" "[ ! -s $O/crashes.txt ]"
kill $NM 2> /dev/null; world_stop; world_end

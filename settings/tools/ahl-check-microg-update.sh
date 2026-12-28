#!/bin/bash
# AHL check of microG's update in the starter app, in a world of the runtime's tests/smoke/world.sh (as settingsvals.sh): microG's two packages
# installed, the pages Google services and Updates, the check against a local source, the question to update. Never the network: the source is
# 127.0.0.1 and the app a test build (ahl-check-microg-update-build.sh).
# env: AHL_SETTINGS_APK (the test build), MG (the directory of microG's APKs; the source lists newer versions than these), RES (the app's res
#   directory), LANGCODE (values-XX of the language, empty: English), LOCALE (that language as de_DE), SRC_PORT (the source's port), SHOTS (a directory for the pictures)
# usage: ahl-check-microg-update.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $1/broker/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.settings VEN=com.android.vending GMS=com.google.android.gms S=${AHL_SETTINGS_APK:?}
. $B/settingsdrive.sh
rm -f $O/steps.txt $O/shot-*.png
STR=${RES:?}/values${LANGCODE:+-$LANGCODE}/strings.xml
str() { sed -n "s/^.*name=.$1.>\(.*\)<.string>.*$/\1/p" $STR | head -1 | tr -d '\\'; }
SHOTS=${SHOTS:-$O}; mkdir -p $SHOTS
Z=$(printf %064d 1); PORT=${SRC_PORT:-18203}
mkdir -p $O/src
cat > $O/src/index.json <<EOF
{"packages":{"$GMS":[{"apkName":"gms.apk","hash":"$Z","hashType":"sha256","versionName":"0.3.99.1","versionCode":999999999}],
"$VEN":[{"apkName":"vending.apk","hash":"$Z","hashType":"sha256","versionName":"0.3.99.1","versionCode":999999998}]}}
EOF
python3 -I -m http.server --bind 127.0.0.1 --directory $O/src $PORT > $O/src.log 2>&1 & SP=$!
SB_ARGS=(--ro-bind $(readlink -f $S) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0)
world_pipewire; testbus
WH=$(mktemp -d /tmp/ahl-world.XXXXXX)
LANG=${LOCALE:-en_US}.UTF-8 LC_ALL=${LOCALE:-en_US}.UTF-8 WORLD_MAX_S=900 world_start "${SB_ARGS[@]}"
install_apks $MG/com.android.vending-84022636.apk $MG/com.google.android.gms-252432036.apk
chk "microG's two packages installed" "sh package list packages | grep -q $GMS && sh package list packages | grep -q $VEN"
copy() { cp $O/shot-$1.png $SHOTS/$2.png 2> /dev/null; }
T1=$(str google_check); T2=$(str google_update); T3=$(str update_microg_q)

window narrow 480x800
open_page google; sleep 1.5; texts; shot google-narrow; copy google-narrow narrow-1-google
chk "Google services: the check row, not asked yet" "grep -qF \"$T1\" $O/texts.txt && ! grep -qF \"$T2\" $O/texts.txt"
taprow microg_check; for i in $(seq 40); do seen microg_update && break; sleep 0.5; done; sleep 1; texts; shot google-narrow-found; copy google-narrow-found narrow-2-found
chk "the check found newer versions: the update row names both packages" "seen microg_update && grep -qF '0.3.99.1 (999999999)' $O/texts.txt && grep -qF '0.3.99.1 (999999998)' $O/texts.txt"
taprow microg_update; waitany alertTitle 10; sleep 1; shot google-narrow-ask; copy google-narrow-ask narrow-3-ask
chk "the question to update" "views . | grep -qE ' (android:)?id/alertTitle ' && waitany button2 2"
tap id/button2 > /dev/null 2>&1; sleep 1.5
chk "not now: both packages still installed, nothing downloading" "sh package list packages | grep -q $GMS && sh package list packages | grep -q $VEN && ! ls $H/apps/$P/ce/cache/setup-* > /dev/null 2>&1"
open_page updates; sleep 1.5; texts; shot updates-narrow; copy updates-narrow narrow-4-updates
chk "Updates page: the update row for microG" "seen microg_update && grep -qF \"$T2\" $O/texts.txt"

asked() { grep -c 'GET /index.json' $O/src.log; }
switch() { texts; grep -E '^microg_daily .*\[' $O/texts.txt; }
key 4; n=$(asked); window off 480x800; sleep 4
chk "opened again: not asked by itself (off as installed)" "[ $(asked) = $n ]"
open_page google; switch > $O/daily.txt; taprow microg_daily; sleep 1; switch >> $O/daily.txt
chk "the switch for a daily look: off, then on" "head -1 $O/daily.txt | grep -q '\[o' && tail -1 $O/daily.txt | grep -q '\[x'"; shot daily; copy daily narrow-5-daily
chk "... it does not ask at once" "[ $(asked) = $n ]"
window on 480x800; sleep 4; chk "opened again: asked once" "[ $(asked) = $((n + 1)) ]"
window soon 480x800; sleep 4; chk "opened again soon: not asked" "[ $(asked) = $((n + 1)) ]"
open_page google; chk "... what was found is still there" "waitview microg_update 5"
chk "nothing is installed by itself" "! grep -q 'GET /[a-z]*.apk' $O/src.log"

window wide 1200x900
open_page google; sleep 1.5; shot google-wide; copy google-wide wide-1-google
open_page updates; sleep 1.5; shot updates-wide; copy updates-wide wide-2-updates
open_page google; sleep 1; taprow microg_settings; for i in $(seq 30); do [ "$(top)" = $GMS ] && break; sleep 0.3; done; sleep 3; shot microg-settings; copy microg-settings wide-3-microg-settings
views "$GMS/" > $O/microg-settings-views.txt 2>&1
chk "the row microG settings opens microG's own page" "[ \"\$(top)\" = $GMS ]"
key 4
kill $SP 2> /dev/null; wait $SP 2> /dev/null
world_stop
world_end

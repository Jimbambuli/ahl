#!/bin/bash
# Smoke test "settingsquit": AHL Settings' list of pages in its order, wide and narrow, and «Quit AHL» at its end: why the world runs, the other running apps named before it ends, two quick
# clicks, no question without another app. Needs AHL_SETTINGS_APK. KWin test session, its own bus and tray (trayhost.py).
# usage: settingsquit.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
WORLD_OUTPUT=2400x1800; . $(dirname $0)/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.settings H0=io.github.jimbambuli.ahl.hello; A=$(readlink -f "$AHL_SETTINGS_APK"); rm -f $O/steps.txt $O/tray.in
[ -f "$A" ] || { echo "FAIL no AHL_SETTINGS_APK" | tee $O/summary.txt; exit 1; }
. $(dirname $(readlink -f $0))/settingsdrive.sh
ORDER="apps google updates display input desktop devices location privacy performance storage troubleshooting about"
order() { views "$P/" | awk '$3 ~ /^id\/page_/ && $3 !~ /page_(pane|title)/ {print $5, substr($3, 9)} $3 == "id/quit" {print $5, "quit"}' | sort -n | awk '{printf "%s%s", s, $2; s = " "}'; }
ended() { local i; for i in $(seq 600); do kill -0 $BW 2> /dev/null || return 0; sleep 0.1; done; return 1; }
world() { world_start --ro-bind $A /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk; }
export WORLD_MAX_S=280
testbus; mkfifo $O/tray.in; python3 -I $B/trayhost.py < $O/tray.in > $O/tray.txt 2>&1 & exec 8> $O/tray.in
world; install_apks $B/hello.apk
start hello $H0/.Main
window narrow 480x900; echo "narrow $(order)" >> $O/steps.txt; shot narrow
timeout 60 $T/own/bin/ahl sandbox am config put $P size 1200x1000 >> $O/drive.txt 2>&1
sh activity force-stop $P; sleep 3; start wide $P/.MainActivity; waitview page_apps 30; sleep 2
echo "wide $(order)" >> $O/steps.txt; echo "why $(txt quit_why)" >> $O/steps.txt; shot wide
open_page desktop; sleep 2; texts; cp $O/texts.txt $O/texts-desktop.txt; taprow tray; sleep 1; shot desktop; echo "tray $(timeout 60 $T/own/bin/ahl sandbox am config get $P 2> /dev/null | sed -n 's/^tray=//p')" >> $O/steps.txt
taprow quit; waitany button2 10 && echo "asks" >> $O/steps.txt; dumpsys activity top > $O/dialog.txt 2>&1; shot dialog
tap android:id/button2 || tap id/button2; sleep 2; kill -0 $BW && echo "cancelled, goes on" >> $O/steps.txt
v=$(views "$P/" | python3 -I $B/viewdump.py --pick id/quit); sh input tap $v & sh input tap $v & wait $!; sleep 2
views . | grep -c 'id/button1 ' | sed 's/^/dialogs /' >> $O/steps.txt
tap android:id/button1 || tap id/button1; ended && echo "ended" >> $O/steps.txt
cp $O/broker.log $O/broker1.log; WKEEP=1 world_stop
testbus; WH=$H world; start alone $P/.MainActivity; waitview quit 30; sleep 2; echo "alone why $(txt quit_why)" >> $O/steps.txt
v=$(views "$P/" | python3 -I $B/viewdump.py --pick id/quit); sh input tap $v & sh input tap $v & ended && echo "alone ended" >> $O/steps.txt
cp $O/broker.log $O/broker2.log; WKEEP=1 world_stop
# «Remove AHL»: asked, with the data; the command that started a world does it once this one has ended (ahl removal), here nobody
testbus; WH=$H world; start remove $P/.MainActivity; waitview page_apps 30; sleep 2; open_page storage; waitview storage_total 20; sleep 1
taprow remove_ahl; waitany remove_ahl_data 10 && echo "remove asks" >> $O/steps.txt; shot remove
tap android:id/button2 || tap id/button2; sleep 2; [ ! -e $H/run/uninstall ] && kill -0 $BW && echo "remove cancelled" >> $O/steps.txt
taprow remove_ahl; waitany remove_ahl_data 10; tap id/remove_ahl_data; sleep 1; tap android:id/button1 || tap id/button1; ended && echo "removal $(cat $H/run/uninstall)" >> $O/steps.txt
exec 8>&-; world_stop
for w in wide narrow; do chk "$w: the pages by subject, «Quit AHL» last" "grep -qx '$w $ORDER quit' $O/steps.txt"; done
chk "why AHL runs, below Quit AHL and on the page Desktop integration ($(grep '^why' $O/steps.txt))" "grep -q '^why Open: .*[Hh]ello' $O/steps.txt && grep -q '^running_why .*Open: ' $O/texts-desktop.txt"
chk "the tray's switch, off" "grep -qx 'tray off' $O/steps.txt"
chk "another app runs: asked first, cancel goes on" "grep -qx asks $O/steps.txt && grep -qx 'cancelled, goes on' $O/steps.txt"
chk "two quick clicks: one question; yes ends the world as ahl stop" "grep -qx 'dialogs 1' $O/steps.txt && grep -qx ended $O/steps.txt && [ \$(grep -c 'the user ends AHL (AHL Settings)' $O/broker1.log) = 1 ]"
chk "no other app: two quick clicks end it without a question ($(grep '^alone why' $O/steps.txt))" "grep -qx 'alone ended' $O/steps.txt && [ \$(grep -c 'the user ends AHL (AHL Settings)' $O/broker2.log) = 1 ]"
chk "Remove AHL: asked first, cancel changes nothing; with the box ticked the data too, and the world ends ($(grep '^remov' $O/steps.txt | tr '\n' ';'))" "grep -qx 'remove asks' $O/steps.txt && grep -qx 'remove cancelled' $O/steps.txt && grep -qx 'removal purge' $O/steps.txt"
world_end

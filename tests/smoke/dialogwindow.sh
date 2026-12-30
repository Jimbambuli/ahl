#!/bin/bash
# Smoke test "dialogwindow": an app's start of a dialog in a task of its own (the package installer's; another app's activity with a dialog theme) shows it over the app's content, in its
# window, dimmed as on a device; it stays so while that window is dragged to another size, maximized and restored. Without an app that asks, and for an activity as large
# as its task, the task has a window of its own. KWin; wintest asks, win2 is the other app.
. "$(readlink -f "$1")"/broker/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.win HELLO=io.github.jimbambuli.ahl.hello I=com.android.packageinstaller
rm -f $O/windows.txt $O/shots.txt $O/shot-*.png
geo() { python3 -I $B/windowplace.py $O get $1; }
top() { dumpsys activity activities 2> /dev/null | sed -n 's/.*mCurrentFocus=.*u0 \([^}]*\)}.*/\1/p' | head -1; }
is() { [[ $(top) = *$1* ]]; }
do_() { sh activity start-activity -f 0x20000000 -n $P/.Dialogs --es do $1 --es package $2 --es class "${3:-none}" >> $O/drive.txt 2>&1; await 15 is $4; sleep 1.2; }   # DO PACKAGE CLASS TOP
delete() { do_ delete $HELLO none UninstallLaunch; }
client() { read -r X Y W H CW CH <<< "$(geo $P)"; Y0=$(awk "BEGIN { print $Y + $H - $CH }"); }   # the frame, the content's top
steady() { local g l= i; for i in $(seq 30); do g=$(geo $P); [ "$g" = "$l" ] && break; l=$g; sleep 0.3; done; sleep 0.7; }
say() { steady; client; screenshot $O/shot-$1.png; echo "$1: app $X $Y $W $H $CW $CH; installer $(geo $I); win2 $(geo ${P}2); top $(top)" >> $O/windows.txt
  SHOT=$(python3 -I $B/dialogshot.py $O/shot-$1.png $X $Y0 $CW $CH); echo "$1: $SHOT (content $CW $CH)" >> $O/shots.txt; }
click() { input abs $1 $2 sleep 100 btn 272 1 sleep 60 btn 272 0; sleep 1; }
cancel() { local c l t r b; read -r c l t r b _ <<< "$SHOT"; click $(awk "BEGIN { print int($X + $r - 165), int($Y0 + $b - 45) }"); }   # the button's place in the dialog as shown last
drag() {   # NAME DX DY: the window's lower right corner, with pictures on the way; the button stays down for the last one
  client; local x=$(awk "BEGIN { print int($X + $W + 4) }") y=$(awk "BEGIN { print int($Y + $H + 4) }") a i
  a=(abs $x $y sleep 300 btn 272 1 sleep 100); for i in $(seq 60); do a+=(abs $((x + $2 * i / 60)) $((y + $3 * i / 60)) sleep 40); done
  input "${a[@]}" sleep 5000 btn 272 0 & local f=$!
  sleep 0.6; for i in 1 2 3; do screenshot $O/shot-$1-moving$i.png; echo "$1-moving$i: $(python3 -I $B/dialogshot.py $O/shot-$1-moving$i.png 0 0 1600 1400 | sed 's/.*bright/bright/')" >> $O/shots.txt; done
  sleep 1.5; say $1-held; wait $f; }
world_start; install_apks $B/win.apk $B/win2.apk $B/hello.apk
sh activity start-activity -a android.intent.action.DELETE -d package:$HELLO >> $O/drive.txt 2>&1; await 15 is UninstallLaunch; sleep 1.5; echo "alone: $(geo $I)" >> $O/windows.txt; screenshot $O/shot-alone.png; key BACK; sleep 1
sh activity start-activity -n $P/.Dialogs >> $O/drive.txt 2>&1; await 20 is Dialogs; sleep 2; say app
for m in yes no; do sh uimode night $m >> $O/drive.txt 2>&1; sleep 1.5
  delete; say delete-$m; key BACK; await 5 is Dialogs; do_ install none none InstallLaunch; say install-$m; key BACK; await 5 is Dialogs; done
say back
delete; click $(awk "BEGIN { print int($X + $CW - 30), int($Y0 + 60) }"); say beside
do_ other ${P}2 Floats win2; say floats; key BACK; sleep 1
python3 -I $B/windowplace.py $O set $P 100 100 412 768; steady
delete; say narrow; drag grow 788 300; say grown; drag shrink -500 -250; say shrunk
python3 -I $B/windowplace.py $O do $P 'w.setMaximize(true, true);'; sleep 1; say max; python3 -I $B/windowplace.py $O do $P 'w.setMaximize(false, false);'; sleep 1; say restored
cancel; say after; is Dialogs && echo "cancel-restored ok" >> $O/windows.txt
delete; drag grow2 500 250; say grown2; cancel; say after2; is Dialogs && echo "cancel-grown ok" >> $O/windows.txt
do_ other ${P}2 Over win2; echo "over: $(geo ${P}2)" >> $O/windows.txt; screenshot $O/shot-over.png; key BACK; sleep 1
do_ other ${P}2 Main win2; echo "opaque: $(geo ${P}2)" >> $O/windows.txt; screenshot $O/shot-opaque.png
python3 -I $B/windowplace.py $O do ${P}2 'w.closeWindow()'; sleep 1; python3 -I $B/windowplace.py $O do $P 'w.minimized = false; workspace.activeWindow = w'; sleep 1
delete; click $(awk "BEGIN { print 0, 0 }") ; say last; read -r _ L_ T_ R_ B_ _ <<< "$SHOT"; click $(awk "BEGIN { print int($X + $R_ - 68), int($Y0 + $B_ - 45) }"); sleep 3; GONE=$(uidof $HELLO); screenshot $O/shot-uninstalled.png
world_stop
in_() { grep -qE "^$1: .*; installer none; win2 none; top $2" $O/windows.txt; }   # NAME TOP: no window but the app's
over() { awk -v n="$1:" '$1 == n { gsub("[()]", ""); w = $(NF - 1); h = $NF; dx = ($3 + $5 - w) / 2; dy = ($4 + $6 - h) / 2
  ok = $5 > $3 && dx * dx <= 9 && dy * dy <= 9 && $8 == "dimmed" && $10 == 0 } END { exit !ok }' $O/shots.txt; }   # in the middle, everything of the app dimmed
size() { sed -n "s/^$1: app \([^;]*\);.*/\1/p" $O/windows.txt; }
chk "no app asks: the package installer has a window of its own" "grep -q '^alone: [0-9]' $O/windows.txt"
for m in no yes; do chk "a removal and an installation the app asks for lie in its window (night $m)" "in_ delete-$m $I && in_ install-$m $I && [ '$(size delete-no)' = '$(size app)' ]"; done
chk "... in its middle, the app dimmed to its edges" "over delete-no && over install-no"
chk "Back and a click beside it end it as on a device: the app has the focus" "in_ back $P/ && in_ beside $P/"
chk "another app's activity with a dialog theme lies in the window too" "in_ floats ${P}2/ && over floats"
for s in grow-held grown shrink-held shrunk max restored grow2-held grown2; do chk "the app's window at another size ($s, $(size $s | cut -d' ' -f5,6)): the dialog in the middle, dimmed to the edges" "in_ $s $I && over $s"; done
chk "... they are other sizes" "[ '$(size narrow | cut -d' ' -f5,6)|$(size grown | cut -d' ' -f5,6)|$(size shrunk | cut -d' ' -f5,6)' = '412 732|1200 1032|700 782' ]"
chk "nothing of the app shows undimmed while the window is dragged ($(grep -c moving $O/shots.txt) pictures)" "[ \$(grep -c 'moving.: bright 0$' $O/shots.txt) = 9 ]"
chk "a click takes the button at its new place" "grep -qx 'cancel-restored ok' $O/windows.txt && grep -qx 'cancel-grown ok' $O/windows.txt && [ -z '$GONE' ]"
chk "the dialog gone, the app has the window's size and nothing is dimmed" "[ '$(size after)' = '$(size restored)' ] && [ '$(size after2)' = '$(size grown2)' ] && grep -q '^after: .* edge bright' $O/shots.txt && grep -q '^after2: .* edge bright' $O/shots.txt"
chk "a see-through activity as large as its task and an opaque one have windows of their own" "grep -q '^over: [0-9]' $O/windows.txt && grep -q '^opaque: [0-9]' $O/windows.txt"
chk "nothing crashed, the desktop's connection lives on" "! grep -aqE 'FATAL EXCEPTION|Fatal signal|compositor.s connection broke' $L"
world_end

#!/bin/bash
# Smoke test "gpuchoice": the graphics card of the desktop for the world, another one for an app that has it chosen. One real card is enough: its render node a second time under
# another number stands for the second card, with a device of its own below /sys/class/drm. So both ways of a window's buffers are real, the drivers' differences are not tested.
# With AHL_SETTINGS_APK also the row of AHL Settings' page Performance.
# usage: gpuchoice.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt); env GPUCHOICE_S: also the frames of a GLES scene in that many seconds with each card (OUTDIR/times.txt)
WORLD_OUTPUT=1600x1300; . $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.settings; A=io.github.jimbambuli.ahl.hello; G=io.github.jimbambuli.ahl.gesturetest; PF=io.github.jimbambuli.ahl.perftest
. $(dirname $(readlink -f $0))/settingsdrive.sh
N=$(ls -d /dev/dri/renderD* 2> /dev/null | head -1)
if [ -z "$N" ] || ! $T/own/bin/ahl_check vulkan 2> /dev/null | grep -q '^gpu '; then echo "ok   no graphics card here: not tested" >> $O/summary.txt; world_end; fi
if [ $(ls -d /sys/class/drm/renderD* | wc -l) != 1 ]; then echo "ok   several graphics cards here: this part's stand-in is for one" >> $O/summary.txt; world_end; fi
# the second card
D=$(readlink -f /sys/class/drm/${N##*/}/device); X=0000:99:00.0; rm -rf $O/drm $O/$X; mkdir -p $O/drm $O/$X
for f in vendor device; do [ ! -e $D/$f ] || cat $D/$f > $O/$X/$f; done; echo 0 > $O/$X/boot_vga; ln -s $(readlink -f $D/driver) $O/$X/driver
second() { mkdir -p $O/drm/renderD199; ln -sfn $O/$X $O/drm/renderD199/device; }
second; for d in /sys/class/drm/*; do ln -s $(readlink -f $d) $O/drm/${d##*/}; done
AR=(--bind $O/drm /sys/class/drm --tmpfs /dev/dri); for d in /dev/dri/*[0-9]; do AR+=(--dev-bind $d $d); done; AR+=(--dev-bind $N /dev/dri/renderD199)
SB_ARGS=(); [ ! -f "$AHL_SETTINGS_APK" ] || SB_ARGS=(--ro-bind $(readlink -f $AHL_SETTINGS_APK) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk)
printf '#!/bin/bash\nwhile [ ! -e %s/done ]; do if [ -e %s/ask ]; then rm %s/ask; { time /app/ahl/own/bin/ahl sandbox cards; } > %s/cards.new 2> %s/cards-time.txt; mv %s/cards.new %s/cards.txt; fi; sleep 0.2; done\n' $O $O $O $O $O $O $O > $O/ask.sh
rm -f $O/cards.txt $O/ask; world_start "${AR[@]}" "${SB_ARGS[@]}" --setenv AHL_WORLD_IN "bash $O/ask.sh"
install_apks $B/hello.apk $B/gesturetest.apk $B/perftest.apk
BL=$WL/broker.log; [ -f $BL ] || BL=$O/broker.log
config() { timeout 60 $T/own/bin/ahl sandbox am config "$@" >> $O/config.txt 2>&1; }
pid() { world_pids "^$1\$" | head -1; }
# server PACKAGE: what of /dev/dri the render server of the app's sandbox has (the one whose socket the sandbox has)
server() { local p s i; i=$(stat -Lc %i /proc/$(pid $1)/root/dev/socket/venus 2> /dev/null); [ -n "$i" ] || return 1
  for p in $(pgrep -s $BW -x virgl_test_serv); do s=/proc/$p/cwd/vtest; [ "$(stat -Lc %i $s 2> /dev/null)" != "$i" ] || { ls /proc/$p/root/dev/dri | paste -sd ' '; return; }; done; return 1; }
allocators() { pgrep -s $BW -f '^/vendor/bin/hw/android.hardware.graphics.allocator' | wc -l; }
seen_colour() { screenshot $O/shot-$1.png; python3 -I $B/windowshot.py $O/shot-$1.png $2 > $O/areas-$1.txt 2>&1; grep -q '^area ' $O/areas-$1.txt; }   # NAME RRGGBB
OTHERS=$(ls /dev/dri | grep '[0-9]$' | paste -sd ' ')

touch $O/ask; await 30 test -e $O/cards.txt; mapfile -t C < <(cut -d' ' -f1 $O/cards.txt)
FIRST=$(grep "@${D##*/} " $O/cards.txt | cut -d' ' -f1); OTHER=$(grep "@$X " $O/cards.txt | cut -d' ' -f1)
chk "the world draws with the desktop's card ($(grep -ahm1 'graphics cards: ' $O/broker.log | sed 's/.*device-world: //'))" "grep -aq '2 graphics cards: the desktop.s is $FIRST, the world.s $FIRST\$' $O/broker.log"
chk "both cards are there with their names ($(paste -sd ';' $O/cards.txt); $(sed -n 's/^real\t//p' $O/cards-time.txt))" "[ ${#C[@]} = 2 ] && [ -n '$FIRST' ] && [ -n '$OTHER' ] && ! grep -q '[()]' $O/cards.txt"
start hello $A/.Main; sleep 2; S=$(server $A)
chk "an app without a choice: the desktop's card alone ($S)" "[ '$S' = '$OTHERS' ] && [ $(allocators) = 1 ]"

config put $G card $OTHER; start other $G/.Main; sleep 3; S=$(server $G); K=$(allocators)
chk "an app with the other card: that one alone ($S), and an allocator of it ($K)" "[ '$S' = renderD199 ] && [ $K = 2 ]"
chk "... its window is on the desktop in its colour" "seen_colour other 3366cc"
chk "... the other app has the desktop's still" "[ '$(server $A)' = '$OTHERS' ]"
PG=$(pid $G); config put $G card; sleep 1; start still $G/.Main; sleep 1
chk "another choice while its window is open ends nothing" "[ -n '$PG' ] && [ '$(pid $G)' = '$PG' ]"
sh activity force-stop $G; sleep 1; start back $G/.Main; sleep 3; S=$(server $G)
chk "... it is for the next start ($S), and the other card's allocator ended" "[ '$S' = '$OTHERS' ] && [ $(allocators) = 1 ]"

if [ -n "$GPUCHOICE_S" ]; then
  rate() { local n=$(applog $PF | grep -c 'perftest: drawn '); start $1 $PF/.Main --ez gl true --ei work ${2:-1} --ei swap 0; sleep $GPUCHOICE_S
    applog $PF | grep -a 'perftest: drawn ' | tail -n +$((n + 3)) | sed -E 's/.*drawn ([0-9]+) in ([0-9]+) us.*/\1 \2/' | awk -v n="$1" '{f += $1; t += $2} END {printf "time   %s: %.0f frames a second drawn\n", n, f * 1e6 / t}' >> $O/times.txt
    sh activity force-stop $PF; sleep 2; }
  config put $PF size 1200x1000; config put $PF vsync fast
  for r in 1 2; do config put $PF card; rate desktops-card-$r; config put $PF card $OTHER; rate other-card-$r; done; config put $PF card
fi

if [ -f "$AHL_SETTINGS_APK" ]; then
  config put $G card $OTHER; window page 1300x1200; open_page performance; texts; waitview perf_card 10; taprow perf_card; waitany select_dialog_listview 10; sleep 1; shot choice; key 4; sleep 1; texts; cp $O/texts.txt $O/texts-page.txt
  chk "AHL Settings has the row with the names ($(grep -c '^perf_card ' $O/texts-page.txt))" "grep -q '^perf_card ' $O/texts-page.txt"
fi

# the card goes, as an external one does
config put $G card $OTHER; sh activity force-stop $G; sleep 1; start before $G/.Main; sleep 2; S0=$(server $G)
sh activity force-stop $G; rm -r $O/drm/renderD199; sleep 1; start gone $G/.Main; sleep 3; S=$(server $G)
chk "a chosen card that is not there: the desktop's ($S0, then $S)" "[ '$S0' = renderD199 ] && [ '$S' = '$OTHERS' ] && seen_colour gone 3366cc"
second; sh activity force-stop $G; sleep 1; start again $G/.Main; sleep 2; S=$(server $G)
chk "... and there again it is the app's ($S)" "[ '$S' = renderD199 ]"
sleep 1; chk "no app crashed" "! cat $L $WL/*.log 2> /dev/null | grep -aqE 'FATAL EXCEPTION|Fatal signal'"
world_stop; world_end

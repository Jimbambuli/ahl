#!/bin/bash
# Smoke test "gpuchoice": the graphics card of the desktop for the world, another one for an app that has it chosen; that one gone and back.
# Two real cards: the whole twice, KWin once on each, so that the desktop's has once the lower and once the higher number of a render node. One card: a second one stands in, with
# a device of its own below /sys/class/drm and the real one's render node under another number. So both ways of a window's buffers are real, the drivers' differences are not tested.
# With AHL_SETTINGS_APK also the row of AHL Settings' page Performance.
# usage: gpuchoice.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt); env GPUCHOICE_S: also the frames of a GLES scene in that many seconds with each card
# (OUTDIR/times.txt); GPUCHOICE_SIZE, _OUTPUT (WxH), _WORK (loops a pixel): that scene's window, the desktop, its load; GPUCHOICE_STAND_IN=1: the stand-in also where there are two
WORLD_OUTPUT=${GPUCHOICE_OUTPUT:-1600x1300}; . $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.settings; A=io.github.jimbambuli.ahl.hello; G=io.github.jimbambuli.ahl.gesturetest; PF=io.github.jimbambuli.ahl.perftest E=io.github.jimbambuli.ahl.evtest
. $(dirname $(readlink -f $0))/settingsdrive.sh
rm -f $O/times.txt $O/config.txt $O/bin/kwin_wayland; mkdir -p $O/bin
$T/own/bin/ahl_check vulkan > $O/vulkan.txt 2> /dev/null; grep -q '^gpu ' $O/vulkan.txt || { echo "ok   no graphics card here: not tested" >> $O/summary.txt; world_end; }
NODES=($(ls /dev/dri | grep '^renderD' | sort -V)); [ -z "$GPUCHOICE_STAND_IN" ] || NODES=(${NODES[0]})
device() { readlink -f /sys/class/drm/$1/device; }
of_card() { local n; for n in $(ls /dev/dri | grep '[0-9]$'); do [ "$(device $n)" != "$(device $1)" ] || echo $n; done | paste -sd ' '; }   # RENDER-NODE: all nodes of that card
SB_ARGS=(); [ ! -f "$AHL_SETTINGS_APK" ] || SB_ARGS=(--ro-bind $(readlink -f $AHL_SETTINGS_APK) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk)
config() { timeout 60 $T/own/bin/ahl sandbox am config "$@" >> $O/config.txt 2>&1; }
pid() { world_pids "^$1\$" | head -1; }
named() { grep "@$1 " $O/cards.txt | cut -d' ' -f3- | sed -E 's/^(AMD )?Radeon //'; }   # SLOT: the card's name as AHL Settings has it below its values
# below PGREP-ARGS...: those of this world (a sandbox has a session of its own, and its environment is not the test's)
below() { local p q; for p in $(pgrep "$@"); do q=$p; while [ "${q:-0}" -gt 1 ]; do [ "$q" != "$BW" ] || { echo $p; break; }; q=$(sed -n 's/^PPid:[[:space:]]*//p' /proc/$q/status 2> /dev/null); done; done; }
# server PACKAGE: what of /dev/dri the render server of the app's sandbox has (the one whose socket the sandbox has)
server() { local p i; i=$(stat -Lc %i /proc/$(pid $1)/root/dev/socket/venus 2> /dev/null); [ -n "$i" ] || return 1
  for p in $(below -x virgl_test_serv); do [ "$(stat -Lc %i /proc/$p/cwd/vtest 2> /dev/null)" != "$i" ] || { ls /proc/$p/root/dev/dri | paste -sd ' '; return; }; done; return 1; }
# the allocators' programs, without the sandboxes around them
allocators() { local p n=0; for p in $(below -f '^/vendor/bin/hw/android.hardware.graphics.allocator'); do n=$((n + 1)); done; echo $n; }
seen_colour() { screenshot $O/shot-$1.png; python3 -I $B/windowshot.py $O/shot-$1.png $2 > $O/areas-$1.txt 2>&1; grep -q '^area ' $O/areas-$1.txt; }   # NAME RRGGBB
printf '#!/bin/bash\ncd %s; while [ ! -e done ]; do if [ -e ask ]; then rm ask; { time /app/ahl/own/bin/ahl sandbox cards; } > cards.new 2> cards-time.txt; mv cards.new cards.txt; fi; if [ -e codec ]; then AHL_GPU_CARD=$(cat codec) python3 -I codec.py > codec.new 2> codec-err.txt; rm codec; mv codec.new codec.txt; fi; sleep 0.2; done\n' $O > $O/ask.sh

cat > $O/codec.py <<'E'
import os, socket, subprocess, time
ours, its = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
box = subprocess.Popen(["/app/ahl/own/bin/ahl", "sandbox", "codec"], stdin=its)
for _ in range(100):   # the program in the sandbox, not the sandbox' own processes
    for p in filter(str.isdigit, os.listdir("/proc")):
        try:
            if open(f"/proc/{p}/comm").read().strip() == "ahl_vaapi_codec":
                print(*sorted(os.listdir(f"/proc/{p}/root/dev/dri")))
                raise SystemExit(box.kill())
        except OSError: pass
    time.sleep(0.05)
box.kill()
E
# cards ROUND: a world whose desktop draws with the card D1 (its slot; its nodes S1), beside the card D2 (S2); AR: the world's further arguments
cards() {
unset AHL_RUN   # (the world's before, which layout.sh exported: ask.sh's commands in the new one would go by it)
R=$1; rm -f $O/cards.txt $O/ask $XDG_RUNTIME_DIR/ahlworld*;   # (a KWin ended with its sandbox leaves its socket, which the next world would take for the new one)
 WORLD_MAX_S=${GPUCHOICE_MAX:-380} world_start --bind $O/drm /sys/class/drm "${AR[@]}" "${SB_ARGS[@]}" --setenv AHL_WORLD_IN "bash $O/ask.sh"; cp $O/broker.log $O/broker-$R.log
install_apks $B/hello.apk $B/gesturetest.apk $B/perftest.apk $B/evtest.apk

touch $O/ask; await 30 test -e $O/cards.txt; mapfile -t C < <(cut -d' ' -f1 $O/cards.txt)
FIRST=$(grep "@$D1 " $O/cards.txt | cut -d' ' -f1); OTHER=$(grep "@$D2 " $O/cards.txt | cut -d' ' -f1)
chk "the world draws with the desktop's card ($(grep -ahm1 'graphics cards: ' $O/broker.log | sed 's/.*device-world: //'))" "[ -n '$FIRST' ] && grep -aq '2 graphics cards: the desktop.s is $FIRST, the world.s $FIRST\$' $O/broker.log"
chk "both cards are there with their names ($(paste -sd ';' $O/cards.txt); $(sed -n 's/^real\t//p' $O/cards-time.txt))" "[ ${#C[@]} = 2 ] && [ -n '$FIRST' ] && [ -n '$OTHER' ] && ! grep -q '[()]' $O/cards.txt"
start hello $A/.Main; sleep 2; S=$(server $A)
chk "an app without a choice: the desktop's card alone ($S)" "[ '$S' = '$S1' ] && [ $(allocators) = 1 ]"

LN=$(($(wc -l < $L) + 1)); config put $G card $OTHER; start other $G/.Main; sleep 3; S=$(server $G); K=$(allocators)
chk "an app with the other card: that one alone ($S), and an allocator of it ($K)" "[ '$S' = '$S2' ] && [ $K = 2 ]"
chk "... its window is on the desktop in its colour" "seen_colour other 3366cc"
BUFFERS=$(tail -n +$LN $L | grep -oE 'ahl_[a-z_]+\([0-9]+\)\]: AB24 [0-9x]+ .*' | sed -E 's/\([0-9]+\)\]//; s/ in .*(: modifier|: strides)/\1/' | sort | uniq -c | sort -rn | head -3 | tr -s ' \n' ' ')
chk "... in linear buffers with rows for every card ($BUFFERS)" "tail -n +$LN $L | grep -aE 'ahl_layout.*AB24 [0-9]+x[0-9]+ in ' | grep -oE 'strides [0-9]+' | awk '{n++; bad += \$2 % 256} END {exit !(n && !bad)}'"
chk "... the other app has the desktop's still" "[ '$(server $A)' = '$S1' ]"
# the codec service's helper has the world's card, and a codec process as it starts them sees that one alone
VP=$(below -x ahl_vaapi | head -1); if [ -z "$VP" ]; then echo "ok   no VA-API helper in this tree: videos not tested" >> $O/summary.txt; else
  VC=$(tr '\0' '\n' < /proc/$VP/environ | sed -n 's/^AHL_GPU_CARD=//p'); rm -f $O/codec.txt; echo $VC > $O/codec; await 20 test -s $O/codec.txt
  chk "videos are the desktop's card's for every app ($VC; $(cat $O/codec.txt))" "[ -n '$FIRST' ] && [ '$VC' = '$FIRST' ] && [ \"\$(cat $O/codec.txt)\" = '$S1' ]"; fi
PG=$(pid $G); config put $G card; sleep 1; start still $G/.Main; sleep 1
chk "another choice while its window is open ends nothing" "[ -n '$PG' ] && [ '$(pid $G)' = '$PG' ]"
sh activity force-stop $G; sleep 1; start back $G/.Main; sleep 3; S=$(server $G)
chk "... it is for the next start ($S), and the other card's allocator ended" "[ '$S' = '$S1' ] && [ $(allocators) = 1 ]"

if [ -n "$GPUCHOICE_S" ]; then
  rate() { local n=$(applog $PF | grep -c 'perftest: drawn '); start $1 $PF/.Main --ez gl true --ei work ${GPUCHOICE_WORK:-1} --ei swap 0; sleep $GPUCHOICE_S; spectacle -b -n -f -o $O/rate-$1.png > /dev/null 2>&1   # (with the overlay)
    applog $PF | grep -a 'perftest: drawn ' | tail -n +$((n + 3)) | sed -E 's/.*drawn ([0-9]+) in ([0-9]+) us.*/\1 \2/' | awk -v n="$1" '{f += $1; t += $2} END {printf "time   %s: %.0f frames a second drawn\n", n, f * 1e6 / t}' >> $O/times.txt
    sh activity force-stop $PF; sleep 2; }
  config put $PF size ${GPUCHOICE_SIZE:-1200x1000}; config put $PF vsync fast; config put $PF overlay 1
  for r in 1 2; do config put $PF card; rate $R-desktops-card-$r; config put $PF card $OTHER; rate $R-other-card-$r; done; config put $PF card
fi

if [ -f "$AHL_SETTINGS_APK" ]; then
  # (the page is of the first app that runs, then stays with it)
  sh activity force-stop $A; sh activity force-stop $G; config put $E card $OTHER; start event $E/.Main; sleep 1; window page 1300x1200; open_page performance; texts; waitview perf_card 10; taprow perf_card; waitany select_dialog_listview 10; sleep 1; shot choice; key 4; sleep 1; texts; cp $O/texts.txt $O/texts-page.txt; mv $O/shot-choice.png $O/shot-choice-$R.png
  grep -A4 '^perf_card ' $O/texts-page.txt | cut -d' ' -f3- > $O/row.txt; named $D2 > $O/name.txt
  chk "AHL Settings has the row with the chosen card's name ($(cat $O/name.txt))" "[ -s $O/name.txt ] && grep -qFf $O/name.txt $O/row.txt"
fi

# the values of the page Performance are of the card the app draws with now, not of the one chosen for its next start
if [ -f "$AHL_SETTINGS_APK" ]; then
  under() { awk -v id="$1" '$1 == id {f = NR} f && NR == f + 3 {sub(/^[^ ]+ [^ ]+ /, ""); print; exit}' $O/texts.txt; }   # RING: the lines below its name
  value() { awk -v id="$1" '$1 == id {f = NR; v = $3} f && NR == f + 1 {$1 = $2 = ""; print v $0; exit}' $O/texts.txt; }   # RING: its value and unit
  total() { local f=$O/drm/$1/device/mem_info_vram_total; [ ! -r $f ] || awk '{printf "of %.1f GB", $1 / 2^30}' $f; }   # RENDER-NODE: as the page has it
  page() { sleep 7; texts; cp $O/texts.txt $O/texts-$R-$1.txt; shot page-$R-$1; echo "$1: $(value ring_vram); $(under ring_gpu); $(txt perf_app | tail -1)" >> $O/page.txt; }   # NAME (the broker looks for the drivers' clients every 5 s)
  is() { texts; grep -qF "$(named $1)" <<< "$(under ring_gpu)" && [ -n "$2" ] && grep -qF "$2" <<< "$(value ring_vram)"; }   # SLOT TOTAL
  none() { texts; local r; for r in ring_gpu ring_vram ring_power; do awk -v id=$r '$1 == id {f = NR; v = $3} f && NR == f + 2 {exit !(v == "–" && $0 !~ /app [0-9]/)}' $O/texts.txt || return 1; done; }   # the three without a value (and why: the line after the name)
  N1=$(total ${S1##* }) N2=$(total $K2); config put $E card $OTHER; sh activity force-stop $E; sleep 1; start values $E/.Main; window values 1300x1200; open_page performance
  page other; chk "the page's values are the other card's ($(value ring_vram); $(under ring_gpu))" "is $D2 '$N2'"
  config put $E card; page chosen; chk "... also once the desktop's is chosen for the next start ($(value ring_vram); $(under ring_gpu))" "is $D2 '$N2'"
  sh activity force-stop $E; sh activity broadcast -n $E/.Manifest >> $O/drive.txt 2>&1; page background   # (a process without a window, as a job starts one)
  chk "a background process: no values of a card ($(txt perf_app | tail -1))" "[ -n '$(pid $E)' ] && none && txt perf_app | grep -q '^Background process'"
  sh package disable-user $E >> $O/drive.txt 2>&1; page ended   # (stopped alone its own job would start it again)
  chk "ended: the same ($(txt perf_app | tail -1))" "none && txt perf_app | grep -q '^Not running'"; sh package enable $E >> $O/drive.txt 2>&1
  start values2 $E/.Main; page again; chk "started again it is the desktop's ($(value ring_vram); $(under ring_gpu))" "is $D1 '$N1'"
fi

# the card goes, as an external one does
config put $G card $OTHER; sh activity force-stop $G; sleep 1; start before $G/.Main; sleep 2; S0=$(server $G)
sh activity force-stop $G; gone; sleep 1; start gone $G/.Main; sleep 3; S=$(server $G)
chk "a chosen card that is not there: the desktop's ($S0, then $S)" "[ '$S0' = '$S2' ] && [ '$S' = '$S1' ] && seen_colour gone 3366cc"
back; sh activity force-stop $G; sleep 1; start again $G/.Main; sleep 2; S=$(server $G)
chk "... and there again it is the app's ($S)" "[ '$S' = '$S2' ]"
sleep 1; chk "no app crashed" "! cat $L $WL/*.log 2> /dev/null | grep -aqE 'FATAL EXCEPTION|Fatal signal'"
world_stop
}

kwin_on() {   # RENDER-NODE: the KWin of the next world has that card alone
  { echo '#!/bin/bash'; printf 'exec %s/bin/bwrap --dev-bind / / --tmpfs /dev/dri' $T; for d in $(of_card $1); do printf ' --dev-bind /dev/dri/%s /dev/dri/%s' $d $d; done; echo ' --die-with-parent -- /usr/bin/kwin_wayland "$@"'; } > $O/bin/kwin_wayland
  chmod +x $O/bin/kwin_wayland; [[ $PATH = $O/bin:* ]] || export PATH=$O/bin:$PATH; }
drm() { rm -rf $O/drm; mkdir -p $O/drm; local d; for d in /sys/class/drm/*; do ln -s $(readlink -f $d) $O/drm/${d##*/}; done; }
if [ ${#NODES[@]} = 1 ]; then
  # (libdrm knows a device by the node of its own number: the stand-in's server has that too, as a device the user names)
  N=${NODES[0]}; X=0000:99:00.0; V=$(device $N); rm -rf $O/$X; mkdir -p $O/$X; for f in vendor device; do [ ! -e $V/$f ] || cat $V/$f > $O/$X/$f; done; echo 0 > $O/$X/boot_vga; echo 3221225472 > $O/$X/mem_info_vram_total; echo 1073741824 > $O/$X/mem_info_vram_used; echo 77 > $O/$X/gpu_busy_percent; ln -s $(readlink -f $V/driver) $O/$X/driver
  back() { mkdir -p $O/drm/renderD199; ln -sfn $O/$X $O/drm/renderD199/device; }
  gone() { rm -r $O/drm/renderD199; }
  AR=(--tmpfs /dev/dri --setenv AHL_GPU_DEVICES /dev/dri/$N); for d in $(of_card $N); do AR+=(--dev-bind /dev/dri/$d /dev/dri/$d); done; AR+=(--dev-bind /dev/dri/$N /dev/dri/renderD199)
  drm; for d in $O/drm/renderD*; do [ ${d##*/} = $N ] || rm $d; done; back; kwin_on $N; D1=${V##*/} S1=$(of_card $N) D2=$X S2="$N renderD199"; K2=renderD199; cards stand-in
else
  for w in 0 1; do
    N=${NODES[$w]} M=${NODES[$((1 - w))]}
    kwin_on $N
    back() { ln -sfn $(readlink -f /sys/class/drm/$M) $O/drm/$M; }
    gone() { rm $O/drm/$M; }
    AR=(); drm; D1=$(basename $(device $N)) S1=$(of_card $N) D2=$(basename $(device $M)) S2=$(of_card $M); K2=$M; cards desktop-on-$N
  done
fi
world_end

#!/bin/bash
# Smoke test "offon": Android's display goes off and on again before DisplayManagerService's thread has heard of the off (ahl.DesktopIdle showAgain), as with an app that turns the
# screen on just when it has gone off. The thread is made late: it shares a processor with loops from the off on, and is held until the on. Meanwhile WindowManager makes a pass, for
# an overlay that comes: DisplayManagerService takes the display from its layers. A round counts where all that came in time; each has its layers again, and windows come.
# usage: offon.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt); env OFFON_ROUNDS (5): that many that count, and on after one that fails
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.hello V=io.github.jimbambuli.ahl.prov; : > $O/rounds.txt; CPU=$(($(nproc) - 1))
WORLD_MAX_S=${AHL_PART_LIMIT:-300} world_start; install_apks $B/hello.apk $B/prov.apk; sh appops set $V SYSTEM_ALERT_WINDOW allow > $O/appops.txt 2>&1
overlay() { sh activity broadcast -a io.github.jimbambuli.ahl.OVERLAY -n $V/$P.Rcv "$@" >> $O/overlay.txt 2>&1; }
start() { sh activity force-stop $P; sh activity start-activity -W -n $P/.Main; } >> $O/start.txt 2>&1
shown() { grep -c 'broker: shown' $L; }
start; sleep 2; BP=$(world_pids 'ahl.D broker' | head -1)
for t in /proc/$BP/task/*; do [ "$(cat $t/comm)" != android.display ] || D=${t##*/}; done
renice -n 19 -p $D > $O/late.txt 2>&1; taskset -pc $CPU $D >> $O/late.txt 2>&1
# (they end with this script, whatever its end, and by themselves with the part's bound)
UNTIL=$(($(date +%s) + ${AHL_PART_LIMIT:-300}))
for i in $(seq 16); do taskset -c $CPU setpriv --pdeathsig KILL bash -c "while [ \$EPOCHSECONDS -lt $UNTIL ]; do :; done" & LOOPS+=($!); done; sleep 1; kill -STOP ${LOOPS[@]}
layers() { tail -n +$FROM $L | grep -aE 'Setting power mode 2 on|Layerstack set' | tail -n 1; }
for n in $(seq $((8 * ${OFFON_ROUNDS:-5}))); do
  [ $(grep -c '^late' $O/rounds.txt) -lt ${OFFON_ROUNDS:-5} ] || break
  kill -CONT ${LOOPS[@]}; overlay --ez remove true; sleep 1; FROM=$(($(wc -l < $L) + 1))
  python3 -I $B/holdthread.py $BW android.display $L 'Setting power mode 2 on' 1 'Setting power mode 0 on' > $O/hold.txt 2>&1 & HP=$!; await 5 grep -q '^ready' $O/hold.txt
  sh power sleep > /dev/null 2>&1; await 5 grep -q '^held' $O/hold.txt; overlay; sleep 0.4; overlay --ez remove true; sleep 0.4; overlay; sleep 0.3
  sh power wakeup > /dev/null 2>&1; wait $HP; kill -STOP ${LOOPS[@]}
  # the layers gone at the on, and DisplayManagerService finds "no change"
  s=$(tail -n +$FROM $L | awk '/Setting power mode 0 on/ {off = 1} /Layerstack set to -1/ {blank = off} /Setting power mode 2 on/ && off && !on {on = 1; late = blank}
    on && /Display device changed/ {late = 0} END {print late ? "late" : "missed"}')
  [ $s = late ] || { echo $s >> $O/rounds.txt; continue; }
  await 8 eval 'layers | grep -q "Layerstack set to 0"'; echo "$s $(layers | grep -oE 'Layerstack set to -?[0-9]+|power mode 2')" >> $O/rounds.txt
  layers | grep -q 'set to 0' || { [ -n "$OFFON_ROUNDS" ] || break; sh power sleep > /dev/null 2>&1; sleep 2; sh power wakeup > /dev/null 2>&1; sleep 1; }
done
kill -CONT ${LOOPS[@]}; kill ${LOOPS[@]}; overlay --ez remove true; n=$(shown); start; await 10 eval "[ \$(shown) -gt $n ]" && NEW=yes
world_stop
R=$(sort $O/rounds.txt | uniq -c | tr -s ' \n' ' ')
chk "off and on before its thread heard of it, in 3 rounds at least ($R)" "[ $(grep -c '^late' $O/rounds.txt) -ge 3 ]"
chk "... the display has its layers again in each" "! grep '^late' $O/rounds.txt | grep -qv 'set to 0$'"
chk "... and an app started then has its window" "[ '$NEW' = yes ]"
world_end

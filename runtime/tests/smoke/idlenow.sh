#!/bin/bash
# Smoke test "idlenow": the background time 0 of AHL Settings: the world ends 2 to 8 s after the last app closed, but not while an app that closes has opened another one
# whose process takes its time (here held for 9 s), nor during an installation, nor before the window of the app it was started for is there.
# usage: idlenow.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $0)/world.sh; world_init "$1" "$2"
FX=io.github.jimbambuli.ahl.fix E=io.github.jimbambuli.ahl.gamepad S=io.github.jimbambuli.ahl.settings
R=$O/steps.txt; : > $R
ends() { grep -q 'broker: nothing to do for 0 s, ends' $O/broker.log; }
now() { date +%s%N; }
stays() { if ends; then echo "$1 ended"; else echo "$1 stays"; fi >> $R; }
window() { dumpsys window 2> /dev/null | grep -q "Window{.* $1/"; }
WORLD_MAX_S=200 world_start
install_apks $B/fix.apk $B/gamepad.apk
start opener $FX/.Opener; timeout 60 $T/own/bin/ahl sandbox am config put $S background 0 > /dev/null 2>&1
sleep 11; stays open
# Opener opens gamepad and ends; what starts for it is held
sh activity broadcast -n $FX/.Cmd --es cmd open --es how finish > /dev/null 2>&1
below() { ps -eo pid=,ppid= | awk -v top=$BW '{up[$1] = $2} END {for (p in up) {q = p; while (q > 1 && q != top) q = up[q]; if (q == top) print p}}' | sort; }   # the world's processes
kept() { local p; for p in $(world_pids '^zygote64$'); do [ -n "$(cat /proc/$p/uid_map)" ] || echo $p; done; }   # the zygote of the sandbox made ahead, which the app gets: it has no uid yet
held=; for p in $(kept); do kill -STOP $p && held+=" $p"; done; echo "ahead $(wc -w <<< "$held")" >> $R
below > $O/before.txt
sh activity broadcast -n $FX/.Cmd --es cmd go > /dev/null 2>&1
for i in $(seq 60); do for p in $(below | comm -13 $O/before.txt -); do   # all that comes up for it
  case " $held " in *" $p "*) ;; *) kill -STOP $p 2> /dev/null && held+=" $p";; esac; done; sleep 0.05; done
echo "held $(wc -w <<< "$held")" >> $R
sleep 9; stays handover; echo "starting $(grep -c "app $E starts" $O/broker.log)" >> $R
kill -CONT $held 2> /dev/null; await 20 window $E && echo "gamepad there" >> $R
T1=$(now); sh activity force-stop $E > /dev/null 2>&1; await 20 ends; echo "one $(( ($(now) - T1) / 1000000 ))" >> $R
for i in $(seq 200); do kill -0 $BW 2> /dev/null || break; sleep 0.1; done
WKEEP=1 world_stop; cp $O/broker.log $O/broker1.log
# the next world, started for an app: ahl holds the command lock until it has told the start
WORLD_MAX_S=200 WH=$H world_start
exec 9> $AHL_OUTSIDE/cmd.lock; flock -s 9   # (after the start: the world must not inherit it)
sleep 7; sh activity start-activity -n $E/.Main > /dev/null 2>&1; stays command; exec 9>&-
sleep 11; stays menu
A=$B/hello.apk; { head -c 5000 $A; sleep 13; tail -c +5001 $A; } | sh package install -S $(stat -c %s $A) > $O/install-slow.txt 2>&1 & IP=$!
sleep 1; sh activity force-stop $E > /dev/null 2>&1; sleep 10; stays install; wait $IP; T1=$(now); await 20 ends; echo "after $(( ($(now) - T1) / 1000000 ))" >> $R
world_stop
in_time() { awk -v w=$1 '$1 == w {ok = $2 >= 2000 && $2 <= 8000} END {exit !ok}' $R; }
chk "an app open: the world stays" "grep -qx 'open stays' $R"
chk "an app opens another one and closes, the other's process takes 9 s ($(grep ^held $R), $(grep ^starting $R)): the world stays, the window comes" \
  "! grep -qx 'held 0' $R && grep -qx 'handover stays' $R && grep -q '^starting [1-9]' $R && grep -qx 'gamepad there' $R"
chk "the last app closed: the end begins 2 to 8 s later ($(grep ^one $R) ms)" "in_time one"
chk "started for an app: the world stays while the command runs, until its window is there, and with it" "grep -qx 'command stays' $R && grep -qx 'menu stays' $R"
chk "an installation of 13 s without an open app is not cut off, then the world ends ($(grep ^after $R) ms)" "grep -qx 'install stays' $R && grep -q '^Success' $O/install-slow.txt && awk '/^after/ {ok = \$2 <= 8000} END {exit !ok}' $R"
world_end

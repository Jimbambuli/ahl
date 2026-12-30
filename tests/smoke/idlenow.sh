#!/bin/bash
# Smoke test "idlenow": the background time 0 of AHL Settings: the world ends 2 to 8 s after the last app closed, but not while an app that closes has opened another one
# whose process takes its time (here held for 9 s), nor during an installation, nor before the window of the app it was started for is there. microG's connection for push messages (stand-ins named as GmsCore and its companion: fakegms, fakevending)
# keeps neither the world nor Android from its rest; their services with a type do, and an ordinary app's without one (fakepush).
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
WKEEP=1 world_stop; cp $O/broker.log $O/broker2.log
# push messages, first with «Always», then with 0
GMS=com.google.android.gms VEN=com.android.vending OWN=io.github.jimbambuli.ahl.fakepush PUSH=io.github.jimbambuli.ahl.push
fgs() { sh activity $1 -n "$2/$PUSH.$3" >> $O/fgs.txt 2>&1; }   # start-foreground-service|stop-service PACKAGE Push|Typed
keeps() { await 12 grep -q "broker: stays, foreground service $1" $O/broker.log && echo "$2 told" >> $R; sleep 9; stays $2; }   # SERVICE NAME
rests() { grep -c 'no app is open: Android rests' $O/broker.log; }
more_rests() { [ $(rests) -gt $1 ]; }
WORLD_MAX_S=200 WH=$H world_start
exec 9> $AHL_OUTSIDE/cmd.lock; flock -s 9
install_apks $B/fakegms.apk $B/fakevending.apk $B/fakepush.apk; timeout 60 $T/own/bin/ahl sandbox am config put $S background always > /dev/null 2>&1; exec 9>&-
fgs start-foreground-service $GMS Push; sh activity start-activity -n $E/.Main > /dev/null 2>&1; await 20 window $E; sleep 6; N=$(rests); sh activity force-stop $E > /dev/null 2>&1
await 15 more_rests $N && echo "push rests" >> $R; stays always
fgs start-foreground-service $GMS Typed; await 12 grep -q "broker: stays, foreground service $GMS/$PUSH.Typed" $O/broker.log
timeout 60 $T/own/bin/ahl sandbox am config put $S background 0 > /dev/null 2>&1; keeps "$GMS/$PUSH.Typed" typed
fgs start-foreground-service $VEN Typed; fgs stop-service $GMS Typed; keeps "$VEN/$PUSH.Typed" companion
fgs start-foreground-service $OWN Push; fgs stop-service $VEN Typed; keeps "$OWN/$PUSH.Push" ordinary
dumpsys activity services $GMS > $O/push.txt 2>&1; dumpsys jobscheduler $GMS > $O/push-jobs.txt 2>&1
T1=$(now); sh activity force-stop $OWN > /dev/null 2>&1; await 20 ends; echo "push $(( ($(now) - T1) / 1000000 ))" >> $R
applog $GMS > $O/push-log.txt; world_stop
in_time() { awk -v w=$1 '$1 == w {ok = $2 >= 2000 && $2 <= 8000} END {exit !ok}' $R; }
chk "an app open: the world stays" "grep -qx 'open stays' $R"
chk "an app opens another one and closes, the other's process takes 9 s ($(grep ^held $R), $(grep ^starting $R)): the world stays, the window comes" \
  "! grep -qx 'held 0' $R && grep -qx 'handover stays' $R && grep -q '^starting [1-9]' $R && grep -qx 'gamepad there' $R"
chk "the last app closed: the end begins 2 to 8 s later ($(grep ^one $R) ms)" "in_time one"
chk "started for an app: the world stays while the command runs, until its window is there, and with it" "grep -qx 'command stays' $R && grep -qx 'menu stays' $R"
chk "an installation of 13 s without an open app is not cut off, then the world ends ($(grep ^after $R) ms)" "grep -qx 'install stays' $R && grep -q '^Success' $O/install-slow.txt && awk '/^after/ {ok = \$2 <= 8000} END {exit !ok}' $R"
chk "«Always» with a connection for push messages and no open app: Android rests, the world stays" "grep -qx 'push rests' $R && grep -qx 'always stays' $R"
for k in "typed:the same package's service with a type" "companion:the companion's with a type (an installation)" "ordinary:an ordinary app's without a type"; do
  chk "${k#*:} keeps the world" "grep -qx '${k%%:*} told' $R && grep -qx '${k%%:*} stays' $R"; done
chk "the connection alone, in the foreground, connected anew $(grep -c 'connected' $O/push-log.txt) times, a job beside it: the world ends ($(grep '^push [0-9]' $R) ms)" \
  "grep -q 'isForeground=true' $O/push.txt && [ \$(grep -c connected $O/push-log.txt) -ge 5 ] && grep -q 'job runs' $O/push-log.txt && awk '/^push [0-9]/ {ok = \$2 <= 8000} END {exit !ok}' $R"
world_end

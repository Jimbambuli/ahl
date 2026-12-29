#!/bin/bash
# Smoke test "startchain": an app opens window after window, some just as the desktop gives the last one the focus. A start holds WindowManager's lock,
# the desktop's focus takes others: taken in the wrong order the whole world stood still after some dozens of windows, and nothing ends it.
# usage: startchain.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.win N=${CHAIN:-600}
WORLD_MAX_S=280 world_start
install_apks $B/win.apk
sh activity start-activity -W -n $P/.Chain --ei left $N > $O/start.txt 2>&1
left() { applog $P | grep -oE 'chain left [0-9]+' | tail -1 | cut -d' ' -f3; }
at=$SECONDS now= last=
until [ "$now" = 0 ] || [ $((SECONDS - at)) -ge 25 ]; do sleep 1; now=$(left); [ "$now" = "$last" ] || { last=$now at=$SECONDS; }; done
timeout 10 $T/own/bin/ahl sandbox am cmd dumpsys activity activities > $O/activities.txt 2>&1; echo $? > $O/answer.txt
# it stands still: who holds what (system_server's threads)
[ "$(cat $O/answer.txt)" = 0 ] || { kill -QUIT $(for p in $(world_pids '^system_server'); do [ $(cat /proc/$p/comm) = system_server ] && echo $p; done) 2>> $O/activities.txt; sleep 5; mkdir -p $O/anr; find $H -path '*/anr/*' -type f -exec cp {} $O/anr/ \; 2>/dev/null; }
world_stop
chk "$N windows, one after the other: all came ($(left) left)" "[ \"\$(left)\" = 0 ]"
chk "WindowManager answers after them" "[ \$(cat $O/answer.txt) = 0 ]"
world_end

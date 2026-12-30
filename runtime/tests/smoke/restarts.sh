#!/bin/bash
# Smoke test "restarts": an app that has started and ended some hundred times in one world still starts. The broker serves an app's uid a bounded
# number of RPC sessions (ro.ahl.rpc.sessions); those of processes that ended must not count, whoever still holds a binder of theirs.
# Nor may they keep descriptors in the broker: its windows had the input, which AOSP's InputMethodManagerService notes per start.
# usage: restarts.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.win N=${STARTS:-200}
WORLD_MAX_S=${WORLD_MAX_S:-280} world_start
install_apks $B/win.apk
broker() { local p; for p in $(world_pids app_process64); do [ "$(cat /proc/$p/comm)" = main ] && echo $p && return; done; }
note() {   # what the broker has after a collection: threads, descriptors, pipes, pidfds of ended processes
  local p=$(broker) f; [ -n "$p" ] || return; kill -USR1 $p; sleep 2; kill -USR1 $p; sleep 2
  pipes=$(ls -l /proc/$p/fd | grep -c 'pipe:') ended=$(cat /proc/$p/fdinfo/* 2>/dev/null | grep -c '^Pid:.-1$')
  [ $pipes -gt $((last - 20)) ] || fell=1
  last=$pipes
  echo "$1: threads $(ls /proc/$p/task | wc -l) descriptors $(ls /proc/$p/fd | wc -l) pipes $pipes, pidfds of ended processes $ended" >> $O/broker.txt
}
came=0 last=0 fell=
for i in $(seq $N); do
  [ $((i % 50)) != 1 ] || note $i
  timeout 12 $T/own/bin/ahl sandbox am cmd cmd activity start-activity -W -n $P/.Chain --ei left 0 > $O/start.txt 2>&1 && grep -q '^Status: ok' $O/start.txt || break
  came=$i; sh activity force-stop $P
done
note end
world_stop
chk "an app started and ended $N times: $came came" "[ $came = $N ]"
chk "none refused for its sessions" "! grep -aq 'sessions: no more' $L"
chk "the broker keeps no process that ended: $(tr '\n' ';' < $O/broker.txt)" "[ -n '$ended' ] && [ '$ended' -le 3 ]"
chk "... and lets go of their sessions: the pipes, one a session, get fewer again (they rise and fall by a hundred)" "[ -n '$fell' ]"
world_end

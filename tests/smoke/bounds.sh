#!/bin/bash
# Smoke test "bounds": what one app does with its own files, sockets and processes neither keeps the system from serving the other apps nor
# takes more of it than its share (tests/apps/isotest Bounds): isoapp misbehaves, isoapp2 is served. Second run, without Landlock (the test
# build ABI 0): a shared user id's link in its /data leads the next start's cleaning to no directory of others.
# usage: bounds.sh TREE OUTDIR | in OUTDIR (inside the world's sandbox) | link OUTDIR (the second run's)
A=io.github.jimbambuli.ahl.isoapp AB=io.github.jimbambuli.ahl.isoapp2 S1=io.github.jimbambuli.ahl.isoshare S2=io.github.jimbambuli.ahl.isoshare2 N=io.github.jimbambuli.ahl.isotest.NsProbe
mode=$1
if [ "$mode" = in ] || [ "$mode" = link ]; then
  O=$2; unset AHL_B; B=/app/ahl/broker; . $B/layout.sh; ahl_layout $AHL_HOME
  exec > $O/in-$mode.txt 2>&1
  . $B/serving.sh; await_serving $O/broker.log
  sh() { timeout 60 bash $B/box.sh am cmd cmd "$@"; }
  lines() { cat $AHL_LOG/$1.log.1 $AHL_LOG/$1.log 2>/dev/null | grep -a 'NSP ' | sed 's/.*NSP /NSP /'; }
  run() { local p=$1 w=$2 n; shift 2; n=$(( $(lines $p | grep -c "^NSP done $w $p\$") + 1 )); sh activity start-activity --activity-single-top -n $p/$N "$@" >> $O/start.txt 2>&1
    for i in $(seq 400); do [ $(lines $p | grep -c "^NSP done $w $p\$") -ge $n ] && return 0; sleep 0.1; done; echo "no 'done $w' of $p"; return 1; }
  b() { local p=$1 w=$2; shift 2; run $p bounds-$w --es step bounds --es what $w "$@"; }
  install() { local a; for a; do sh package install -S $(stat -c %s $B/$a.apk) < $B/$a.apk >> $O/install.txt 2>&1; done; }
  if [ "$mode" = link ]; then
    install isoshare isoshare2; run $S1 mark --es step mark; b $S1 link --es to $O/desk
    : > $O/link-done; exit 0
  fi
  install isoapp isoapp2; run $A mark --es step mark; run $AB mark --es step mark
  BP=$(sed -n 's/.*broker: serving .* broker pid \([0-9]*\) .*/\1/p' $O/broker.log | head -1)
  threads() { echo "threads $1 $(sed -n 's/^Threads:\s*//p' /proc/$BP/status) fds $(ls /proc/$BP/fd | wc -l)" >> $O/bounds.txt; }
  : > $O/bounds.txt
  # files: a name that leads to a pipe, a directory, a file of 6 GB without data, copies
  b $A take --es other $AB --es file ns-marker; b $A take --es other $AB --es file ns-pipe; b $A take --es other $AB --es file ns-marker
  b $A take --es other $AB --es file ns-dir; b $A take --es other $AB --es file ns-hole; b $A copies --es other $AB
  # connections: to the app's broker socket, to netd's fwmark server with few descriptors left to it
  threads before; b $A connect --es socket /dev/socket/rpc_servicemanager --ei n 1000; threads connected
  run $AB mark --es step mark && echo "served connections" >> $O/bounds.txt; b $A release; sleep 2; threads released
  b $A connect --es socket /dev/socket/rpc_servicemanager --ei n 1000 --ez header true; threads sessions
  sh activity force-stop $AB; run $AB mark --es step mark && echo "served sessions" >> $O/bounds.txt; b $A release; sleep 3; threads ended
  RP=$(for p in /proc/[0-9]*; do case "$(tr '\0' ' ' < $p/cmdline 2> /dev/null)" in /system_ext/bin/ahl_resolv\ *|/system/system_ext/bin/ahl_resolv\ *) echo ${p#/proc/};; esac; done | tail -1)
  b $A fwmark; prlimit --pid $RP --nofile=48:48; b $A connect --es socket /dev/socket/fwmarkd --ei n 60; b $A release; sleep 1; b $A fwmark
  # user namespaces
  b $A userns
  # the zygote's socket under another meaning, then the zygote stopped: its app's next process; the other app starts meanwhile
  b $A rename; sleep 5; threads renamed
  sh activity force-stop $AB; b $A connect --es socket /dev/socket/zygote --ei n 0
  sh activity force-stop $A; sleep 1; run $A mark --es step mark; b $A stop; sleep 1; t=$SECONDS
  run $AB mark --es step mark && echo "served stopped $((SECONDS - t))" >> $O/bounds.txt
  run $A mark --es step mark && echo "again" >> $O/bounds.txt
  : > $O/in-done; exit 0
fi
. $(dirname $0)/world.sh; world_init "$1" "$2"
rm -f $O/in-done $O/link-done
# a small share of copies in memory and in all
cp -rL $T/data $O/data; chmod -R u+w $O/data; printf '\nro.ahl.copies.memory_mb=20\nro.ahl.copies.total_mb=50\n' >> $O/data/build.prop
world_start --ro-bind $O/data /app/ahl/data --setenv AHL_WORLD_IN "bash /app/ahl/broker/bounds.sh in $O"
for i in $(seq 3600); do [ -e $O/in-done ] && break; kill -0 $BW 2> /dev/null || break; sleep 0.1; done
world_stop; for x in $A:a $AB:b; do applog ${x%:*} | sed -n 's/.*NSP /NSP /p' > $O/app-${x#*:}.txt; done; cp $O/broker.log $O/broker-in.log; cp $L $O/logcat-in.txt
f=$O/app-a.txt; g=$O/bounds.txt; got() { sed -n "s/^NSP bounds take $1 //p" $f | tr '\n' ';'; }
chk "another app's file is handed on as the reader's, as its owner opened it ($(got ns-marker))" "[ \$(grep -c '^NSP bounds take ns-marker .* rdonly true flags 0 ' $f) = 2 ]"
chk "one whose old name is a pipe: a copy, at once ($(got ns-pipe))" "sed -n 's/^NSP bounds take ns-pipe ms \([0-9]*\) size 1048576 .*/\1/p' $f | awk '\$1 < 1500 {k = 1} END {exit !k}'"
chk "a directory is not handed on ($(got ns-dir))" "grep -q '^NSP bounds take ns-dir .* refused ' $f"
chk "a file of 6 GB without data: a copy without them ($(got ns-hole))" "grep -qE '^NSP bounds take ns-hole ms [0-9]+ size 6442450944 blocks [0-9]{1,3} ' $f"
chk "copies kept: as many as the share allows, again when they are closed ($(sed -n 's/^NSP bounds copies //p' $f | tr '\n' ' '))" "[ \"\$(sed -n 's/^NSP bounds copies //p' $f | tr '\n' ' ')\" = '50 50 ' ]"
n() { sed -n "s/^threads $1 \([0-9]*\) .*/\1/p" $g; }
chk "1000 connections of an app without a word cost the broker no thread each ($(n before), $(n connected), $(n released)); the other app is served" "[ $(( $(n connected) - $(n before) )) -lt 60 ] && grep -qx 'served connections' $g"
chk "1000 new sessions of it: its share of them ($(n sessions), $(n ended) once closed); the other app starts" "[ $(( $(n sessions) - $(n released) )) -gt 60 ] && [ $(( $(n sessions) - $(n released) )) -lt 300 ] && [ $(( $(n ended) - $(n released) )) -lt 60 ] && grep -qx 'served sessions' $g"
chk "netd's fwmark server answers, also after it had no descriptor left ($(sed -n 's/^NSP bounds fwmark //p' $O/app-a.txt | tr '\n' ';'))" "[ \$(grep -c '^NSP bounds fwmark answered 0' $O/app-a.txt) = 2 ]"
chk "an app makes no user namespace ($(sed -n 's/^NSP bounds userns //p' $O/app-a.txt))" "grep -q '^NSP bounds userns rc [1-9]' $O/app-a.txt"
chk "the zygote is reached whatever its socket's name leads to" "grep -q '^NSP bounds rename true 0\$' $O/app-a.txt && grep -q '^NSP bounds second' $O/app-a.txt && [ $(( $(n renamed) - $(n released) )) -lt 60 ]"
chk "a stopped zygote: the other app starts all the same ($(sed -n 's/^served stopped //p' $g) s), its sandbox ends and starts again" \
  "grep -q '^NSP bounds stop 0\$' $O/app-a.txt && grep -q '^served stopped ' $g && grep -q 'ended: no answer of its zygote' $O/broker-in.log && grep -qx again $g"
# the second run
mkdir -p $O/desk/app; echo keep > $O/desk/app/keep; WKEEP=1
Z=$B/appzygote-abi0.so
world_start --ro-bind $Z /app/ahl/device/system/lib64/libahl_d_appzygote.so --ro-bind $Z $(readlink -f $T/device)/system/lib64/libahl_d_appzygote.so --setenv AHL_WORLD_IN "bash /app/ahl/broker/bounds.sh link $O"
for i in $(seq 1200); do [ -e $O/link-done ] && break; kill -0 $BW 2> /dev/null || break; sleep 0.1; done
world_stop; applog $S1 | sed -n 's/.*NSP /NSP /p' > $O/app-link.txt; WH=$H WKEEP=; world_start; world_stop
chk "a shared user id's link at /data/root ($(sed -n 's/^NSP bounds link //p' $O/app-link.txt)): the next start leaves what it leads to" "grep -q '^NSP bounds link 0\$' $O/app-link.txt && [ -s $O/desk/app/keep ]"
world_end

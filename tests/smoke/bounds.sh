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
  sh() { timeout 60 /app/ahl/own/bin/ahl sandbox am cmd cmd "$@"; }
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
  # its name service; shared memory that could shrink
  b $A dns; b $A shrink; b $A tempo
  # user namespaces
  b $A userns
  # the zygote's socket under another meaning; its app stops the zygote, which goes on; then one that is stopped from outside: its app's next process; the other app starts meanwhile
  b $A rename; sleep 5; threads renamed
  sh activity force-stop $AB; b $A connect --es socket /dev/socket/zygote --ei n 0
  sh activity force-stop $A; sleep 1; run $A mark --es step mark; b $A stop
  Z=$(sed -n "s/.*system zygote: $A uid .*, here \([0-9]*\) .*/\1/p" $O/broker.log | tail -1); Z=$(sed -n 's/^PPid:\s*//p' /proc/$Z/status); kill -STOP $Z; b $A second; sleep 1; t=$SECONDS
  run $AB mark --es step mark && echo "served stopped $((SECONDS - t))" >> $O/bounds.txt
  run $A mark --es step mark && echo "again" >> $O/bounds.txt
  # 3000 binders another app keeps, whose process ends: the broker's most threads meanwhile
  b $A give --es other $AB --ei n 3000; threads given; ( for i in $(seq 200); do sed -n 's/^Threads:\s*//p' /proc/$BP/status; sleep 0.02; done | sort -n | tail -1 > $O/peak.txt ) & k=$!
  sh activity force-stop $A; wait $k; echo "threads told $(cat $O/peak.txt) fds 0" >> $O/bounds.txt
  for i in $(seq 100); do lines $AB | grep -q '^NSP bounds deaths' && break; sleep 0.1; done
  # an app that reads nothing any more gets broadcasts: ActivityManager serves the others
  b $AB deaf; sleep 4; b $A cast --es other $AB --ei n 10; t=$SECONDS
  sh activity get-current-user > $O/user.txt 2>&1; sh activity force-stop $A; run $A mark --es step mark && echo "served deaf $((SECONDS - t))" >> $O/bounds.txt
  sh activity force-stop $AB; run $AB mark --es step mark && echo "hears" >> $O/bounds.txt
  : > $O/in-done; exit 0
fi
. $(dirname $0)/world.sh; world_init "$1" "$2"
rm -f $O/in-done $O/link-done
# a small share of copies in memory and in all
cp -rL $T/data $O/data; chmod -R u+w $O/data; printf '\nro.ahl.copies.memory_mb=20\nro.ahl.copies.total_mb=50\n' >> $O/data/build.prop
WORLD_MAX_S=480 world_start --ro-bind $O/data /app/ahl/data --setenv AHL_WORLD_IN "bash /app/ahl/broker/bounds.sh in $O"
for i in $(seq 4800); do [ -e $O/in-done ] && break; kill -0 $BW 2> /dev/null || break; sleep 0.1; done
world_stop; for x in $A:a $AB:b; do applog ${x%:*} | sed -n 's/.*NSP /NSP /p' > $O/app-${x#*:}.txt; done; cp $O/broker.log $O/broker-in.log; cp $L $O/logcat-in.txt
f=$O/app-a.txt; g=$O/bounds.txt; got() { sed -n "s/^NSP bounds take $1 //p" $f | tr '\n' ';'; }
chk "another app's file is handed on as the reader's, as its owner opened it ($(got ns-marker))" "[ \$(grep -c '^NSP bounds take ns-marker .* rdonly true flags 0 ' $f) = 2 ]"
chk "one whose old name is a pipe: a copy, at once ($(got ns-pipe))" "sed -n 's/^NSP bounds take ns-pipe ms \([0-9]*\) size 1048576 .*/\1/p' $f | awk '\$1 < 1500 {k = 1} END {exit !k}'"
chk "a directory is not handed on ($(got ns-dir))" "grep -q '^NSP bounds take ns-dir .* refused ' $f"
chk "a file of 6 GB without data: a copy without them ($(got ns-hole))" "grep -qE '^NSP bounds take ns-hole ms [0-9]+ size 6442450944 blocks [0-9]{1,3} ' $f"
chk "copies kept: as many as the share allows, again when they are closed ($(sed -n 's/^NSP bounds copies //p' $f | tr '\n' ' '))" "[ \"\$(sed -n 's/^NSP bounds copies //p' $f | tr '\n' ' ')\" = '50 50 ' ]"
n() { local v; v=$(sed -n "s/^threads $1 \([0-9]*\) .*/\1/p" $g); echo "${v:-0}"; }
chk "1000 connections of an app without a word cost the broker no thread each ($(n before), $(n connected), $(n released)); the other app is served" "[ $(( $(n connected) - $(n before) )) -lt 60 ] && grep -qx 'served connections' $g"
chk "1000 new sessions of it: its share of them ($(n sessions), $(n ended) once closed); the other app starts" "[ $(( $(n sessions) - $(n released) )) -gt 60 ] && [ $(( $(n sessions) - $(n released) )) -lt 300 ] && [ $(( $(n ended) - $(n released) )) -lt 60 ] && grep -qx 'served sessions' $g"
chk "netd's fwmark server answers, also after it had no descriptor left ($(sed -n 's/^NSP bounds fwmark //p' $O/app-a.txt | tr '\n' ';'))" "[ \$(grep -c '^NSP bounds fwmark answered 0' $O/app-a.txt) = 2 ]"
chk "an app's name service answers ($(sed -n 's/^NSP bounds dns //p' $O/app-a.txt))" "grep -q '^NSP bounds dns answered' $O/app-a.txt"
chk "memory of another process is shared memory only if its size is fixed ($(sed -n 's/^NSP bounds shrink //p' $O/app-a.txt))" "grep -q '^NSP bounds shrink open refused sealed taken own 4096\$' $O/app-a.txt"
echo "note microseconds a call: with a reply, oneway, oneway of 16 KB, with a reply from 4 threads: $(sed -n 's/^NSP bounds tempo //p' $O/app-a.txt)" >> $O/summary.txt
chk "3000 binders of a process that ends, kept by another app ($(sed -n 's/^NSP bounds deaths //p' $O/app-b.txt) told dead): no thread each at the broker ($(n given), at most $(n told))" \
  "grep -q '^NSP bounds deaths 3000\$' $O/app-b.txt && [ $(( $(n told) - $(n given) )) -lt 60 ]"
chk "an app that reads nothing gets 10 broadcasts of 400 KB: the others are served ($(sed -n 's/^served deaf //p' $g) s), it is there again once started anew" "[ \"\$(sed -n 's/^served deaf //p' $g)\" -lt 15 ] && grep -qx hears $g"
chk "an app makes no user namespace ($(sed -n 's/^NSP bounds userns //p' $O/app-a.txt))" "grep -q '^NSP bounds userns rc [1-9]' $O/app-a.txt"
chk "the zygote is reached whatever its socket's name leads to" "grep -q '^NSP bounds rename true 0\$' $O/app-a.txt && grep -q '^NSP bounds second' $O/app-a.txt && [ $(( $(n renamed) - $(n released) )) -lt 60 ]"
chk "an app cannot stop its zygote; one that is stopped: the other app starts all the same ($(sed -n 's/^served stopped //p' $g) s), its sandbox ends and starts again" \
  "grep -q '^NSP bounds stop -1 state S' $O/app-a.txt && grep -q '^NSP bounds asked' $O/app-a.txt && grep -q '^served stopped ' $g && grep -q 'ended: no answer of its zygote' $O/broker-in.log && grep -qx again $g"
# the second run
mkdir -p $O/desk/app; echo keep > $O/desk/app/keep; WKEEP=1
Z=$B/appzygote-abi0.so
world_start --ro-bind $Z /app/ahl/device/system/lib64/libahl_d_appzygote.so --ro-bind $Z $(readlink -f $T/device)/system/lib64/libahl_d_appzygote.so --setenv AHL_WORLD_IN "bash /app/ahl/broker/bounds.sh link $O"
for i in $(seq 1200); do [ -e $O/link-done ] && break; kill -0 $BW 2> /dev/null || break; sleep 0.1; done
world_stop; applog $S1 | sed -n 's/.*NSP /NSP /p' > $O/app-link.txt; WH=$H WKEEP=; world_start; world_stop
chk "a shared user id's link at /data/root ($(sed -n 's/^NSP bounds link //p' $O/app-link.txt)): the next start leaves what it leads to" "grep -q '^NSP bounds link 0\$' $O/app-link.txt && [ -s $O/desk/app/keep ]"
world_end

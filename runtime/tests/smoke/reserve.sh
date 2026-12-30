#!/bin/bash
# Smoke test "reserve": a sandbox that is no app's yet and what makes it one (ahl.Reserve, ahl sandbox neutral and appzygote, rust/storage/src/join.rs, jni/appzygote_device.c).
# Covers: the one kept ahead has nothing of any app and runs nothing but its zygote, ActivityManagerService knows no process of it, the next app's start takes it. An app without
# INTERNET finds the machine's network in no way round. Whoever is not the assigner gets nothing from the zygote, nor does one that ends half way: that sandbox ends, the next start
# has another. A sandbox that is an app's cannot become another's. Orphans, and signals to the first process. An app that has lost a right, one whose sandbox cannot be made.
# usage: reserve.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2"
K=io.github.jimbambuli.ahl; P=$K.hello A=$K.isoapp A2=$K.isoapp2 Q=$K.isoaside QS=$K.isoshare N=$K.isotest.NsProbe ST=$K.settings
# a service of the machine: TCP on the loopback device and an abstract socket
python3 -I - $O > $O/machine-heard.txt 2>&1 <<'PY' &
import os, socket, sys, time
t = socket.socket(); t.bind(("127.0.0.1", 0)); t.listen(16); n = "ahl-reserve-%d" % os.getpid(); u = socket.socket(socket.AF_UNIX); u.bind("\0" + n); u.listen(16)
open(sys.argv[1] + "/machine.new", "w").write("%d %s\n" % (t.getsockname()[1], n)); os.rename(sys.argv[1] + "/machine.new", sys.argv[1] + "/machine")
for s in (t, u): s.setblocking(False)
end = time.time() + 400
while time.time() < end:
    for s in (t, u):
        try: c, _ = s.accept(); print("accepted", "tcp" if s is t else "abstract", flush=True); c.close()
        except BlockingIOError: pass
    time.sleep(0.1)
PY
MACHINE=$!; await 20 test -e $O/machine; read -r PORT ABS < $O/machine
# --- the program that makes and assigns them (storagemount), where it cannot: it says so and ends, and leaves no process
SM=$T/own/bin/storagemount; mkdir -p $O/sm/{mnt,gpu,cache}
timeout -k 2 15 unshare -Ur bash -c "echo 2 > /proc/sys/user/max_user_namespaces; $SM neutral -- /usr/bin/true" > $O/sm/users.txt 2>&1; echo "rc $?" >> $O/sm/users.txt
cat > $O/sm/gone.py <<'PY'
import os, socket, sys
os.chdir(os.path.dirname(sys.argv[1])); s = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET); s.bind(os.path.basename(sys.argv[1])); s.listen(1); c, _ = s.accept(); c.recv(4096)
PY
SK=$(mktemp -d /tmp/ahl-sm.XXXXXX); BO=(--die-with-parent --as-pid-1 --unshare-pid --ro-bind / / --dev /dev --proc /proc)
( cd $O/sm; exec $SM neutral -- $T/bin/bwrap "${BO[@]}" --unshare-ipc --userns 97 --userns2 98 /usr/bin/sleep 41 ) 2> /dev/null & S1=$!
( cd $O/sm; exec $T/bin/bwrap "${BO[@]}" --unshare-user --bind $O/sm/cache $O/sm/cache /usr/bin/sleep 41 ) 2> /dev/null & S2=$!
await 5 eval "pgrep -P $S1 && pgrep -P $S2" > /dev/null; python3 -I $O/sm/gone.py $SK/s & sleep 0.5
( cd $O/sm; exec timeout 20 $SM $SK/s 10123 $O/sm/mnt a.b --into $S1 $(pgrep -P $S1) -- --cache $O/sm/gpu $O/sm/cache $(pgrep -P $S2) --own a.b ) > $O/sm/gone.txt 2>&1; echo "rc $?" >> $O/sm/gone.txt
kill $S1 $S2; sleep 1; for p in $(pgrep -x storagemount); do [ "$(readlink /proc/$p/cwd)" != $O/sm ] || { echo $p; kill -KILL $p; }; done > $O/sm/left.txt; rm -r $SK
threshold() { sed "s/^ro.ahl.reserve.memory_mb=.*/ro.ahl.reserve.memory_mb=$1/" $T/device/system/product/etc/build.prop > $2; }
threshold 1 $O/any.prop   # one is kept here whatever memory the machine has, a phone's too
WORLD_MAX_S=500 world_start --ro-bind $O/any.prop /app/ahl/device/system/product/etc/build.prop; T0=$(date +%s%3N)
BL=$O/broker.log; said() { [ $(grep -cE "$1" $BL) -gt ${2:-0} ]; }; count() { grep -cE "$1" $BL; }
MADE="its zygote's socket"; ENDED="the neutral sandbox n[0-9]+ ended"
# the kept one's zygote: the only one with no uid, by the machine's numbers
kept() { local p; for p in $(world_pids '^zygote64$'); do [ -n "$(cat /proc/$p/uid_map)" ] || echo $p; done | tail -1; }
have() { KP1=$(kept); [ -n "$KP1" ]; }
apps() { local p; for p in $(world_pids "^$1\$"); do echo $p; done | head -1; }   # PACKAGE: its process
up() { sed -n 's/^PPid:[[:space:]]*//p' /proc/$1/status; }
said_by() { applog $1 | grep -a "NSP $2" | sed 's/.*NSP //'; }
here() { local p; for p in $(world_pids "$2"); do [ "$(in_world $p)" != "$1" ] || echo $p; done; }   # NUMBER REGEX: the process with that number in the world
in_world() { sed -n 's/^NSpid://p' /proc/$1/status | awk '{ print $2 }'; }   # PID: its number in the world
BP=$(here $(sed -n 's/.*broker: serving .* broker pid \([0-9]*\) .*/\1/p' $BL | head -1) .)
run() { local p=$1; shift; sh activity start-activity -W --activity-single-top -n $p/$N "$@"; }
# --- one is made as the world serves, though Android's own processes still start (n1 is the system packages' sandbox); how long after, without the time it takes itself
await 60 said "$MADE" 1 && AT=$(( $(date +%s%3N) - T0 - $(grep -E "$MADE" $BL | sed -n '2s/.*socket \([0-9]*\) ms.*/\1/p') ))
install_apks $B/hello.apk $B/isoapp.apk $B/isoapp2.apk $B/isoshare.apk $B/isoaside.apk
# in the world, as the broker: its environment, its namespaces
as_broker() { local e=(); mapfile -d '' e < <(grep -zv '^LD_' /proc/$BP/environ); nsenter -t $BP -U --preserve-credentials -m -p -- env -i "${e[@]}" "$@"; }

# --- what waits
sh activity start-activity -W -n $P/.Main > $O/start-first.txt 2>&1
# processes go on starting, in the sandbox of the app that took it: the next one comes all the same
for i in {1..20}; do have && break; sh activity stop-app $P; sh activity start-activity -W -n $P/.Main > /dev/null 2>&1; done; [ -n "$KP1" ] && AMID=yes; TURNS=$i
await 60 have; sleep 4; Z=$KP1; ZW=$(in_world $Z); BW2=$(up $Z)
sed 's/^[0-9]* [0-9]* [^ ]* //' /proc/$Z/mountinfo > $O/kept-mounts.txt; cat /proc/$Z/status > $O/kept-status.txt
for p in $(world_pids .); do [ "$(readlink /proc/$p/ns/pid 2> /dev/null)" != "$(readlink /proc/$Z/ns/pid 2> /dev/null)" ] || cat /proc/$p/comm; done > $O/kept-readable.txt 2>/dev/null
ps -o pid=,comm= --ppid $Z > $O/kept-children.txt
KNOWN=$(dumpsys activity processes | grep -cE "[ :]$ZW:")
MADE1=$(count "$MADE")
# --- the next app takes it
run $A2 --es step mark > $O/start-taken.txt 2>&1; TAKEN=$(up $(apps $A2)); cat /proc/$TAKEN/uid_map > $O/taken-map.txt; TAKENW=$(in_world $TAKEN)
grep "zygote of $A2 uid" $BL > $O/taken.txt
# --- the network
run $A2 --es step away --ei port $PORT --es abstract $ABS > /dev/null 2>&1; await 30 eval "said_by $A2 'done away' | grep -q ."
run $A --es step away --ei port $PORT --es abstract $ABS > /dev/null 2>&1; await 30 eval "said_by $A 'done away' | grep -q ."
said_by $A2 'away' > $O/away-none.txt; said_by $A 'away' > $O/away-inet.txt
NET="$(readlink /proc/self/ns/net) $(readlink /proc/$(up $(apps $A))/ns/net) $(readlink /proc/$(up $(apps $A2))/ns/net)"
# --- how many files each may have open, soft and hard, by which the kernel also counts descriptors under way
files() { awk '/^Max open files/ { print $4, $5 }' /proc/$1/limits; }
FA=$(files $(apps $A)) FB=$(files $BP); echo "app $FA, broker $FB, this session's hard limit $(ulimit -Hn)" > $O/files.txt
# --- orphans, signals
run $A2 --es step orphans > /dev/null 2>&1; await 40 eval "said_by $A2 'done orphans' | grep -q ."; said_by $A2 'orphans' > $O/orphans.txt; AFTER=$(up $(apps $A2))
# --- a sandbox that is an app's, once more: another's data into it
Z2=$(up $(apps $A2)); before=$(md5sum < /proc/$Z2/mountinfo); U=$(uidof $P); FS=$(tr '\0' '\n' < /proc/$BP/environ | sed -n 's/^AHL_STORAGE=//p'); mkdir -p $O/again; cp $O/again $H/again -r
as_broker $(tr '\0' '\n' < /proc/$BP/environ | sed -n 's/^AHL_N=//p')/bin/storagemount $FS $U $H/again $P --into $(in_world $(up $Z2)) $(in_world $Z2) -- --bind $AHL_APPS/$P/ce /data/data/$P --own $P > $O/again.txt 2>&1; echo "rc $?" >> $O/again.txt
[ "$before" = "$(md5sum < /proc/$Z2/mountinfo)" ] && SAME=yes; run $A2 --es step mark > $O/start-again.txt 2>&1; AGAIN=$(up $(apps $A2))
# --- whoever else asks the zygote that waits: AOSP's request, silence and then the end, half an assignment
cat > $O/ask.py <<'PY'
import socket, sys, time
s = socket.socket(socket.AF_UNIX); s.settimeout(20); s.connect(f"/proc/{sys.argv[1]}/root/dev/socket/zygote"); print("first", s.recv(1))
if sys.argv[2] == "request": s.sendall(b"6\n--setuid=10057\n--setgid=10057\n--runtime-args\n--target-sdk-version=36\n--nice-name=forged\nandroid.app.ActivityThread\n")
if sys.argv[2] == "half": s.sendall(b"AHL1\1\0\0\0\0\0\0\0\x20\0\0\0io.github")
if sys.argv[2] != "request": s.shutdown(socket.SHUT_WR)
try: print("then", s.recv(100))
except OSError as e: print("then", type(e).__name__)
PY
for how in request nothing half; do
  await 60 have || echo "$how: none waits" >> $O/forged.txt; Z=$KP1; n=$(count "forked by AOSP's")
  { echo "== $how"; python3 -I $O/ask.py $Z $how; await 10 eval "[ ! -d /proc/$Z ]" && echo "ended"; echo "forked $(( $(count "forked by AOSP's") - n ))"; } >> $O/forged.txt 2>&1
  sh activity stop-app $P; sh activity start-activity -W -n $P/.Main > $O/start-$how.txt 2>&1   # (each start has another made)
done
# --- an assigner that fails half way: the mounts are there, its last step is not possible
await 60 have; Z=$KP1
as_broker $(tr '\0' '\n' < /proc/$BP/environ | sed -n 's/^AHL_N=//p')/bin/storagemount $FS $U $H/again $P --into $(in_world $(up $Z)) $(in_world $Z) -- --bind $AHL_APPS/$P/ce /data/data/$P --chmod 0111 /data/none --own $P > $O/half.txt 2>&1; echo "rc $?" >> $O/half.txt
await 10 eval "[ ! -d /proc/$Z ]" && echo "ended" >> $O/half.txt
# --- the other app's directories after the assignment
run $A --es step look --es paths "a=/data/data/$A2,b=/data/user_de/0/$A2,c=/data/misc/profiles/cur/0/$A2,d=/storage/emulated/0/Android/data/$A2,own=/data/data/$A" > /dev/null 2>&1
await 30 eval "said_by $A 'done look' | grep -q ."; said_by $A 't look' > $O/look.txt
# --- rights changed: Q's uid has INTERNET by QS alone
run $Q --es step mark > $O/start-q1.txt 2>&1; NQ1=$(readlink /proc/$(up $(apps $Q))/ns/net); UQ=$(uidof $Q)
sh activity force-stop $Q; sh package uninstall $QS > $O/uninstall.txt 2>&1; run $Q --es step mark > $O/start-q2.txt 2>&1; NQ2=$(readlink /proc/$(up $(apps $Q))/ns/net)
# --- a directory of the app's that leads elsewhere: no sandbox can be made, neither at once nor again
sh activity force-stop $A2; E=$(count "zygote of uid $(uidof $A2) ended"); await 30 said "zygote of uid $(uidof $A2) ended" $((E - 1)); sleep 12
mv $AHL_APPS/$A2/de $AHL_APPS/$A2/de.kept; ln -s ../$P/ce $AHL_APPS/$A2/de; run $A2 > $O/start-stray.txt 2>&1; STRAY=$(apps $A2)
# ... the same where another waits for that sandbox too: the thread that makes the one kept ahead, held up meanwhile
AGAINST=$(grep -c "become the app's: .*did not become that of $A2 " $BL); F0=$(count "no sandbox for $A2"); await 60 have; kill -KILL $KP1; sleep 1
# (the next one waits where it says what bwrap told of its render server: that file is a pipe nobody reads yet)
used=$(for p in $(pgrep -f virgl_test_server); do readlink /proc/$p/cwd; done | grep "^$H/" | grep -o 'n[0-9]*$'); PIPES=()
for n in n{1..12}; do [[ " $(echo $used) " = *" $n "* ]] && continue; rm -f $H/run-venus-app-$n.info; mkfifo $H/run-venus-app-$n.info; PIPES+=($H/run-venus-app-$n.info); done
M0=$(count "$MADE"); sh activity start-activity -W -n $P/.Main > /dev/null 2>&1; sleep 6; [ $(count "$MADE") = $M0 ] && HELD=yes
( run $A2 > $O/start-stray2.txt 2>&1 ) & W=$!; sleep 2; for f in ${PIPES[@]}; do exec {fd}<> $f; done; rm ${PIPES[@]}; wait $W; sleep 3
BOTH=$(( $(grep -c "become the app's: .*did not become that of $A2 " $BL) - AGAINST )); SAID=$(( $(count "no sandbox for $A2") - F0 ))
rm $AHL_APPS/$A2/de; mv $AHL_APPS/$A2/de.kept $AHL_APPS/$A2/de; run $A2 --es step mark > $O/start-mended.txt 2>&1
# --- memory is short, as ActivityManagerService says it, and is not any more
await 60 have; E=$(count "$ENDED: none is kept"); sh activity memory-factor set CRITICAL > $O/memory.txt 2>&1; await 50 said "$ENDED: none is kept" $E; SHORT=$?; have && STILL=yes
sh activity memory-factor reset >> $O/memory.txt 2>&1; sh activity stop-app $P; sh activity start-activity -W -n $P/.Main > /dev/null 2>&1; await 60 have; ENOUGH=$?
# --- switched off
E=$(count "$ENDED: none is kept")
await 60 have; timeout 60 $T/own/bin/ahl sandbox am config put $ST reserve off > $O/off.txt 2>&1
await 40 said "$ENDED: none is kept" $E; OFF=$?; sleep 6; have; NONE=$?; sh activity force-stop $P; sleep 12; sh activity start-activity -W -n $P/.Main > $O/start-off.txt 2>&1
world_stop; kill $MACHINE; cp $BL $O/broker-1.log
# --- a machine below the threshold of memory: none by itself, one by the user's choice, none again once that is taken back
threshold 100000000 $O/build.prop; grep -c 'memory_mb=100000000' $O/build.prop > $O/small.txt
conf() { timeout 60 $T/own/bin/ahl sandbox am config put $ST "$@" >> $O/small.txt 2>&1; }
WORLD_MAX_S=200 world_start --ro-bind $O/build.prop /app/ahl/device/system/product/etc/build.prop
install_apks $B/hello.apk; sh activity start-activity -W -n $P/.Main > $O/start-small.txt 2>&1; sleep 12; have && SMALL=one || SMALL=none
conf reserve on; await 20 have && CHOSEN=one || CHOSEN=none; Z=$KP1
conf reserve; await 20 eval "[ ! -d /proc/${Z:-self} ]" && BACK=none || BACK=one
world_stop

[ "$(ulimit -Hn)" != unlimited ] && [ $(ulimit -Hn) -lt 65536 ] || chk "an app may have as many files open as on a device and cannot raise it, the broker twice as many ($(cat $O/files.txt))" "[ '$FA' = '32768 32768' ] && [ '${FB% *}' = 65536 ]"
chk "one is made as the world serves (${AT:-none} ms after), without an app's start" "[ ${AT:-9999} -lt 1500 ]"
chk "... taken, the next one comes while processes go on starting (after ${TURNS:-no} starts)" "[ '$AMID' = yes ]"
chk "one waits, with no uid, and nothing in it but its zygote and the process that waits for the native one ($(tr -s ' \n' ' ' < $O/kept-children.txt))" "[ \$(wc -l < $O/kept-children.txt) = 1 ] && grep -q 'zygote_next-ini' $O/kept-children.txt"
chk "nothing of any app is mounted in it" "[ \$(wc -l < $O/kept-mounts.txt) -ge 20 ] && ! grep -qE '/apps/|/data/data/|/storage/emulated|\.uid-' $O/kept-mounts.txt"
chk "ActivityManagerService knows no process of it" "[ '$KNOWN' = 0 ]"
chk "the next app's start takes it: $(sed 's/.*: the neutral/the neutral/' $O/taken.txt | head -1)" "grep -q '^Status: ok' $O/start-taken.txt && grep -qE '^ *10[0-9]+ +[0-9]+ +1$' $O/taken-map.txt && [ -n '$ZW' ] && [ '$ZW' = '$TAKENW' ]"
if own_network; then
  # (each has a network of its own; isoapp's sockets are made outside, tests/appnet.sh has the rule)
  chk "isoapp (INTERNET): only a loopback device in its own network, every process and thread" "[ \$(grep -c ' devices' $O/away-inet.txt) -ge 6 ] && ! grep ' devices' $O/away-inet.txt | grep -qv ' devices lo\$'"
  chk "... the machine's service and its abstract socket: refused" "grep -q '^away machine tcp e111' $O/away-inet.txt && grep -q '^away machine abstract e' $O/away-inet.txt && ! grep -q accepted $O/machine-heard.txt"
  chk "the namespaces: three ($NET)" "set -- $NET; [ -n \"\$3\" ] && [ \$1 != \$2 ] && [ \$1 != \$3 ] && [ \$2 != \$3 ]"
else
chk "control: isoapp (INTERNET) sees the machine's network devices and reaches its service: $(grep -m1 ' devices' $O/away-inet.txt)" "grep -qE '^away .* devices .*(e|w)[a-z0-9]+' $O/away-inet.txt && grep -q '^away machine tcp OPEN' $O/away-inet.txt"
fi
chk "isoapp2 (without): only a loopback device in its own process, every other and every thread" "[ \$(grep -c ' devices' $O/away-none.txt) -ge 6 ] && ! grep ' devices' $O/away-none.txt | grep -qv ' devices lo\$'"
chk "... it gets no namespace, no descriptor and no hold of the zygote and the others" "[ \$(grep -c ' attach ' $O/away-none.txt) -ge 2 ] && ! grep -E ' (ns|attach|join|joinpid|unshare) ' $O/away-none.txt | grep -q OPEN && ! grep ' descriptors ' $O/away-none.txt | grep -qv ' descriptors 0 '"
chk "... and reaches neither the machine's service nor its abstract socket; its own loopback device is up" "! grep '^away machine' $O/away-none.txt | grep -q OPEN && [ \$(grep -c '^away machine' $O/away-none.txt) = 2 ] && grep -q '^away machine tcp e111' $O/away-none.txt"
own_network || chk "the namespaces: the machine's for isoapp, another for isoapp2 ($NET)" "set -- $NET; [ \$1 = \$2 ] && [ -n \"\$3\" ] && [ \$3 != \$1 ]"
chk "processes whose parent ended are reaped, the app may send the first process no signal ($(cat $O/orphans.txt | head -1))" "grep -q '^orphans zombies 0 left 0 first main' $O/orphans.txt && ! grep -q '=sent' $O/orphans.txt && [ -n '$AFTER' ] && [ '$AFTER' = '$TAKEN' ]"
chk "an app's sandbox becomes no other's: refused ($(head -1 $O/again.txt)), nothing in it changed, the app goes on" "grep -q '^rc [1-9]' $O/again.txt && grep -qi 'uid_map.*not permitted' $O/again.txt && [ '$SAME' = yes ] && grep -q '^Status: ok' $O/start-again.txt && [ '$AGAIN' = '$Z2' ]"
chk "whoever asks the waiting zygote without an assignment, or half of one, gets nothing and ends it" "[ \$(grep -c '^ended' $O/forged.txt) = 3 ] && [ \$(grep -c '^forked 0' $O/forged.txt) = 3 ] && ! grep -q 'none waits' $O/forged.txt"
chk "... and the next start has another" "[ \$(cat $O/start-request.txt $O/start-nothing.txt $O/start-half.txt | grep -c '^Status: ok') = 3 ]"
chk "an assigner that fails half way ends the sandbox" "grep -q '^rc [1-9]' $O/half.txt && grep -q '^ended' $O/half.txt"
chk "an app sees nothing of another's after the assignment" "[ \$(grep -c '=e2' $O/look.txt) = 4 ] && grep 'look:own' $O/look.txt | grep -q OPEN"
chk "an app whose uid has lost INTERNET: its sandbox ends, the next is without the network" "grep -qE 'zygote of uid $UQ ended: its app has other (rights|code)' $O/broker-1.log && grep -q '^Status: ok' $O/start-q2.txt && { own_network || [ '$NQ1' = '${NET%% *}' ]; } && [ -n '$NQ1' ] && [ -n '$NQ2' ] && [ '$NQ2' != '$NQ1' ]"
chk "a sandbox that cannot be made: two tries, then the log says so ($(grep -oE 'no sandbox for [^)]*\)' $O/broker-1.log | head -1)); mended the app starts" "[ '$AGAINST' = 2 ] && grep -q 'no sandbox for $A2' $O/broker-1.log && [ -z '$STRAY' ] && grep -q '^Status: ok' $O/start-mended.txt"
chk "while memory is short none is kept, afterwards again" "[ $SHORT = 0 ] && [ -z '$STILL' ] && [ $ENOUGH = 0 ]"
chk "... the same where another waits for it as well ($BOTH tries, said $SAID times)" "[ -n '$HELD' ] && [ '$BOTH' = 2 ] && [ $SAID -ge 1 ]"
chk "storagemount without a second user namespace: says so and ends ($(tail -1 $O/sm/users.txt))" "grep -q '^rc 71' $O/sm/users.txt"
chk "... an assignment that fails before the render server's cache leaves no process ($(tail -1 $O/sm/gone.txt), left $(wc -l < $O/sm/left.txt))" "grep -q '^rc 1$' $O/sm/gone.txt && [ ! -s $O/sm/left.txt ]"
chk "no socket an app has open before its own is of the machine's network, but those handed to it: $(grep -c '^away handed' $O/away-none.txt)" "grep -q '^away inherited 0' $O/away-none.txt"
chk "switched off none is kept, an app starts the same way" "[ $OFF = 0 ] && [ $NONE != 0 ] && grep -q '^Status: ok' $O/start-off.txt"
chk "a machine below the threshold: none by itself ($SMALL), one when the user wants it ($CHOSEN), none when that is taken back ($BACK)" "grep -qx 1 $O/small.txt && [ '$SMALL $CHOSEN $BACK' = 'none one none' ] && grep -q '^Status: ok' $O/start-small.txt"
world_end

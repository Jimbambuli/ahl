#!/bin/bash
# Smoke test "robust": the broker (ahl.D) through what a long day brings, on the world without a desktop session: a log file that takes nothing (as on a full disk), large logs, a settings file with a broken character and an empty one,
# an app that opens many readers of its log and leaves them silently, sandboxes that end, a moment without free descriptors, and a needed system service that does not start.
# usage: robust.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt); robust.sh in OUTDIR: the part beside the broker
if [ "$1" = in ]; then
  for i in $(seq 3000); do [ -e $2/go ] && break; sleep 0.1; done
  exec python3 -I -c 'import os, socket, sys, time
def to(name): s = socket.socket(socket.AF_UNIX); s.settimeout(10); s.connect("/dev/socket/" + name); return s
l = [to("zygote") for i in range(3)]
print("connected", flush=True)
while not os.path.exists(sys.argv[1] + "/again"): time.sleep(0.1)
for s in l: s.close()
s = to("zygote"); s.sendall(b"1\n--query-abi-list\n")
try: print("answer", s.recv(100)[4:].decode(), flush=True)
except OSError as e: print("no answer:", e, flush=True)' $2 > $2/in.txt 2>&1
fi
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" -- "$@"
P=io.github.jimbambuli.ahl.hello; rm -f $O/go $O/again $O/in.txt
# the broker's process as seen here (the one with the thread "hals"), its threads of a name (comm: 15 characters)
broker() { local p; for p in $(pgrep -s $BW); do grep -qsx hals /proc/$p/task/*/comm && { echo $p; return; }; done; }
threads() { cat /proc/$BP/task/*/comm 2> /dev/null | grep -cE "$1"; }
fewer() { [ $(threads "$1") -le $2 ]; }
said() { applog $P | grep -qE "$1"; }   # (not waitfor: it reads every log file, one here has no end)
ended() { [ $(grep -c "system zygote: AOSP's zygote of uid $U ended" $O/broker.log) -ge $1 ]; }

WH=$(mktemp -d /tmp/ahl-world.XXXXXX); mkdir -p $WH/log $WH/broker/system
ln -s /dev/full $WH/log/audioserver.log
for n in broker device; do yes "$n: a line of an earlier day" | head -c 6000000 > $WH/log/$n.log; done
printf 'org.example.a window phone\norg.example.b note caf\351\norg.example.c bar back\n' > $WH/broker/system/app-config
world_start --setenv AHL_WORLD_IN "bash /app/ahl/broker/robust.sh in $O"
BP=$(broker); install_apks $B/hello.apk; U=$(uidof $P)
chk "a log file that takes nothing: the service's output is read on" "[ $(threads '^log audioserver') = 1 ] && grep -q 'log of audioserver: .*lines of it are lost' $O/broker.log"
await 15 eval "[ \$(stat -c %s $WL/broker.log) -lt 4200000 ] && [ \$(stat -c %s $WL/device.log) -lt 4200000 ]"
chk "broker.log and device.log over their limit begin anew, what they had is in .log.1" \
  "[ \$(stat -c %s $WL/broker.log) -lt 4200000 ] && [ \$(stat -c %s $WL/device.log) -lt 4200000 ] && [ \$(stat -c %s $WL/broker.log.1) -ge 6000000 ] && [ \$(stat -c %s $WL/device.log.1) -ge 6000000 ]"
chk "app settings with a broken character are read, the others kept" "grep -aqx 'org.example.a size 412x732' $H/broker/system/app-config && grep -aqx 'org.example.c bar back' $H/broker/system/app-config && grep -aq '^org.example.b note caf' $H/broker/system/app-config"

# readers of its log: 40 at once
start main1 $P/.Main; sh activity broadcast -a io.github.jimbambuli.ahl.LOGREADERS -n $P/.Rcv --ei n 40 >> $O/drive.txt 2>&1 &   # (returns once the app has closed them)
N1=0; for i in $(seq 150); do n=$(threads "^logdr (reader|$U-)"); [ $n -le $N1 ] || N1=$n; ! said 'RCV .* logreaders 40' || break; sleep 0.1; done   # the most at a time
wait $!
chk "an app opens 40 readers of its log: 16 are served ($N1 threads; $(applog $P | grep -ao 'logreaders 40.*'))" "[ $N1 -ge 16 ] && [ $N1 -le 17 ] && applog $P | grep -aq 'logreaders 40 kept 16'"
await 15 fewer "^logdr (reader|$U-)" 0; N2=$(threads "^logdr (reader|$U-)")
chk "... closed again without another line of the app: none is left ($N2 threads)" "[ $N2 = 0 ]"
# sandboxes that end
for i in 1 2 3; do sh activity force-stop $P; await 40 ended $i; [ $i = 3 ] || start again$i $P/.Main; done; sleep 2
N3=$(threads "^logdr $U|^${P: -15}\$")   # (the log's and "zygote ends PACKAGE": of a name with a dot its last 15 characters)
chk "three sandboxes of the app ended: no thread of theirs is left ($N3)" "ended 3 && [ $N3 = 0 ]"
# no free descriptor for a moment, while someone connects to the zygote's socket
HARD=$(awk '/Max open files/ {print $5}' /proc/$BP/limits); SOFT=$(awk '/Max open files/ {print $4}' /proc/$BP/limits)
prlimit --pid $BP --nofile=8:$HARD; touch $O/go; await 10 test -s $O/in.txt; sleep 1; prlimit --pid $BP --nofile=$SOFT:$HARD; touch $O/again; await 20 grep -q answer $O/in.txt
sh activity force-stop $P; timeout 60 $T/own/bin/ahl sandbox am cmd cmd activity start-activity -W -n $P/.Main > $O/start-after.txt 2>&1
chk "after a moment without free descriptors ($(tr '\n' ' ' < $O/in.txt)) the zygote's socket answers and apps start" "grep -q '^answer [a-z]' $O/in.txt && grep -q '^Status: ok' $O/start-after.txt"
cp $O/broker.log $O/broker-1.log; WKEEP=1 world_stop; rm -f $H/log/audioserver.log

V=$H/broker/system/users/0/ahl_settings_version; cat $V > $O/version.txt; : > $V
WH=$H world_start
chk "an empty version file: the settings' upgrade runs and writes it again" "[ -n \"\$(cat $V)\" ] && cmp $V $O/version.txt && ! grep -q 'step settingsupgrade FAILED' $O/broker.log"
cp $O/broker.log $O/broker-2.log; WKEEP=1 world_stop

grep -v '^step installer' $B/system-services.txt > $O/services.txt
( WORLD_START_S=100; WH=$H; world_start --ro-bind $O/services.txt /app/ahl/broker/system-services.txt; echo "it serves"; touch $O/done; sleep 5; kill -KILL -- -$BW ) > $O/start3.txt 2>&1
sed -i '/^FAIL the world serves/d' $O/summary.txt   # what this world is for
chk "without a service it needs the world ends and says which" "! grep -q 'it serves' $O/start3.txt && grep -q 'the world ended before it served' $O/start3.txt && grep -q 'service step \"pms\" failed, without which nothing runs' $O/broker.log"
rm -f $O/done; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf --one-file-system $H
world_end

# Smoke test "adbd" (sourced by pkg.sh): AOSP's adbd is a CTS test world's alone (tests/cts/adbd, in the tree's test part). Not in a normal world; not from a tree without the test part (the Flatpak's), whatever its environment says; in a test world an adb client gets shell, install, push, pull, logcat, the debuggable apps' JDWP and reboot, with the shell's rights and no port.
ok=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
rm -f $O/summary.txt
P=io.github.jimbambuli.ahl.st DP=io.github.jimbambuli.ahl.stdbg BL=$AHL_HOME/log/broker.log
. $T/broker/layout.sh; ahl_layout $AHL_HOME
box() { local t=$1; shift; AHL_TREE=$t AHL_B=$t/broker bash $t/broker/box.sh "$@"; }
# this test's processes of a program (its sandboxes show this directory's files)
mine() { local p; for p in $(pgrep -u $(id -u) -f "$1"); do grep -qF "${O#/home}/run/ahl/" /proc/$p/mountinfo /proc/$p/environ 2> /dev/null && echo $p; done; }
prop() { local p; p=$(mine '^/system/bin/app_process64 .*ahl\.D broker' | head -1); nsenter -t $p -U -m --preserve-credentials env -i /system/bin/getprop $1; }
stopworld() { $CLI stop > /dev/null 2>&1; for i in $(seq 100); do flock -n $AHL_HOME/broker.lock true && return; sleep 0.1; done; }
apps() { $1/broker/ahl --install $T/broker/st.apk; $1/broker/ahl --install $T/broker/st_dbg.apk; $1/broker/ahl start $P; $1/broker/ahl start $DP; }
none() {   # TREE WHAT: no adbd, nothing of it
  chk "$2: init.svc.adbd is stopped" '[ "$(prop init.svc.adbd)" = stopped ]'
  chk "$2: no address for adbd, no adbd, no socket of it" '[ -z "$(prop service.adb.listen_addrs)" ] && [ -z "$(mine ^/apex/com.android.adbd/bin/adbd)" ] && [ ! -e $AHL_SHELL/adbd.sock ] && [ ! -e $AHL_SHELL/jdwp.sock ]'
  r=0; box $1 adbd > $O/box-adbd.txt 2>&1 < /dev/null || r=$?
  chk "$2: box.sh adbd is refused" '[ $r = 2 ]'
  AHL_BOX_TRACE=1 box $1 am cmd dumpsys -l > /dev/null 2> $O/trace.txt
  chk "$2: the shell has no socket to read the log" 'grep -q "/dev/socket/logdw" $O/trace.txt && ! grep -q logdr $O/trace.txt'
  chk "$2: a debuggable app's JDWP stays with the broker" 'waitlog $BL "jdwp: process $DP pid" 20'
}
$CLI boot; apps $T > $O/apps1.txt 2>&1
none $T "a normal world of a test tree"
stopworld
# the tree as the Flatpak has it: without device/test
N=$O/tree; mkdir -p $N/device; for e in $T/*; do [ ${e##*/} = device ] || ln -s $(readlink -f $e) $N/${e##*/}; done
for e in $T/device/*; do [ ${e##*/} = test ] || cp -a --reflink=auto $e $N/device/; done
export AHL_TEST_ADBD=1
AHL_TREE=$N $N/broker/ahl boot; AHL_TREE=$N apps $N > $O/apps2.txt 2>&1
none $N "a tree without the test part, AHL_TEST_ADBD=1"
stopworld
# a test world and an adb server of its own, in a network namespace of its own, without USB
mkdir -p $O/adbhome/.android $AHL_SHELL/misc/adb; export HOME=$O/adbhome ADB_MDNS_AUTO_CONNECT=0 ADB_USB=0 ADB_EMU=0
AD=$(readlink -f $T/device)/test/host/adb; $AD keygen $HOME/.android/adbkey; cp $HOME/.android/adbkey.pub $AHL_SHELL/misc/adb/adb_keys
$CLI boot; box $T adbd > $O/adbd.txt 2>&1 < /dev/null & BA=$!
for i in $(seq 300); do [ -S $AHL_SHELL/adbd.sock ] && break; sleep 0.1; done
AP=$(mine ^/apex/com.android.adbd/bin/adbd | head -1)
chk "a test world: adbd has a network namespace of its own and no port in it" '[ -n "$AP" ] && [ "$(readlink /proc/$AP/ns/net)" != "$(readlink /proc/self/ns/net)" ] && [ $(cat /proc/$AP/net/tcp /proc/$AP/net/tcp6 /proc/$AP/net/udp | grep -c ": ") = 0 ]'
chk "... no capability and none to be had" '[ $(grep -cE "^Cap(Inh|Prm|Eff|Amb):.0*$|^NoNewPrivs:.1" /proc/$AP/status) = 5 ]'
cat > $O/client.sh <<'IN'
S=localfilesystem:$1/adbd.sock; AD=$2 T=$3 O=$4 P=$5 DP=$6; export ANDROID_SERIAL=$S
a() { timeout 60 $AD "$@"; }
a start-server; for i in $(seq 60); do a connect $S | grep -q '^connected\|already' && a get-state && break; sleep 0.5; done
for i in $(seq 60); do [ "$(a shell getprop sys.boot_completed)" = 1 ] && break; sleep 0.5; done
a shell 'id -u; echo err >&2; exit 7' > $O/c-shell.txt 2> $O/c-shell.err; echo "rc $?" >> $O/c-shell.txt
a install -r $T/broker/st_dbg.apk > $O/c-install.txt 2>&1
a shell am start -W -n $P/$P.Main > $O/c-start.txt 2>&1; a shell am start -W -n $DP/$P.Main >> $O/c-start.txt 2>&1
timeout 5 $AD jdwp > $O/c-jdwp.txt; a shell dumpsys activity processes > $O/c-ps.txt
a push $AD /data/local/tmp/x > $O/c-push.txt 2>&1; a pull /data/local/tmp/x $O/c-pull > /dev/null 2>&1; cmp $AD $O/c-pull && echo same >> $O/c-push.txt
a push $T/data/bus.conf /sdcard/ahladbd/new/ahl-adbd.txt > $O/c-sdcard.txt 2>&1; a shell cat /sdcard/ahladbd/new/ahl-adbd.txt | cmp - $T/data/bus.conf && echo same >> $O/c-sdcard.txt
a logcat -d -t 200 > $O/c-logcat.txt 2>&1
{ a root; a remount; a shell pm create-user u2; } > $O/c-refused.txt 2>&1
a shell df /sdcard > $O/c-df.txt 2>&1
a reboot; echo "rc $?" > $O/c-reboot.txt; for i in $(seq 100); do [ "$(a get-state 2> /dev/null)" = device ] || break; sleep 0.1; done; a kill-server
IN
bwrap --ro-bind / / --bind $O $O --dev /dev --proc /proc --tmpfs /tmp --unshare-net --unshare-pid --die-with-parent bash $O/client.sh $AHL_SHELL $AD $T $O $P $DP > $O/client.txt 2>&1
chk "adb shell: uid 2000, both streams, the exit status" '[ "$(tr "\n" " " < $O/c-shell.txt)" = "2000 rc 7 " ] && grep -qx err $O/c-shell.err'
chk "adb install" 'grep -qx Success $O/c-install.txt'
chk "adb push and pull" 'grep -qx same $O/c-push.txt'
chk "adb push to the shared storage, its directories made" 'grep -qx same $O/c-sdcard.txt'
chk "df of the shared storage: its file system's space" 'tail -n +2 $O/c-df.txt | grep -qE " [1-9][0-9]* +[0-9]+ +[1-9][0-9]* "'
chk "adb logcat reads the world's log" 'grep -q " ActivityTaskManager:\| ActivityManager:" $O/c-logcat.txt'
chk "adb jdwp: the debuggable app with the pid ActivityManager knows, no other process" '[ $(grep -c . $O/c-jdwp.txt) = 1 ] && grep -q "ProcessRecord{[^ ]* $(cat $O/c-jdwp.txt):$DP/" $O/c-ps.txt && grep -q "ProcessRecord{[^ ]* [0-9]*:$P/" $O/c-ps.txt'
chk "adb root, remount and another user are refused" 'grep -q "cannot run as root in production builds" $O/c-refused.txt && grep -q "remount: inaccessible" $O/c-refused.txt && grep -q "couldn.t create User" $O/c-refused.txt'
for i in $(seq 200); do flock -n $AHL_HOME/broker.lock true && break; sleep 0.1; done
chk "adb reboot ends the world, which starts again" 'flock -n $AHL_HOME/broker.lock true && $CLI boot && [ "$(prop init.svc.adbd)" = stopped ]'
kill $BA 2> /dev/null; wait $BA
cat $O/summary.txt
[ $ok = 0 ]

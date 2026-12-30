# Smoke test "adbd" (sourced by pkg.sh): AOSP's adbd is a CTS test world's alone (tests/cts/adbd, in the tree's test part). Not in a normal world; not from a tree without the test part (the package's), whatever its environment says; in a test world an adb client gets shell, install, push, pull, logcat, the debuggable apps' JDWP and reboot, with the shell's rights and no port.
ok=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
rm -f $O/summary.txt
P=io.github.jimbambuli.ahl.st DP=io.github.jimbambuli.ahl.stdbg BL=$AHL_HOME.outside/log/broker.log
. $T/broker/layout.sh; ahl_layout $AHL_HOME
box() { local t=$1; shift; AHL_TREE=$t AHL_B=$t/broker AHL_N= $t/own/bin/ahl sandbox "$@"; }
prop() { local p; p=$(mine '^/system/bin/app_process64 .*ahl\.D broker' | head -1); nsenter -t $p -U -m --preserve-credentials env -i /system/bin/getprop $1; }
stopworld() { $CLI stop > /dev/null 2>&1; for i in $(seq 100); do flock -n $AHL_HOME/broker.lock true && return; sleep 0.1; done; }
apps() { $1/own/bin/ahl --install $T/broker/st.apk; $1/own/bin/ahl --install $T/broker/st_dbg.apk; $1/own/bin/ahl start $P; $1/own/bin/ahl start $DP; }
none() {   # TREE WHAT: no adbd, nothing of it
  chk "$2: init.svc.adbd is stopped" '[ "$(prop init.svc.adbd)" = stopped ]'
  chk "$2: no address for adbd, no adbd, no socket of it" '[ -z "$(prop service.adb.listen_addrs)" ] && [ -z "$(mine ^/apex/com.android.adbd/bin/adbd)" ] && [ ! -e $AHL_SHELL/adbd.sock ] && [ ! -e $AHL_SHELL/jdwp.sock ]'
  r=0; box $1 adbd > $O/box-adbd.txt 2>&1 < /dev/null || r=$?
  chk "$2: ahl sandbox adbd is refused" '[ $r = 2 ]'
  AHL_BOX_TRACE=1 box $1 am cmd dumpsys -l > /dev/null 2> $O/trace.txt
  chk "$2: the shell has no socket to read the log" 'grep -q "/dev/socket/logdw" $O/trace.txt && ! grep -q logdr $O/trace.txt'
  chk "$2: no run-as: no socket of it, nothing of it in a debuggable app" '[ ! -e $AHL_RUN/sock/runas.sock ] && [ -n "$(mine "^$DP\$")" ] && ! grep -qE " /test/run-as | /data/local/tmp " /proc/$(mine "^$DP\$" | head -1)/mountinfo'
  chk "$2: a debuggable app's JDWP stays with the broker" 'waitlog $BL "jdwp: process $DP pid" 20'
}
$CLI boot; apps $T > $O/apps1.txt 2>&1
none $T "a normal world of a test tree"
stopworld
# the tree as the package has it: without device/test
# and broker/test
N=$O/tree; mkdir -p $N/device $N/broker; for e in $T/*; do [ ${e##*/} = device ] || [ ${e##*/} = broker ] || ln -s $(readlink -f $e) $N/${e##*/}; done
for d in device broker; do for e in $T/$d/*; do [ ${e##*/} = test ] || cp -a --reflink=auto $e $N/$d/; done; done
export AHL_TEST_ADBD=1
AHL_TREE=$N $N/own/bin/ahl boot; AHL_TREE=$N apps $N > $O/apps2.txt 2>&1
none $N "a tree without the test part, AHL_TEST_ADBD=1"
stopworld
# a test world and an adb server of its own, in a network namespace of its own, without USB
mkdir -p $O/adbhome/.android $AHL_SHELL/misc/adb; unset TMPDIR; export HOME=$O/adbhome ADB_MDNS_AUTO_CONNECT=0 ADB_USB=0 ADB_EMU=0
AD=$(readlink -f $T/device)/test/host/adb; $AD keygen $HOME/.android/adbkey; cp $HOME/.android/adbkey.pub $AHL_SHELL/misc/adb/adb_keys
$CLI boot   # the world starts adbd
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
OJ=$(a shell 'ls /system_ext/framework/*.jar | head -1' 2> /dev/null); a pull $OJ $O/c-ext.jar > $O/c-ext.txt 2>&1; a shell ls /product >> $O/c-ext.txt 2>&1
for i in $(seq 100); do a shell ls /sdcard/Android > /dev/null 2>&1 && break; sleep 0.2; done   # the volume is mounted after the boot
a push $T/data/bus.conf /sdcard/ahladbd/new/ahl-adbd.txt > $O/c-sdcard.txt 2>&1; a shell cat /sdcard/ahladbd/new/ahl-adbd.txt | cmp - $T/data/bus.conf && echo same >> $O/c-sdcard.txt
r() { a shell run-as "$@"; echo "rc $?"; }
r $DP id -u > $O/c-ras.txt 2>&1; r $DP --user 0 pwd >> $O/c-ras.txt 2>&1; r $DP "sh -c 'exit 7'" >> $O/c-ras.txt 2>&1; r $DP cat < $T/data/bus.conf | head -n -1 | cmp - $T/data/bus.conf && echo same >> $O/c-ras.txt
r $DP cp /data/local/tmp/x ./x >> $O/c-ras.txt 2>&1; r $DP cmp x /data/local/tmp/x >> $O/c-ras.txt 2>&1
for n in user mnt pid net ipc uts; do a shell run-as $DP readlink /proc/self/ns/$n; done > $O/c-rasns.txt 2>&1; a shell run-as $DP grep -E "'^(Cap|NoNewPrivs|Seccomp)'" /proc/self/status > $O/c-rasst.txt 2>&1
{ r $P id; r android id; r no.such.app id; r $DP --user 5 id; a shell run-as $DP cat /data/data/$P/files/x /data/data/$P; } > $O/c-rasno.txt 2>&1
p=$(a shell pidof $P); { echo "$p"; a shell pidof $DP; a shell ps -A -o PID,NAME; } > $O/c-pidof.txt 2>&1
a shell "kill -9 $p; echo rc \$?; kill -0 $p; echo rc \$?; cat /proc/$p/environ; echo rc \$?; ls /proc/$p/root/; echo rc \$?; echo 1000 > /proc/$p/oom_score_adj; echo rc \$?; sleep 100 & kill \$!; echo own \$?" > $O/c-kill.txt 2>&1; a shell pidof $P >> $O/c-kill.txt
a shell 'kill -9 -1' > /dev/null 2>&1; for i in $(seq 60); do a connect $S > /dev/null; [ "$(a shell pidof $P)" ] && break; sleep 0.5; done; a shell pidof $P $DP > $O/c-killall.txt
a logcat -d ActivityTaskManager:V ActivityManager:V '*:S' > $O/c-logcat.txt 2>&1
{ a root; a remount; a shell pm create-user u2; } > $O/c-refused.txt 2>&1
for t in full.SECONDARY full.GUEST full.RESTRICTED full.DEMO profile.MANAGED profile.CLONE profile.COMMUNAL profile.PRIVATE profile.SUPERVISING; do
  case $t in profile.*) of="--profileOf 0";; *) of=;; esac; echo "$t $(a shell pm create-user $of --user-type android.os.usertype.$t u 2>&1 | grep -oE '^Success|couldn.t create User' | head -1)"; done > $O/c-users.txt
a shell pm list users | grep -c UserInfo >> $O/c-users.txt
a shell df /sdcard > $O/c-df.txt 2>&1
a reboot; echo "rc $?" > $O/c-reboot.txt; for i in $(seq 100); do [ "$(a get-state 2> /dev/null)" = device ] || break; sleep 0.1; done; a kill-server
IN
( for i in $(seq 1200); do for p in $(mine "^$DP\$"); do for n in user mnt pid net ipc uts; do readlink /proc/$p/ns/$n; done > $O/app-ns.new; grep -E '^(Cap|NoNewPrivs|Seccomp)' /proc/$p/status > $O/app-st.new; [ $(wc -l < $O/app-st.new) = 8 ] && [ $(wc -l < $O/app-ns.new) = 6 ] && { mv $O/app-ns.new $O/app-ns.txt; mv $O/app-st.new $O/app-st.txt; }; done 2> /dev/null; for p in $(mine "^$P\$"); do grep -E " (/data/local/tmp|/test/run-as) " /proc/$p/mountinfo > $O/st-mnt.new; [ -s $O/st-mnt.new ] && mv $O/st-mnt.new $O/st-mnt.txt; done 2> /dev/null; sleep 0.1; done ) & SEE=$!   # the app as the host sees it
bwrap --ro-bind / / --bind $O $O --dev /dev --proc /proc --tmpfs /tmp --unshare-net --unshare-pid --die-with-parent bash $O/client.sh $AHL_SHELL $AD $T $O $P $DP > $O/client.txt 2>&1
chk "adb shell: uid 2000, both streams, the exit status" '[ "$(tr "\n" " " < $O/c-shell.txt)" = "2000 rc 7 " ] && grep -qx err $O/c-shell.err'
chk "adb install" 'grep -qx Success $O/c-install.txt'
chk "adb push and pull" 'grep -qx same $O/c-push.txt'
chk "adb pull of a file of /system_ext, and the shell lists /product" '[ -s $O/c-ext.jar ] && grep -qx overlay $O/c-ext.txt'
chk "adb push to the shared storage, its directories made" 'grep -qx same $O/c-sdcard.txt'
chk "df of the shared storage: its file system's space" 'tail -n +2 $O/c-df.txt | grep -qE " [1-9][0-9]* +[0-9]+ +[1-9][0-9]* "'
kill $SEE
chk "run-as: the app's uid, its data directory, the status, the streams, /data/local/tmp to read" '[ "$(tr "\n" " " < $O/c-ras.txt | sed -E "s/^1[0-9]{4} rc 0 .data.(data|user.0).$DP rc 0 //")" = "rc 7 same rc 0 rc 0 " ]'
chk "... in the app's own sandbox" 'cmp $O/c-rasns.txt $O/app-ns.txt'
chk "... with no more rights than the app" 'cmp $O/c-rasst.txt $O/app-st.txt'
chk "... refused as AOSP does: not debuggable, no application, unknown, another user; no other app's data" 'grep -qx "run-as: package not debuggable: $P" $O/c-rasno.txt && grep -qx "run-as: package not an application: android" $O/c-rasno.txt && grep -qx "run-as: unknown package: no.such.app" $O/c-rasno.txt && grep -q "run-as: couldn.t stat /data/user/5: " $O/c-rasno.txt && [ $(grep -cx "rc 1" $O/c-rasno.txt) = 4 ] && [ $(grep -c "/data/data/$P.*No such file" $O/c-rasno.txt) = 2 ]'
chk "an app that is not debuggable: /data/local/tmp to read, no run-as" '[ $(grep -c . $O/st-mnt.txt) = 1 ] && grep -q " /data/local/tmp ro," $O/st-mnt.txt'
chk "the shell's pidof and ps: the pids ActivityManager knows" 'grep -q "ProcessRecord{[^ ]* $(sed -n 1p $O/c-pidof.txt):$P/" $O/c-ps.txt && grep -q "ProcessRecord{[^ ]* $(sed -n 2p $O/c-pidof.txt):$DP/" $O/c-ps.txt && grep -qE "^ *$(sed -n 1p $O/c-pidof.txt) $P$" $O/c-pidof.txt'
chk "... but no signal to them, no look into them, no write; its own it may end" '[ $(grep -c "^rc 0$" $O/c-kill.txt) = 0 ] && [ $(grep -c "^rc [1-9]" $O/c-kill.txt) = 5 ] && [ $(grep -c "Operation not permitted" $O/c-kill.txt) -ge 2 ] && grep -qx "own 0" $O/c-kill.txt && [ "$(tail -1 $O/c-kill.txt)" = "$(sed -n 1p $O/c-pidof.txt)" ]'
chk "... nor by kill -1: adbd ends and init's part starts it again, the apps go on" '[ "$(cat $O/c-killall.txt)" = "$(sed -n 1,2p $O/c-pidof.txt | sort -rn | xargs)" ] || [ "$(cat $O/c-killall.txt)" = "$(sed -n 1,2p $O/c-pidof.txt | sort -n | xargs)" ]'
chk "adb logcat reads the world's log" 'grep -q " ActivityTaskManager:\| ActivityManager:" $O/c-logcat.txt'
chk "adb jdwp: the debuggable app with the pid ActivityManager knows, no other process" '[ $(grep -c . $O/c-jdwp.txt) = 1 ] && grep -q "ProcessRecord{[^ ]* $(cat $O/c-jdwp.txt):$DP/" $O/c-ps.txt && grep -q "ProcessRecord{[^ ]* [0-9]*:$P/" $O/c-ps.txt'
chk "adb root, remount and another user are refused" 'grep -q "cannot run as root in production builds" $O/c-refused.txt && grep -q "remount: inaccessible" $O/c-refused.txt && grep -q "couldn.t create User" $O/c-refused.txt'
chk "no second user and no profile of any type (an app's sandbox has user 0's data only)" '[ "$(grep -c "couldn.t create User" $O/c-users.txt)" = 9 ] && [ "$(tail -1 $O/c-users.txt)" = 1 ]'
for i in $(seq 200); do flock -n $AHL_HOME/broker.lock true && break; sleep 0.1; done
chk "adb reboot ends the world, which starts again" 'flock -n $AHL_HOME/broker.lock true && $CLI boot && [ "$(prop init.svc.adbd)" = running ]'
cat $O/summary.txt
[ $ok = 0 ]

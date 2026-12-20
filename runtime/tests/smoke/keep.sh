#!/bin/bash
# Smoke test "keep": an app's files are kept over a restart of the world (open item 3t), started as sysserv starts it:
#  - io.github.jimbambuli.ahl.systest (step keep), installed through PackageManagerService and started through
#    ActivityManagerService, writes a media file (its APK's tone880.mp3) into its own storage (filesDir) and into its
#    directory of the shared storage (getExternalFilesDir(DIRECTORY_MOVIES): where an app such as a video library keeps
#    its downloads) and opens each with MediaPlayer;
#  - the world ends and starts again on its data (as the next start of ahl); the app, started again, finds both
#    files and opens them as before. The shared storage is the world's emulated volume (StorageManagerService, the vold
#    stand-in), user 0's at the data directory's storage/0.
#  - the records of an app's process ends are kept too, with the pid the app knew its process by: isoapp (tests/apps/isotest
#    NsProbe) ends its process with a signal, the system writes its records (AppExitInfoTracker writes them when a package
#    is removed: hello, installed for that), and in the next world the app reads the same record, with its own number of
#    the process, not the system's (AHL 8.3 §5, aosp/patches frameworks-base-0030).
# usage: keep.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); ok=0; : > $O/summary.txt; B=$T/broker
rm -f $O/done
H=$(mktemp -d /tmp/ahl-keep.XXXXXX)   # short: its sockets' paths have at most 108 bytes
mkdir -p $O/xdg $O/home; chmod 700 $O/xdg
export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/session_bus
unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind-try /dev/udmabuf /dev/udmabuf --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H
  --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk)   # as part sysserv
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
world() {   # world N: the world on the data of $H (N: its logs' suffix), returns when the broker serves
  setsid nice -n 19 "${SB[@]}" bash -c 'bash /app/ahl/broker/device-world.sh & w=$!
    for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
    env -i /system/bin/logcat -b all > '$O'/logcat'$1'.txt 2>&1 &
    for i in $(seq '$(( ${AHL_PART_LIMIT:-180} * 10 ))'); do [ -e '$O'/done ] && break; kill -0 $w || break; sleep 0.1; done
    kill $w; wait $w' > $O/broker$1.log 2>&1 & BW=$!
  for i in $(seq 1200); do grep -q 'broker: serving /' $O/broker$1.log && break; kill -0 $BW 2>/dev/null || break; sleep 0.1; done
}
world_end() {   # the world ends (as ahl's): up to 10 s, under load a killed process takes a while to end (A1-1)
  touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
  kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done; rm -f $O/done
}
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
P=io.github.jimbambuli.ahl.systest
sh() { timeout 120 bash $B/box.sh am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS (Shell: cmd)
run() {   # run N: start the app's step keep, wait for its end, its lines to $O/appN.log
  sh activity start-activity -W -n $P/.Main --es io.github.jimbambuli.ahl.steps keep > $O/start$1.txt 2>&1
  for i in $(seq 600); do grep -qs 'SYS done' $H/log/$P.log && break; sleep 0.1; done
  { cat $H/log/$P.log 2>/dev/null; sed -n 's/.* System\.\(out\|err\): \(SYS .*\)$/\2/p' $O/logcat$1.txt; } | grep '^.*SYS ' > $O/app$1.log
  mv $H/log/$P.log $O/app$1.raw.log 2>/dev/null
}
A=io.github.jimbambuli.ahl.isoapp N=io.github.jimbambuli.ahl.isotest.NsProbe
nsp() { grep -ah 'NSP ' $H/log/$A.log.1 $H/log/$A.log 2>/dev/null | sed 's/.*NSP /NSP /'; }   # isoapp's lines
probe() {   # probe STEP COUNT: NsProbe's step, until its COUNT-th "done" line
  sh activity start-activity -W --activity-single-top -n $A/$N --es step $1 >> $O/start-probe.txt 2>&1
  for i in $(seq 300); do [ $(nsp | grep -c "^NSP done $1 $A\$") -ge $2 ] && break; sleep 0.1; done
}
world 1
sh package install -S $(stat -c %s $B/systest.apk) < $B/systest.apk > $O/install.txt 2>&1
run 1
for a in isoapp hello; do sh package install -S $(stat -c %s $B/$a.apk) < $B/$a.apk >> $O/install.txt 2>&1; done
probe mark 1
# the process as the app numbers it, and as the system does (the broker's log of its fork)
IA=$(nsp | sed -n "s/^NSP system $A getMyMemoryState pid \([0-9]*\) .*/\1/p" | tail -1)
PA=$(sed -n "s/.*system zygote: $A uid [0-9]* seq [0-9]* forked by AOSP.s zygote as pid $IA, here \([0-9]*\) .*/\1/p" $O/broker1.log | tail -1)
probe die 1
for i in $(seq 100); do grep -aqE "Process $A \\(pid $PA\\) has died" $O/logcat1.txt && break; sleep 0.1; done
sleep 1   # the zygote's report is joined to the record (AppExitInfoTracker's handler)
probe mark 2; nsp | grep '^NSP exits' | tail -1 > $O/exits1.txt
sh package uninstall io.github.jimbambuli.ahl.hello > $O/uninstall-hello.txt 2>&1   # the records are written
for i in $(seq 100); do [ -s $H/broker/system/procexitstore/ahl-inner-pids ] && break; sleep 0.1; done
ls -l $H/broker/system/procexitstore > $O/procexitstore.txt 2>&1; cat $H/broker/system/procexitstore/ahl-inner-pids >> $O/procexitstore.txt 2>&1
echo "killed $A inner $IA outer $PA" > $O/exits.txt
world_end
world 2
run 2
probe mark 3; nsp | grep '^NSP exits' | tail -1 > $O/exits2.txt
world_end
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
chk "the shell installs the app through PackageManagerService, ActivityManagerService starts it" "grep -q '^Success' $O/install.txt && grep -q 'system zygote: $P uid [0-9]* seq [0-9]* forked' $O/broker1.log"
for w in internal external; do
  chk "$w: the app writes the media file and MediaPlayer opens it" "grep -q 'SYS keep $w wrote ' $O/app1.log && grep -q 'SYS keep $w opened .* duration [1-9][0-9]* ms' $O/app1.log"
  chk "$w: after a restart of the world the app finds the file (not written again) and MediaPlayer opens it" "! grep -q 'SYS keep $w wrote ' $O/app2.log && grep -q 'SYS keep $w opened .* duration [1-9][0-9]* ms' $O/app2.log"
done
chk "the shared storage is StorageManagerService's emulated volume, mounted at /storage/emulated/0 (both starts)" "grep -q 'SYS keep external storage mounted /storage/emulated/0\$' $O/app1.log && grep -q 'SYS keep external storage mounted /storage/emulated/0\$' $O/app2.log"
chk "the external file is in the data directory's shared storage of user 0 (storage/0/Android/data/PKG)" "[ -s $H/storage/0/Android/data/$P/files/Movies/keep.mp3 ]"
grep -h 'SYS keep' $O/app1.log $O/app2.log >> $O/summary.txt
chk "an app's process ended by a signal: its record names it by the app's own pid, as signaled" "[ -n '$IA' ] && [ -n '$PA' ] && [ '$IA' != '$PA' ] && grep -qE '^NSP exits $A (.*,)?$IA:2:9,' $O/exits1.txt"
chk "after a restart of the world the app reads the same record, with its own pid of that process, not the system's" \
  "grep -q ' $IA\$' $O/procexitstore.txt && grep -qE '^NSP exits $A (.*,)?$IA:2:9,' $O/exits2.txt && ! grep -qE '^NSP exits $A (.*,)?$PA:' $O/exits2.txt"
chk "every process ended with the broker" "! pgrep -s $BW > /dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H
cat $O/summary.txt; exit $ok

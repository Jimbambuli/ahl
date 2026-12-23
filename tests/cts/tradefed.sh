#!/bin/bash
# AOSP's cts-tradefed, unchanged, over N test worlds of an assembled tree as its adb devices (device.sh). A thin layer: it gives Tradefed
# the devices and says nothing about modules or tests; those are chosen with Tradefed's own options.
# adb server, Tradefed and its devices' sockets are in a network namespace of their own without USB: no port of the machine, never the
# user's adb server or phones.
# usage: tradefed.sh TREE ANDROID-CTS OUTDIR WORLDS [run commandAndExit PLAN OPTIONS...]    without a command: OUTDIR/run.sh is run there, else a shell
#   WORLDS: how many plain worlds, or each one's kind (session.sh): plain,net,bt; the first is localfilesystem:/tmp/w1 (Tradefed's -s) and so on
#   ANDROID-CTS: a suite directory (tools/, lib64/, jdk/, testcases/, empty results/ and logs/); its results are in OUTDIR/results, its logs in OUTDIR/logs
T=$(readlink -f $1) A=$(readlink -f $2); mkdir -p $3; O=$(readlink -f $3) W=$4; shift 4; export CTSD=$(cd "$(dirname "$0")" && pwd -P)
export LANG=en_US.UTF-8 LANGUAGE=en_US; unset LC_ALL LC_MESSAGES   # as CTS sets a device up
export AHL_STARTER_APK=${AHL_STARTER_APK-$T/broker/ststarter.apk}
if [[ $W =~ ^[0-9]+$ ]]; then K=(); for i in $(seq $W); do K+=(plain); done; else IFS=, read -r -a K <<< "$W"; fi; N=${#K[@]}
ulimit -u 40000
mkdir -p $O/home/.android $O/results $O/logs; rm -f $O/w*/stop
ADB=$A/tools/adb; [ -f $O/home/.android/adbkey ] || HOME=$O/home $ADB keygen $O/home/.android/adbkey 2> /dev/null
export AHL_ADB_KEY=$O/home/.android/adbkey.pub
WP=()
for i in $(seq $N); do bash $CTSD/session.sh ${K[i-1]} $T $O/w$i $CTSD/device.sh > $O/w$i.txt 2>&1 & WP+=($!); done
finish() { local i; for i in $(seq $N); do touch $O/w$i/stop; done; wait "${WP[@]}"; }
# a run that is ended (watchdog, ^C) ends its worlds too: a world is a session of its own, and the group's end would end this script first (as cts.sh)
stop_worlds() { local i w; for i in $(seq $N); do touch $O/w$i/stop; w=$O/w$i/run/ahl; [ -e $w/broker.lock ] && AHL_HOME=$w setsid timeout 60 bash $T/broker/ahl stop < /dev/null > /dev/null 2>&1 & done; }
trap 'stop_worlds; exit 143' TERM INT HUP
cat > $O/inner.sh <<'IN'
# inside the namespace: the adb server, its devices, Tradefed
export DISABLE_CLEARCUT=1 JAVA_TOOL_OPTIONS=-Duser.home=$HOME PATH=$A/tools:$PATH ADB_MDNS_AUTO_CONNECT=0 ADB_EMU=0 ADB_USB=0
adb start-server
for i in $(seq $N); do for s in $(seq 120); do adb connect localfilesystem:/tmp/w$i 2>&1 | grep -q '^connected\|already' && break; sleep 1; done; done
for i in $(seq $N); do for s in $(seq 120); do [ "$(adb -s localfilesystem:/tmp/w$i shell getprop sys.boot_completed 2> /dev/null)" = 1 ] && break; sleep 1; done; done
adb devices -l
if [ $# -gt 0 ]; then cts-tradefed "$@"; elif [ -f $O/run.sh ]; then . $O/run.sh; else bash; fi; r=$?
adb kill-server
exit $r
IN
D=(); for i in $(seq $N); do D+=(--symlink $O/w$i/adbd.sock /tmp/w$i); done
S=$O/suite; mkdir -p $S/android-cts
export T A O N USE_ATS=false CTS_ROOT=$S
bwrap --unshare-net --unshare-pid --unshare-user --die-with-parent --ro-bind / / --dev /dev --proc /proc --tmpfs /tmp --bind $O $O "${D[@]}" \
  --ro-bind $A $S/android-cts --bind $O/results $S/android-cts/results --bind $O/logs $S/android-cts/logs \
  --setenv HOME $O/home bash $O/inner.sh "$@" & BW=$!; wait $BW; r=$?
finish
exit $r

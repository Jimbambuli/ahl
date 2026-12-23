#!/bin/bash
# AOSP's cts-tradefed, unchanged, over test worlds of an assembled tree as its adb devices (device.sh). Called by cts; it gives Tradefed the devices and says nothing about modules or tests.
# adb server, Tradefed and its devices' sockets are in a network namespace of their own without USB: no port of the machine, never the user's adb server or phones.
# usage: tradefed.sh TREE SUITE OUTDIR KIND,... [COMMAND of cts-tradefed]    without a command: a shell there
#   KIND: one per world (session.sh): plain, net, bt; the first is localfilesystem:/tmp/w1 (Tradefed's -s) and so on
#   SUITE: android-cts and media (cts build); the results are in OUTDIR/results, the logs in OUTDIR/logs
# TERM ends Tradefed, then the worlds. KILL for Tradefed: on its own TERM it records the tests it did not run as skipped; the finished modules are in results/*/proto (cts run --resume).
T=$(readlink -f $1) A=$(readlink -f $2/android-cts) M=$(readlink -f $2/media); mkdir -p $3; O=$(readlink -f $3); IFS=, read -r -a K <<< "$4"; N=${#K[@]}; shift 4
export CTSD=$(cd "$(dirname "$0")" && pwd -P) LANG=en_US.UTF-8 LANGUAGE=en_US; unset LC_ALL LC_MESSAGES   # as CTS sets a device up
export AHL_STARTER_APK=${AHL_STARTER_APK-$T/broker/ststarter.apk}   # the home screen
ulimit -u 40000
mkdir -p $O/home/.android $O/results $O/logs; rm -f $O/stop $O/w*/stop
trap 'touch $O/stop' TERM INT HUP
ADB=$A/tools/adb; [ -f $O/home/.android/adbkey ] || HOME=$O/home $ADB keygen $O/home/.android/adbkey 2> /dev/null
export AHL_ADB_KEY=$O/home/.android/adbkey.pub
WP=()
for i in $(seq $N); do bash $CTSD/session.sh ${K[i-1]} $T $O/w$i $CTSD/device.sh > $O/w$i.txt 2>&1 & WP+=($!); done
cat > $O/inner.sh <<'IN'
# inside the namespace: the adb server, its devices, Tradefed
export DISABLE_CLEARCUT=1 JAVA_TOOL_OPTIONS=-Duser.home=$HOME PATH=$A/tools:$PATH ADB_MDNS_AUTO_CONNECT=0 ADB_EMU=0 ADB_USB=0
( until [ -e $O/stop ]; do sleep 1; done; pkill -KILL -x java ) &
adb start-server
for i in $(seq $N); do for s in $(seq 120); do [ -e $O/stop ] && exit 143; adb connect localfilesystem:/tmp/w$i 2>&1 | grep -q '^connected\|already' && break; sleep 1; done; done
for i in $(seq $N); do for s in $(seq 120); do [ -e $O/stop ] && exit 143; [ "$(adb -s localfilesystem:/tmp/w$i shell getprop sys.boot_completed 2> /dev/null)" = 1 ] && break; sleep 1; done; done
adb devices | grep -q "device$" || { echo "no world came up: $O/w1.txt"; adb kill-server; exit 1; }   # else Tradefed waits for one
adb devices -l; adb -s localfilesystem:/tmp/w1 shell 'getprop ro.build.fingerprint; getprop ro.vendor.build.fingerprint' > $O/fingerprint
if [ $# -gt 0 ]; then cts-tradefed "$@"; else bash; fi; r=$?
adb kill-server
exit $r
IN
D=(); for i in $(seq $N); do D+=(--symlink $O/w$i/adbd.sock /tmp/w$i); done
for m in $M/*/; do [ -d $m ] && D+=(--symlink ${m%/} /tmp/$(basename $m)); done   # MediaPreparer's cache in its java.io.tmpdir
S=$O/suite; mkdir -p $S/android-cts
# in the place of Google's server for newer dynamic configurations: an answer without entries (AOSP's UrlReplacement), so the suite's own are used
echo '{}' > $O/dynamic.json; echo "<urlReplacement><dynamicConfigUrl>file://$O/dynamic.json</dynamicConfigUrl></urlReplacement>" > $O/urls.xml
export A O N USE_ATS=false CTS_ROOT=$S URL_REPLACEMENT_PATH=$O/urls.xml
bwrap --unshare-net --unshare-pid --unshare-user --die-with-parent --ro-bind / / --dev /dev --proc /proc --tmpfs /tmp --bind $O $O "${D[@]}" \
  --ro-bind $A $S/android-cts --bind $O/results $S/android-cts/results --bind $O/logs $S/android-cts/logs \
  --setenv HOME $O/home bash $O/inner.sh "$@" & BW=$!
while kill -0 $BW 2> /dev/null; do wait $BW; r=$?; done   # a signal ends the wait, not bwrap
for i in $(seq $N); do touch $O/w$i/stop; done
for p in "${WP[@]}"; do while kill -0 $p 2> /dev/null; do wait $p; done; done
exit $r

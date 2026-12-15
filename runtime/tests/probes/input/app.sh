#!/bin/bash
# Probe "gamepad app": an app of the user's with a test game controller in the device world, by hand (the APKs are no part
# of the tree). As the smoke part input (tests/smoke/input.sh: driver world.sh in a desktop session of the test's own, an
# Xbox 360 pad of uinput.py, visible system-wide while the probe runs, the world's /dev/input a directory with that node
# alone), the app installed and started as a user does; after SECONDS_SHOWN (default 15) the screen, then the pad's STEPS
# with the screen where they say so, at the end the reader's state.
# usage: app.sh TREE OUTDIR PACKAGE APK...     env SECONDS_SHOWN, INSTALL_ARGS (pm install's, e.g. --abi arm64-v8a),
#   STEPS: "STEP;..." a line for uinput.py's device 0 (key CODE VALUE, abs CODE VALUE), sleep S, shot NAME (OUTDIR/shot-NAME.png),
#   tap X,Y (display px)
#   OUTDIR/summary.txt, shot-*.png, dumpsys-input.txt, app.log
. $(readlink -f $1)/broker/world.sh; world_init "$1" "$2" desktop -- "$@"
trap "" PIPE
P=$3; shift 3
rm -rf $O/dev; mkdir -p $O/dev/input; rm -f $O/ctl $O/nodes; mkfifo $O/ctl
python3 -I $B/uinput.py $O/nodes "ahl test gamepad $$:045e:028e" < $O/ctl > $O/uinput.log 2>&1 & UP=$!
exec 7> $O/ctl
for i in $(seq 200); do [ -s $O/nodes ] && break; kill -0 $UP 2>/dev/null || break; sleep 0.05; done
ND=$(sed -n 's/^0 //p' $O/nodes); [ -n "$ND" ] || { echo "probe: no uinput device"; cat $O/uinput.log; exit 1; }
ln -s /run/ahl-test/evdev/$(basename $ND) $O/dev/input/event-ahl0
WORLD_MAX_S=400 world_start --dev-bind /dev/input /run/ahl-test/evdev --bind $O/dev/input /dev/input
if [ $# -gt 1 ]; then   # split APKs: one session
  S=$(sh package install-create $INSTALL_ARGS | sed -n 's/.*\[\([0-9]*\)\].*/\1/p'); n=0
  for a; do sh package install-write -S $(stat -c %s $a) $S s$((n++)).apk - < $a >> $O/install.txt 2>&1; done; sh package install-commit $S >> $O/install.txt 2>&1
else install_apks "$1"; fi
for p in POST_NOTIFICATIONS READ_MEDIA_IMAGES READ_MEDIA_VIDEO READ_MEDIA_AUDIO READ_EXTERNAL_STORAGE WRITE_EXTERNAL_STORAGE; do sh package grant $P android.permission.$p >> $O/grant.txt 2>&1; done
A=$(sh package resolve-activity --brief -c android.intent.category.LAUNCHER $P | tail -1)
start app "$A"
sleep ${SECONDS_SHOWN:-15}
shot() { spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; }
shot start
IFS=';' read -ra ST <<< "$STEPS"
for s in "${ST[@]}"; do set -- $s
  case $1 in sleep) sleep $2;; shot) shot $2;; tap) sh input tap ${2%,*} ${2#*,} >> $O/drive.txt 2>&1;; "") ;; *) echo "0 $s" >&7; sleep 0.15;; esac
done
shot end
dumpsys input > $O/dumpsys-input.txt 2>&1
dumpsys activity activities | grep -E 'ResumedActivity|topResumedActivity' > $O/resumed.txt 2>&1
echo quit >&7; exec 7>&-; wait $UP
world_stop
applog $P > $O/app.log
chk "the app is installed and started ($A)" "grep -q '^Success' $O/install.txt && grep -q '^Status: ok' $O/start-app.txt"
chk "the reader has the pad as a game controller" "grep -aqE \"Device added: id=[0-9]+, eventHubId=[0-9]+, name='ahl test gamepad $$'.*GAMEPAD \\| JOYSTICK\" $L"
chk "the seat's keyboard focus was on the app's window" "grep -aq \"event hub source: the seat's keyboard focus on a window\" $L"
chk "no fatal exception of the app" "! grep -aq 'FATAL EXCEPTION' $O/app.log $L"
grep -aih "ahl test gamepad\|x-box\|xbox" $O/app.log | grep -v 'PAD ' | cut -c1-200 | sort | uniq -c | head -12 | sed 's/^/info  /' >> $O/summary.txt
sed 's/^/info  /' $O/resumed.txt >> $O/summary.txt
for f in $O/shot-*.png; do echo "info  $(basename $f) $(sha256sum < $f | cut -c1-12)" >> $O/summary.txt; done
world_end

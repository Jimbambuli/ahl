#!/bin/bash
# Smoke test "startfocus": an app that has drawn its only frame before SurfaceFlinger's boot finished takes keys all the same, on the device world with a test desktop session (world.sh).
# WindowManager ends that boot once the boot animation has (init.svc.bootanim): the test says it runs until the app's window is shown, so the order is the same on any machine.
# usage: startfocus.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.hello; rm -f $O/end $O/anim.txt
cat > $O/anim.sh <<EOF
anim() { env -i AHL_SELINUX_CONTEXT=u:r:init:s0 /usr/bin/python3 -I /app/ahl/broker/propset.py init.svc.bootanim \$1; }
for i in \$(seq 500); do r=\$(anim running 2> /dev/null); [ "\$r" = 0 ] && break; sleep 0.01; done; echo "running: result \$r" >> $O/anim.txt
until [ -e $O/end ]; do sleep 0.05; done; echo "stopped: result \$(anim stopped)" >> $O/anim.txt
EOF
world_start --setenv AHL_WORLD_IN "bash $O/anim.sh"; install_apks $B/hello.apk
sh activity start-activity -n $P/.Main > $O/start.txt 2>&1
waitfor "hwc3-wayland: -> broker: shown" 30; SHOWN=$?; waitfor "the seat's keyboard focus on a window" 10; sleep 2
BEFORE=$(grep -c 'SurfaceFlinger: Boot is finished' $L)
touch $O/end; waitfor 'SurfaceFlinger: Boot is finished' 30
waitfor "Focus entering [0-9a-f]+ $P/" 8; F1=$?
input key 45 1 sleep 40 key 45 0; waitfor 'HELLO key up KEYCODE_X' 5; K1=$?
[ $F1 = 0 ] || { dumpsys input > $O/input.txt; dumpsys SurfaceFlinger > $O/sf.txt; }
world_stop
chk "the app's window is shown before SurfaceFlinger's boot has finished ($(tr '\n' ' ' < $O/anim.txt))" "grep -q '^running: result 0' $O/anim.txt && [ $SHOWN = 0 ] && [ $BEFORE = 0 ] && grep -q 'SurfaceFlinger: Boot is finished' $L"
chk "... it has Android's focus once that boot finished, without another frame of its own" "[ $F1 = 0 ]"
chk "... and takes a key" "[ $K1 = 0 ]"
world_end

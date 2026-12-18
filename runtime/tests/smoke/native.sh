#!/bin/bash
# Smoke test "native": a native app (nattest: android.app.NativeActivity with the NDK's glue, no Java code) on the device
# world in a desktop session of the test's own (world.sh), as x86_64 code and as arm64 code (through the native bridge):
#  - the desktop resizes its window: the task follows, the app's surface and ANativeWindow get the size (WINDOW_RESIZED
#    and WINDOW_REDRAW_NEEDED from the glue), and it draws 120 frames again;
#  - it finishes itself (ANativeActivity_finish): PAUSE, TERM_WINDOW, STOP, DESTROY;
#  - at rest (x86_64): once it asks for no frame it uses no CPU time (no vsync wakes it); minimised by the desktop while it
#    draws, its activity stays resumed and goes on drawing (the owner's decision 17.12.2026: minimising does not hold apps,
#    as a window behind others; AOSP's desktop mode keeps a minimised task's activity, the desktop windowing's suspension
#    is not built); shown again it draws again; a minimised window closed by the desktop ends the activity.
# Its start up to a drawn EGL window, 120 frames and input from its queue are in the part arm64. The desktop's steps are
# KWin's scripting (appdrive.py); the app's keys go through InputManager.
# usage: native.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
NT=io.github.jimbambuli.ahl.nattest
world_start
drive() { python3 -I $B/appdrive.py $O $L $O $T/own/bin/fakein $NT "$@" >> $O/drive.txt 2>&1; }
cnt() { grep -acE "nattest *: NAT $1" $L; }
# after CMD...: one more line "NAT REGEX" than before it, within S seconds
after() { local re=$1 s=$2 c i; shift 2; c=$(cnt "$re"); "$@"; for i in $(seq $(( s * 10 ))); do [ $(cnt "$re") -gt $c ] && return 0; sleep 0.1; done; echo "no line NAT $re after: $*" >> $O/drive.txt; return 1; }
lines() { grep -a 'nattest *: NAT ' $L | sed 's/.*nattest *: \(NAT .*\)/\1/'; }
# cpu: the CPU time in ms the app's process uses in 5 s (the host's /proc: utime and stime)
# (the process named as the package among the world's: a descendant of its sandbox)
ours() { local q=$1; while [ "${q:-1}" -gt 1 ]; do [ $q = $BW ] && return 0; q=$(ps -o ppid= -p $q | tr -d ' '); done; return 1; }
cpu() { local p= q a b; for q in $(pgrep -f "^$NT"); do ours $q && p=$q; done; [ -n "$p" ] || { echo -1; return; }
  a=$(awk '{print $14 + $15}' /proc/$p/stat); sleep 5; b=$(awk '{print $14 + $15}' /proc/$p/stat); echo $(( (b - a) * 1000 / $(getconf CLK_TCK) )); }
for abi in arm64-v8a x86_64; do
  sh package install --abi $abi -S $(stat -c %s $B/nattest.apk) < $B/nattest.apk > $O/install-$abi.txt 2>&1
  after 'frames 120' 60 start nat-$abi $NT/android.app.NativeActivity
  after 'surface 640x' 20 drive "resize:640,500"
  after 'frames 120' 30 key 46   # R: counts again
  after 'destroyed' 20 key 45    # Q: ANativeActivity_finish
  lines > $O/all.txt; tail -n +$(( ${seen:-0} + 1 )) $O/all.txt > $O/nat-$abi.txt; seen=$(wc -l < $O/all.txt)
  [ $abi = x86_64 ] || { sh activity force-stop $NT >> $O/drive.txt 2>&1; sh package uninstall $NT >> $O/drive.txt 2>&1; }
done
# at rest and minimised (x86_64, a new process)
sh activity force-stop $NT >> $O/drive.txt 2>&1
after 'frames 120' 60 start nat-rest $NT/android.app.NativeActivity
after 'still' 10 key 44; sleep 1; REST=$(cpu)   # P: no frame and no vsync asked for from here on
after 'frames 120' 30 key 46
M0=$(lines | wc -l); drive "minimize:1"; sleep 3; HIDDEN=$(cpu); lines | tail -n +$((M0 + 1)) > $O/nat-minimised.txt
drive "minimize:0"; sleep 1
after 'frames 120' 30 key 46; SHOWN=$?
drive "minimize:1"; sleep 1
after 'destroyed' 20 drive "close:"; CLOSED=$?
lines > $O/all.txt; tail -n +$(( seen + 1 )) $O/all.txt > $O/nat-rest.txt
world_stop
for abi in x86_64:x86_64 arm64-v8a:arm64; do f=$O/nat-${abi%:*}.txt; touch $f
  chk "a native app as ${abi#*:} code: the desktop resizes its window, its surface and window get the size ($(grep -m1 '^NAT surface 640x' $f)), to be drawn again" \
    "grep -q '^Success' $O/install-${abi%:*}.txt && grep -qE '^NAT start ${abi#*:} ' $f && grep -qE '^NAT surface 640x[0-9]+ window 640x' $f && grep -q '^NAT cmd WINDOW_RESIZED' $f && sed -n '/^NAT surface 640x/,\$p' $f | grep -q '^NAT frames 120'"
  chk "... it finishes itself: PAUSE, TERM_WINDOW, STOP, DESTROY" "for c in PAUSE TERM_WINDOW STOP DESTROY; do grep -q \"^NAT cmd \$c\" $f || exit 1; done; grep -q '^NAT destroyed' $f"
done
chk "every step got the app's line" "! grep -q '^no line NAT' $O/drive.txt"
chk "at rest (no frame asked for): $REST ms of CPU time in 5 s" "[ $REST -ge 0 ] && [ $REST -le 30 ]"
chk "minimised by the desktop while it draws: the activity stays resumed (no PAUSE, STOP or TERM_WINDOW) and draws on ($(grep -c '^NAT frames' $O/nat-minimised.txt) times 120 frames counted in 8 s, $HIDDEN ms of CPU time in 5 s)" "[ $HIDDEN -ge 0 ] && ! grep -qE '^NAT cmd (PAUSE|STOP|TERM_WINDOW)' $O/nat-minimised.txt && [ \$(grep -c '^NAT frames' $O/nat-minimised.txt) -ge 2 ]"
chk "shown again it draws 120 frames again" "[ $SHOWN = 0 ]"
chk "a minimised window closed by the desktop ends the activity" "[ $CLOSED = 0 ] && grep -q '^NAT destroyed' $O/nat-rest.txt"
world_end

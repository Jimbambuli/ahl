#!/bin/bash
# Smoke test "idleend": the world that ends by itself, with nothing left to do (ahl.DeviceLife: 30 s without work), ends as a
# device shuts down (AHL 8.3 §4: persistent rights and AppOps written before the shutdown), as `apk-starter stop` ends it:
# AOSP's ShutdownThread, whose services write what they keep in memory first, then sys.powerctl ends the broker
# (device-world.sh). UsageStatsService writes the apps' use 20 min after it or at its shutdown (ActivityManagerService.shutdown:
# an end without it lost hello's use, 18.12.2026); the runtime permissions, the app ops' modes and accesses and the settings
# were on disk before the end. Checked on the next start of the world on the same data (world.sh, the world as apk-starter's sandbox):
#  - what the world before was told: hello's permission CAMERA granted, its app op RUN_ANY_IN_BACKGROUND ignore, a global
#    setting, its app op VIBRATE noted (the access's time), its use (started, stopped: UsageStatsService's records, which it
#    writes 20 min after a use or at its shutdown) are there;
#  - the world ended by itself (nothing to do), through ShutdownThread and sys.powerctl, with the broker's sockets for
#    commands gone, as before (the desktop bridge's stays, as at `apk-starter stop`: the next broker replaces it).
# usage: idleend.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $0)/world.sh; world_init "$1" "$2"
P=io.github.jimbambuli.ahl.hello
WORLD_MAX_S=400 world_start   # it ends by itself long before
install_apks $B/hello.apk
{ sh package grant $P android.permission.CAMERA; sh appops set $P RUN_ANY_IN_BACKGROUND ignore; sh settings put global ahl_idleend 7
  sh appops note $P VIBRATE; } > $O/set.txt 2>&1
start hello $P/.Main; waitfor 'HELLO onResume' 30; sh activity force-stop $P >> $O/set.txt 2>&1   # its use (UsageStatsService)
state() {   # N: what the world has of it, OUTDIR/stateN.txt
  { dumpsys package $P | grep -m1 'android.permission.CAMERA: granted='; sh appops get $P RUN_ANY_IN_BACKGROUND
    echo "setting $(sh settings get global ahl_idleend)"; sh appops get $P VIBRATE
    echo "usage $(dumpsys usagestats | grep -c "package=$P ")"; } > $O/state$1.txt 2>&1; }
state 1
T0=$(date +%s); for i in $(seq 1800); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done   # by itself: within 180 s
echo "time   the world's end by itself: $(( $(date +%s) - T0 )) s after the last command" >> $O/times.txt
ls -A $AHL_RUN/sock $AHL_SHELL > $O/sockets.txt 2>&1
cp $O/broker.log $O/broker1.log; cp $L $O/logcat1.txt
WKEEP=1 world_stop
WH=$H world_start   # the next start, on the same data
state 2
world_stop
chk "the world was told: hello's CAMERA granted, RUN_ANY_IN_BACKGROUND ignore, a setting, VIBRATE noted, hello used ($(tr '\n' ' ' < $O/state1.txt | cut -c1-200))" \
  "grep -q 'CAMERA: granted=true' $O/state1.txt && grep -q 'RUN_ANY_IN_BACKGROUND: ignore' $O/state1.txt && grep -q '^setting 7\$' $O/state1.txt && grep -q 'VIBRATE: .*time=' $O/state1.txt && grep -q '^usage [1-9]' $O/state1.txt"
chk "it ended by itself with nothing to do" "grep -q 'broker: nothing to do for [0-9]* s, ends' $O/broker1.log && ! kill -0 $BW 2>/dev/null"
chk "... as a device shuts down: AOSP's ShutdownThread wrote the app ops before its low-level shutdown, then sys.powerctl ended the broker" \
  "sed -n '/broker: nothing to do for/,\$p' $O/broker1.log | grep -q 'sys.powerctl: the broker ends\|the broker ended' && grep -q 'AppOps *: Writing app ops before shutdown' $O/logcat1.txt && grep -q 'ShutdownThread: Performing low-level shutdown' $O/logcat1.txt"
chk "... its sockets for commands gone ($(tr '\n' ' ' < $O/sockets.txt))" "! grep -qx 'broker.sock\|shell.sock' $O/sockets.txt"
# AOSP's "Finishing system update…" (PreBootBroadcaster, channel UPDATES): at the first start of a new world (AOSP's first boot:
# the user has no lastLoggedInFingerprint yet), not at the next start without an update (owner's decision 18.12.2026)
chk "the first start is AOSP's first boot: PRE_BOOT_COMPLETED with the system update's notification" "grep -aq 'PreBootBroadcaster: Pre-boot of' $O/logcat1.txt && grep -aq 'PreBootBroadcaster.*Notification(channel=UPDATES' $O/logcat1.txt"
chk "... the next start without an update: none, no notification" "! grep -aq 'PreBootBroadcaster' $L"
chk "the next start has them: the permission, the mode, the setting" "grep -q 'CAMERA: granted=true' $O/state2.txt && grep -q 'RUN_ANY_IN_BACKGROUND: ignore' $O/state2.txt && grep -q '^setting 7\$' $O/state2.txt"
chk "... and the access of VIBRATE: $(grep VIBRATE $O/state2.txt | head -1)" "grep -q 'VIBRATE: .*time=' $O/state2.txt"
chk "... and hello's use (UsageStatsService writes it 20 min later, or at its shutdown): $(grep '^usage' $O/state2.txt)" "grep -q '^usage [1-9]' $O/state2.txt"
world_end

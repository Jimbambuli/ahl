#!/bin/bash
# Smoke test "headless": AHL on a server, by its own command line: no desktop, no GPU, no session bus. ahl headless with a size, an app installed and started, its picture by ahl screenshot.
# usage: headless.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; P=io.github.jimbambuli.ahl.gesturetest
H=$(mktemp -d /tmp/ahl-headless.XXXXXX); mkdir -p $H/home $H/xdg; chmod 700 $H/xdg; rm -f $O/*.png
export HOME=$H/home XDG_RUNTIME_DIR=$H/xdg AHL_HOME=$H/ahl LANG=C.UTF-8 AHL_SPLASH=0 AHL_PIPEWIRE= AHL_LOGS=${AHL_LOGS-verbose}
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/session_bus
unset WAYLAND_DISPLAY DISPLAY PULSE_SERVER XDG_DATA_HOME XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DOWNLOAD_DIR XDG_DOCUMENTS_DIR XDG_PICTURES_DIR XDG_MUSIC_DIR XDG_VIDEOS_DIR
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
ahl() { timeout 200 bwrap --dev-bind / / --dev /dev --dev-bind /dev/fuse /dev/fuse $T/own/bin/ahl "$@"; }   # (as a machine without a GPU and without /dev/udmabuf)
trap 'ahl stop > /dev/null 2>&1; cp -r $H/ahl/log $O/ 2> /dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf --one-file-system $H' EXIT
ahl headless --size 1000x700 > $O/start.txt 2>&1; r1=$?
ahl headless > $O/again.txt 2>&1; r2=$?
ahl install $B/gesturetest.apk > $O/install.txt 2>&1; r3=$?
ahl start $P > $O/app.txt 2>&1; r4=$?
sleep 5; ahl screenshot $O/shot.png > $O/shot.txt 2>&1; r5=$?
ahl screenshot - 2> /dev/null | cmp -s -n 8 - $O/shot.png; r6=$?
ahl shell cmd window size > $O/size.txt 2>&1
python3 -I -c 'import struct, sys; print("%dx%d" % struct.unpack(">II", open(sys.argv[1], "rb").read(24)[16:]))' $O/shot.png > $O/png.txt 2>&1
python3 -I $B/windowshot.py $O/shot.png 3366cc > $O/areas.txt 2>&1
sleep 20; ahl debug > $O/debug.txt 2>&1
ahl stop > $O/stop.txt 2>&1; r7=$?
chk "ahl headless starts AHL and says its display ($r1)" "[ $r1 = 0 ] && grep -q '1000x700' $O/start.txt"
chk "... not a second time ($r2)" "[ $r2 = 1 ] && grep -q 'ahl stop' $O/again.txt"
chk "the display has the size asked for ($(cat $O/size.txt))" "grep -q 'Physical size: 1000x700' $O/size.txt"
chk "an app is installed and started ($r3, $r4)" "[ $r3$r4 = 00 ]"
chk "ahl screenshot: a PNG of the display, to a file or the standard output ($r5, $r6; $(cat $O/png.txt))" "[ $r5$r6 = 00 ] && [ \"\$(cat $O/png.txt)\" = 1000x700 ]"
chk "... with the app in its colour ($(grep -m1 '^area ' $O/areas.txt))" "grep -q '^area ' $O/areas.txt"
chk "AHL stays until ahl stop ($r7)" "grep -q '^broker: running' $O/debug.txt && [ $r7 = 0 ]"
cat $O/summary.txt; exit $ok

#!/bin/bash
# Smoke test "gpudevices": a graphics driver whose device files AHL does not know. AHL's program with another name in the place of /dev/dri stands for it, on a machine with a real card:
# what ahl check and the start say, then the user's file gpu-devices, with which the same AHL draws on the card; and that the world has no way to that file.
# usage: gpudevices.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); P=io.github.jimbambuli.ahl.gesturetest
H=$(mktemp -d /tmp/ahl-gpudevices.XXXXXX); mkdir -p $H/home $H/xdg $H/tree; chmod 700 $H/xdg
export HOME=$H/home XDG_RUNTIME_DIR=$H/xdg AHL_HOME=$H/ahl LANG=C.UTF-8 AHL_SPLASH=0 AHL_PIPEWIRE= AHL_LOGS=verbose
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/session_bus
unset WAYLAND_DISPLAY DISPLAY PULSE_SERVER XDG_DATA_HOME XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DOWNLOAD_DIR XDG_DOCUMENTS_DIR XDG_PICTURES_DIR XDG_MUSIC_DIR XDG_VIDEOS_DIR AHL_GPU_DEVICES
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
trap 'ahl stop > /dev/null 2>&1; cp -r $H/ahl/log $O/ 2> /dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf --one-file-system $H' EXIT
$T/own/bin/ahl_check vulkan 2> /dev/null | grep -q '^gpu ' || { echo "ok   no graphics card here: not tested" | tee $O/summary.txt; exit 0; }
# (the card's driver alone, else Mesa's for the processor draws in its place)
for f in /usr/share/vulkan/icd.d/*.json; do ! VK_DRIVER_FILES=$f timeout 10 $T/own/bin/ahl_check vulkan 2> /dev/null | grep -q '^gpu ' || export VK_DRIVER_FILES=$f; done
for f in $T/*; do [ ${f##*/} = own ] || ln -s $(readlink -f $f) $H/tree/${f##*/}; done
cp -r $(readlink -f $T/own) $H/tree/own; chmod -R u+w $H/tree/own
# (the list of sandbox/src/gpu.rs: its first name, of the same length)
python3 -I - $H/tree/own/bin/ahl <<'E' || exit 1
import sys
all = open(sys.argv[1], "rb").read()
assert b"/dev/dri" in all, "no /dev/dri in the program"
open(sys.argv[1], "wb").write(all.replace(b"/dev/dri", b"/dev/dr_"))
E
unset AHL_TREE AHL_B AHL_N; ahl() { timeout 200 $H/tree/own/bin/ahl "$@"; }
ahl check > $O/check.txt 2>&1
AHL_GPU_DEVICES=$(ls /dev/dri/render* | head -1) ahl check > $O/checkenv.txt 2>&1
t=$SECONDS; ahl headless > $O/closed.txt 2>&1; r1=$? t=$((SECONDS - t))
mkdir -p $H/home/.config/ahl; printf '# the card\n/dev/dri/render*\n/dev/video*\n/dev/input/event0\n' > $H/home/.config/ahl/gpu-devices; sum=$(sha256sum < $H/home/.config/ahl/gpu-devices)
ahl check > $O/check2.txt 2>&1
ahl headless > $O/start.txt 2>&1; r2=$?
ahl install $T/broker/gesturetest.apk > $O/install.txt 2>&1; ahl start $P > $O/app.txt 2>&1; sleep 4
ahl screenshot $O/shot.png > $O/shot.txt 2>&1; python3 -I $T/broker/windowshot.py $O/shot.png 3366cc > $O/areas.txt 2>&1
# the world as its broker sees it
W=$(sed -n 's/.*"child-pid": *\([0-9]*\).*/\1/p' $XDG_RUNTIME_DIR/.flatpak/ahl-*/bwrapinfo.json); R=/proc/$W/root
{ ls -d $R/app/ahl; ls -d $R$H/home/.config/ahl/gpu-devices; } > $O/world.txt 2> /dev/null
mkdir -p $R$H/home/.config/ahl 2> $O/write.txt && echo /dev/null > $R$H/home/.config/ahl/gpu-devices 2>> $O/write.txt   # (at the file's path, in the world's own root)
ls $R/dev/dri > $O/dri.txt 2>&1; ls -d $R/dev/video* > $O/video.txt 2> /dev/null
ahl stop > $O/stop.txt 2>&1
chk "ahl check: the card is missing in the sandbox, with its device file" "grep '^missing  Graphics ' $O/check.txt | grep -q 'not in AHL.s sandbox.*(/dev/dri/render'"
chk "... the environment names no device" "grep -q '^missing  Graphics ' $O/checkenv.txt"
chk "the start ends with the same words ($r1, $t s)" "[ $r1 = 1 ] && grep -q '^ahl: The driver finds your graphics card, but not in AHL.s sandbox.*(/dev/dri/render' $O/closed.txt"
chk "with the file: ahl check finds the card, and names the lines without effect" "grep -q '^good     Graphics ' $O/check2.txt && grep '^limited  Graphics devices' $O/check2.txt | grep -q ' 4 (/dev/input/event0)'"
chk "... AHL starts and draws on it ($r2; $(grep -m1 '^area ' $O/areas.txt))" "[ $r2 = 0 ] && grep -aq 'vulkan: devices [1-9].*level' $H/ahl.outside/log/broker.log && grep -q '^area ' $O/areas.txt"
chk "the world has the devices named and no camera ($(paste -sd ' ' $O/dri.txt))" "grep -q '^render' $O/dri.txt && ! grep -q card $O/dri.txt && [ ! -s $O/video.txt ]"
chk "... and neither sees nor changes the file" "[ \"\$(cat $O/world.txt)\" = $R/app/ahl ] && [ \"\$(sha256sum < $H/home/.config/ahl/gpu-devices)\" = '$sum' ]"
cat $O/summary.txt; exit $ok

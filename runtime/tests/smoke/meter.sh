#!/bin/bash
# Smoke test "meter": the overlay of measured values in an app's window: Shift+F12, what it shows, a scale of 1.5, clicks through it, nothing of it once it is off;
# an app started with it on has its frames counted.
# usage: meter.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
WORLD_OUTPUT=1600x1200; . $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.perftest; rm -f $O/steps.txt $XDG_CONFIG_HOME/kwinoutputconfig.json
drive() { python3 -I $B/appdrive.py $O $L $O $T/own/bin/fakein $P "$@" >> $O/drive.txt 2>&1; }
toggle() { drive fake:key,42,1,sleep,60,key,88,1,sleep,60,key,88,0,sleep,60,key,42,0,sleep,1500; }   # Shift+F12
conf() { timeout 60 $T/own/bin/ahl sandbox am config $1 $P "${@:2}" 2>> $O/drive.txt; }
sizes() { grep -aoE 'overlay [0-9]+x[0-9]+' $L | tail -1 | cut -d' ' -f2; }
seen() { grep -acE "hwc3-wayland: task [0-9]+: $1" $L; }
dark() {   # NAME: how much of the window's picture (its left upper part below the bar) is the overlay's ground, darker than all the app draws, %
  screenshot $O/full-$1.png; python3 -I - $O/full-$1.png $O/shot-$1.png <<'P'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert('RGB'); im = im.crop(im.getbbox()); im.save(sys.argv[2])
part = im.crop((20, 150, 140, 200)); px = list(part.getdata())
print(round(100 * sum(max(p) < 27 for p in px) / len(px)))
P
}
curve() { python3 -I -c "
import sys; from PIL import Image
print(sum(abs(r - 110) < 40 and abs(g - 231) < 40 and abs(b - 183) < 40 for r, g, b in Image.open(sys.argv[1]).convert('RGB').getdata()))" $O/shot-$1.png; }   # NAME: the pixels of the frame times' curve (green), 0 without frames
world_pipewire
WORLD_MAX_S=200 world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0; install_apks $B/perftest.apk
start app $P/.Main; drive move:100,100; sleep 3
echo "off $(dark off) made $(seen 'overlay ')" >> $O/steps.txt
toggle; sleep 4; echo "on $(dark on) size $(sizes) setting $(conf get | grep '^overlay=')" >> $O/steps.txt
n=$(applog $P | grep -c 'perftest: mark'); drive move:100,100 fake:at,60,120,sleep,100,btn,272,1,sleep,40,btn,272,0,sleep,500   # on the overlay
echo "clicks $(( $(applog $P | grep -c 'perftest: mark') - n ))" >> $O/steps.txt
conf put overlayshows cpu,ram; sleep 2; screenshot $O/two.png
kscreen-doctor output.1.scale.1.5 >> $O/drive.txt 2>&1; sleep 4; conf put overlayshows; conf put overlay; sleep 1; toggle; sleep 1
echo "scaled $(sizes)" >> $O/steps.txt
toggle; g=$(seen 'overlay '); sleep 3; echo "ended $(seen 'no overlay') setting $(conf get | grep '^overlay=') again $(( $(seen 'overlay ') - g ))" >> $O/steps.txt
sh activity force-stop $P >> $O/drive.txt 2>&1; sleep 2; conf put overlay 1; start before $P/.Main; drive move:100,100; sleep 4; dark before > /dev/null
echo "before $(curve before) toggled $(curve on)" >> $O/steps.txt
world_stop
s() { sed -n "s/^$1 //p" $O/steps.txt; }
chk "no overlay unless it is asked for ($(s off))" "s off | grep -qE ' made 0$'"
chk "Shift+F12 shows it and is kept as the app's setting ($(s on))" "s on | grep -qE ' size 150x[0-9]+ setting overlay=1$' && [ $(s on | cut -d' ' -f1) -ge $(( $(s off | cut -d' ' -f1) + 20 )) ]"
chk "a click on it is the app's ($(s clicks))" "[ $(s clicks) = 1 ]"
chk "at the desktop's scale 1.5 it has the pixels of it ($(s scaled))" "s scaled | grep -qE '^225x'"
chk "Shift+F12 again ends it ($(s ended))" "s ended | grep -qE '^[1-9][0-9]* setting overlay=(null)? again 0$'"
chk "an app started with it on has its frames counted: the curve of their times ($(s before) pixels)" "s before | grep -qE '^[1-9][0-9]+ toggled [1-9][0-9]+$'"
chk "no crash" "! grep -qE 'FATAL EXCEPTION|Fatal signal' $L"
world_end

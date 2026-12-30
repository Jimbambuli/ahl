#!/bin/bash
# Smoke test "overlap": two windows side by side on the desktop whose tasks lie over each other on Android's display, both with layers in SurfaceFlinger's client target (more than the desktop composes), at the scale WORLD_SCALE:
# neither window shows the other one's layers, and the covered one keeps its own.
# usage: overlap.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
export WORLD_SCALE=${WORLD_SCALE:-1.5}
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
N=io.github.jimbambuli.ahl.ndktest; F=$T/own/bin/fakein
world_start
drive() { local p=$1; shift; python3 -I $B/appdrive.py $O $L $O $F $p "$@" >> $O/drive.txt 2>&1; }
# colours NAME: "ORANGE-LEFT BLUE-LEFT ORANGE-RIGHT BLUE-RIGHT", the pixels left and right of the second window's edge
colours() { spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; python3 -I - $O/shot-$1.png $WORLD_SCALE <<'P'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB"); w, h = im.size; edge = round(440 * w * float(sys.argv[2]) / 1600)
n = [0] * 4
for i, (r, g, b) in enumerate(im.getdata()):
    c = 0 if r > 225 and 75 < g < 95 and b < 10 else 1 if r < 10 and 75 < g < 95 and b > 225 else None
    if c is not None: n[c + 2 * (i % w >= edge)] += 1
print(*n)
P
}
# green NAME SIDE: the pixels of the later colour left (0) or right (1) of that edge
green() { python3 -I - $O/shot-$1.png $WORLD_SCALE $2 <<'P'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB"); w, h = im.size; edge = round(440 * w * float(sys.argv[2]) / 1600)
print(sum((i % w >= edge) == (sys.argv[3] == "1") and r in range(24, 45) and g > 190 and b in range(40, 62) for i, (r, g, b) in enumerate(im.getdata())))
P
}
many() { sh activity start-activity -W -f 0x18000000 -n $N/.Main --es url layers --es what $1 > $O/start-$1.txt 2>&1; waitfor 'NDKT layers' 30 $2; }
sh package install --abi x86_64 -S $(stat -c %s $B/ndktest.apk) < $B/ndktest.apk >> $O/install.txt 2>&1
many many 1; drive $N move:0,0; sleep 1; read -r A0 _ < <(colours alone)
many manyblue 2; drive $N move:440,0; sleep 1; drive $N "resize:900,800"; sleep 1; drive $N move:440,0; sleep 2
read -r OL BL OR BR < <(colours both)
grep -oE 'task [0-9]+ at [0-9]+,[0-9]+ [0-9]+x[0-9]+' $L | tail -4 >> $O/tasks.txt
# the right one's layers are transparent but for a part, over the left one's, which change meanwhile
GL=0; GG=0; if [ -n "$OL" ]; then
  sh activity force-stop $N > /dev/null 2>&1; sleep 1
  sh activity start-activity -W -f 0x18000000 -n $N/.Main --es url layers --es what manylater > $O/start-manylater.txt 2>&1; sleep 3; drive $N move:0,0; many manyglass 3; drive $N move:440,0; sleep 1; drive $N "resize:900,800"; sleep 1; drive $N move:440,0; sleep 1.5
  read -r GL _ GR GB < <(colours glass); waitfor 'NDKT layers manylater' 20; sleep 1.5; read -r _ _ HR _ < <(colours later); GG=$(green later 0); GX=$(green later 1); fi
[ $WORLD_SCALE = 1.25 ] || waitfor 'hwc3-wayland: turns in' 12   # the first summary, 10 s after the first turn (at 1.25 the windows' tasks do not mix here)
world_stop
chk "the tasks lie over each other in the client target (scale $WORLD_SCALE)" "grep -q 'layers in its part of the client target, shown without them' $L"
chk "the left window has none of the right one's layers ($BL pixels), the right none of the left's ($OR)" "[ $BL = 0 ] && [ $OR = 0 ]"
chk "the left window has its own as before ($A0, then $OL), the right its own ($BR)" "[ $A0 -gt 1000 ] && [ $((OL * 100)) -ge $((A0 * 98)) ] && [ $((OL * 98)) -le $((A0 * 100)) ] && [ $BR -gt 1000 ]"
chk "layers that are transparent show nothing of the other window below them ($GR and $GX pixels of it, $GB of their own)" "[ '$GR' = 0 ] && [ '$HR' = 0 ] && [ '$GX' = 0 ] && [ '${GB:-0}' -gt 200 ]"
chk "... and that window goes on beside them ($GL pixels, then $GG in its next colour)" "[ '${GL:-0}' -gt 1000 ] && [ '$GG' -gt 1000 ]"
# llvmpipe: no GPU, shared memory
grep -aqE 'minigbm:.*opened in' $L && ! grep -aqE 'minigbm:.*llvmpipe.*opened in' $L &&
  chk "the windows' buffers and the client target lie in the GPU's memory, in a layout of its own the desktop takes" "grep -aqE 'client target buffer .* modifier [1-9a-f]' $L"
if [ $WORLD_SCALE = 1.25 ]; then chk "no window waits for a turn, no summary says so" "! grep -q 'hwc3-wayland: turns in' $L"; else
  TU=$(grep -oE 'hwc3-wayland: turns in .*' $L | head -1 | cut -c15-)
  chk "a summary says what the turns of mixed windows cost, no line a frame (${TU:-none})" "grep -qE 'turns in [0-9]+ s at scale $(LC_ALL=C printf %.3f $WORLD_SCALE): [1-9][0-9]* frames with windows mixed \(2 at most\)' $L && [ \$(grep -c 'hwc3-wayland: turns in' $L) -le 3 ]"
fi
world_end

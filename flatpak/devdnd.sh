#!/bin/bash
# devdnd.sh OUTDIR COMPOSITOR OWNBIN FILE: (devcase.sh dnd, outside the Flatpak, on the test session's desktop) once the
# starter app's window is shown (OUTDIR/dnd-want, devcase-in.sh), a program of the desktop as a file manager offers FILE
# (OWNBIN/testdnd --ft: a FileTransfer of the session's document portal, which a file manager offers a sandboxed program,
# and file://): the compositors place its window over the middle of the starter's, a drag on its right part moves it
# 600 px to the left, then its file is dragged onto that middle (the starter's window). OUTDIR/dnd-done after the drag;
# at OUTDIR/dnd-want2 the app win's file is dragged out of its window onto testdnd (OUTDIR/dnd-done2 after it); testdnd ends
# at OUTDIR/dnd-end (or after 120 s). KWin: its fake input (OWNBIN/fakein); Mutter: mutterseat.py with a
# screen cast (a PipeWire of the session, which devcase.sh started).
O=$1; C=$2; OB=$3; FILE=$4; S=$(cd $(dirname $0)/../tests/smoke && pwd -P); D=$O/testdnd.log
for i in $(seq 1200); do [ -e $O/dnd-want ] && break; sleep 0.25; done
[ -e $O/dnd-want ] || exit 0
if [ $C = mutter ]; then
  mkfifo $O/seat.in; AHL_SEAT_SCREEN=1 python3 -I $S/mutterseat.py < $O/seat.in > $O/seat.txt 2>&1 & MS=$!; exec 7> $O/seat.in
  for i in $(seq 100); do grep -q '^ready' $O/seat.txt && break; sleep 0.1; done
fi
seat() { local n=$(grep -c '^done' $O/seat.txt); printf '%s\n' "$@" >&7
  for i in $(seq 600); do [ $(grep -c '^done' $O/seat.txt) -ge $((n + $#)) ] && break; sleep 0.1; done; }
input() { if [ $C = kwin ]; then $OB/fakein "$@"; else local a=(); while [ $# -gt 0 ]; do case $1 in abs|btn) a+=("$1 $2 $3"); shift 3;; sleep) a+=("sleep $2"); shift 2;; esac; done; seat "${a[@]}"; fi; }
shot() { if [ $C = kwin ]; then QT_QPA_PLATFORM=wayland spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; else seat "shot $O/shot-$1.png"; fi; }
area() { python3 -I $S/windowshot.py $O/shot-$1.png $2 > $O/areas-$1-$2.txt 2>&1   # SHOT RRGGBB: the largest area of that colour, X Y W H
  awk '$1 == "area" && $4 * $5 > m {m = $4 * $5; a = $2 " " $3 " " $4 " " $5} END {if (m) print a}' $O/areas-$1-$2.txt; }
dwait() { for i in $(seq $(( $2 * 10 ))); do [ $(grep -cE "$1" $D) -ge ${3:-1} ] && return 0; sleep 0.1; done; return 1; }
: > $D; $OB/testdnd --ft file://$FILE > /dev/null 2>> $D & DP=$!
dwait 'testdnd .* shown' 10; sleep 1; shot d1
read -r X Y W H < <(area d1 7f3f1f)
if [ -n "$H" ]; then
  XS=$((X + W / 2)); YS=$((Y + H / 2))   # the starter's window there
  a=(abs $((X + 80)) $YS sleep 80 btn 272 1 sleep 60); for i in $(seq 30); do a+=(abs $((X + 80 - 20 * i)) $YS sleep 16); done
  input "${a[@]}" btn 272 0 sleep 300; sleep 1; shot d2
  read -r X2 Y2 W2 H2 < <(area d2 7f3f1f)
  if [ -n "$H2" ]; then
    a=(abs $((X2 + 20)) $((Y2 + H2 / 2)) sleep 80 btn 272 1 sleep 80); n=40
    for i in $(seq $n); do a+=(abs $(( X2 + 20 + (XS - X2 - 20) * i / n )) $(( Y2 + H2 / 2 + (YS - Y2 - H2 / 2) * i / n )) sleep 16); done
    input "${a[@]}" sleep 400 btn 272 0 sleep 400
    echo "testdnd at $X2,$Y2, dragged onto $XS,$YS" > $O/dnd-steps.txt
  fi
fi
dwait 'testdnd .* (finished|cancelled)' 20; : > $O/dnd-done
# then (OUTDIR/dnd-want2: the app win's window is shown) its file (its block #33aa77) out of its window onto testdnd, which
# takes its FileTransfer (as a sandboxed program); OUTDIR/dnd-done2 after it
for i in $(seq 1200); do [ -e $O/dnd-want2 ] || [ -e $O/dnd-end ] && break; sleep 0.1; done
if [ -e $O/dnd-want2 ]; then
  shot d3; read -r XF YF WF HF < <(area d3 33aa77); read -r XD YD WD HD < <(area d3 7f3f1f)
  if [ -n "$HF" ] && [ -n "$HD" ]; then
    a=(abs $((XF + 8)) $((YF + HF / 2)) sleep 80 btn 272 1 sleep 80); for i in 1 2 3 4; do a+=(abs $((XF + 8 + 3 * i)) $((YF + HF / 2)) sleep 30); done
    a+=(sleep 400); for i in $(seq 40); do a+=(abs $(( XF + 20 + (XD + 30 - XF - 20) * i / 40 )) $(( YF + HF / 2 + (YD + HD / 2 - YF - HF / 2) * i / 40 )) sleep 16); done
    input "${a[@]}" sleep 400 btn 272 0 sleep 400
    echo "the app's file at $XF,$YF, dragged onto testdnd at $XD,$YD" >> $O/dnd-steps.txt
  fi
  dwait 'testdnd .* received' 10; : > $O/dnd-done2
fi
for i in $(seq 1200); do [ -e $O/dnd-end ] && break; sleep 0.1; done
kill $DP 2> /dev/null; wait $DP 2> /dev/null
[ $C = mutter ] && { exec 7>&-; wait $MS 2> /dev/null; }
exit 0

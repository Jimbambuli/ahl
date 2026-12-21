#!/bin/bash
# devpointer.sh OUTDIR COMPOSITOR FAKEIN: (devcase.sh win, after the screenshot) the pointer from the desktop's corner onto the
# lower part of hello's text field (HELLO views; hello's colour in OUTDIR/areas.txt spans its window's width and reaches its
# bottom). KWin: by its fake input (FAKEIN); Mutter: the steps on stdout for mutterseat.py.
O=$1; C=$2; FI=$3; L=$O/logcat.txt
read -r X Y W H < <(awk '$1 == "area" && $4 * $5 > m {m = $4 * $5; a = $2 " " $3 " " $4 " " $5} END {print a}' $O/areas.txt)
T=$(grep -oE 'hwc3-wayland: task [0-9]+: app io.github.jimbambuli.ahl.hello ' $L | head -1 | awk '{print $3}' | tr -d :)
TH=$(grep -oE "hwc3-wayland: task $T at [0-9]+,[0-9]+ [0-9]+x[0-9]+" $L | tail -1 | awk '{split($6, s, "x"); print s[2]}')
[ -n "$H" ] && [ -n "$TH" ] || exit 0
read -r EX EY < <(grep -oE "HELLO views .* task $T" $L | tail -1 | grep -oE "edit [0-9]+,[0-9]+ [0-9]+x[0-9]+" | tr ',x' '  ' |
  awk -v x=$X -v y=$((Y + H - TH)) '{print x + $2 + int($4 / 6), y + $3 + int($5 * 3 / 4)}')
[ -n "$EY" ] || exit 0
# the system may still be finishing its boot (under load): the pointer's way again from the corner until Android's text icon came
if [ $C = kwin ]; then
  for i in 1 2 3 4 5; do $FI abs 5 5 sleep 300 abs $EX $EY sleep 1500; sed -n "/hwc3-wayland: pointer default on task $T/,\$p" $L | grep -q "hwc3-wayland: pointer text on task $T" && break; done
else for i in 1 2; do printf '%s\n' "abs 5 5" "sleep 300" "abs $EX $EY" "sleep 800"; done; fi

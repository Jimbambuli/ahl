#!/bin/bash
# Smoke test "accent": Android's colors (Material You) follow the desktop's accent color (Settings portal accent-color, a fake one; ahl.DesktopTheme).
# World 1: orange at the first start, then at run time green, a picker being dragged, dark, more contrast, gray, no accent. World 2: the same desktop, nothing is computed. World 3: another accent, the first app starts in it.
# usage: accent.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.hello
rm -f $O/w[1-3]-*
export WKEEP=1 WH=$(mktemp -d /tmp/ahl-world.XXXXXX)   # one data directory for all worlds
look() { printf '%s\n' "org.freedesktop.appearance color-scheme u ${2:-2}" "org.freedesktop.appearance accent-color (ddd) $1" > $O/look.new; mv $O/look.new $O/look.txt; }   # "R G B" [1 dark, 2 light]
bus() {   # the Settings portal's fake on a session bus of its own for the next world (world_stop ends them)
  [ -z "$PF" ] || { kill $PF 2>/dev/null; wait $PF 2>/dev/null; }
  rm -f $O/bus; world_bus; AHL_FAKE_LOOK=$O/look.txt python3 -I $B/portalfake.py $O/none >> $O/portal.log 2>&1 & PF=$!
  await 30 eval "dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.portal.Desktop 2>/dev/null | grep -q true"
}
made() { grep -ac "desktop theme: the desktop's accent color" $O/broker.log; }   # each a new setting, from which ThemeManagerService makes the overlays
shown() { applog $P | grep -a 'HELLO palette ' | tail -1 | sed 's/.*HELLO palette \([0-9a-f]* [0-9a-f]*\) .*/\1/'; }   # accent1 500 and primary (light) as hello sees them
# change NAME CMD...: CMD, then hello's palette once it is another one ($O/NAME.txt)
change() { local n=$1 was=$(shown); shift; "$@"; await 20 eval "[ \"\$(shown)\" != '$was' ]"; sleep 1; shown > $O/$n.txt; }
hue() { python3 -I -c 'import colorsys, sys; c = sys.argv[1]; h, l, s = colorsys.rgb_to_hls(*(int(c[i:i + 2], 16) / 255 for i in (0, 2, 4))); print(round(h * 360) if s > .1 else "gray")' $(cut -d' ' -f1 $O/$1.txt) 2> /dev/null; }
hello() { start hello-$1 $P/.Main; await 30 eval "[ -n \"\$(shown)\" ]"; sleep 1; shown > $O/$1.txt; }

look "1.0 0.5 0.0"; bus; world_start; install_apks $B/hello.apk; hello w1-orange
change w1-green look "0.1 0.7 0.2"
N0=$(made); for i in $(seq 10 29) 80; do look "0.$i 0.1 0.8"; sleep 0.1; done; sleep 3; shown > $O/w1-drag.txt; ND=$(( $(made) - N0 ))   # (the fake portal looks every 200 ms and tells a new color each time)
N0=$(made); look "0.8 0.1 0.8" 1; await 20 eval "applog $P | grep -a 'HELLO night ' | tail -1 | grep -q true"; sleep 2; shown > $O/w1-dark.txt; NN=$(( $(made) - N0 ))
change w1-contrast sh settings put secure contrast_level 1.0
sh settings put secure contrast_level 0.0; sleep 2
change w1-gray look "0.5 0.5 0.5"
change w1-none look "-1 -1 -1"
sh overlay list android > $O/w1-overlays.txt 2>&1; sh settings get secure theme_customization_overlay_packages > $O/w1-setting.txt 2>&1
change w1-blue look "0.2 0.5 0.9"
cp $O/broker.log $O/w1-broker.log; world_stop; rm -f $WH/log/$P*.log

bus; world_start; hello w2-blue; cp $O/broker.log $O/w2-broker.log; world_stop; rm -f $WH/log/$P*.log
look "1.0 0.5 0.0"; bus; world_start; hello w3-orange; applog $P | grep -ac 'HELLO palette ' > $O/w3-starts.txt; cp $O/broker.log $O/w3-broker.log; world_stop
[ -z "$PF" ] || { kill $PF 2>/dev/null; wait $PF 2>/dev/null; }
findmnt -rn -o TARGET | grep -q "^$WH" || rm -rf --one-file-system $WH

in_() { local h=$(hue $1); [[ $h =~ ^[0-9]+$ ]] && [ $h -ge $2 ] && [ $h -le $3 ]; }
step() { sed -n 's/.*step desktoptheme ok \([0-9]*\) ms.*/\1/p' $O/$1-broker.log; }
chk "world 1: an orange accent: the app's palette is orange (hue $(hue w1-orange))" "in_ w1-orange 10 50"
chk "... the desktop's accent turns green: the running app has a green palette (hue $(hue w1-green))" "in_ w1-green 90 160"
chk "... a new color every 200 ms for 2 s: the last one's palette (purple, hue $(hue w1-drag)), made once ($ND)" "in_ w1-drag 270 330 && [ $ND = 1 ]"
chk "... dark: the same light primary color, nothing computed ($NN)" "[ '$(cut -d' ' -f2 $O/w1-drag.txt)' = '$(cut -d' ' -f2 $O/w1-dark.txt)' ] && [ $NN = 0 ]"
chk "... more contrast in Android's settings: another primary color ($(cat $O/w1-dark.txt) -> $(cat $O/w1-contrast.txt))" "[ -s $O/w1-contrast.txt ] && ! cmp -s $O/w1-dark.txt $O/w1-contrast.txt"
chk "... a gray accent: a gray palette ($(cat $O/w1-gray.txt))" "[ '$(hue w1-gray)' = gray ]"
chk "... no accent: Android's own colors, no overlay, no setting" "[ -s $O/w1-none.txt ] && ! grep -qE '(accent|neutral|dynamic)\$' $O/w1-overlays.txt && grep -qx null $O/w1-setting.txt"
chk "world 2: the same desktop: the palette is there ($(cat $O/w2-blue.txt)), nothing computed (step $(step w2) ms)" "cmp -s $O/w1-blue.txt $O/w2-blue.txt && in_ w2-blue 190 250 && ! grep -aq 'desktop theme: ' $O/w2-broker.log"
chk "world 3: the accent changed while no world ran: the first app starts in it, once (hue $(hue w3-orange), step $(step w3) ms)" "in_ w3-orange 10 50 && cmp -s $O/w1-orange.txt $O/w3-orange.txt && [ '$(cat $O/w3-starts.txt)' = 1 ]"
chk "no failure of the theme" "! grep -ahE 'desktop theme: .*(Exception|not ready|no accent)' $O/w[1-3]-broker.log"
world_end

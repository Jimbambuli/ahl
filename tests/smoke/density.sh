#!/bin/bash
# Smoke test "density": the display's density is the desktop's scale times its text size (Settings portal: KDE's general font, GNOME's font-name and text-scaling-factor), so that Android's body text (16 sp) is as large as the desktop's text; ahl.DesktopDensity.
# World 1 KDE 10 pt at 1.5: the world starts with it, «Default» of Android's display size is it, the font and the scale changed at run time, then the user's own value. 2 same desktop: the user's value stays. 3 GNOME at 2, from data of a world without a density of the desktop. 4 a touch screen: not below 160 dpi per logical pixel.
# usage: density.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.hello F=$T/own/bin/fakein
rm -f $O/w[1-4]-* $O/shot-*.png
export WKEEP=1 WH=$(mktemp -d /tmp/ahl-world.XXXXXX)   # one data directory for all worlds
look() { printf '%s\n' "$@" > $O/look.new; mv $O/look.new $O/look.txt; }
kde() { look "org.freedesktop.appearance color-scheme u 2" "org.kde.kdeglobals.General font s Noto Sans,$1,-1,5,400,0,0,0,0,0,0,0,0,0,0,1"; }
bus() {   # the Settings portal's fake on a session bus of its own for the next world (world_stop ends them)
  [ -z "$PF" ] || { kill $PF 2>/dev/null; wait $PF 2>/dev/null; }
  rm -f $O/bus; world_bus; AHL_FAKE_LOOK=$O/look.txt python3 -I $B/portalfake.py $O/none >> $O/portal.log 2>&1 & PF=$!
  await 30 eval "dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.portal.Desktop 2>/dev/null | grep -q true"
}
world() { bus; WORLD_SCALE=$1 world_start; [ -e $WH/installed ] || { install_apks $B/hello.apk; touch $WH/installed; }
  await 60 eval "grep -aq \"desktop tasks: the desktop's scale\" $O/broker.log"; }
wm() { sh window density > $O/$1.txt 2>&1; }   # NAME: the display's own density («Default») and the one set over it
own() { sed -n 's/^Physical density: //p' $O/$1.txt; }
now() { sed -n 's/^Override density: //p; s/^Physical density: //p' $O/$1.txt | tail -1; }
app() { applog $P | grep -a "HELLO density " | tail -1 | sed 's/^.*HELLO density //; s/ .*//'; }
size() { dumpsys activity activities | grep -A40 "$P" | grep -oE 'mBounds=Rect\([^)]*\)' | head -1; }
became() { await 20 eval "sh window density 2>/dev/null | tail -1 | grep -q ': $1\$'"; sleep 2; }

kde 10; world 1.5; wm w1-start; start w1-hello $P/.Main; sleep 2; app > $O/w1-app.txt; size > $O/w1-size0.txt
kde 12; became 240; wm w1-font; size > $O/w1-size1.txt; app >> $O/w1-app.txt
kde 10; became 200; wm w1-back
sh window density 230 >> $O/drive.txt 2>&1; wm w1-user; sh window density reset >> $O/drive.txt 2>&1; wm w1-default
kscreen-doctor output.1.scale.2 >> $O/scale.txt 2>&1; became 266; wm w1-scale
kscreen-doctor output.1.scale.1.5 >> $O/scale.txt 2>&1; became 200; wm w1-scale2
sh window density 230 >> $O/drive.txt 2>&1; sleep 1; cp $WH/broker/system/ahl_desktop_display $O/w1-state.txt; cp $O/broker.log $O/w1-broker.log; world_stop

world 1.5; wm w2-start; cp $O/broker.log $O/w2-broker.log; world_stop

sed -i '/^density=/d; /^text=/d' $WH/broker/system/ahl_desktop_display
look "org.freedesktop.appearance color-scheme u 2" "org.gnome.desktop.interface font-name s Adwaita Sans 12" "org.gnome.desktop.interface text-scaling-factor d 1.125"
world 2; wm w3-start; cp $O/broker.log $O/w3-broker.log; world_stop

kde 10; W0=$WAYLAND_DISPLAY
touchdesk() { for i in $(seq 100); do [ -S $XDG_RUNTIME_DIR/ahlworld ] && break; sleep 0.1; done; WAYLAND_DISPLAY=ahlworld $F sleep 60000 > $O/fakein.txt 2>&1; }   # a fake input client: the seat has touch while it is there
rm -f $XDG_RUNTIME_DIR/ahlworld*; touchdesk & TD=$!
world 1; wm w4-start; cp $O/broker.log $O/w4-broker.log; world_stop; kill $TD 2>/dev/null; wait $TD 2>/dev/null
[ -z "$PF" ] || { kill $PF 2>/dev/null; wait $PF 2>/dev/null; }
findmnt -rn -o TARGET | grep -q "^$WH" || rm -rf --one-file-system $WH

chk "world 1: KDE's 10 pt at 1.5: the display's own density is 200 dpi (16 sp = 20 px = 10 pt), nothing set over it" "[ '$(own w1-start)' = 200 ] && ! grep -q Override $O/w1-start.txt"
chk "... an app has it ($(head -1 $O/w1-app.txt) dpi)" "[ '$(head -1 $O/w1-app.txt)' = 200 ]"
chk "... 12 pt while it runs: 240 dpi, in the app too; the window keeps its size ($(cat $O/w1-size1.txt))" "[ '$(now w1-font)' = 240 ] && [ '$(sed -n 2p $O/w1-app.txt)' = 240 ] && [ -s $O/w1-size0.txt ] && cmp -s $O/w1-size0.txt $O/w1-size1.txt"
chk "... 10 pt again: 200 dpi" "[ '$(now w1-back)' = 200 ]"
chk "... the user's 230 dpi, and «Default» of Android's display size is the desktop's 200" "[ '$(now w1-user)' = 230 ] && [ '$(now w1-default)' = 200 ] && ! grep -q Override $O/w1-default.txt"
chk "... the scale 2 while it runs: 266 dpi, 1.5 again: 200" "[ '$(now w1-scale)' = 266 ] && [ '$(now w1-scale2)' = 200 ]"
chk "world 2: the same desktop: the user's 230 dpi stays, «Default» is 200" "[ '$(now w2-start)' = 230 ] && [ '$(own w2-start)' = 200 ] && ! grep -q 'dpi (was' $O/w2-broker.log"
chk "world 3: GNOME's 12 pt times 1.125 at 2 (18 px): 360 dpi; data without a density of the desktop take it once" "[ '$(own w3-start)' = 360 ] && [ '$(now w3-start)' = 360 ] && grep -q 'density 360 dpi (was' $O/w3-broker.log"
chk "world 4: a touch screen: 160 dpi, not the text's 134" "[ '$(own w4-start)' = 160 ] && [ '$(now w4-start)' = 160 ]"
chk "each world: the density before SurfaceFlinger, $(sed -n 's/.*desktop density: .* in \([0-9]* ms\)$/\1/p' $O/w[1-4]-broker.log | tr '\n' ' ')" "[ \$(cat $O/w[1-4]-broker.log | grep -c 'desktop density: the display starts with') = 4 ]"
world_end

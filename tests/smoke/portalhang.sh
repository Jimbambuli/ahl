#!/bin/bash
# Smoke test "portalhang": the desktop's portal has its name on the bus and never answers (portalfake.py stopped): the world starts about as fast as with one that answers, with the desktop's last look;
# what the portal says when it goes on, and one that starts anew, is taken while the world runs (ahl.DesktopLook, device-world.sh answers)
# usage: portalhang.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
rm -f $O/w[1-2]-*
export WKEEP=1 WH=$(mktemp -d /tmp/ahl-world.XXXXXX)   # one data directory for both worlds
look() { printf '%s\n' "org.freedesktop.appearance color-scheme u 2" "org.kde.kdeglobals.General font s Noto Sans,$1,-1,5,400,0,0,0,0,0,0,0,0,0,0,1" > $O/look.new; mv $O/look.new $O/look.txt; }
fake() { rm -f $O/bus; world_bus; portal; }   # the bus of the next world (world_stop ends it) and the portal on it
portal() { AHL_FAKE_LOOK=$O/look.txt python3 -I $B/portalfake.py $O/none >> $O/portal.log 2>&1 & PF=$!
  await 30 eval "dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.portal.Desktop 2>/dev/null | grep -q true"; }
end() { kill -CONT $PF; kill $PF; wait $PF; } 2> /dev/null
ms() { local t=${EPOCHREALTIME/[.,]/}; echo $((t / 1000)); }
world() { local s=$(ms); WORLD_SCALE=1.5 world_start; echo $(($(ms) - s)) > $O/$1-ms.txt; await 60 eval "grep -aq \"desktop tasks: the desktop's scale\" $O/broker.log"; }
density() { sh window density 2> /dev/null | tail -1 | grep -oE '[0-9]+$'; }

look 10; fake
world w0; world_stop; end   # (the first start of the data is slower)
fake; world w1; density > $O/w1-density.txt; cp $O/broker.log $O/w1-broker.log; world_stop; end
fake; kill -STOP $PF; world w2; density > $O/w2-density.txt; cp $O/broker.log $O/w2-broker.log
look 12; kill -CONT $PF; await 20 eval '[ "$(density)" = 240 ]'; density > $O/w2-late.txt
end; look 10; portal; await 20 eval '[ "$(density)" = 200 ]'; density > $O/w2-anew.txt
cp $O/broker.log $O/w2-end.log; world_stop; end
findmnt -rn -o TARGET | grep -q "^$WH" || rm -rf --one-file-system $WH

a=$(cat $O/w1-ms.txt) b=$(cat $O/w2-ms.txt)
chk "a portal that hangs: the world starts in $b ms, with one that answers in $a ms: at most 1 s more" "[ $((b - a)) -le 1000 ]"
chk "... the world says so" "grep -q 'the desktop did not answer yet:.* print' $O/w2-broker.log && ! grep -q 'the desktop did not answer yet' $O/w1-broker.log"
chk "... the density is the last one ($(cat $O/w2-density.txt) dpi)" "[ '$(cat $O/w1-density.txt)' = 200 ] && [ '$(cat $O/w2-density.txt)' = 200 ]"
chk "... what it says when it goes on is taken: 12 pt, $(cat $O/w2-late.txt) dpi" "[ '$(cat $O/w2-late.txt)' = 240 ]"
chk "a portal that starts anew is read again: 10 pt, $(cat $O/w2-anew.txt) dpi" "[ '$(cat $O/w2-anew.txt)' = 200 ]"
world_end

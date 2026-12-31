#!/bin/bash
# Smoke test "captionsize": the title bar AHL draws (bar "back") has the size of the desktop's own, also with a display size chosen in Android (before the window
# opens and while it is there), and its buttons and title with it.
# KWin: as high as the bar KWin draws in the same session (hello has AHL's bar, gesturetest KWin's; KWin's number from a script of its), at the scales
# 1, 1.25, 1.5 and 2, and with a second title font. Mutter, which draws none: libadwaita's 46 logical pixels at the scales 1 and 1.5.
# env AHL_TEST_COMPOSITOR=kwin (default) | mutter
# usage: captionsize.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
C=${AHL_TEST_COMPOSITOR:-kwin} P=io.github.jimbambuli.ahl.hello G=io.github.jimbambuli.ahl.gesturetest
rm -f $O/sizes.txt $O/parts.txt; mkdir -p $XDG_CONFIG_HOME/QtProject
printf '[Rules]\nkwin_scripting.debug=true\njs.debug=true\n' > $XDG_CONFIG_HOME/QtProject/qtlogging.ini; export QT_FORCE_STDERR_LOGGING=1
[ $C = mutter ] || export XDG_CURRENT_DESKTOP=KDE KDE_FULL_SESSION=true KDE_SESSION_VERSION=6   # KWin's Breeze reads the title font as on Plasma
look() {   # FAMILY POINTS: KWin's title font (kdeglobals) and what KDE's portal tells of it
  if [ $C = mutter ]; then printf '%s\n' "org.freedesktop.appearance color-scheme u 0" "org.gnome.desktop.interface font-name s $1 $2" \
    "org.gnome.desktop.wm.preferences button-layout s appmenu:minimize,close" > $O/look.txt; return; fi
  local f="$1,$2,-1,5,400,0,0,0,0,0,0,0,0,0,0,1"
  printf '[General]\nfont=%s\n\n[WM]\nactiveFont=%s\n\n[Colors:Header]\nBackgroundNormal=222,224,226\nForegroundNormal=35,38,41\n\n[Colors:Header][Inactive]\nBackgroundNormal=239,240,241\nForegroundNormal=112,125,138\n' "$f" "$f" > $XDG_CONFIG_HOME/kdeglobals
  printf '%s\n' "~ org.kde.kdeglobals.Colors:Header BackgroundNormal s 222,224,226" "~ org.kde.kdeglobals.Colors:Header ForegroundNormal s 35,38,41" \
    "~ org.kde.kdeglobals.Colors:Header][Inactive BackgroundNormal s 239,240,241" "~ org.kde.kdeglobals.Colors:Header][Inactive ForegroundNormal s 112,125,138" \
    "org.freedesktop.appearance color-scheme u 2" "org.kde.kdeglobals.General font s $f" "org.kde.kdeglobals.WM activeFont s $f" > $O/look.new; mv $O/look.new $O/look.txt
}
cat > $O/geo.js <<'JS'
for (const w of workspace.windowList()) if (w.normalWindow) print("GEO " + w.resourceClass + " " + (w.clientGeometry.y - w.frameGeometry.y));
JS
kwin() { dbus-send --session --print-reply --dest=org.kde.KWin "$@" 2>> $O/kwin-calls.txt; }
theirs() {   # the height of KWin's bar in logical pixels
  local n=$(grep -c "GEO $G" $O/kwin.log) id; id=$(kwin /Scripting org.kde.kwin.Scripting.loadScript string:$O/geo.js string:geo$SECONDS$RANDOM | awk '/int32/ {print $2}')
  kwin /Scripting/Script$id org.kde.kwin.Script.run > /dev/null; await 5 eval "[ \$(grep -c 'GEO $G' $O/kwin.log) -gt $n ]"; grep "GEO $G" $O/kwin.log | tail -1 | awk '{print $NF}'; }
bar() { grep -oE 'window bar: task [0-9]+ \(bar back, [^)]*\): caption [0-9]+ px.*' $O/broker.log | tail -1; }
ours() { bar | grep -oE 'caption [0-9]+' | cut -d' ' -f2; }
parts() { bar | sed -nE 's/.*buttons ([0-9]+) px.* title ([0-9]+) px.*/buttons \1 px, title \2 px/p'; }
sized() {   # NAME SCALE: once the bar rests, "NAME ours the-desktop's" in pixels, and its buttons and title in parts.txt
  local a= b=x d; for i in $(seq 20); do sleep 1; a=$b; b="$(bar)"; [ $i -gt 3 ] && [ "$a" = "$b" ] && break; done
  if [ $C = mutter ]; then d=46; else d=$(theirs); fi
  echo "$1 $(ours) $(python3 -I -c "import sys; print(round(float(sys.argv[1]) * float(sys.argv[2])))" "$d" $2)" >> $O/sizes.txt; echo "$1 $(parts)" >> $O/parts.txt; [ $C = mutter ] || screenshot $O/shot-$1.png; }
same() { awk -v n="$1" '$1 == n {d = $2 - $3; ok = NF == 3 && $2 > 0 && $3 > 0 && d <= 1 && d >= -1} END {exit !ok}' $O/sizes.txt; }
is() { awk -v n="$1" '$1 == n {print "AHL " $2 " px, the desktop " $3 " px"}' $O/sizes.txt; }
part() { sed -n "s/^$1 //p" $O/parts.txt; }
like() { [ -n "$(part $2)" ] && [ "$(part $1)" = "$(part $2)" ]; }
scale() { if [ $C = mutter ]; then python3 -I $B/mutteroutput.py 1 scale:$1; else kscreen-doctor output.1.scale.$1; fi >> $O/scale.txt 2>&1; }
config() { timeout 60 $T/own/bin/ahl sandbox am config put "$@" >> $O/config.txt 2>&1; }
size() { sh window density "$@" >> $O/density.txt 2>&1; echo "$1: $(sh window density | tr '\n' ' ')" >> $O/density.txt; }   # Android's display size (a step larger than the desktop's), "reset": the desktop's
world() {   # the desktop with look.txt at the scale 1.5, its data in WH
  world_bus; AHL_FAKE_LOOK=$O/look.txt python3 -I $B/portalfake.py $O/none >> $O/portal.log 2>&1 & PF=$!
  await 30 eval "dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner string:org.freedesktop.portal.Desktop 2>/dev/null | grep -q true"
  WORLD_OUTPUT=2400x1800 WORLD_AFTER_KWIN="scale 1.5" world_start
}
windows() { [ $C = mutter ] || { start desktop $G/.Main; sleep 1; screenshot $O/shot-desktop-$1.png; }; start ahl $P/.Main; }
end() { cp $O/broker.log $O/broker-$1.txt; world_stop; kill $PF 2>/dev/null; wait $PF 2>/dev/null; }

export WH=$(mktemp -d /tmp/ahl-world.XXXXXX) WKEEP=1
if [ $C = mutter ]; then SCALES="1.5 1" BIG=234; look "Adwaita Sans" 11; else SCALES="1.5 1 1.25 2" BIG=232; look "Noto Sans" 10; fi
world; install_apks $B/hello.apk $B/gesturetest.apk; config $P bar back; config $G bar system
size $BIG; windows 1; sized chosen-before 1.5
size reset; sized 1.5 1.5
size $BIG; sized chosen-later 1.5; size reset
for s in ${SCALES#* }; do scale $s; sized $s $s; done
[ $C = kwin ] || { size 180; sized chosen-1 1; size reset; }
end 1
if [ $C = kwin ]; then look "DejaVu Sans" 14; world; windows 2; sized font 1.5; end 2; fi
findmnt -rn -o TARGET | grep -q "^$WH" || rm -rf --one-file-system $WH $WH.outside

for s in $SCALES; do chk "scale $s: AHL's title bar as high as the desktop's ($(is $s); $(part $s))" "same $s"; done
chk "with a display size chosen in Android before the window opens ($BIG dpi) too: $(is chosen-before); $(part chosen-before)" "same chosen-before && like chosen-before 1.5"
chk "... chosen while it is there: $(is chosen-later); $(part chosen-later)" "same chosen-later && like chosen-later 1.5"
if [ $C = mutter ]; then chk "... at the scale 1 (180 dpi): $(is chosen-1); $(part chosen-1)" "same chosen-1 && like chosen-1 1"
else chk "another title font (DejaVu Sans 14): $(is font); $(part font)" "same font"; fi
chk "Android had the chosen display size, and the desktop's again" "[ \$(grep -c '^$BIG: .*Override density: $BIG' $O/density.txt) = 2 ] && grep '^reset: ' $O/density.txt | grep -qv Override"
world_end

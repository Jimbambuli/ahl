# Smoke test "splash" (sourced by pkg.sh): ahl's splash screen (native/splash.c) at an app's start, in pkg.sh's KWin session.
# With no world running it shows at once with its steps (AHL_RUN/splash) and ends with the app's first window; with the world running, or switched off in AHL Settings, none; if the world cannot start it shows ahl's message until closed.
export AHL_SPLASH=1
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
ms() { date +%s%3N; }
F=$AHL_HOME/run/splash ST=io.github.jimbambuli.ahl.settings
# the splash screens of this session (by the status file they read): seen when, their status lines
watch() {   # NAME: until OUTDIR/NAME.stop; OUTDIR/NAME.seen: "MS PID" per splash screen first seen, NAME.gone: "MS PID", NAME.lines
  local p seen=() s
  while [ ! -e $O/$1.stop ]; do
    for p in $(pgrep -f "ahl_splash $F "); do [[ " ${seen[*]} " == *" $p "* ]] || { seen+=($p); echo "$(ms) $p" >> $O/$1.seen; tr '\0' ' ' < /proc/$p/cmdline >> $O/$1.cmd; }; done
    for s in "${seen[@]}"; do kill -0 $s 2> /dev/null || { grep -q " $s\$" $O/$1.gone 2> /dev/null || echo "$(ms) $s" >> $O/$1.gone; }; done
    if [ -n "$SHOT" ] && [ ! -e $O/shot-$1.png ] && grep -q '^services' $F 2> /dev/null; then spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; fi
    sleep 0.05
  done
  cp $F.last $O/$1.lines 2> /dev/null   # its steps (ahl keeps them)
}
spectacle -b -n -f -o $O/shot-empty.png > /dev/null 2>&1
differs() { python3 -I -c "import sys; from PIL import Image, ImageChops; a, b = Image.open(sys.argv[1]).convert('RGB'), Image.open(sys.argv[2]).convert('RGB')
print(sum(1 for p in ImageChops.difference(a, b).getdata() if max(p) > 24))" $1 $2 2> /dev/null || echo 0; }

# 1. a start of an app while no world runs (the starter's stand-in has no desktop window)
$CLI --install $T/broker/hello.apk > $O/install.txt 2>&1; $CLI stop > /dev/null 2>&1
SHOT=1 watch first & WP=$!
t0=$(ms); GTK_THEME=Adwaita $CLI io.github.jimbambuli.ahl.hello > $O/start1.txt 2>&1; echo "rc $?" >> $O/start1.txt; t1=$(ms)
sleep 1; touch $O/first.stop; wait $WP
s0=$(head -1 $O/first.seen 2> /dev/null | cut -d' ' -f1); g0=$(head -1 $O/first.gone 2> /dev/null | cut -d' ' -f1)
echo "command $t0 .. $t1, splash seen ${s0:-never} (+$(( ${s0:-0} - t0 )) ms), gone ${g0:-never} (+$(( ${g0:-0} - t0 )) ms)" > $O/times.txt
awk '$1 == "native" {print "native service " $2} $1 == "step" {s = s "system service " $2 "\n"} END {printf "%s", s}' $T/broker/system-services.txt > $O/steps-want.txt
N=$(grep -c . $O/steps-want.txt)
grep '^services ' $O/first.lines | awk '{i = $2; $1 = $2 = $3 = ""; sub(/^ +/, ""); print (i == ++k ? "" : "WRONG " i " ") $0}' > $O/steps-seen.txt
chk "the command shows the splash screen at once (before the world: its first line start), one" "[ \$(grep -c . $O/first.seen) = 1 ] && [ \$(( s0 - t0 )) -lt 1500 ] && [ \"\$(head -1 $O/first.lines)\" = start ]"
chk "... its steps: the world's $N services in order by name (native, system), each of N" "diff -q $O/steps-want.txt $O/steps-seen.txt > /dev/null && [ \$(grep '^services ' $O/first.lines | cut -d' ' -f3 | sort -u) = $N ]"
chk "... then the app by its name and its steps (task, sandbox, process), its window last" "grep -qx 'app' $O/first.lines && grep -qx 'app Hello' $O/first.lines && [ \"\$(grep '^appstep ' $O/first.lines | sort | tr '\\n' ' ')\" = 'appstep 1 3 task appstep 2 3 app sandbox appstep 3 3 app process ' ] && [ \"\$(tail -1 $O/first.lines)\" = done ]"
chk "... it ends with the app's first window (the bridge's shown), the command after it" "grep -q 'rc 0' $O/start1.txt && grep -q 'desktop tasks: shown [0-9]' $AHL_HOME/log/broker.log && [ -n \"$g0\" ] && [ $g0 -le $(( t1 + 500 )) ] && [ ! -e $F ]"
chk "... with AHL's version (the tree's: build, VERSION)" "grep -qF ' $F '\$(cat $T/data/version)' ' $O/first.cmd"
chk "... on the screen (the screenshot differs from the empty desktop)" "[ \$(differs $O/shot-empty.png $O/shot-first.png) -gt 5000 ]"
# the splash's window: differs from the empty desktop; no dark band (theme title bar) in its top rows
python3 -I -c "import sys; from PIL import Image, ImageChops
a, b = Image.open(sys.argv[1]).convert('RGB'), Image.open(sys.argv[2]).convert('RGB')
x0, y0, x1, y1 = ImageChops.difference(a, b).point(lambda v: 255 if v > 24 else 0).getbbox()
dark = [y for y in range(y0, min(y0 + 80, y1)) if sum(1 for x in range(x0 + 20, x1 - 20) if sum(b.getpixel((x, y))) < 90) > (x1 - x0 - 40) // 2]
print('window', x0, y0, x1, y1, 'dark rows', len(dark))" $O/shot-empty.png $O/shot-first.png > $O/band.txt 2>&1
chk "... under Adwaita no dark band at its top (an empty title bar took the theme's style)" "grep -q 'dark rows 0\$' $O/band.txt"
# 2. the world runs: no splash screen
watch running & WP=$!
$CLI io.github.jimbambuli.ahl.hello > $O/start2.txt 2>&1; echo "rc $?" >> $O/start2.txt; sleep 1; touch $O/running.stop; wait $WP
chk "a start while the world runs: no splash screen" "grep -q 'rc 0' $O/start2.txt && [ ! -s $O/running.seen ]"
# 3. switched off in AHL Settings (its setting, read before the start)
$CLI shell config put $ST splash off > $O/config.txt 2>&1; $CLI stop > /dev/null 2>&1
watch off & WP=$!
$CLI io.github.jimbambuli.ahl.hello > $O/start3.txt 2>&1; echo "rc $?" >> $O/start3.txt; sleep 1; touch $O/off.stop; wait $WP
chk "switched off (the starter's splash off): none, the start as before" "grep -qx '$ST splash off' $AHL_HOME/broker/system/app-config && grep -q 'rc 0' $O/start3.txt && [ ! -s $O/off.seen ]"
$CLI shell config put $ST splash >> $O/config.txt 2>&1; $CLI stop > /dev/null 2>&1
# 4. the world does not start (the broker cannot write run/version): ahl's message on the splash screen until it is closed
rm -f $AHL_HOME/run/version; mkdir $AHL_HOME/run/version
watch failed & WP=$!
$CLI io.github.jimbambuli.ahl.hello > $O/start4.txt 2>&1 & CP=$!
for i in $(seq 300); do grep -qs '^error ' $F && break; sleep 0.1; done; sleep 2
spectacle -b -n -f -o $O/shot-failed.png > /dev/null 2>&1
kill -0 $CP 2> /dev/null && echo "waits" > $O/failed-wait.txt
pkill -f "ahl_splash $F "; wait $CP; echo "rc $?" >> $O/start4.txt; sleep 1; touch $O/failed.stop; wait $WP; rmdir $AHL_HOME/run/version
cp $AHL_HOME/log/broker.log $O/broker-failed.log 2> /dev/null
chk "the world does not start: the splash screen shows ahl's message, the command waits until it is closed" "grep -q '^error ' $O/failed.lines && [ -s $O/failed-wait.txt ] && ! grep -q 'rc 0' $O/start4.txt && [ \$(differs $O/shot-empty.png $O/shot-failed.png) -gt 5000 ]"
# 5. the logo moves (waves, sway, blink) and stands still: with animations switched off in the desktop, once the start failed, with an app's icon
SP=$T/own/bin/ahl_splash; SS=$O/logo.status
logo_shots() {   # NAME [ARGS]: the splash screen NAME seen twice 0.7 s apart; the pixels that differ
  printf 'start\nservices 1 4 a\n' > $SS
  $SP $SS 1.0.0 "${@:2}" < $SS > /dev/null 2>&1 & local P=$!   # the status is its input, as ahl starts it
  sleep 1.5; spectacle -b -n -f -o $O/shot-$1-a.png > /dev/null 2>&1; sleep 0.7; spectacle -b -n -f -o $O/shot-$1-b.png > /dev/null 2>&1
  if [ "$1" = failed-logo ]; then echo 'error no' >> $SS; sleep 1; spectacle -b -n -f -o $O/shot-$1-a.png > /dev/null 2>&1; sleep 0.7; spectacle -b -n -f -o $O/shot-$1-b.png > /dev/null 2>&1; fi
  kill $P 2> /dev/null; wait $P 2> /dev/null; differs $O/shot-$1-a.png $O/shot-$1-b.png > $O/diff-$1.txt
}
logo_shots moving
mkdir -p $XDG_CONFIG_HOME/glib-2.0/settings; printf '[org/gnome/desktop/interface]\nenable-animations=false\n' > $XDG_CONFIG_HOME/glib-2.0/settings/keyfile
GSETTINGS_BACKEND=keyfile logo_shots still; rm -f $XDG_CONFIG_HOME/glib-2.0/settings/keyfile
logo_shots failed-logo
python3 -I -c "from PIL import Image; Image.new('RGB', (64, 64), (200, 40, 40)).save('$O/icon.png')"
logo_shots icon $O/icon.png
chk "the logo moves: two views 0.7 s apart differ (waves at the balls, sway)" "[ \$(cat $O/diff-moving.txt) -gt 100 ]"
chk "... animations off in the desktop (gtk-enable-animations): it stands still" "[ \$(cat $O/diff-still.txt) = 0 ]"
chk "... the start failed: it stands still (the message and its button stay)" "[ \$(cat $O/diff-failed-logo.txt) = 0 ] && [ \$(differs $O/shot-moving-a.png $O/shot-failed-logo-a.png) -gt 1000 ]"
chk "... an app's icon as argument: that icon, standing still" "[ \$(cat $O/diff-icon.txt) = 0 ] && [ \$(differs $O/shot-moving-a.png $O/shot-icon-a.png) -gt 100 ]"
cat $O/times.txt >> $O/summary.txt
cat $O/summary.txt; [ $ok = 0 ]

# Smoke test "splash" (sourced by pkg.sh): ahl's splash screen (native/splash.c) at an app's start, in pkg.sh's KWin session.
#  - the world does not run: `ahl PACKAGE` (hello, installed before) shows it at once, before the world, with its steps (AHL_RUN/splash: start,
#    services I N NAME of the world's native and system services, app, app LABEL, appstep I N NAME of the app, done); it ends with the app's
#    first window, the command after it; a screenshot of it, under GTK's own theme (Adwaita) without a title bar of it
#  - the world runs: none; AHL Settings' switch off (the starter's setting splash off): none, the start as before
#  - the world does not start (its broker cannot write run/version here): the splash screen shows ahl's message until it is closed
# Results in $O/summary.txt.
export AHL_SPLASH=1
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
ms() { date +%s%3N; }
F=$AHL_HOME/run/splash ST=io.github.jimbambuli.ahl.settings
# the splash screens of this session (their processes, by the status file they read): seen when, their status lines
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

# 1. a start of an app while no world runs (hello: the starter's stand-in has no window of the desktop, the home task)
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
chk "... then the app by its name and its steps (activity, sandbox, process), its window last" "grep -qx 'app' $O/first.lines && grep -qx 'app Hello' $O/first.lines && [ \"\$(grep '^appstep ' $O/first.lines | tr '\\n' ' ')\" = 'appstep 1 3 activity appstep 2 3 app sandbox appstep 3 3 app process ' ] && [ \"\$(tail -1 $O/first.lines)\" = done ]"
chk "... it ends with the app's first window (the bridge's shown), the command after it" "grep -q 'rc 0' $O/start1.txt && grep -q 'desktop tasks: shown [0-9]' $AHL_HOME/log/broker.log && [ -n \"$g0\" ] && [ $g0 -le $(( t1 + 500 )) ] && [ ! -e $F ]"
chk "... with AHL's version (the tree's: build, VERSION)" "grep -qF ' $F '\$(cat $T/data/version)' ' $O/first.cmd"
chk "... on the screen (the screenshot differs from the empty desktop)" "[ \$(differs $O/shot-empty.png $O/shot-first.png) -gt 5000 ]"
# the splash's window: what differs from the empty desktop; no dark band (a title bar of the theme) in its top rows
python3 -I -c "import sys; from PIL import Image, ImageChops
a, b = Image.open(sys.argv[1]).convert('RGB'), Image.open(sys.argv[2]).convert('RGB')
x0, y0, x1, y1 = ImageChops.difference(a, b).point(lambda v: 255 if v > 24 else 0).getbbox()
dark = [y for y in range(y0, min(y0 + 80, y1)) if sum(1 for x in range(x0 + 20, x1 - 20) if sum(b.getpixel((x, y))) < 90) > (x1 - x0 - 40) // 2]
print('window', x0, y0, x1, y1, 'dark rows', len(dark))" $O/shot-empty.png $O/shot-first.png > $O/band.txt 2>&1
chk "... under Adwaita no dark band at its top (an empty title bar took the theme's style: R59)" "grep -q 'dark rows 0\$' $O/band.txt"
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
cat $O/times.txt >> $O/summary.txt
cat $O/summary.txt; [ $ok = 0 ]

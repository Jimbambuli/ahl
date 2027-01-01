# Smoke test "splash" (sourced by pkg.sh): ahl's splash screen (rust/splash) at an app's start, in pkg.sh's KWin session.
# With no world running it shows at once with its steps (AHL_RUN/splash) and ends with the app's first window; with the world running, or switched off in AHL Settings, none; if the world cannot start it ends and a notification
# says so; where the desktop has none a mark stays until it is closed.
unset LANGUAGE LC_ALL LC_MESSAGES; export AHL_SPLASH=1 LANG=C.UTF-8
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
t0=$(ms); $CLI io.github.jimbambuli.ahl.hello > $O/start1.txt 2>&1; echo "rc $?" >> $O/start1.txt; t1=$(ms)
sleep 1; touch $O/first.stop; wait $WP
s0=$(head -1 $O/first.seen 2> /dev/null | cut -d' ' -f1); g0=$(head -1 $O/first.gone 2> /dev/null | cut -d' ' -f1)
echo "command $t0 .. $t1, splash seen ${s0:-never} (+$(( ${s0:-0} - t0 )) ms), gone ${g0:-never} (+$(( ${g0:-0} - t0 )) ms)" > $O/times.txt
awk '$1 == "native" {print "native service " $2} $1 == "step" {s = s "system service " $2 "\n"} END {printf "%s", s}' $T/broker/system-services.txt > $O/steps-want.txt
N=$(grep -c . $O/steps-want.txt)
grep '^services ' $O/first.lines | awk '{i = $2; $1 = $2 = $3 = ""; sub(/^ +/, ""); print (i == ++k ? "" : "WRONG " i " ") $0}' > $O/steps-seen.txt
chk "the command shows the splash screen at once (before the world: its first line start), one" "[ \$(grep -c . $O/first.seen) = 1 ] && [ \$(( s0 - t0 )) -lt 1500 ] && [ \"\$(head -1 $O/first.lines)\" = start ]"
chk "... its steps: the world's $N services in order by name (native, system), each of N" "diff -q $O/steps-want.txt $O/steps-seen.txt > /dev/null && [ \$(grep '^services ' $O/first.lines | cut -d' ' -f3 | sort -u) = $N ]"
chk "... then the app by its name and its steps (task, sandbox, process), its window last" "grep -qx 'app' $O/first.lines && grep -qx 'app Hello' $O/first.lines && [ \"\$(grep '^appstep ' $O/first.lines | sort | tr '\\n' ' ')\" = 'appstep 1 3 task appstep 2 3 app sandbox appstep 3 3 app process ' ] && [ \"\$(tail -1 $O/first.lines)\" = done ]"
chk "... it ends with the app's first window (the bridge's shown), the command after it" "grep -q 'rc 0' $O/start1.txt && grep -q 'desktop tasks: shown [0-9]' $AHL_HOME.outside/log/broker.log && [ -n \"$g0\" ] && [ $g0 -le $(( t1 + 500 )) ] && [ ! -e $F ]"
chk "... with the picture of AHL's name and version (the tree's: build)" "grep -qF ' $F $T/data/logo-text.pgm ' $O/first.cmd"
chk "... on the screen (the screenshot differs from the empty desktop)" "[ \$(differs $O/shot-empty.png $O/shot-first.png) -gt 5000 ]"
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
# 4. the world does not start (the broker cannot write outside/version): a notification says it, the splash screen goes and the command ends
rm -f $AHL_HOME.outside/version; mkdir $AHL_HOME.outside/version
notes() { grep "^NOTIFY .*|the Android services did not start" $O/notify.log 2> /dev/null; }
watch failed & WP=$!
timeout 60 $CLI io.github.jimbambuli.ahl.hello > $O/start4.txt 2>&1; echo "rc $?" >> $O/start4.txt; sleep 1; touch $O/failed.stop; wait $WP
chk "the world does not start: a notification that stays says so, the command says it too and ends" "[ \$(notes | grep -c 'urgency=2') = 1 ] && grep -q 'the Android services did not start' $O/start4.txt && grep -qx 'rc 1' $O/start4.txt && grep -q 'did not start' $AHL_HOME.outside/log/message.log"
chk "... the splash screen goes" "grep -qx start $O/failed.lines && ! pgrep -f 'ahl_splash $F ' > /dev/null"
# a question: its button, its end by the user, and by the end of who asked
notify() { gdbus call --session -d org.freedesktop.Notifications -o /org/freedesktop/Notifications -m io.github.jimbambuli.ahl.TestNotify.$1 "${@:2}" > /dev/null; }
question() {   # the notification's number in ID, the program that asks in QP
  local n=$(grep -c '^NOTIFY .*|do,Do it|' $O/notify.log)
  $T/own/bin/ahl_desktop ask 30 message urgent AHL 'a & <b>?' 'Do it' & QP=$!
  for i in $(seq 50); do [ $(grep -c '^NOTIFY .*|do,Do it|' $O/notify.log) -gt $n ] && break; sleep 0.1; done
  sleep 0.2; ID=$(sed -n 's/^NOTIFY \([0-9]*\) .*|do,Do it|.*/\1/p' $O/notify.log | tail -1)
}
question; notify Action $ID do; wait $QP; r1=$?; question; notify Dismiss $ID; wait $QP; r2=$?; question; kill $QP; wait $QP; r3=$?
chk "a question: its button ($r1), closed ($r2), who asked ends ($r3) and it goes; its text is no markup" "[ $r1.$r2.$r3 = 10.0.0 ] && grep -qx 'CLOSE $ID' $O/notify.log && grep -q '|a &amp; &lt;b&gt;?|' $O/notify.log"
# a desktop without notifications: the mark, until it is closed
kill $(mine "notifyd.py $O/notify.log"); sleep 0.5
timeout 60 $CLI io.github.jimbambuli.ahl.hello > $O/start5.txt 2>&1 & CP=$!
for i in $(seq 300); do pgrep -f "ahl_splash $AHL_HOME.outside/window-" > $O/mark.txt && break; sleep 0.1; done; sleep 1
spectacle -b -n -f -o $O/shot-failed.png > /dev/null 2>&1; kill -0 $CP 2> /dev/null && echo "waits" > $O/failed-wait.txt
$T/own/bin/fakein sleep 300 key 1 1 sleep 50 key 1 0 > $O/fakein.txt 2>&1; for i in $(seq 30); do kill -0 $CP 2> /dev/null || { echo closed >> $O/failed-wait.txt; break; }; sleep 0.1; done
kill $(mine "ahl_splash $AHL_HOME.outside/window-") 2> /dev/null; wait $CP; rmdir $AHL_HOME.outside/version; cp $AHL_HOME.outside/log/broker.log $O/broker-failed.log 2> /dev/null
chk "... without a notification service a mark is there until Escape closes it" "[ -s $O/mark.txt ] && [ \"\$(tr '\\n' ' ' < $O/failed-wait.txt)\" = 'waits closed ' ] && [ \$(differs $O/shot-empty.png $O/shot-failed.png) -gt 5000 ]"
# 5. the logo moves (waves, sway, blink) and stands still: with animations switched off in the desktop, and as a mark; a bar that grows, as the last start did where its times are known; dark by the portal
SP=$T/own/bin/ahl_splash; SS=$O/logo.status
logo_shots() {   # NAME LINES [TIMES]: a splash screen seen twice 0.7 s apart; the pixels that differ
  printf "$2" > $SS
  $SP $SS $T/data/logo-text.pgm $3 < $SS > /dev/null 2>&1 & local P=$!   # the status is its input, as ahl starts it
  sleep 1.5; spectacle -b -n -f -o $O/shot-$1-a.png > /dev/null 2>&1; sleep 0.7; spectacle -b -n -f -o $O/shot-$1-b.png > /dev/null 2>&1
  [ "$1" != bar ] || { echo 'services 4 4 d' >> $SS; sleep 0.5; spectacle -b -n -f -o $O/shot-later.png > /dev/null 2>&1; }
  kill $P 2> /dev/null; wait $P 2> /dev/null; differs $O/shot-$1-a.png $O/shot-$1-b.png > $O/diff-$1.txt
}
green() { python3 -I -c "import sys; from PIL import Image
i = Image.open(sys.argv[1]).convert('RGB'); w, h = i.size; print(sum(1 for x in range(w) if i.getpixel((x, h // 2 + 107)) == (48, 182, 121)))" $1 2> /dev/null || echo -1; }
portal() { printf "$1" > $O/look; AHL_FAKE_LOOK=$O/look python3 -I $T/broker/portalfake.py > $O/portal.log 2>&1 & PP=$!; sleep 1; }
logo_shots bar 'start\npoints 4\nstep a\nservices 1 4 b\n' $O/new.times; logo_shots mark 'error\n'; printf '1000 services a\n9000 services b\n10000 done\n' > $O/known.times; logo_shots known 'start\nservices 1 4 a\n' $O/known.times
portal 'org.gnome.desktop.interface enable-animations b false\n'; logo_shots still 'start\n'; kill $PP; wait $PP 2> /dev/null
portal 'org.freedesktop.appearance color-scheme u 1\n'; logo_shots dark 'start\n'; kill $PP; wait $PP 2> /dev/null
chk "the logo moves: two views 0.7 s apart differ (waves at the balls, sway)" "[ \$(cat $O/diff-bar.txt) -gt 100 ]"
chk "... animations off in the desktop: it stands still" "[ \$(cat $O/diff-still.txt) = 0 ]"
chk "... the mark that a start failed: it stands still" "[ \$(cat $O/diff-mark.txt) = 0 ] && [ \$(differs $O/shot-still-a.png $O/shot-mark-a.png) -gt 500 ]"
chk "... dark as the desktop" "[ \$(differs $O/shot-bar-a.png $O/shot-dark-a.png) -gt 30000 ]"
b=($(green $O/shot-bar-b.png) $(green $O/shot-later.png) $(green $O/shot-known-a.png) $(green $O/shot-known-b.png))
chk "a bar from the beginning; it grows with the steps, and with the time where the last start's is known (${b[*]} pixels)" "[ ${b[0]} -gt 20 ] && [ ${b[1]} -gt ${b[0]} ] && [ ${b[2]} -gt 10 ] && [ ${b[3]} -gt ${b[2]} ]"
cat $O/times.txt >> $O/summary.txt
cat $O/summary.txt; [ $ok = 0 ]

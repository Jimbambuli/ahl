#!/bin/bash
# Smoke test "background": an app sent away by Back, Home, its window's minimize button or by itself. On a desktop that minimizes windows its window is minimized; on one that does not
# (xdg_toplevel.wm_capabilities, the phones' phoc: here KWin behind capsproxy.py) its window goes, the app stays in the background, and a start brings the same task back in a new window.
# usage: background.sh TREE OUTDIR goes|minimizes    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.background; MODE=$3; R=$O/steps.txt; rm -f $R; ENV=(); XP=
proxy() { only_std python3 -I $B/capsproxy.py $XDG_RUNTIME_DIR/ahlcaps $XDG_RUNTIME_DIR/ahlworld > $O/proxy.txt 2>&1 & XP=$!; await 10 grep -q '^ready' $O/proxy.txt; }
[ $MODE = minimizes ] || { WORLD_AFTER_KWIN=proxy; ENV=(--setenv WAYLAND_DISPLAY ahlcaps); }
WORLD_MAX_S=400 world_start "${ENV[@]}"
seat_held; install_apks $B/background.apk
timeout 60 $T/own/bin/ahl sandbox am config put $P bar back >> $O/drive.txt 2>&1   # the world's caption, with its buttons

count() { applog $P | grep -ac "BGT $1"; }
more() { [ $(count "$1") -gt $2 ]; }   # REGEX N: more than N such lines of the app
text() { applog $P | sed -n 's/.*BGT Main text "\(.*\)" task.*/\1/p' | tail -1; }
text_is() { [ "$(text)" = "$1" ]; }
focus() { dumpsys window 2> /dev/null | grep -m1 'mCurrentFocus=' | grep -q " $P/"; }
# the app's green on the desktop's screen
green() { screenshot $O/shot.png; python3 -I -c "
import sys; from PIL import Image
c = Image.open(sys.argv[1]).convert('RGB').getcolors(1 << 24)
sys.exit(sum(n for n, p in c if abs(p[0] - 0x20) + abs(p[1] - 0xa0) + abs(p[2] - 0x40) < 24) < 20000)" $O/shot.png; }
dark() { ! green; }
launch() { sh activity start-activity -W -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n $P/.${1:-Main} >> $O/drive.txt 2>&1; }   # as a launcher does
# a start without the launcher's activation token does not bring back a window the user minimized: KWin's task bar does
taskbar() {
  [ $MODE = minimizes ] || return 0; local n=taskbar-$RANDOM id
  echo "const w = workspace.windowList().filter(w => String(w.resourceClass).includes('$P'))[0]; w.minimized = false; workspace.activeWindow = w;" > $O/$n.js
  id=$(dbus-send --session --print-reply --dest=org.kde.KWin /Scripting org.kde.kwin.Scripting.loadScript string:$O/$n.js string:$n | awk '/int32/ {print $2}')
  dbus-send --session --print-reply --dest=org.kde.KWin /Scripting/Script$id org.kde.kwin.Script.run >> $O/drive.txt 2>&1
}
ask() { sh activity broadcast -a $P.$1 -p $P >> $O/drive.txt 2>&1; }
# NAME CMD...: CMD sends the app away: it stops, nothing of it is on the screen, its process and its task stay
away() {
  local n=$1 s=$(count 'Main onStop') p=$(world_pids "^$P\$") r=; shift; "$@"
  if [ $MODE = goes ] || [ $n != button ]; then await 10 more 'Main onStop' $s || r+=' not-stopped'; fi   # (Android keeps a window the user minimized running)
  await 10 dark || { r+=' window-there'; cp $O/shot.png $O/shot-$n-away.png; }
  [ -n "$p" ] && [ "$(world_pids "^$P\$")" = "$p" ] || r+=' process-gone'
  echo "$n away:${r:- ok}" >> $R
}
# NAME TEXT: a start brings it back on the screen with the focus, and what is typed goes to the text it had
back() {
  local r= was=$(text); launch; [ $1 != button ] || taskbar; await 10 green || { r+=' no-window'; cp $O/shot.png $O/shot-$1-back.png; }
  await 10 focus || r+=' no-focus'; sh input text $2; await 10 text_is "$was$2" || r+=" text-$(text)"
  echo "$1 back:${r:- ok}" >> $R
}
launch; await 20 green; await 10 focus; sh input text a; await 10 text_is a || echo "first: text $(text)" >> $R
for i in 1 2 3 4 5; do away back$i key BACK; back back$i $i; done
# a dialog: Back closes it alone; sent away with it, both come back
N=$(count 'Main onStop'); ask DIALOG; await 10 more 'Main dialog open' 0; sleep 1; key BACK; await 10 more 'Main dialog closed' 0; sleep 1
echo "dialog closed $(count 'Main dialog closed') stops $(($(count 'Main onStop') - N))" >> $R
ask DIALOG; await 10 more 'Main dialog open' 1; sleep 1; away dialog ask TO_BACK
launch; await 10 focus; sleep 1; key BACK; await 10 more 'Main dialog closed' 1; away afterdialog key BACK; back afterdialog d
# Back right after typing, the desktop's text input on
grep -aq 'hwc3-wayland: text input enabled on task' $L && echo "text input on" >> $R
typing() { sh input text xyz; key BACK; }
away typing typing; text_is "a12345dxyz" || echo "typed $(text)" >> $R; back typing t
away home key HOME; back home h
T1=$(applog $P | grep -aoE 'BGT Main onCreate task [0-9]+' | tail -1 | grep -oE '[0-9]+$')
button() { sh ahl.desktop_tasks request $T1 minimize >> $O/drive.txt 2>&1; }
away button button; back button b
# sent home before its first frame: no window, and the next start shows it
sh activity force-stop $P; await 10 dark; C=$(count 'Main onCreate')
sh activity start-activity -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n $P/.Main >> $O/drive.txt 2>&1; key HOME; sleep 6
dark && echo "early away: ok" >> $R || cp $O/shot.png $O/shot-early.png
launch; taskbar; await 10 green && await 10 focus && echo "early back: ok" >> $R
echo "main made $C" >> $R
# Android keeps a picture of the task it leaves: the system's server maps the window's buffer for it, whatever the card's kernel driver. Fullscreen: a new, larger buffer
# (and the activity made anew, without the text)
T1=$(applog $P | grep -aoE 'BGT Main onCreate task [0-9]+' | tail -1 | grep -oE '[0-9]+$')
picture() { find $H -path '*/snapshots/*' -name $T1.jpg -newer $O/before 2> /dev/null | grep .; }
input key 87 1 key 87 0; await 10 grep -q "hwc3-wayland: -> broker: state $T1 .*fullscreen" $L && echo "fullscreen: ok" >> $R; sleep 2
sh input text f; sleep 1; touch $O/before; away fullscreen key HOME; await 20 picture > /dev/null; sleep 1; cp "$(picture | head -1)" $O/snapshot.jpg 2>> $O/drive.txt
back fullscreen g
# Back that finishes
launch Ends; await 10 more 'Ends onCreate' 0; await 10 focus; sleep 1; key BACK; await 10 more 'Ends onDestroy' 0 && echo "ends: ok" >> $R
if [ $MODE = goes ]; then   # the app in the background counts as open, as a minimized one: the world does not end beneath it
  sh activity start-activity -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n $P/.Main >> $O/drive.txt 2>&1; await 10 green; away last key BACK
  timeout 60 $T/own/bin/ahl sandbox am config put io.github.jimbambuli.ahl.settings background 30 >> $O/drive.txt 2>&1; sleep 45
  kill -0 $BW 2> /dev/null && echo "stays: ok" >> $R
  sh activity force-stop $P; for i in $(seq 700); do kill -0 $BW 2> /dev/null || { echo "then ends: ok" >> $R; break; }; sleep 0.1; done
fi
world_stop; [ -z "$XP" ] || kill $XP 2> /dev/null

for s in back1 back2 back3 back4 back5; do chk "Back on the main page, $s: away and back in the same state ($(grep "^$s " $R | tr '\n' ' '))" "[ \$(grep -cE '^$s (away|back): ok' $R) = 2 ]"; done
chk "Back closes a dialog alone ($(grep '^dialog closed' $R))" "grep -qx 'dialog closed 1 stops 0' $R"
chk "sent away with a dialog open, back with it ($(grep -E '^(after)?dialog (away|back)' $R | tr '\n' ' '))" "[ \$(grep -cE '^(dialog away|afterdialog away|afterdialog back): ok' $R) = 3 ]"
chk "Back while typing, the text input on ($(grep -E '^(typ|text input)' $R | tr '\n' ' '))" "grep -qx 'text input on' $R && [ \$(grep -cE '^typing (away|back): ok' $R) = 2 ] && ! grep -q '^typed' $R"
for s in home button; do chk "$s: away and back ($(grep "^$s " $R | tr '\n' ' '))" "[ \$(grep -cE '^$s (away|back): ok' $R) = 2 ]"; done
chk "fullscreen: away and back ($(grep '^fullscreen' $R | tr '\n' ' '))" "[ \$(grep -cE '^fullscreen( away| back)?: ok' $R) = 3 ]"
SP=$(python3 -I -c "
import sys; from PIL import Image
i = Image.open(sys.argv[1]).convert('RGB'); c = i.getcolors(1 << 24)
print(100 * sum(n for n, p in c if abs(p[0] - 0x20) + abs(p[1] - 0xa0) + abs(p[2] - 0x40) < 40) // (i.width * i.height))" $O/snapshot.jpg 2>> $O/drive.txt)
chk "... and the system's picture of the task shows the app (its green on ${SP:-no picture:} %)" "[ '${SP:-0}' -ge 50 ] && ! grep -aqE 'lock buffer failed|drv_dumb_bo_map' $L"
chk "the same activity all the time ($(grep '^main made' $R))" "grep -qx 'main made 1' $R"
chk "home before its first frame: no window, and back ($(grep '^early' $R | tr '\n' ' '))" "[ \$(grep -cE '^early (away|back): ok' $R) = 2 ]"
chk "Back that finishes: the task ends" "grep -qx 'ends: ok' $R"
if [ $MODE = goes ]; then
  chk "the desktop's word was taken, nothing asked that it cannot" "grep -aq 'hwc3-wayland: the desktop does not minimize windows, has no window menu' $L && ! grep -q '^ignored' $O/proxy.txt"
  chk "the caption has no minimize button" "grep 'window bar: .*caption texts' $O/broker.log | tail -1 | grep -q 'close' && ! grep 'window bar: .*caption texts' $O/broker.log | tail -1 | grep -q 'minimize'"
  chk "the app in the background keeps the world, without it the world ends ($(grep -E '^(last|stays|then)' $R | tr '\n' ' '))" "[ \$(grep -cE '^(last away|stays|then ends): ok' $R) = 3 ]"
else
  chk "the desktop minimizes: its windows stay, asked to be minimized" "grep -aq 'hwc3-wayland: task [0-9]*: minimize 0 0 asked of the desktop' $L && ! grep -aq 'in the background: the desktop does not minimize' $L"
  chk "the caption has its minimize button" "grep 'window bar: .*caption texts' $O/broker.log | tail -1 | grep -q 'minimize'"
fi
world_end

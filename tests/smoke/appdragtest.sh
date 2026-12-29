# Smoke test "appdrag" (sourced by pkg.sh): an app dragged out of AHL Settings, from the list and from its page, by the mouse and by a finger. The program of the desktop under it (testdnd) gets a link to the app's menu entry, whose copy starts the app. An app without an entry, and another app's drag of an app, bring the desktop nothing.
# Needs AHL_STARTER_APK (AHL Settings itself).
ok=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
rm -f $O/summary.txt $O/testdnd.log
B=$T/broker S=io.github.jimbambuli.ahl.settings P=io.github.jimbambuli.ahl.hello WI=io.github.jimbambuli.ahl.win
BL=$AHL_HOME.outside/log/broker.log F=$T/own/bin/fakein D=$O/testdnd.log E=io.github.Jimbambuli.AHL.$P.desktop
await() { local t=$((SECONDS + $1)); shift; until "$@"; do [ $SECONDS -lt $t ] || return 1; sleep 0.1; done; }
n() { grep -cE "$2" $1 2> /dev/null; }                   # FILE REGEX: the lines that match
more() { [ $(n "$1" "$2") -gt $3 ]; }                    # FILE REGEX N
views() { $CLI shell cmd window dump-visible-window-views > $O/views.zip 2> /dev/null; python3 -I $B/viewdump.py $O/views.zip "$1/"; }
seen() { views $S | grep -q " id/$1 "; }
# at PACKAGE SELECTOR: "X Y" of the view's middle on the desktop: its place in Android's window from the desktop's window
at() {
  local v f g; v=($(views $1 | python3 -I $B/viewdump.py --pick $2)) || return 1
  f=($($CLI shell dumpsys window windows | awk -v p="$1/" 'index($0, "Window #") {f = index($0, p) > 0} f && match($0, / frame=\[-?[0-9]+,-?[0-9]+\]/) {s = substr($0, RSTART + 8, RLENGTH - 9); sub(",", " ", s); print s; exit}'))
  g=($(place $1)); echo $((g[0] + v[0] - f[0])) $((g[1] + v[1] - f[1]))
}
place() { drive $1 geo: | awk '$1 == "GEO" {x = int($(NF - 6)) " " int($(NF - 5)) " " int($(NF - 4)) " " int($(NF - 3))} END {print x}'; }   # its window on the desktop: X Y W H
# back to the list by its row (not by the key Back: the drop gave another window the desktop's focus)
list() { local p=($(at $S id/page_apps)); $F abs ${p[@]} sleep 100 btn 272 1 sleep 60 btn 272 0; await 10 seen shown_apps; sleep 1; }
# drag X Y X2 Y2, by the mouse; tdrag: by a finger, after a long press
drag() { local a=(abs $1 $2 sleep 150 btn 272 1 sleep 100) i; for i in $(seq 40); do a+=(abs $(($1 + ($3 - $1) * i / 40)) $(($2 + ($4 - $2) * i / 40)) sleep 16); done; $F "${a[@]}" sleep 800 btn 272 0 sleep 300; }
tdrag() { local a=(tdown 1 $1 $2 tframe sleep 900) i; for i in $(seq 40); do a+=(tmove 1 $(($1 + ($3 - $1) * i / 40)) $(($2 + ($4 - $2) * i / 40)) tframe sleep 16); done; $F "${a[@]}" sleep 800 tup 1 tframe sleep 300; }
out() {   # PACKAGE SELECTOR [t]: that view dragged onto testdnd (t: by a finger)
  local a=($(at $1 $2)) d=($(place testdnd)); [ ${#a[@]} = 2 ] && [ ${#d[@]} = 4 ] || { echo "out $*: ${a[*]} / ${d[*]}" >> $O/drive.txt; return 1; }
  ${3}drag ${a[@]} $((d[0] + d[2] / 2)) $((d[1] + d[3] / 2))
}
got() { await 5 more $D 'received file \[Desktop Entry\]' $1; }

$CLI $B/hello.apk > $O/install.txt 2>&1; await 30 test -f $DATA/applications/$E
touch $APPSLOG/testdnd.log; $F hold & HP=$!
$T/own/bin/testdnd --move x 2>> $D & DP=$!; await 10 grep -q shown $D
# a message with a button stays longer than its 2.75 s, which a busy machine needs to find the button
$CLI shell cmd settings put secure accessibility_interactive_ui_timeout_ms 60000 > /dev/null 2>&1
$CLI --size 900x700 $S > /dev/null 2>&1; await 30 seen shown_apps; sleep 2
drive $S move:20,20 > /dev/null; drive testdnd move:1150,600 > /dev/null; sleep 1
spectacle -b -n -f -o $O/shot-list.png > /dev/null 2>&1

# by the mouse from the list; the desktop copies what it gets, as a file manager does (a link stays a link)
out $S id/label; got 0
U=$(sed -n 's/.*received file .*(file:\/\/\(.*\))$/\1/p' $D | tail -1); mkdir -p $O/desk; rm -f $O/desk/*; cp -P "$U" $O/desk/
chk "the list, mouse: the desktop gets one file as text/uri-list, a link to the app's menu entry" '[ "$U" = $AHL_HOME/links/$E ] && [ "$(readlink $U)" = $DATA/applications/$E ] && [ $(n $D received) = 1 ]'
chk "... no other type of the drag (text would be a second meaning)" 'grep -q "may leave its window: 0 bytes of text" $BL'
chk "... its icon the app's, as large as in the list (36 dp)" 'grep -qE "desktop drag: an app.s drag.s shadow 36x36 touched at 18,18, [1-9][0-9]* pixels drawn" $BL'
chk "... AHL Settings stays on its list" 'seen shown_apps && ! seen shown_app'
C=$O/desk/$E
eval "$(sed -n 's/^Exec=//p' $C | sed 's/ %u / /')" > $O/start.txt 2>&1
chk "the copy on the desktop starts the app" '[ -L $C ] && await 20 more $BL "told app [0-9]* $P " 0'
$CLI shell cmd activity force-stop $P > /dev/null 2>&1; sleep 1

# a click opens the app's page as before; from its head
p=($(at $S id/label)); $F abs ${p[@]} sleep 100 btn 272 1 sleep 60 btn 272 0
chk "a click still opens the app's page" 'await 10 seen shown_app'
sleep 2; spectacle -b -n -f -o $O/shot-page.png > /dev/null 2>&1
m=$(n $D received); h=($(at $S id/app_start)); d=($(place testdnd)); drag ${h[0]} $((h[1] - 60)) $((d[0] + 50)) $((d[1] + 50)); got $m
chk "the app's page, mouse: the same link" '[ $(n $D "received file .*links/$E") = $((m + 1)) ]'
list

m=$(n $D received); out $S id/label t; got $m
chk "the list, a finger after a long press: the same link" '[ $(n $D "received file .*links/$E") = $((m + 1)) ]'
p=($(at $S id/label)); $F tdown 1 ${p[@]} tframe sleep 60 tup 1 tframe
chk "... the touch screen works afterwards: a tap opens the page" 'await 10 seen shown_app'
list

# without a menu entry: nothing for the desktop, AHL Settings says so and offers the entry
$CLI shell config put $P menu off > /dev/null 2>&1; rm -f $DATA/applications/$E
m=$(n $D received); out $S id/label; await 5 seen snackbar_text; spectacle -b -n -f -o $O/shot-none.png > /dev/null 2>&1
chk "an app without a menu entry: AHL Settings says so, the desktop gets nothing" 'seen snackbar_text && [ $(n $D received) = $m ]'
p=($(at $S id/snackbar_action)) && $F abs ${p[@]} sleep 100 btn 272 1 sleep 60 btn 272 0
chk "... its button adds the entry" 'await 10 test -f $DATA/applications/$E'

# another app may not
$CLI $B/win.apk >> $O/install.txt 2>&1; await 20 more $BL "told app [0-9]* $WI " 0; sleep 3; drive $WI move:20,20 > /dev/null; sleep 1
spectacle -b -n -f -o $O/shot-win.png > /dev/null 2>&1
c=($(python3 -I $B/windowshot.py $O/shot-win.png 22bbcc | awk '$1 == "area" {print $2 + int($4 / 2), $3 + int($5 / 2); exit}')); d=($(place testdnd))
m=$(n $D received); drag ${c[@]} $((d[0] + 50)) $((d[1] + 50)); sleep 1
chk "another app's drag of an app: not for the desktop" 'grep -q "of an app to start: only AHL Settings. goes to the desktop" $BL && [ $(n $D received) = $m ]'
kill $DP $HP; cp $BL $O/
cat $O/summary.txt
[ $ok = 0 ]

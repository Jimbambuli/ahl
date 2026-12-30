# Smoke test "startersize" (sourced by pkg.sh): the size the command line sets (--size WxH, AppConfig "size") reaches the app as its configuration.
ok=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
rm -f $O/summary.txt
P=io.github.jimbambuli.ahl.st B=$T/broker L=$APPSLOG/io.github.jimbambuli.ahl.st.log
rc() { "$@" > $O/last.txt 2>&1 < /dev/null; echo $?; }
new() { wc -l < $1 2> /dev/null || echo 0; }
since() { tail -n +$(($2 + 1)) $1 2> /dev/null; }
swait() { for i in $(seq $(($4 * 10))); do since $1 $2 | grep -qaE "$3" && return 0; sleep 0.1; done; echo "timeout: $3"; return 1; }
$CLI $B/st.apk > $O/install.txt 2>&1; swait $L 0 "ST create" 20
chk "--size: remembered" '[ $(rc $CLI --size 700x500 $P -- --es cmd kill) = 0 ]; sleep 2; n=$(new $L); $CLI $P > /dev/null; swait $L $n "ST (create .*config|config) 700x500" 20'
# an app never opened before that starts the world: its task comes after WindowManager's display is on, its window has the app's size, not the screen's
H=io.github.jimbambuli.ahl.hello BL=$AHL_HOME.outside/log/broker.log
$CLI --install $B/hello.apk >> $O/install.txt 2>&1; $CLI stop > /dev/null 2>&1; $CLI $H > $O/cold.txt 2>&1; swait $BL 0 "desktop tasks: size [0-9]+ " 30
chk "an app that starts the world: a window of 412x732, not the screen's ($(grep -aoE 'desktop tasks: size [0-9]+ .*' $BL | head -1))" '[ "$(grep -aoE "desktop tasks: size [0-9]+ .*" $BL | head -1 | cut -d" " -f5-)" = "412 732" ]'
chk "... started once the display is on" 'awk "/system services: the display is on/ {on = 1} /onTaskCreated .*ahl.hello/ {exit !on}" $BL'
# chosen while the app's window opens: the size the window opens with, told after it, is no later choice
$CLI shell cmd activity force-stop $H > /dev/null 2>&1; sleep 2; $CLI shell config put $H size > /dev/null 2>&1
$CLI $H > /dev/null 2>&1 & S=$!; $CLI shell config put $H size 700x500 > /dev/null 2>&1; wait $S; sleep 3
chk "a size chosen while the window opens stays" '[ "$($CLI shell config get $H 2> /dev/null | sed -n "s/^ *size=//p")" = 700x500 ]'
cat $O/summary.txt
[ $ok = 0 ]

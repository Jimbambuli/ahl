# Smoke test "sfend" (sourced by pkg.sh): SurfaceFlinger ends (killed, as if it crashed). On a device init restarts zygote with it: every app and system_server end and start anew. Here the world does:
# the next one comes by itself, shows no window of its own, and the app opens again. The end of the world the user asked for brings no next one.
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
P=io.github.jimbambuli.ahl.hello; BL=$AHL_HOME.outside/log/broker.log
broker() { ! flock -n $AHL_HOME/broker.lock true; }
shown() { spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; python3 -I $T/broker/windowshot.py $O/shot-$1.png 2a7f62 > $O/areas-$1.txt 2>&1; grep -q '^area ' $O/areas-$1.txt; }   # hello's colour is on the screen
await() { local t=$((SECONDS + $1)); shift; until "$@"; do [ $SECONDS -lt $t ] || return 1; sleep 0.2; done; }
sf() {   # this world's SurfaceFlinger: a process above it has the world's data directory in its environment
  local p q; for p in $(pgrep -x surfaceflinger); do q=$p
    while [ "${q:-0}" -gt 1 ]; do
      tr '\0' '\n' < /proc/$q/environ 2> /dev/null | grep -qx "AHL_HOME=$AHL_HOME" && { echo $p; return; }
      q=$(sed -n 's/^PPid:[[:space:]]*//p' /proc/$q/status 2> /dev/null); done; done
}
$CLI $T/broker/hello.apk > $O/install.txt 2>&1
chk "the app's window is shown" "await 60 shown before"
S1=$(sf); t0=$(date +%s%N); [ -z "$S1" ] || kill -KILL $S1
chk "SurfaceFlinger ended (pid $S1): zygote's restart, and the world's" "await 20 grep -qs 'zygote restarts, and the world with it' $BL $BL.1"
await 60 test -s $BL.1; await 60 grep -qs "broker: serving /" $BL; t1=$(date +%s%N); S2=$(sf)
chk "the next world comes by itself, with a SurfaceFlinger of its own ($S2)" "grep -q 'broker: serving /' $BL && [ -n '$S2' ] && [ '$S2' != '$S1' ]"
sleep 3; chk "... and shows no window nobody asked for" "! shown between"
chk "... the user is told once why his app is gone" "[ $(grep -c 'NOTIFY [0-9]* AHL|AHL|Android stopped working and was started again' $O/notify.log) = 1 ]"
$CLI $P > $O/again.txt 2>&1
chk "the app opens again" "await 60 shown again"
$CLI stop > $O/stop.txt 2>&1; sleep 3
chk "ahl stop ends the world for good" "! broker && [ ! -e $AHL_HOME/run/restart ]"
echo "time   the next world served $(( (t1 - t0) / 1000000 )) ms after SurfaceFlinger's end" >> $O/summary.txt
cat $O/summary.txt; [ $ok = 0 ]

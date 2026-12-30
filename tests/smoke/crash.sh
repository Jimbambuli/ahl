# Smoke test "crash" (sourced by pkg.sh): the process of Android's services ends by itself, as if it crashed. The next world comes without a window and the user is told once why his app is gone; after the third in a
# short while none comes before he opens an app, and he is told that. One the user ends brings no next one.
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
P=io.github.jimbambuli.ahl.hello; BL=$AHL_HOME.outside/log/broker.log; export AHL_AUTOSTART=
await() { local t=$((SECONDS + $1)); shift; until "$@"; do [ $SECONDS -lt $t ] || return 1; sleep 0.2; done; }
told() { grep -c "NOTIFY [0-9]* AHL|AHL|$1" $O/notify.log; }
runs() { ! flock -n $AHL_HOME/broker.lock true; }
broker() { local p; for p in $(mine '^ahl.D|app_process64'); do [ "$(cat /proc/$p/comm)" = main ] && { echo $p; return; }; done; }
next() { runs && [ -n "$(broker)" ] && [ "$(broker)" != $1 ] && grep -qs 'broker: serving /' $BL; }
crash() { B=$(broker); [ -n "$B" ] && kill -KILL $B; }   # B: its pid
$CLI --install $T/broker/hello.apk > $O/install.txt 2>&1; $CLI $P > $O/start1.txt 2>&1
crash; chk "it crashed (pid $B): the next world comes by itself" "[ -n '$B' ] && await 60 next $B && grep -qs 'the Android services crashed: the world starts anew' $BL.1"
await 10 eval '[ $(told "Android stopped working and was started again") = 1 ]'; sleep 3
chk "... the user is told once ($(told 'Android stopped'))" "[ $(told 'Android stopped') = 1 ]"
chk "the app opens again" "$CLI $P > $O/start2.txt 2>&1"
crash; chk "a second time" "await 60 next $B"
crash; chk "not after the third in a short while" "await 60 eval '! runs'; sleep 3; ! runs"
chk "... which the user is told, until he closes it" "await 10 eval '[ \$(told \"Android stopped working several times.*urgency=2\") = 1 ]' && [ $(told 'Android stopped working and was') = 2 ]"
chk "the next app starts the services" "$CLI $P > $O/start3.txt 2>&1"
$CLI stop > $O/stop.txt 2>&1; sleep 3; chk "ahl stop ends the world for good" "! runs"
cat $O/summary.txt; [ $ok = 0 ]

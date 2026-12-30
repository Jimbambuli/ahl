# Smoke test "watchdog" (sourced by pkg.sh): the services of system_server block each other (AOSP's own `am hang`: it keeps ActivityManager's lock). AOSP's Watchdog ends the process after 60 s and the
# next world comes by itself, without a window; not for a process that only stood still, and not a third time in a short while. The world the user ends stays ended.
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
P=io.github.jimbambuli.ahl.hello; BL=$AHL_HOME.outside/log/broker.log; export AHL_AUTOSTART=
await() { local t=$((SECONDS + $1)); shift; until "$@"; do [ $SECONDS -lt $t ] || return 1; sleep 0.2; done; }
served() { grep -qs 'broker: serving /' $BL; }
told() { grep -c "NOTIFY [0-9]* AHL|AHL|$1" $O/notify.log; }   # what the desktop's notifications say
runs() { ! flock -n $AHL_HOME/broker.lock true; }
broker() { local p; for p in $(mine '^ahl.D|app_process64'); do [ "$(cat /proc/$p/comm)" = main ] && { echo $p; return; }; done; }
hang() {   # NAME: until the next world serves or none runs; ms in TOOK
  local b=$(broker) t=$(date +%s%N); timeout 200 $CLI shell cmd activity hang --allow-restart > $O/hang-$1.txt 2>&1 &
  await 150 eval "! kill -0 $b 2> /dev/null"; await 60 eval "! runs || { [ -n \"\$(broker)\" ] && [ \"\$(broker)\" != $b ] && served; }"
  TOOK=$((($(date +%s%N) - t) / 1000000))
}
$CLI --install $T/broker/hello.apk > $O/install.txt 2>&1; $CLI $P > $O/start1.txt 2>&1; B1=$(broker)
[ -z "$B1" ] || { kill -STOP $B1; sleep 75; kill -CONT $B1; }; sleep 20
chk "a broker that stood still for 75 s goes on (pid $B1)" "[ -n '$B1' ] && [ \"\$(broker)\" = '$B1' ] && timeout 20 $CLI shell cmd activity get-current-user | grep -q 0"
hang 1; B2=$(broker)
chk "services that block each other: the next world comes by itself (pid $B2, $TOOK ms)" "[ -n '$B2' ] && [ '$B2' != '$B1' ] && [ $TOOK -ge 60000 ] && [ $TOOK -lt 150000 ]"
chk "... which the log says" "grep -qs 'the Android services did not answer any more' $BL.1"
chk "... and the user is told once ($(told 'Android stopped working and was started again'))" "[ $(told 'Android stopped') = 1 ] && [ $(told 'Android stopped working and was started again') = 1 ]"
chk "the app opens again" "$CLI $P > $O/start2.txt 2>&1"
hang 2; chk "a second time ($TOOK ms)" "[ -n \"\$(broker)\" ]"
hang 3; chk "not after the third in a short while ($TOOK ms)" "! runs && grep -q 'stopped answering 3 times' $BL"
chk "... which the user is told in place of a new start, until he closes it" "await 10 eval '[ \$(told \"Android stopped working several times.*urgency=2\") = 1 ]' && [ $(told 'Android stopped working and was') = 2 ]"
chk "the next app starts the services" "$CLI $P > $O/start3.txt 2>&1"
$CLI stop > $O/stop.txt 2>&1; sleep 3; chk "ahl stop ends the world for good" "! runs"
cat $O/summary.txt; [ $ok = 0 ]

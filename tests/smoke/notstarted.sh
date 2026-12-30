# Smoke test "notstarted" (sourced by pkg.sh): an app whose sandbox cannot be made (its data directory leads elsewhere) does not start at the second try either. The user who opened it is told once, by the
# app's name; for work in the background nobody is told. Mended, it starts.
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
await() { local t=$((SECONDS + $1)); shift; until "$@"; do [ $SECONDS -lt $t ] || return 1; sleep 0.2; done; }
P=io.github.jimbambuli.ahl.hello; BL=$AHL_HOME.outside/log/broker.log; D=$AHL_HOME/apps/$P
told() { grep -c 'NOTIFY [0-9]* AHL|AHL|.*did not start, not at the second try' $O/notify.log; }
failed_() { grep -c "no sandbox for $P" $BL; }
$CLI --install $T/broker/hello.apk > $O/install.txt 2>&1
$CLI shell cmd activity force-stop $P > /dev/null 2>&1; sleep 1; mkdir -p $D.other; mv $D/de $D/de.kept; ln -s ../$P.other $D/de
timeout 60 $CLI shell cmd activity broadcast --include-stopped-packages -n $P/.Rcv > $O/background.txt 2>&1; await 20 eval '[ $(failed_) -ge 1 ]'; sleep 3
chk "work in the background that cannot start ($(failed_)): nobody is told ($(told))" "[ $(failed_) -ge 1 ] && [ $(told) = 0 ]"
F=$(failed_); timeout 60 $CLI $P > $O/start.txt 2>&1; await 20 eval '[ $(told) -ge 1 ]'; sleep 5
chk "an app the user opens that cannot start ($(( $(failed_) - F ))): he is told once ($(told)), by its name" "[ $(failed_) -gt $F ] && [ $(told) = 1 ] && grep -q 'NOTIFY.*AHL|AHL|“[^”.]*” did not start' $O/notify.log"
rm $D/de; mv $D/de.kept $D/de; rmdir $D.other
$CLI $P > $O/mended.txt 2>&1; chk "mended, it starts, and nothing more is said ($(told))" "[ -n \"\$(mine '^$P')\" ] && [ $(told) = 1 ]"
cat $O/summary.txt; [ $ok = 0 ]

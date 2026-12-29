# Smoke test "quit" (sourced by pkg.sh): AHL as an application of the desktop session (ahl.DesktopApp): the broker owns io.github.Jimbambuli.AHL (org.freedesktop.Application); an unknown action is refused; Plasma's quit and ActivateAction("quit") shut the world down as `ahl stop`, no error.
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
NAME=io.github.Jimbambuli.AHL OBJ=/io/github/Jimbambuli/AHL BL=$AHL_HOME.outside/log/broker.log
owner() { gdbus call --session --dest org.freedesktop.DBus --object-path /org/freedesktop/DBus --method org.freedesktop.DBus.NameHasOwner $NAME 2>&1; }
act() { timeout 30 gdbus call --session --dest $NAME --object-path $OBJ --method org.freedesktop.Application.ActivateAction "$1" '[]' '{}' 2>&1; echo "rc $?"; }
broker() { ! flock -n $AHL_HOME/broker.lock true; }   # the world runs (as ahl sees it: its sandbox holds the lock until it ended)
owner > $O/owner0.txt
$CLI boot > $O/boot.txt 2>&1; echo "rc $?" >> $O/boot.txt
for i in $(seq 100); do owner | grep -q true && break; sleep 0.1; done; owner > $O/owner1.txt
chk "no owner of $NAME before the world; the broker owns it" "grep -q false $O/owner0.txt && grep -q true $O/owner1.txt && grep -q 'broker: $NAME owned on the session bus' $BL"
act nonsense > $O/nonsense.txt
chk "an unknown action is refused, the world goes on" "grep -q 'InvalidArgs' $O/nonsense.txt && broker"
# Plasma's (6.8) call, a method quit: without an answer it kills every instance
timeout 30 gdbus call --session --dest $NAME --object-path $OBJ --method org.freedesktop.Application.quit '[]' '{}' > $O/quitplasma.txt 2>&1; echo "rc $?" >> $O/quitplasma.txt
for i in $(seq 600); do broker || break; sleep 0.1; done
chk "Plasma's quit: answered, AOSP's shutdown, the world ends" "grep -q 'rc 0' $O/quitplasma.txt && grep -q 'asks AHL to quit' $BL && grep -q 'ShutdownThread' $AHL_HOME/log/system.log && ! broker"
$CLI boot > $O/boot2.txt 2>&1
for i in $(seq 100); do owner | grep -q true && break; sleep 0.1; done
t0=$(date +%s); act quit > $O/quit.txt
for i in $(seq 600); do broker || break; sleep 0.1; done; t1=$(date +%s)
sleep 2; ps -eo pid,args | grep -F "$AHL_HOME" | grep -v grep > $O/left.txt
chk "ActivateAction quit: answered, AOSP's shutdown, the world ends" "grep -qx '()' $O/quit.txt && grep -q 'rc 0' $O/quit.txt && grep -q 'the desktop asks AHL to quit' $BL && grep -q 'ShutdownThread' $AHL_HOME/log/system.log && ! broker"
chk "... every process of it ended, the name is free again" "[ ! -s $O/left.txt ] && grep -q false <(owner)"
# the tray's «Quit AHL», through the world's D-Bus filter (a tray of the test's own bus)
mkfifo $O/tray.in; python3 -I $T/broker/trayhost.py < $O/tray.in > $O/tray.txt 2>&1 & TP=$!; exec 5> $O/tray.in
$CLI boot > $O/boot3.txt 2>&1
for i in $(seq 200); do grep -q '^item ' $O/tray.txt && break; sleep 0.1; done
echo menu >&5; for i in $(seq 100); do grep -q '^end' $O/tray.txt && break; sleep 0.1; done
echo "click Quit AHL" >&5; for i in $(seq 600); do broker || break; sleep 0.1; done; exec 5>&-; wait $TP; rm -f $O/tray.in
chk "the tray's icon, from the tree, and its menu; its Quit AHL ends the world" "grep -q '^icon io.github.Jimbambuli.AHL-symbolic found' $O/tray.txt && grep -q ' Quit AHL\$' $O/tray.txt && grep -q 'the user ends AHL (the tray)' $BL && ! broker"
echo "the world ended $(( t1 - t0 )) s after quit" >> $O/summary.txt
cat $O/summary.txt; [ $ok = 0 ]

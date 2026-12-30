#!/bin/bash
# The timer that wakes the computer for an alarm (rust/host/src/alarm.rs), against a real systemd: in a virtual machine that may sleep, as root (it puts the machine to sleep; never on one in use).
# usage: alarm.sh USER TREE    TREE: own/bin/ahl (cargo build --example alarm), own/bin/ahl_desktop (ahl_helpers), broker/. Exit 0 if all checks hold
[ "$(systemd-detect-virt --vm)" != none ] && [ $(id -u) = 0 ] || { echo "alarm.sh: only in a virtual machine, as root"; exit 2; }
N=$1 T=$2 U=$(id -u $1); H=$(getent passwd $N | cut -d: -f6); A=$H/.local/share/ahl/run/alarm; bad=0
as() { runuser -u $N -- env -u AHL_HOME HOME=$H XDG_RUNTIME_DIR=/run/user/$U DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$U/bus "$@"; }
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; bad=1; fi; }
timers() { as systemctl --user list-units --all --no-legend --plain 'app-io.github.Jimbambuli.AHL-alarm-*.timer' | cut -d' ' -f1; }
at() { if [ $1 = none ]; then rm -f $A/at; else as sh -c "echo $1 > $A/new; mv $A/new $A/at"; fi; }   # as ahl.DesktopAlarm
loginctl enable-linger $N; for i in $(seq 60); do [ -S /run/user/$U/bus ] && break; sleep 1; done; sleep 2
for i in $(seq 50); do as $T/own/bin/ahl_desktop ask 5 wakes 2> $H/wakes.txt && break; grep -q 'no owner\|not exist\|NoOwner' $H/wakes.txt || break; sleep 0.2; done; cat $H/wakes.txt   # (a user manager that has just started)
as $T/own/bin/ahl follow 1 > $H/first.txt 2>&1; cat $H/first.txt
CAN=$(( 0x$(sed -n 's/^CapEff:[[:space:]]*//p' /proc/$(systemctl show user@$U.service -P MainPID)/status) >> 35 & 1 ))
chk "the computer can be woken as its systemd has the right ($CAN)" "[ $CAN = $(grep -q 'nothing wakes' $H/first.txt && echo 0 || echo 1) ]"
if [ $CAN = 0 ]; then echo "systemd $(systemctl --version | sed -n 's/^systemd \([0-9]*\).*/\1/p'): no timer ($(timers | wc -l))"; exit $bad; fi
S=$(date +%s); at $(((S + 1000) * 1000 + 5)); as $T/own/bin/ahl follow 1; t=$(timers)
chk "one timer, which wakes, a minute before the alarm and at it" "[ $(echo $t | wc -w) = 1 ] && [ $(as systemctl --user show $t -P WakeSystem) = yes ] && [ $(as systemctl --user show $t -P TimersCalendar | grep -cE "=$(date -u -d @$((S + 940)) '+%F %T') UTC|=$(date -u -d @$((S + 1000)) '+%F %T') UTC") -ge 1 ]"
as systemctl --user show $t -P TimersCalendar -P ActiveState | tr '\n' ' '; echo
chk "... which holds: the broker is told" "[ \"$(cat $A/set)\" = $((S + 1000)) ]"
at $(((S + 2000) * 1000)); as $T/own/bin/ahl follow 1; chk "another alarm: another timer in its place" "[ $(timers | wc -l) = 1 ] && [ $(timers) != $t ]"
at none; as $T/own/bin/ahl follow 1; chk "no alarm any more: no timer, the broker is told" "[ $(timers | wc -l) = 0 ] && [ \"$(cat $A/set)\" = none ]"
at $(((S - 10) * 1000)); as $T/own/bin/ahl follow 1; chk "one that is past: none" "[ $(timers | wc -l) = 0 ]"
at $(((S + 1000) * 1000)); as $T/own/bin/ahl follow 1; as $T/own/bin/ahl remove; chk "AHL removed: none" "[ $(timers | wc -l) = 0 ]"
printf '[Unit]\nBindsTo=graphical-session.target\nBefore=graphical-session.target\n' > /etc/systemd/user/desk.target; as systemctl --user daemon-reload; as systemctl --user start desk.target
at $(((S + 1000) * 1000)); as $T/own/bin/ahl follow 1; n=$(timers | wc -l); as systemctl --user stop desk.target graphical-session.target; sleep 1
chk "the desktop session ends: the timer with it ($n, then $(timers | wc -l))" "[ $n = 1 ] && [ $(timers | wc -l) = 0 ]"
# --- asleep, with no AHL running
S=$(date +%s); W=$((S + 50)); at $(((W + 60) * 1000)); as $T/own/bin/ahl follow 1; sleep 1; rm -f $H/boot; echo "asleep"; echo mem > /sys/power/state; E=$(date +%s); sleep 5
chk "asleep: awake $((E - W)) s after the minute before the alarm, AHL is started" "[ $((E - S)) -gt 20 ] && [ $((E - W)) -ge -1 ] && [ $((E - W)) -le 5 ] && [ $(wc -l < $H/boot) = 1 ]"
sleep $((W + 60 - $(date +%s) + 3)); chk "at the alarm once more, for a computer asleep again; then the timer is gone" "[ $(wc -l < $H/boot) = 2 ] && [ $(timers | wc -l) = 0 ]"
cat $H/boot; exit $bad

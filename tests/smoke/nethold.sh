#!/bin/bash
# Smoke test "nethold": the desktop's networks when NetworkManager answers late or in part, and with a resolv.conf Android's parser refuses; the autostart entry (a file, then the Background portal) when it cannot be made at first. Two worlds without a desktop, no app.
# usage: nethold.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2"
S=io.github.jimbambuli.ahl.settings
# 1. the kernel's view; resolv.conf with what is no address; the autostart's directory cannot be made (a file is in its way)
rm -rf $O/resolv $O/auto; mkdir -p $O/resolv; printf 'nameserver no.address\nnameserver 300.1.1.1\nnameserver 192.0.2.53\n' > $O/resolv/stub-resolv.conf
cp $O/resolv/stub-resolv.conf $O/resolv/resolv.conf; : > $O/auto
rc=$(readlink -f /etc/resolv.conf); case $rc in /run/*) RB=(--ro-bind $O/resolv $(dirname $rc));; *) RB=(--ro-bind $O/resolv/resolv.conf $rc);; esac
WORLD_MAX_S=200 world_start "${RB[@]}" --setenv AHL_AUTOSTART $O/auto/dir --setenv AHL_CLI ahl
timeout 60 bash $B/box.sh am config put $S background always > $O/config.txt 2>&1
await 15 grep -q 'broker: autostart: ' $O/broker.log; rm -f $O/auto; ls $O/auto/dir > $O/entry1.txt 2>&1
await 80 test -s $O/auto/dir/io.github.Jimbambuli.AHL.desktop; ls $O/auto/dir > $O/entry2.txt 2>&1
dumpsys connectivity > $O/connectivity.txt 2>&1
world_stop; cp $O/broker.log $O/broker1.log
# 2. NetworkManager (nmfake.py): an active connection that is gone when it is read, then a manager that does not answer, then again; at last the networks go
python3 -I $B/nmfake.py $O/nm.ctl host > $O/nmfake.log 2>&1 & NM=$!
await 10 grep -q '^bus ' $O/nmfake.log
export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^bus //p' $O/nmfake.log)
# a session bus that starts no service (world_bus's would start the machine's own portals)
rm -f $O/bus $O/bus.txt; dbus-daemon --config-file=$T/data/bus.conf --nofork --print-address=1 --address=unix:path=$O/bus > $O/bus.txt 2>&1 & WBD=$!
await 30 test -s $O/bus.txt; export DBUS_SESSION_BUS_ADDRESS=$(head -1 $O/bus.txt)
WORLD_MAX_S=240 world_start --setenv AHL_AUTOSTART portal --setenv AHL_CLI ahl   # no portal on the session bus at first
timeout 60 bash $B/box.sh am config put $S background always >> $O/config.txt 2>&1
await 15 grep -q 'autostart: the entry is not made' $O/broker.log
python3 -I $B/portalfake.py $O/none > $O/portal.log 2>&1 & PF=$!
set_to() { echo $1 > $O/nm.ctl; sleep $2; }
await 20 grep -q 'broker: net: agent up: [0-9]* ethernet fake-eth0' $O/broker.log
set_to both 3; set_to both+gone 4; G1=$(grep -c 'gone from the desktop' $O/broker.log)
set_to both+silent 14; G2=$(grep -c 'gone from the desktop' $O/broker.log); set_to both 9; G3=$(grep -c 'gone from the desktop' $O/broker.log)
UP=$(grep -c 'broker: net: agent up: [0-9]* ethernet fake-eth0' $O/broker.log)
await 80 grep -q 'autostart true: portal response 0' $O/broker.log; sleep 1; PE=$(timeout 60 bash $B/box.sh am config get $S 2>/dev/null | grep '^autostart=')
set_to none 4; G4=$(grep -c 'gone from the desktop' $O/broker.log)
world_stop; kill $NM $PF 2>/dev/null; wait $NM 2>/dev/null; rm -f $O/nm.ctl
chk "resolv.conf with what is no address: the world serves, the network has the address that is one" \
  "grep -q 'broker: serving /' $O/broker1.log && grep -q 'no address, left out: no.address' $O/broker1.log && grep -q 'DnsAddresses: \[ */192.0.2.53' $O/connectivity.txt"
chk "the autostart entry cannot be made: tried again, then it is there" "grep -q 'autostart: the entry is not made' $O/broker1.log && ! grep -q AHL.desktop $O/entry1.txt && grep -q AHL.desktop $O/entry2.txt"
chk "... through the portal, which is not there at first ($PE)" "grep -q 'autostart: the entry is not made' $O/broker.log && [ '$PE' = autostart=entry ]"
chk "a connection that ended while NetworkManager was read: the other networks stay" "[ '$G1' = 0 ] && [ '$UP' = 1 ] && grep -q 'state both+gone' $O/nmfake.log"
chk "NetworkManager does not answer: the networks stay, also when it does again (one ethernet agent: $UP)" "[ '$G2' = 0 ] && [ '$G3' = 0 ] && [ '$UP' = 1 ] && grep -q ' silent' $O/nmfake.log"
chk "the networks ended on the desktop: they go" "[ '$G4' = 2 ]"
world_end

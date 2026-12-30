#!/bin/bash
# Smoke test "ownnet": what an app reaches when each has a network namespace of its own (AHL_OWN_NETWORK=1, rust/appnet), on a made-up computer in a made-up network: eth0 with a router, wlan0 with
# another, services on localhost alone, on all addresses, at an abstract socket, and a container whose port is published as Docker does it (a DNAT rule). The rule itself: tests/appnet.sh.
# Covers: no service of localhost, with the user's choice for the app it does; the computer's address, a container's port, the router, a group's answer; from outside to a server of the app; the
# desktop's network changes from ethernet to Wi-Fi and back; the program ends or hangs: the app ends and comes back with a network, never past it; native code, arm64 code translated too.
# usage: ownnet.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
if [ "$3" = world ]; then   # without the capabilities of the namespace's setup, as ahl's
  export AHL_OWN_NETWORK=1; . $(dirname $0)/world.sh; world_init "$1" "$2"; P=io.github.jimbambuli.ahl.nettest
  export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^bus //p' $O/nmfake.log)
  world_bus; python3 -I $B/notifyd.py $O/notify.log > $O/notifyd.txt 2>&1 & ND=$!   # the desktop's notification service
  ST=io.github.jimbambuli.ahl.settings; SB_ARGS=(); if [ -f "$AHL_SETTINGS_APK" ]; then SB_ARGS=(--ro-bind $(readlink -f $AHL_SETTINGS_APK) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk); fi
  WORLD_MAX_S=400 world_start "${SB_ARGS[@]}"; install_apks $B/nettest.apk
  setup() { echo "$*" > $O/setup.in; read -r < $O/setup.out; }   # COMMAND: by the namespaces' own shell
  did() { local id=$1; shift; start $id $P/.Main --es id $id --es do "$*"; await 60 eval "applog $P | grep -q 'NET done $id\$'"; applog $P | sed -n 's/.*NET //p' > $O/app.txt; }   # ID STEP...
  got() { grep -qxE "$1" $O/app.txt; }
  R="ECONNREFUSED.*|ConnectException.*|IOException Connection refused"
  did rules tcp/127.0.0.1/7001 tcp/::1/7001 udp/127.0.0.1/7001 abstract/ahl-ownnet tcp/192.0.2.10/7002 tcp/192.0.2.10/8081 tcp/203.0.113.1/7003 udp/203.0.113.1/7003 name/who.test group/224.0.0.251/5353 interfaces many/203.0.113.1/7003/200 listen/7300 tcp/127.0.0.1/7300
  chk "localhost's services and an abstract socket: refused, they hear nothing" "got 'tcp/127.0.0.1/7001: ($R)' && got 'tcp/::1/7001: ($R)' && ! got 'udp/127.0.0.1/7001: reached.*' && ! got 'abstract/.*: reached' && ! grep -q '7001\\|abstract\\|accepted .*ownnet' $O/computer.txt"
  chk "a service on all addresses at the computer's address" "got 'tcp/192.0.2.10/7002: reached computer .*'"
  chk "a container's published port (DNAT, nobody listens on the computer)" "got 'tcp/192.0.2.10/8081: reached container .*'"
  chk "the internet: tcp and udp by ethernet, a name" "got 'tcp/203.0.113.1/7003: reached router 192.0.2.10' && got 'udp/203.0.113.1/7003: reached router 192.0.2.10' && got 'name/who.test: 203.0.113.1'"
  chk "a group's answer (as mDNS)" "got 'group/224.0.0.251/5353: reached .*'"
  chk "the app's list of interfaces is the computer's ($(sed -n 's/^interfaces: //p' $O/app.txt))" "got 'interfaces: .*eth0 192.0.2.10.*' && got 'interfaces: .*wlan0 198.51.100.20.*'"
  chk "200 connections at once ($(sed -n 's/^many[^:]*: //p' $O/app.txt))" "got 'many/.*: 200 of 200'"
  OUT=$(python3 -I -c 'import socket; s = socket.create_connection(("127.0.0.1", 7300), 5); print(s.recv(99).decode().strip())' 2>&1 | tail -1); setup "nsenter -t $ROUTER -n python3 -I -c 'import socket; s = socket.create_connection((\"192.0.2.10\", 7300), 5); print(s.recv(99).decode().strip())' > $O/lan.txt 2>&1"; LAN=$(tail -1 $O/lan.txt)
  chk "a server of the app: from itself, the computer at localhost ($OUT) and another one ($LAN)" "got 'tcp/127.0.0.1/7300: reached the app' && [ '$OUT' = 'the app' ] && [ '$LAN' = 'the app' ]"
  # native code's own ways to send; arm64 code's go through the translator
  NB=io.github.jimbambuli.ahl.nbnet; [ "${AHL_HOST_ARCH:-$(uname -m)}" = x86_64 ] && ABIS="x86_64 arm64-v8a" || ABIS=arm64-v8a
  for abi in $ABIS; do n=$(applog $NB | grep -c 'NBNET done'); INSTALL_ARGS="--abi $abi" install_apks $B/nbnet.apk; start native-$abi $NB/.Main --es to "203.0.113.1/7003 127.0.0.1/7001"
    await 60 eval "[ \$(applog $NB | grep -c 'NBNET done') -gt $n ]"; applog $NB | sed -n 's/.*NBNET //p' | awk -v n=$n '/^done/ {k++; next} k == n' > $O/native-$abi.txt; sh activity force-stop $NB; sh package uninstall $NB >> $O/drive.txt 2>&1
    c=${abi%-v8a}; chk "$c code: udp by connect, sendto, sendmsg with ECN and sendmmsg, and tcp: another computer reached, the computer's service refused" \
      "[ \$(grep -cE '^203.0.113.1/7003 $c (connect|sendto|sendmsg|tcp): reached 1\$|^203.0.113.1/7003 $c sendmmsg: reached 3\$' $O/native-$abi.txt) = 5 ] && [ \$(grep -cE '^127.0.0.1/7001 $c [a-z]+: Connection refused\$' $O/native-$abi.txt) = 5 ]"
  done
  chk "the broker has AHL Settings tell the user, once" "[ \$(grep -c \"apps' network: $P looked for a service of this computer\" $O/broker.log) = 1 ]"
  if [ ${#SB_ARGS[@]} != 0 ]; then   # AHL Settings itself: its notification, whose button allows it; the switch on the app's page takes it back
    await 20 grep -q '^NOTIFY .*Net test was kept from a service of this computer' $O/notify.log; NL=$(grep '^NOTIFY .*Net test was kept' $O/notify.log | head -1); NI=$(cut -d' ' -f2 <<< "$NL")
    KEY=$(grep -oE '[^|,=]+[,=]Allow' <<< "$NL" | head -1 | sed 's/[,=]Allow$//')
    gdbus call --session --dest org.freedesktop.Notifications --object-path /org/freedesktop/Notifications --method io.github.jimbambuli.ahl.TestNotify.Action "${NI:-0}" "$KEY" >> $O/drive.txt 2>&1
    sleep 2; did button tcp/127.0.0.1/7001
    chk "AHL Settings' notification on the desktop, once; its button Allow: the app reaches the service" "[ \$(grep -c '^NOTIFY .*Net test was kept' $O/notify.log) = 1 ] && sed '1,/^done rules/d' $O/app.txt | grep -qx 'tcp/127.0.0.1/7001: reached computer 127.0.0.1'"
    N=$P; P=$ST; . $(dirname $(readlink -f $0))/settingsdrive.sh; T1="Allow services of this computer"
    window settings 1100x760; open_page apps; taprow label && waitview shown_app 10; await 10 eval '[ -n "$(switch "$T1")" ]'; S1=$(switch "$T1"); cp $O/texts.txt $O/page.txt; frame > $O/frame.txt; views "$P/" > $O/page-views.txt
    tapswitch "$T1"; await 10 eval '[ "$(switch "$T1")" = off ]'; S2=$(switch "$T1"); P=$N; sleep 1; did switched tcp/127.0.0.1/7001
    chk "... the switch on the app's page ($S1, then $S2) takes it back: refused" "[ '$S1' = on ] && [ '$S2' = off ] && sed '1,/^done button/d' $O/app.txt | grep -qxE 'tcp/127.0.0.1/7001: ($R)'"
  fi
  # --- the user's choice, in the running app
  computer $P > $O/computer-set.txt 2>&1; did may tcp/127.0.0.1/7001 udp/127.0.0.1/7001 abstract/ahl-ownnet; cp $O/app.txt $O/app-may.txt
  computer $P off >> $O/computer-set.txt 2>&1; did maynot tcp/127.0.0.1/7001
  chk "with the user's choice for the app: it reaches localhost's service, not the abstract socket" "grep -qx 'tcp/127.0.0.1/7001: reached computer 127.0.0.1' $O/app-may.txt && grep -qx 'udp/127.0.0.1/7001: reached computer 127.0.0.1' $O/app-may.txt && ! got 'abstract/.*: reached'"
  chk "... taken back: refused again" "sed '1,/^done may/d' $O/app.txt | grep -qxE 'tcp/127.0.0.1/7001: ($R)'"
  # --- the desktop's network changes
  did before keep/203.0.113.1/7003
  echo wifi-metered > $O/nm.ctl; setup ip link set eth0 down; await 20 eval "applog $P | grep -q 'NET default network wlan0'"
  did wifi kept tcp/203.0.113.1/7003 name/who.test; cp $O/app.txt $O/app-wifi.txt
  setup "ip link set eth0 up; ip route add default via 192.0.2.1 dev eth0 metric 100"; echo both > $O/nm.ctl; await 20 eval "[ \$(applog $P | grep -c 'NET default network eth0') -ge 2 ]"
  did wired tcp/203.0.113.1/7003
  chk "ethernet ends, Wi-Fi is the default network: new connections go over it" "sed '1,/^done before/d' $O/app-wifi.txt | grep -qx 'tcp/203.0.113.1/7003: reached router 198.51.100.20'"
  chk "... and back" "sed '1,/^done wifi/d' $O/app.txt | grep -qx 'tcp/203.0.113.1/7003: reached router 192.0.2.10'"
  # --- the program ends, and hangs
  for how in KILL STOP; do
    N=$(pgrep -s $BW -x appnet | head -1); A=$(world_pids "^$P\$" | head -1); n=$(grep -c "apps' network: started" $O/broker.log); kill -$how $N
    await 45 eval "[ \$(grep -c \"apps' network: started\" $O/broker.log) -gt $n ]"; await 20 eval "[ ! -e /proc/$A ]"; [ -e /proc/$A ] && echo "$how: the app still runs" >> $O/ended.txt
    did after$how tcp/203.0.113.1/7003 tcp/127.0.0.1/7001; cp $O/app.txt $O/app-$how.txt
    chk "the program $([ $how = KILL ] && echo ends || echo hangs): the app ends, started again it has a network, localhost stays closed" "! grep -q ^$how $O/ended.txt 2>/dev/null && sed -n '/^tcp/p' $O/app-$how.txt | tail -2 | head -1 | grep -qx 'tcp/203.0.113.1/7003: reached router 192.0.2.10' && sed -n '/^tcp/p' $O/app-$how.txt | tail -1 | grep -qxE 'tcp/127.0.0.1/7001: ($R)'"
  done
  world_stop; kill $ND 2>/dev/null; world_end
fi
if [ "$3" != in ]; then   # a user namespace with our uid and a network namespace of its own; the router in another one
  O=$(mkdir -p $2 && readlink -f $2); rm -f $O/summary.txt
  nice -n 19 timeout 420 unshare -n -U --map-user=$(id -u) --map-group=$(id -g) --keep-caps bash $(readlink -f $0) "$1" $O in; r=$?
  [ -s $O/summary.txt ] || { echo "FAIL the test ended early (rc $r)" >> $O/summary.txt; r=1; }
  exit $r
fi
# --- inside: the namespaces
O=$2; B=$(readlink -f $1)/broker
ip link set lo up; ip addr add 127.0.0.1/8 dev lo 2> /dev/null
space() { unshare -n sleep 600 & local p=$!; for i in $(seq 50); do [ "$(readlink /proc/$p/ns/net)" != "$(readlink /proc/self/ns/net)" ] && break; sleep 0.1; done; SPACE=$p; }
space; export ROUTER=$SPACE; space; BOX=$SPACE
ip link add eth0 type veth peer name eth0r netns $ROUTER; ip link add wlan0 type veth peer name wlan0r netns $ROUTER; ip link add docker0 type veth peer name eth0 netns $BOX
ip addr add 192.0.2.10/24 dev eth0; ip link set eth0 up; ip addr add 198.51.100.20/24 dev wlan0; ip link set wlan0 up; ip addr add 172.30.0.1/24 dev docker0; ip link set docker0 up
ip route add default via 192.0.2.1 dev eth0 metric 100; ip route add default via 198.51.100.1 dev wlan0 metric 600
nsenter -t $BOX -n bash -c 'ip link set lo up; ip addr add 172.30.0.2/24 dev eth0; ip link set eth0 up; ip route add default via 172.30.0.1'
nsenter -t $ROUTER -n bash -c 'ip link set lo up; ip addr add 203.0.113.1/32 dev lo; ip addr add 192.0.2.1/24 dev eth0r; ip addr add 192.0.2.53/24 dev eth0r; ip link set eth0r up
  ip addr add 198.51.100.1/24 dev wlan0r; ip addr add 198.51.100.53/24 dev wlan0r; ip link set wlan0r up'
nft -f - <<< 'table ip published { chain output { type nat hook output priority -100; ip daddr != 127.0.0.0/8 tcp dport 8081 fib daddr type local dnat to 172.30.0.2:80; }; }' > $O/nft.txt 2>&1
python3 -I $B/ownnetsrv.py computer tcp:127.0.0.1:7001 tcp:0.0.0.0:7002 udp:127.0.0.1:7001 abstract:ahl-ownnet > $O/computer.txt 2>&1 & S="$!"
nsenter -t $BOX -n python3 -I $B/ownnetsrv.py container tcp:0.0.0.0:80 > $O/container.txt 2>&1 & S="$S $!"
nsenter -t $ROUTER -n python3 -I $B/ownnetsrv.py router tcp:0.0.0.0:7003 udp:203.0.113.1:7003 group:224.0.0.251:5353:192.0.2.1 > $O/router.txt 2>&1 & S="$S $!"
nsenter -t $ROUTER -n python3 -I $B/netsrv.py 192.0.2.53=203.0.113.1 198.51.100.53=203.0.113.1 > $O/netsrv.log 2>&1 & S="$S $!"
python3 -I $B/nmfake.py $O/nm.ctl > $O/nmfake.log 2>&1 & S="$S $!"
for i in $(seq 50); do grep -q '^bus ' $O/nmfake.log && grep -q serving $O/netsrv.log && [ $(cat $O/{computer,container,router}.txt | grep -c ready) = 3 ] && break; sleep 0.1; done
echo both > $O/nm.ctl; sleep 1; { ip -br addr; ip route; nft list ruleset; } > $O/net.txt 2>&1
# what changes the network while the world runs keeps the capabilities the world does not have
rm -f $O/setup.{in,out}; mkfifo $O/setup.in $O/setup.out; while read -r l < $O/setup.in; do eval "$l" >> $O/net.txt 2>&1; echo done > $O/setup.out; done & S="$S $!"
setpriv --inh-caps=-all --ambient-caps=-all bash $0 $1 $O world; r=$?
kill $S $ROUTER $BOX 2>/dev/null; wait 2>/dev/null; rm -f $O/setup.{in,out}
exit $r

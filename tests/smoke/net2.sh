#!/bin/bash
# Smoke test "net2": several networks on the device world (world.sh), headless. The world runs in a network namespace of its
# own (a user namespace with our uid, as tests/cts/cts.sh's netns: its capabilities only to set the namespace up, the world
# starts without them) with two networks to a router namespace: eth0 192.0.2.10/24 (default route, metric 100) and wlan0
# 198.51.100.20/24 (default route, metric 600), each with its own DNS server (.53 of its subnet) that answers who.test
# differently; a server behind the router (203.0.113.1/.2) answers with the address a connection came from.
# The fake NetworkManager (nmfake.py, state "both", on a bus of the test's own, never the machine's) describes the two as
# ethernet (default) and metered Wi-Fi: NetworkAgents makes them ConnectivityService's networks, the DnsResolver module
# (ahl_resolv) asks each network's server. A device in the Wi-Fi network announces _ahltest._tcp over mDNS (mdnsfake.py):
# NsdManager (the tethering APEX's mDNS stack in system_server) finds it there.
# The Wi-Fi network is not the default one: as on a device, NetworkAgents offers it (NetworkProvider, NetworkOffer) and it is
# up only while a request needs it.
# io.github.jimbambuli.ahl.systest (step multinet), installed through PackageManagerService and started through
# ActivityManagerService, requests the Wi-Fi network and, while the request holds, binds a socket, a lookup, a connection
# and its process to it (Network.bindSocket and getSocketFactory, getAllByName, openConnection, bindProcessToNetwork) and
# browses mDNS on all and on one network; the request released, the network goes; a new request brings it back. Apps keep their sandbox and no capabilities: bionic's netd client sends a socket of a network to netd's
# fwmark server (ahl_resolv, broker/jni/resolv_device.c), which binds it to the network's interface with SO_BINDTOIFINDEX
# (none needed on a socket not yet bound to an interface; a stream socket when it connects, not to an address of this
# machine). Nothing of the machine's networks is touched.
# usage: net2.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
if [ "$3" = world ]; then   # the world, without the capabilities of the namespace's setup, as apk-starter's
  . $(dirname $0)/world.sh; world_init "$1" "$2"
  WORLD_MAX_S=240 P=io.github.jimbambuli.ahl.systest
  export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^bus //p' $O/nmfake.log)
  world_start
  install_apks $B/systest.apk
  start multinet $P/.Main --es io.github.jimbambuli.ahl.steps multinet
  waitfor 'SYS (done|multinet FAILED)' 90
  sed -n 's/.* System\.\(out\|err\): \(SYS .*\)$/\2/p' $L > $O/app.log; applog $P >> $O/app.log
  world_stop
  A=$O/app.log
  chk "the shell installs the app through PackageManagerService, ActivityManagerService starts it" "grep -q '^Success' $O/install.txt && grep -q '^Status: ok' $O/start-multinet.txt"
  chk "NetworkManager's two networks are offers (NetworkProvider), ethernet (the default) an agent" "grep -q 'broker: net: offer: ethernet eth0 default' $O/broker.log && grep -q 'broker: net: offer: wifi wlan0' $O/broker.log && grep -q 'broker: net: agent up: [0-9]* ethernet eth0 default' $O/broker.log"
  chk "no request needs the Wi-Fi network: it is not up (ConnectivityService has the default network only)" "grep -q 'SYS multinet before request: networks \\[ethernet\\]\$' $A"
  chk "requestNetwork Wi-Fi without INTERNET beside the default network: the Wi-Fi network comes up for it" "grep -q 'SYS multinet request wifi true peer 198.51.100.20\$' $A && grep -q 'broker: net: agent up: [0-9]* wifi wlan0 .*(needed for request' $O/broker.log"
  chk "two networks" "grep -q 'SYS multinet networks wifi [0-9]* ethernet [0-9]* default [0-9]* all \\[ethernet, wifi\\]\$' $A"
  chk "each network's DNS server (Network.getAllByName)" "grep -q 'SYS multinet dns wifi 203.0.113.2 ethernet 203.0.113.1\$' $A"
  chk "an unbound socket over the default network" "grep -q 'SYS multinet default peer 192.0.2.10\$' $A"
  chk "Network.getSocketFactory/bindSocket: over the Wi-Fi network" "grep -q 'SYS multinet socket wifi peer 198.51.100.20\$' $A"
  chk "an unconnected socket bound to another network again: over that one (Network.bindSocket allows it, as on Android)" "grep -q 'SYS multinet rebind allowed peer 192.0.2.10\$' $A"
  chk "a socket of the Wi-Fi network reaches 127.0.0.1 (Android: the local table before the networks' rules)" "grep -q 'SYS multinet loopback from wifi true\$' $A"
  chk "Network.openConnection: lookup and connection on the Wi-Fi network" "grep -q 'SYS multinet connection wifi peer 198.51.100.20\$' $A"
  chk "bindProcessToNetwork" "grep -q 'SYS multinet process bound true ' $A"
  chk "the process's sockets and lookups on the Wi-Fi network" "grep -q 'SYS multinet process wifi peer 198.51.100.20 lookup 203.0.113.2\$' $A"
  chk "unbound process: the default network again" "grep -q 'SYS multinet process none peer 192.0.2.10\$' $A"
  chk "NsdManager: a device in the Wi-Fi network, found on all networks and on that one" "grep -q 'SYS multinet nsd all \\[ahl-far@[0-9]*\\] resolved \\[/198.51.100.1\\]:7000 ethernet \\[\\] wifi \\[ahl-far@[0-9]*\\]' $A"
  chk "the request released: the Wi-Fi network goes (onLost; ConnectivityService has the default network only)" "grep -q 'SYS multinet released wifi lost true networks \\[ethernet\\]\$' $A"
  chk "a new request brings it back as a new network, NsdManager finds the device on it" "grep -q 'SYS multinet again wifi true new true peer 198.51.100.20 nsd \\[ahl-far@[0-9]*\\] resolved \\[/198.51.100.1\\]:7000\$' $A"
  # WifiService (step wifi) only where the machine has a Wi-Fi device (device-world.sh declares FEATURE_WIFI then); without
  # one the world is a device without Wi-Fi: no feature, no WifiManager to an app (the networks above are NetworkManager's still)
  W=false; for n in /sys/class/net/*; do { [ -d $n/wireless ] || grep -qx DEVTYPE=wlan $n/uevent 2> /dev/null; } && W=true && break; done
  echo "this machine has a Wi-Fi device: $W" >> $O/summary.txt
  if [ $W = true ]; then
    chk "WifiManager: the Wi-Fi network's addresses and WifiInfo, though ethernet is the default network" "grep -q 'SYS multinet wifi dhcp 198.51.100.20 info 198.51.100.20 ssid .* transport WifiInfo ethernet null\$' $A"
  else chk "no Wi-Fi device: no FEATURE_WIFI, no WifiManager to an app" "grep -q 'SYS multinet wifi manager none feature false\$' $A"; fi
  chk "TestNetworkManager: refused to an app (SecurityException)" "grep -q 'SYS multinet testnet denied .*MANAGE_TEST_NETWORKS' $A"
  if [ $W = true ]; then
    chk "an app (target Q+): no saved networks to it, no radio switch; VpnService.prepare asks for consent" "grep -q 'SYS multinet wifi saved 0 enable false vpn com.android.vpndialogs/.ConfirmDialog\$' $A"
  else chk "VpnService.prepare asks an app for consent" "grep -q 'SYS multinet wifi none vpn com.android.vpndialogs/.ConfirmDialog\$' $A"; fi
  world_end
fi
if [ "$3" != in ]; then   # a user namespace with our uid and a network namespace of its own; the router in another one
  O=$(mkdir -p $2 && readlink -f $2); rm -f $O/summary.txt
  nice -n 19 timeout 280 unshare -n -U --map-user=$(id -u) --map-group=$(id -g) --keep-caps bash $(readlink -f $0) "$1" $O in; r=$?
  [ -s $O/summary.txt ] || { echo "FAIL the test ended early (rc $r)" >> $O/summary.txt; r=1; }
  { cat $O/net.txt; cat $O/netsrv.log; tail -5 $O/mdns.log; } > $O/net-log.txt 2>/dev/null
  exit $r
fi
# --- inside: the namespaces
O=$2; B=$(readlink -f $1)/broker
ip link set lo up
unshare -n sleep 600 & RP=$!
for i in $(seq 50); do [ "$(readlink /proc/$RP/ns/net)" != "$(readlink /proc/self/ns/net)" ] && break; sleep 0.1; done
ip link add eth0 type veth peer name eth0r netns $RP
ip link add wlan0 type veth peer name wlan0r netns $RP
ip addr add 192.0.2.10/24 dev eth0; ip link set eth0 up
ip addr add 198.51.100.20/24 dev wlan0; ip link set wlan0 up
ip route add default via 192.0.2.1 dev eth0 metric 100
ip route add default via 198.51.100.1 dev wlan0 metric 600
nsenter -t $RP -n bash -c 'ip link set lo up; ip addr add 203.0.113.1/32 dev lo; ip addr add 203.0.113.2/32 dev lo
  ip addr add 192.0.2.1/24 dev eth0r; ip addr add 192.0.2.53/24 dev eth0r; ip link set eth0r up
  ip addr add 198.51.100.1/24 dev wlan0r; ip addr add 198.51.100.53/24 dev wlan0r; ip link set wlan0r up'
{ ip -br addr; ip route; } > $O/net.txt
nsenter -t $RP -n python3 -I $B/netsrv.py 192.0.2.53=203.0.113.1 198.51.100.53=203.0.113.2 > $O/netsrv.log 2>&1 & SRV=$!
nsenter -t $RP -n python3 -I $B/mdnsfake.py wlan0r 198.51.100.1 ahl-far > $O/mdns.log 2>&1 & MD=$!   # a device in the Wi-Fi network
python3 -I $B/nmfake.py $O/nm.ctl > $O/nmfake.log 2>&1 & NM=$!
for i in $(seq 50); do grep -q '^bus ' $O/nmfake.log && grep -q serving $O/netsrv.log && break; sleep 0.1; done
echo both > $O/nm.ctl; sleep 1   # ethernet (default) and Wi-Fi beside it
setpriv --inh-caps=-all --ambient-caps=-all bash $0 $1 $O world; r=$?
kill $NM $SRV $MD $RP 2>/dev/null; wait 2>/dev/null
exit $r

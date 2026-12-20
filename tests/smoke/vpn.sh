#!/bin/bash
# Smoke test "vpn": a VPN of the machine on the device world (world.sh), headless, netlink, no NetworkManager. The world runs in
# a network namespace of its own (a user namespace with our uid, as tests/cts/cts.sh's netns: its capabilities only to set
# the namespace up, the world starts without them): eth0 192.0.2.10/24 to a router namespace with the default route (main
# table, metric 100), and a TUN device tun0 10.66.0.2 that takes everything else by a rule of its own (table 51820, as
# wg-quick does), held open by a program as a VPN program holds it (tunhold.py). Without NetworkManager (no system bus)
# NetworkAgents reads the kernel's networks (HostNetwork, netlink). io.github.jimbambuli.ahl.systest (step vpn), installed
# through PackageManagerService and started through ActivityManagerService, sees two networks: tun0 as TRANSPORT_VPN over
# eth0 (its transport too, no NOT_VPN, VpnTransportInfo) and eth0; the default network is the VPN, getActiveNetworkInfo
# the underlying network's. Nothing of the machine's networks is touched.
# usage: vpn.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
if [ "$3" = world ]; then   # the world, without the capabilities of the namespace's setup, as ahl's
  . $(dirname $0)/world.sh; world_init "$1" "$2"
  WORLD_MAX_S=200 P=io.github.jimbambuli.ahl.systest
  world_start
  install_apks $B/systest.apk
  start vpn $P/.Main --es io.github.jimbambuli.ahl.steps vpn
  waitfor 'SYS (done|vpn FAILED)' 60
  sed -n 's/.* System\.\(out\|err\): \(SYS .*\)$/\2/p' $L > $O/app.log; applog $P >> $O/app.log
  world_stop
  A=$O/app.log
  chk "the shell installs the app through PackageManagerService, ActivityManagerService starts it" "grep -q '^Success' $O/install.txt && grep -q '^Status: ok' $O/start-vpn.txt"
  chk "the VPN beside its underlying network, with its transport" "grep -q 'SYS vpn networks \[eth0 ethernet notvpn internet, tun0 ethernet vpn internet info=VpnTransportInfo\]\$' $A"
  chk "the VPN is the default network; getActiveNetworkInfo: the underlying network's" "grep -q 'SYS vpn default tun0 info ETHERNET\$' $A"
  world_end
fi
if [ "$3" != in ]; then   # a user namespace with our uid and a network namespace of its own; the router in another one
  O=$(mkdir -p $2 && readlink -f $2); rm -f $O/summary.txt
  DGRAM_QLEN=$(cat /proc/sys/net/unix/max_dgram_qlen) nice -n 19 timeout 240 unshare -n -U --map-user=$(id -u) --map-group=$(id -g) --keep-caps bash $(readlink -f $0) "$1" $O in; r=$?
  [ -s $O/summary.txt ] || { echo "FAIL the test ended early (rc $r)" >> $O/summary.txt; r=1; }
  exit $r
fi
# --- inside: the namespaces
O=$2; B=$(readlink -f $1)/broker
ip link set lo up
echo $DGRAM_QLEN > /proc/sys/net/unix/max_dgram_qlen   # as the desktop's: logd's socket takes as many lines (liblog drops one when it is full)
unshare -n sleep 600 & RP=$!
for i in $(seq 50); do [ "$(readlink /proc/$RP/ns/net)" != "$(readlink /proc/self/ns/net)" ] && break; sleep 0.1; done
ip link add eth0 type veth peer name eth0r netns $RP
ip addr add 192.0.2.10/24 dev eth0; ip link set eth0 up
ip route add default via 192.0.2.1 dev eth0 metric 100
nsenter -t $RP -n bash -c 'ip link set lo up; ip addr add 192.0.2.1/24 dev eth0r; ip link set eth0r up'
ip tuntap add mode tun name tun0; python3 -I $B/tunhold.py tun0 > $O/tunhold.log 2>&1 & TH=$!   # attached, as a VPN program keeps it
ip addr add 10.66.0.2/32 dev tun0; ip link set tun0 up
ip route add default dev tun0 table 51820; ip rule add not fwmark 0xca6c table 51820 priority 100
{ ip -br addr; ip route; ip rule; ip route show table 51820; } > $O/net.txt
setpriv --inh-caps=-all --ambient-caps=-all bash $0 $1 $O world; r=$?
kill $RP $TH 2>/dev/null; wait 2>/dev/null
exit $r

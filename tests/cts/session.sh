#!/bin/bash
# session.sh KIND TREE OUTDIR SCRIPT: pkg.sh's session with SCRIPT and a world of KIND (tradefed.sh has one per world):
# plain: nothing more.
# net: in a network namespace of its own (nothing of the machine's network is touched), with
# - a Wi-Fi network: pasta (user-mode networking) gives the namespace wlan0 (10.0.2.15/24 via 10.0.2.2, 2001:db8::3/64 via fe80::1, DNS 10.0.2.3 forwarded), connections made as the user's sockets;
#   the fake NetworkManager (nmfake.py, state "wifi") describes it as the connected, saved Wi-Fi network; a Wi-Fi device (FEATURE_WIFI) is a phy in the broker's /sys. No port is forwarded; pasta ends when killed (--no-netns-quit).
# - persistent devices testtap0-511 and testtun0-511 made beforehand for the broker's uid, up: AOSP's TestNetworkService counts the names of both up from 0 in each world and attaches to them without CAP_NET_ADMIN (adbd/testtap.c). No addresses.
# bt: with a fake BlueZ (tests/smoke/btfake.py) on a test bus as the world's system bus; never the machine's bus or adapter.
K=$1 T=$2 O=$3 S=$4; mkdir -p $O
case $K in
plain) exec bash $T/broker/pkg.sh $T $O $S;;
net)
  unshare -n -U --map-user=$(id -u) --map-group=$(id -g) --keep-caps bash $0 net-inside $T $O $S & NS=$!
  for i in $(seq 50); do [ "$(readlink /proc/$NS/ns/net)" != "$(readlink /proc/self/ns/net)" ] && break; sleep 0.1; done
  pasta -q -f --no-netns-quit --config-net -I wlan0 -a 10.0.2.15 -n 24 -g 10.0.2.2 -a 2001:db8::3 -g fe80::1 --dns-forward 10.0.2.3 --no-map-gw -t none -u none -T none -U none $NS \
    > $O-pasta.txt 2>&1 & PA=$!
  wait $NS; r=$?
  kill $PA 2>/dev/null; wait $PA 2>/dev/null
  exit $r;;
net-inside)   # a user namespace of our own (our uid, its capabilities until setpriv below) with its network namespace
  ip link set lo up
  # as netd's InterfaceController on a device: a link-local address is usable at once, not after up to 2 s (the tests' limit)
  for i in optimistic_dad use_optimistic; do echo 1 > /proc/sys/net/ipv6/conf/default/$i; done
  # TestNetworkService asks netd for these on its interfaces (disableIpv6ProvisioningDelay), which the world may not set
  for i in dad_transmits router_solicitation_delay; do echo 0 > /proc/sys/net/ipv6/conf/default/$i; done
  export AHL_TEST_TAPS=512; ME="$(id -u) group $(id -g)"
  echo "$(id -g) $(id -g)" > /proc/sys/net/ipv4/ping_group_range   # an app's ping socket, as in the desktop's namespace (a new one lets none)
  for k in tap tun; do for ((i = 0; i < AHL_TEST_TAPS; i++)); do
    echo "tuntap add mode $k user $ME name test$k$i"; echo "link set test$k$i multicast on up"; done; done > $O-devices
  ip -batch $O-devices || { echo "cts: no test network: a TAP or TUN device not made"; exit 1; }
  for i in $(seq 100); do ip -4 addr show wlan0 2>/dev/null | grep -q 10.0.2.15 && break; sleep 0.1; done
  ip -4 addr show wlan0 | grep -q 10.0.2.15 || { echo "cts: no Wi-Fi (pasta)"; exit 1; }
  mkdir -p $O/sys/class/ieee80211/phy0
  for f in /sys/*; do [ "$f" = /sys/class ] || ln -sfn /run/ahl/sys/${f#/sys/} $O/sys/${f##*/}; done
  for f in /sys/class/*; do [ "$f" = /sys/class/ieee80211 ] || ln -sfn /run/ahl/sys/class/${f#/sys/class/} $O/sys/class/${f##*/}; done
  export AHL_SYSFS=$O/sys
  python3 -I $T/broker/nmfake.py $O/nm.ctl > $O/nmfake.txt 2>&1 & NM=$!
  for i in $(seq 50); do grep -q "^bus " $O/nmfake.txt && break; sleep 0.1; done
  export AHL_SYSTEM_BUS=$(sed -n "s/^bus //p" $O/nmfake.txt)
  echo wifi > $O/nm.ctl
  for i in $(seq 50); do grep -q "^state wifi" $O/nmfake.txt && break; sleep 0.1; done
  setpriv --inh-caps=-all --ambient-caps=-all bash $T/broker/pkg.sh $T $O $S; r=$?
  kill $NM; wait $NM
  exit $r;;
bt)   # the fake BlueZ's commands come from the FIFO, which this shell holds open
  rm -f $O/bt.ctl $O/sysbus; mkfifo $O/bt.ctl; exec 7<> $O/bt.ctl
  python3 -I $T/broker/btfake.py $O/sysbus < $O/bt.ctl > $O/btfake.txt 2>&1 & BF=$!
  trap 'kill $BF 2>/dev/null' EXIT
  for i in $(seq 100); do grep -q "^bus " $O/btfake.txt && break; sleep 0.1; done
  grep -q "^bus " $O/btfake.txt || { echo "cts: no fake BlueZ"; exit 1; }
  export AHL_SYSTEM_BUS=$(sed -n "s/^bus //p" $O/btfake.txt)
  bash $T/broker/pkg.sh $T $O $S 7>&-; exit $?;;   # ahl wants its descriptors free
*) echo "session.sh: KIND plain, net or bt, not '$K'" >&2; exit 2;;
esac

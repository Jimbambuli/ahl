#!/bin/bash
# net.sh TREE OUTDIR: what the WebView asks for on its own. The test app shows a page of its own (media.html) in a world with a network of its own (pasta,
# as tests/cts/session.sh), the jobs of the WebView's provider are forced, and every packet is in OUTDIR.pcap. On stdout the names asked for and the
# addresses connected to: example.com, which the WebView is told to open at the end, and the world's own network check (www.gstatic.com), nothing else. Needs pasta, tcpdump and tshark.
D=$(dirname $(readlink -f $0));
case $1 in
in)   # the namespace
  T=$2 O=$3
  for i in $(seq 100); do [ -e $O.up ] && break; sleep 0.1; done
  ip link set lo up; ip -4 addr | grep -q 10.0.2.15 || { echo "net: no network (pasta)"; exit 1; }
  python3 -I $T/broker/nmfake.py $O/nm.ctl > $O/nmfake.txt 2>&1 & NM=$!
  for i in $(seq 50); do grep -q "^bus " $O/nmfake.txt && break; sleep 0.1; done
  export AHL_SYSTEM_BUS=$(sed -n "s/^bus //p" $O/nmfake.txt); echo wifi > $O/nm.ctl
  tcpdump -i wlan0 -U -w $O.pcap > $O.tcpdump.txt 2>&1 & TD=$!
  sleep 1
  setpriv --inh-caps=-all --ambient-caps=-all bash $T/broker/pkg.sh $T $O $D/page.sh > $O.txt 2>&1; r=$?
  kill $NM $TD; wait $NM $TD 2> /dev/null; exit $r;;
esac
T=$(readlink -f $1); mkdir -p $2; O=$(readlink -f $2); rm -f $O.up $O.pcap
unshare -n -U --map-user=$(id -u) --map-group=$(id -g) --keep-caps timeout 280 bash $0 in $T $O & NS=$!
for i in $(seq 50); do [ "$(readlink /proc/$NS/ns/net)" != "$(readlink /proc/self/ns/net)" ] && break; sleep 0.1; done
pasta -q -f --no-netns-quit --config-net -I wlan0 -a 10.0.2.15 -n 24 -g 10.0.2.2 --dns-forward 10.0.2.3 --no-map-gw -t none -u none -T none -U none $NS > $O.pasta.txt 2>&1 & PA=$!
sleep 1.5; touch $O.up
wait $NS; r=$?; kill $PA; wait $PA 2> /dev/null
python3 -I $D/names.py $O.pcap | tee $O.names
grep -q 'server_name example.com$' $O.names || { echo "net: the control, https://example.com, is not in the capture: this run says nothing"; r=1; }
exit $r

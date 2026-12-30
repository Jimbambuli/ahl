#!/bin/bash
# Smoke test "ctlist": the switch for Android's daily list of certificate logs (Certificate Transparency), in a network namespace whose DNS server (netsrv.py) says who asks for the list's server, www.gstatic.com, and
# knows no such name. On, as at first: it is asked for. Off: at once no more, also not again for a download that failed, and the list that is there goes; nor by the next world. On again: asked for without a restart.
# usage: ctlist.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
if [ "$3" = world ]; then   # the worlds, without the capabilities of the namespace's setup, as ahl's
  . $(dirname $0)/world.sh; world_init "$1" "$2"
  export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^bus //p' $O/nmfake.log); S=io.github.jimbambuli.ahl.settings
  asked() { grep -c '^dns [^ ]* www\.gstatic\.com ' $O/netsrv.log; }
  config() { timeout 60 $T/own/bin/ahl sandbox am config "$@" 2>&1; }
  daily() { dumpsys activity broadcasts 2> /dev/null | grep -q 'Action: "android.intent.action.UPDATE_CT_LOGS"'; }
  WORLD_MAX_S=300 world_start; L1=$H/keychain/ct/v3
  await 120 eval '[ $(asked) -ge 1 ]'; N1=$(asked); daily && D1=there; config get $S > $O/config1.txt
  mkdir -p $L1/logs-1.1; echo old > $L1/logs-1.1/log_list.ctfb; ln -sfn /data/misc/keychain/ct/v3/logs-1.1 $L1/current
  config put $S ctlist off > /dev/null; await 5 eval '[ ! -e $L1 ]' && LIST=gone; daily || D2=gone; sleep 4; N2=$(asked)
  sleep 60; N3=$(asked); dumpsys jobscheduler > $O/jobs.txt 2>&1   # (DownloadManager tries again after 30 s)
  WKEEP=1 world_stop; WH=$H; cp $O/broker.log $O/broker-1.log
  world_start; sleep 90; N4=$(asked); daily || D3=gone; config get $S > $O/config2.txt
  config put $S ctlist > /dev/null; await 10 daily && D4=there; dumpsys alarm > $O/alarm.txt 2>&1
  await 60 eval "[ \$(asked) -gt $N4 ]" && AGAIN=yes
  world_stop
  chk "on at first: the list is asked for ($N1 times by then), and will be each day" "[ $N1 -ge 1 ] && [ '$D1' = there ] && grep -qx 'ctlist=null' $O/config1.txt"
  chk "off: the list that is there goes at once, so nothing is checked with an old one" "[ '$LIST' = gone ]"
  chk "... it is not asked for any more, not even for the download that failed ($N2, a minute later $N3)" "[ '$D2' = gone ] && [ $N2 = $N3 ]"
  chk "... nor by the next world in 90 s ($N4)" "[ $N4 = $N3 ] && [ '$D3' = gone ] && grep -qx 'ctlist=off' $O/config2.txt"
  chk "on again: asked for without a restart" "[ '$AGAIN' = yes ] && [ '$D4' = there ]"
  world_end
fi
if [ "$3" != in ]; then   # a user namespace with our uid and a network namespace of its own; the DNS server in another one
  O=$(mkdir -p $2 && readlink -f $2); rm -f $O/summary.txt
  nice -n 19 timeout 580 unshare -n -U --map-user=$(id -u) --map-group=$(id -g) --keep-caps bash $(readlink -f $0) "$1" $O in; r=$?
  [ -s $O/summary.txt ] || { echo "FAIL the test ended early (rc $r)" >> $O/summary.txt; r=1; }
  exit $r
fi
# --- inside: the namespaces
O=$2; B=$(readlink -f $1)/broker
ip link set lo up
unshare -n sleep 600 & RP=$!
for i in $(seq 50); do [ "$(readlink /proc/$RP/ns/net)" != "$(readlink /proc/self/ns/net)" ] && break; sleep 0.1; done
ip link add eth0 type veth peer name eth0r netns $RP
ip addr add 192.0.2.10/24 dev eth0; ip link set eth0 up; ip route add default via 192.0.2.1 dev eth0 metric 100
nsenter -t $RP -n bash -c 'ip link set lo up; ip addr add 192.0.2.1/24 dev eth0r; ip addr add 192.0.2.53/24 dev eth0r; ip link set eth0r up'
nsenter -t $RP -n python3 -I $B/netsrv.py 192.0.2.53=203.0.113.1 > $O/netsrv.log 2>&1 & SRV=$!
python3 -I $B/nmfake.py $O/nm.ctl > $O/nmfake.log 2>&1 & NM=$!
for i in $(seq 50); do grep -q '^bus ' $O/nmfake.log && grep -q serving $O/netsrv.log && break; sleep 0.1; done
echo ethernet > $O/nm.ctl; sleep 1
setpriv --inh-caps=-all --ambient-caps=-all bash $0 $1 $O world; r=$?
kill $NM $SRV $RP 2>/dev/null; wait 2>/dev/null
exit $r

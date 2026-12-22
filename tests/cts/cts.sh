#!/bin/bash
# Selected CTS packages (data/cts.txt) on an assembled tree through `am instrument`; known failures: data/cts-exceptions.txt. Not part of the tree: `build --cts` builds the APKs and runs this.
# Lines "netns APK RUNNER CLASS..." run afterwards in a second session in a network namespace of its own (nothing of the machine's network is touched); results are added to OUTDIR/results.txt. Its networks:
# - a Wi-Fi network: pasta (user-mode networking) gives the namespace wlan0 (10.0.2.15/24 via 10.0.2.2, 2001:db8::3/64 via fe80::1, DNS 10.0.2.3 forwarded), connections made as the user's sockets;
#   the fake NetworkManager (nmfake.py, state "wifi") describes it as the connected, saved Wi-Fi network; a Wi-Fi device (FEATURE_WIFI) is a phy in the broker's /sys. No port is forwarded; pasta ends when killed (--no-netns-quit).
# - persistent TAP devices testtap0-127 made beforehand for the broker's uid, up: AOSP's TestNetworkService counts its names up from 0 in each world and attaches to them without CAP_NET_ADMIN (jni/testtap_device.c). No testtun devices, no addresses.
#   A stage that cannot make a test network ends with "cts: no test network".
# Lines "btfake APK RUNNER CLASS..." run in a session of their own with a fake BlueZ (tests/smoke/btfake.py) on a test bus as the world's system bus; never the machine's bus or adapter. Results are added to OUTDIR/results.txt.
# The whole CTS of the AOSP tree, in stages that go on where they ended: ctsplan.py (plan from module-info.json and data/cts-groups.txt), ctsfull.sh (CTS_RESUME, CTS_BUDGET of ctstest.sh), ctsresult.py summary.
# usage: AHL_CTS=DIR cts.sh TREE OUTDIR    env ONLY="APK ...", CTSLIST, LIMIT (s for a class), TEST_STALL (s without output: a test hangs)
T=$(readlink -f $1); mkdir -p $2; O=$(readlink -f $2); export CTSD=$(cd "$(dirname "$0")" && pwd -P)
# the device's language as CTS sets it up (English (United States)); the world would take the desktop's, and tests look for English texts
export LANG=en_US.UTF-8 LANGUAGE=en_US; unset LC_ALL LC_MESSAGES
# the starter app is the home screen (HOME role; tests go home with `am start -c HOME`): in a tree without it (no Flatpak) its stand-in
export AHL_STARTER_APK=${AHL_STARTER_APK-$T/broker/ststarter.apk}
if [ "$3" = netns ]; then   # inside: a user namespace of our own (our uid, its capabilities until setpriv below) with its network namespace
  ip link set lo up
  # as netd's InterfaceController on a device: a link-local address is usable at once, not after up to 2 s (the tests' limit)
  for i in optimistic_dad use_optimistic; do echo 1 > /proc/sys/net/ipv6/conf/default/$i; done
  export AHL_TEST_TAPS=128
  for ((i = 0; i < AHL_TEST_TAPS; i++)); do ip tuntap add mode tap user $(id -u) group $(id -g) name testtap$i && ip link set testtap$i multicast on up \
    || { echo "cts: no test network: TAP device testtap$i not made"; exit 1; }; done
  for i in $(seq 100); do ip -4 addr show wlan0 2>/dev/null | grep -q 10.0.2.15 && break; sleep 0.1; done
  ip -4 addr show wlan0 | grep -q 10.0.2.15 || { echo "cts: no Wi-Fi (pasta)"; exit 1; }
  mkdir -p $O/sys/class/ieee80211/phy0
  for f in /sys/*; do [ "$f" = /sys/class ] || ln -s /run/ahl/sys/${f#/sys/} $O/sys/; done
  for f in /sys/class/*; do [ "$f" = /sys/class/ieee80211 ] || ln -s /run/ahl/sys/class/${f#/sys/class/} $O/sys/class/; done
  export AHL_SYSFS=$O/sys
  python3 -I $T/broker/nmfake.py $O/nm.ctl > $O/nmfake.txt 2>&1 & NM=$!
  for i in $(seq 50); do grep -q "^bus " $O/nmfake.txt && break; sleep 0.1; done
  export AHL_SYSTEM_BUS=$(sed -n "s/^bus //p" $O/nmfake.txt)
  echo wifi > $O/nm.ctl
  for i in $(seq 50); do grep -q "^state wifi" $O/nmfake.txt && break; sleep 0.1; done
  setpriv --inh-caps=-all --ambient-caps=-all bash -c 'AHL_HWUI_RENDERER=${AHL_HWUI_RENDERER-skiagl} bash $0/broker/pkg.sh $0 $1 $2/ctstest.sh' $T $O $CTSD; r=$?
  kill $NM; wait $NM
  exit $r
fi
if [ "$3" = btfake ]; then   # inside: the fake BlueZ (its commands come from the FIFO, which this shell holds open)
  rm -f $O/bt.ctl $O/sysbus; mkfifo $O/bt.ctl; exec 7<> $O/bt.ctl
  python3 -I $T/broker/btfake.py $O/sysbus < $O/bt.ctl > $O/btfake.txt 2>&1 & BF=$!
  for i in $(seq 100); do grep -q "^bus " $O/btfake.txt && break; sleep 0.1; done
  grep -q "^bus " $O/btfake.txt || { echo "cts: no fake BlueZ"; kill $BF; exit 1; }
  export AHL_SYSTEM_BUS=$(sed -n "s/^bus //p" $O/btfake.txt) AHL_CTS_BTFAKE=1
  trap 'kill $BF 2>/dev/null' EXIT
  exec 3>&1
  AHL_HWUI_RENDERER=${AHL_HWUI_RENDERER-skiagl} bash $T/broker/pkg.sh $T $O $CTSD/ctstest.sh; exit $?
fi
# A run that is ended (watchdog, timeout, ^C) ends its device worlds too: ahl starts a broker in a session of its own, which the run's process group does not reach. Detached, as the group's end would end the stop as well.
stop_worlds() { local w; for w in $O/run/ahl $O-netns/run/ahl $O-btfake/run/ahl; do
  [ -e $w/broker.lock ] && AHL_HOME=$w setsid timeout 60 bash $T/broker/ahl stop < /dev/null > /dev/null 2>&1 & done; }
trap 'stop_worlds; exit 143' TERM INT HUP
exec 3>&1   # each test as it starts (ctstest.sh progress), for the caller's log
# (in the background: a signal's trap runs at once, not after the command)
AHL_HWUI_RENDERER=${AHL_HWUI_RENDERER-skiagl} bash $T/broker/pkg.sh $T $O $CTSD/ctstest.sh > $O.txt 2>&1 & wait $!; r=$?
grep -E "^(FAIL|cts:)" $O.txt
if grep -q '^netns ' ${CTSLIST:-$CTSD/../../data/cts.txt}; then
  unshare -n -U --map-user=$(id -u) --map-group=$(id -g) --keep-caps bash $0 $T $O-netns netns > $O-netns.txt 2>&1 & NS=$!
  for i in $(seq 50); do [ "$(readlink /proc/$NS/ns/net)" != "$(readlink /proc/self/ns/net)" ] && break; sleep 0.1; done
  pasta -q -f --no-netns-quit --config-net -I wlan0 -a 10.0.2.15 -n 24 -g 10.0.2.2 -a 2001:db8::3 -g fe80::1 --dns-forward 10.0.2.3 --no-map-gw -t none -u none -T none -U none $NS \
    > $O-pasta.txt 2>&1 & PA=$!
  wait $NS || r=1
  kill $PA 2>/dev/null; wait $PA 2>/dev/null
  grep -E "^(FAIL|cts:)" $O-netns.txt; cat $O-netns/results.txt >> $O/results.txt 2>/dev/null
fi
if grep -q '^btfake ' ${CTSLIST:-$CTSD/../../data/cts.txt}; then
  bash $0 $T $O-btfake btfake > $O-btfake.txt 2>&1 & wait $! || r=1
  grep -E "^(FAIL|cts:)" $O-btfake.txt; cat $O-btfake/results.txt >> $O/results.txt 2>/dev/null
fi
exit $r

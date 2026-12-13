#!/bin/bash
# Smoke test "sysnet": the network on the device-ART broker (AHL draft 7.2 §4 Netz, §7 c), started as sysserv starts it:
#  - AOSP's ConnectivityService unchanged (step connectivity: libservice-connectivity with packages-modules-Connectivity-0001,
#    its 8 BPF maps in memory, no stand-in "connectivity"), the network_stack counterpart and NetworkManager's networks as
#    NetworkAgents (step network);
#  - NetworkManager is a fake one on a private bus (nmfake.py, never the machine's): its networks are on interfaces that
#    are not there, so an app's sockets stay unbound; their DNS server is the machine's resolver (nmfake.py host);
#  - names resolve as on a device: bionic's resolver asks /dev/socket/dnsproxyd, the DnsResolver module unchanged in
#    ahl_resolv (a native service of the broker), with the servers ConnectivityService hands it (IDnsResolver);
#  - the app io.github.jimbambuli.ahl.systest (step net), installed through PackageManagerService and started through
#    ActivityManagerService, sees the network ConnectivityService has from the agent (active network, capabilities with
#    VALIDATED from NetworkManager's check, LinkProperties, NetworkInfo), resolves names (InetAddress, Network,
#    DnsResolver) and fetches https://example.org/ over Network.openConnection with 200;
#  - NetworkManager's changes reach the app as ConnectivityService's callbacks: ethernet -> ethernet with metered Wi-Fi
#    beside it -> Wi-Fi alone (the default network changes) -> no network (onLost) -> ethernet -> the same ethernet metered
#    (NetworkManager's Metered changed) -> behind a captive portal (NetworkManager's connectivity check: PORTAL; as
#    NetworkMonitor's result, the network has CAPTIVE_PORTAL and is not validated) -> ethernet;
#  - a Wi-Fi network has its WifiInfo from NetworkManager's access point (as TransportInfo, redacted for an app without location);
#  - WifiService (step wifi) runs unchanged where the machine has a Wi-Fi device (FEATURE_WIFI): the app's WifiManager, a
#    multicast lock, Wi-Fi off (no Wi-Fi interface of the world's own); without one there is no WifiManager;
#  - every process ends with the broker.
# usage: sysnet.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); ok=0; : > $O/summary.txt; B=$T/broker
rm -f $O/done
H=$(mktemp -d /tmp/ahl-sysnet.XXXXXX)   # short: its sockets' paths have at most 108 bytes
mkdir -p $O/xdg $O/home; chmod 700 $O/xdg
export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg
export DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/session_bus
unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN
python3 -I $B/nmfake.py $H/nm.ctl host > $O/nmfake.log 2>&1 & NM=$!
for i in $(seq 50); do grep -q '^bus ' $O/nmfake.log && break; sleep 0.1; done
export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^bus //p' $O/nmfake.log)
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind-try /dev/udmabuf /dev/udmabuf --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H
  --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk)
# name resolution as apk-starter's sandbox has it (/run of the host): /etc/resolv.conf often links into /run (systemd-resolved)
rc=$(readlink -f /etc/resolv.conf) || rc=; [ "${rc#/run/}" != "$rc" ] && SB+=(--ro-bind $(dirname $rc) $(dirname $rc))
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
setsid nice -n 19 "${SB[@]}" bash -c 'bash /app/ahl/broker/device-world.sh & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > '$O'/logcat.txt 2>&1 &
  for i in $(seq 1800); do [ -e '$O'/done ] && break; kill -0 $w || break; sleep 0.1; done
  kill $w; wait $w' > $O/broker.log 2>&1 & BW=$!
for i in $(seq 1200); do grep -q 'broker: serving /' $O/broker.log && break; kill -0 $BW 2>/dev/null || break; sleep 0.1; done
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
P=io.github.jimbambuli.ahl.systest
sh() { timeout 120 bash $B/box.sh am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS (Shell: cmd)
sh package install -S $(stat -c %s $B/systest.apk) < $B/systest.apk > $O/install.txt 2>&1
sh activity start-activity -W -n $P/.Main --es io.github.jimbambuli.ahl.steps net > $O/start.txt 2>&1
# the app's lines: its process writes System.out/err to the log (logcat)
AL=$H/log/$P.log
for i in $(seq 600); do grep -qs 'SYS done' $AL $O/logcat.txt && break; sleep 0.1; done
# NetworkManager's changes: ethernet and metered Wi-Fi beside it -> Wi-Fi alone -> no network -> ethernet -> metered -> portal -> ethernet
for s in both wifi-metered none ethernet ethernet+metered ethernet+portal ethernet; do echo $s > $H/nm.ctl; sleep 2; done
{ cat $AL 2>/dev/null; sed -n 's/.* System\.\(out\|err\): \(SYS .*\)$/\2/p' $O/logcat.txt; } > $O/app.log
sed -n 's/.*system services: step \([a-z_]*\) \(ok\|FAILED\) \([0-9]*\) ms.*/\1 \2 \3/p' $O/broker.log > $O/steps.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
chk "the broker serves in the device ART after the list's steps" "grep -q 'broker: serving /' $O/broker.log && grep -q 'system services: [0-9]* steps after' $O/broker.log"
chk "ConnectivityService runs unchanged with its BPF maps in memory (steps connectivity, network)" \
  "grep -qx 'connectivity ok [0-9]*' $O/steps.txt && grep -qx 'network ok [0-9]*' $O/steps.txt && grep -q 'BPF maps in memory: \[.*,.*,.*,.*,.*,.*,.*,.*\]' $O/broker.log && ! grep -q 'stand-in: connectivity ' $O/broker.log"
chk "NetworkManager's network is an agent, validated by its result" "grep -q 'broker: net: agent up: [0-9]* ethernet fake-eth0 default' $O/broker.log && grep -q 'NetworkManager connectivity 4 -> validation result 1' $O/broker.log"
chk "the shell installs the app through PackageManagerService, ActivityManagerService starts it" "grep -q '^Success' $O/install.txt && grep -q 'system zygote: $P uid [0-9]* seq [0-9]* forked' $O/broker.log"
chk "the app's active network: ethernet, internet, validated, not metered" "grep -q 'SYS net active [0-9]* wifi=false ethernet=true internet=true validated=true notMetered=true' $O/app.log"
chk "the app's NetworkInfo and LinkProperties (with the directly connected routes ConnectivityService adds)" "grep -q 'SYS net info ETHERNET connected=true metered=false' $O/app.log && grep -q 'SYS net link iface=fake-eth0 addrs=2 dns=[1-9] routes=4' $O/app.log"
chk "DnsResolver runs unchanged in ahl_resolv: no stand-in dnsresolver" "grep -q 'ahl_resolv: DnsResolver up' $O/logcat.txt && ! grep -q 'stand-in: dnsresolver ' $O/broker.log"
chk "the app resolves names (InetAddress, the network's, DnsResolver)" "grep -q 'SYS net dns example.org -> [1-9][0-9]* addresses' $O/app.log && grep -q 'SYS net dns via network [1-9][0-9]* addresses' $O/app.log \
  && grep -q 'SYS net dnsresolver raw rcode 0 answer true [1-9]' $O/app.log && grep -q 'SYS net dnsresolver query rcode 0 [1-9][0-9]* addresses' $O/app.log"
chk "the app fetches https://example.org/ over the network with 200" "grep -q 'SYS net https https://example.org/ -> 200 ' $O/app.log"
chk "a Wi-Fi network beside the default one: the listen gets it" "grep -q 'SYS net listen onAvailable .* wifi=true .* all=2' $O/app.log"
chk "the default network changes to the metered Wi-Fi" "grep -q 'SYS net callback onCapabilitiesChanged wifi=true ethernet=false internet=true validated=true notMetered=false' $O/app.log"
chk "the Wi-Fi network's WifiInfo from NetworkManager's access point (TransportInfo; SSID and BSSID redacted for an app without location)" \
  "grep -q 'SYS net listen onAvailable .* wifi=true .* wifiinfo ssid=<unknown ssid> bssid=02:00:00:00:00:00 rssi=-52 freq=5180 speed=[0-9-]* security=2 all=2' $O/app.log"
# WifiService (step wifi) with FEATURE_WIFI, which the world declares when the machine has a Wi-Fi device (a wireless interface)
W=false; for n in /sys/class/net/*; do { [ -d $n/wireless ] || grep -qx DEVTYPE=wlan $n/uevent 2> /dev/null; } && W=true && break; done
echo "this machine has a Wi-Fi device: $W" >> $O/summary.txt
if [ $W = true ]; then
  chk "WifiService runs unchanged (step wifi, no stand-in): the app's WifiManager is there with FEATURE_WIFI" "grep -qx 'wifi ok [0-9]*' $O/steps.txt && grep -q 'SYS wifi manager true feature true' $O/app.log"
  chk "a multicast lock of the app is held and released (WifiMulticastLockManager)" "grep -q 'SYS wifi multicast lock held true released true' $O/app.log"
  chk "Wi-Fi off in WifiService: no Wi-Fi interface of the world's own (state 1 disabled)" "grep -q 'SYS wifi state 1 enabled false' $O/app.log"
else
  chk "no Wi-Fi device: no FEATURE_WIFI, no WifiManager (as on a device without Wi-Fi)" "grep -qx 'wifi ok [0-9]*' $O/steps.txt && grep -q 'SYS wifi manager false feature false' $O/app.log"
fi
chk "no network: onLost, then ethernet again as a new network" "grep -q 'SYS net listen onLost .* all=0' $O/app.log && [ \$(grep -c 'SYS net callback onAvailable' $O/app.log) -ge 3 ] \
  && grep 'SYS net callback on\(Lost\|Available\)' $O/app.log | tail -1 | grep -q onAvailable"
chk "the same network becomes metered at run time (NetworkManager's Metered): onCapabilitiesChanged without NOT_METERED" \
  "grep -q 'SYS net callback onCapabilitiesChanged wifi=false ethernet=true internet=true validated=true notMetered=false' $O/app.log"
chk "a captive portal (NetworkManager's connectivity PORTAL): CAPTIVE_PORTAL, not validated, as NetworkMonitor reports one" \
  "grep -q 'SYS net callback onCapabilitiesChanged wifi=false ethernet=true internet=true validated=false notMetered=true portal=true' $O/app.log && grep -q 'NetworkManager connectivity 2 -> validation result 0 portal' $O/broker.log"
chk "... and validated again after the login (FULL)" "grep 'SYS net callback onCapabilitiesChanged' $O/app.log | tail -1 | grep -q 'ethernet=true internet=true validated=true notMetered=true portal=false'"
touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
grep -o 'stand-in: [^ ]* [^ ]*' $O/broker.log | sort -u > $O/standins.txt
kill -KILL -- -$BW 2>/dev/null; kill $NM 2>/dev/null; wait $NM 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done   # up to 10 s: under load a killed process takes a while to end (A1-1)
chk "every process ended with the broker" "! pgrep -s $BW > /dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H
cat $O/summary.txt; exit $ok

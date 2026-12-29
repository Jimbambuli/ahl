#!/bin/bash
# Smoke test "sysnet": the network on the device-ART broker, started as sysserv starts it.
# Fake NetworkManager on a private bus (nmfake.py); unchanged ConnectivityService and DnsResolver (ahl_resolv); app systest sees active network, DNS, https fetch, and NetworkManager's changes (ethernet, metered Wi-Fi, none, captive portal) as callbacks; WifiService (FEATURE_WIFI on every desktop) with WifiInfo, scan results, redaction without location, and admin-restricted changes.
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); ok=0; : > $O/summary.txt; B=$T/broker
rm -f $O/done
H=$(mktemp -d /tmp/ahl-sysnet.XXXXXX); mkdir -p $H.outside/log; : >> $H.outside/cmd.lock   # short: its sockets' paths have at most 108 bytes
mkdir -p $O/xdg $O/home; chmod 700 $O/xdg
export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg
export DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/session_bus
unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN
python3 -I $B/nmfake.py $H/nm.ctl host > $O/nmfake.log 2>&1 & NM=$!
for i in $(seq 50); do grep -q '^bus ' $O/nmfake.log && break; sleep 0.1; done
export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^bus //p' $O/nmfake.log)
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind /dev/fuse /dev/fuse --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --bind $H.outside $H.outside --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H
  --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk)
# name resolution as ahl's sandbox has it: /etc/resolv.conf often links into /run (systemd-resolved)
rc=$(readlink -f /etc/resolv.conf) || rc=; [ "${rc#/run/}" != "$rc" ] && SB+=(--ro-bind $(dirname $rc) $(dirname $rc))
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
setsid nice -n 19 "${SB[@]}" bash -c '/app/ahl/own/bin/ahl world & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > '$O'/logcat.txt 2>&1 &
  for i in $(seq '$(( ${AHL_PART_LIMIT:-180} * 10 ))'); do [ -e '$O'/done ] && break; kill -0 $w || break; sleep 0.1; done
  kill $w; wait $w' > $O/broker.log 2>&1 & BW=$!
. $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker.log $BW
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
P=io.github.jimbambuli.ahl.systest
sh() { timeout 120 $T/own/bin/ahl sandbox am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS (Shell: cmd)
sh package install -S $(stat -c %s $B/systest.apk) < $B/systest.apk > $O/install.txt 2>&1
sh activity start-activity -W -n $P/.Main --es io.github.jimbambuli.ahl.steps net > $O/start.txt 2>&1
# the app's lines: its System.out/err in the log
AL=$H/log/$P.log
for i in $(seq 600); do grep -qs 'SYS done' $AL $O/logcat.txt && break; sleep 0.1; done
# NetworkManager's changes: ethernet + metered Wi-Fi -> Wi-Fi alone -> none -> ethernet -> metered -> portal -> ethernet
for s in both wifi-metered none ethernet ethernet+metered ethernet+portal ethernet; do echo $s > $H/nm.ctl; sleep 2; done
# the radio switch off and on, then the app with location permission and location on: SSID, scan results, a scan
for s in both+radiooff both; do echo $s > $H/nm.ctl; sleep 2; done
sh package grant $P android.permission.ACCESS_FINE_LOCATION > $O/grant.txt 2>&1
sh location set-location-enabled true >> $O/grant.txt 2>&1
sh activity start-activity -W --activity-clear-top -n $P/.Main --es io.github.jimbambuli.ahl.steps wifiloc > $O/start2.txt 2>&1   # a new instance (onCreate)
for i in $(seq 100); do grep -qs 'SYS wifi location startScan' $AL $O/logcat.txt && break; sleep 0.1; done; sleep 2   # the scan: 0.5 s
{ cat $AL 2>/dev/null; sed -n 's/.* System\.\(out\|err\): \(SYS .*\)$/\2/p' $O/logcat.txt; } > $O/app.log
{ sh netpolicy set restrict-background true; sh netpolicy get restrict-background; } > $O/datasaver.txt 2>&1
timeout 30 $T/own/bin/ahl sandbox am cmd dumpsys connectivity > $O/connectivity.txt 2>&1
timeout 30 $T/own/bin/ahl sandbox am cmd dumpsys dnsresolver > $O/dnsresolver.txt 2>&1
sed -n 's/.*system services: step \([a-z_]*\) \(ok\|FAILED\) \([0-9]*\) ms.*/\1 \2 \3/p' $O/broker.log > $O/steps.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
chk "the broker serves in the device ART after the list's steps" "grep -q 'broker: serving /' $O/broker.log && grep -q 'system services: [0-9]* steps after' $O/broker.log"
chk "ConnectivityService runs unchanged with its BPF maps in memory (steps connectivity, network)" \
  "grep -qx 'connectivity ok [0-9]*' $O/steps.txt && grep -qx 'network ok [0-9]*' $O/steps.txt && grep -q 'BPF maps in memory: \[.*,.*,.*,.*,.*,.*,.*,.*\]' $O/broker.log && ! grep -q 'stand-in: connectivity ' $O/broker.log"
chk "NetworkManager's network is an agent, validated by its result" "grep -q 'broker: net: agent up: [0-9]* ethernet fake-eth0 default' $O/broker.log && grep -q 'NetworkManager connectivity 4 -> validation result 1' $O/broker.log"
chk "the shell installs the app through PackageManagerService, ActivityManagerService starts it" "grep -q '^Success' $O/install.txt && grep -q 'system zygote: $P uid [0-9]* seq [0-9]* forked' $O/broker.log"
chk "the app's active network: ethernet, internet, validated, not metered" "grep -q 'SYS net active [0-9]* wifi=false ethernet=true internet=true validated=true notMetered=true' $O/app.log"
chk "the app's NetworkInfo and LinkProperties (with the directly connected routes ConnectivityService adds)" "grep -q 'SYS net info ETHERNET connected=true metered=false' $O/app.log && grep -q 'SYS net link iface=fake-eth0 addrs=2 dns=[1-9] routes=4' $O/app.log"
chk "DnsResolver runs unchanged in ahl_resolv: no stand-in dnsresolver" "grep -q 'hals: started dnsresolver (/system_ext/bin/ahl_resolv ' $O/broker.log && grep -q '^NetId: ' $O/dnsresolver.txt && ! grep -q 'stand-in: dnsresolver ' $O/broker.log"
chk "the app resolves names (InetAddress, the network's, DnsResolver)" "grep -q 'SYS net dns example.org -> [1-9][0-9]* addresses' $O/app.log && grep -q 'SYS net dns via network [1-9][0-9]* addresses' $O/app.log \
  && grep -q 'SYS net dnsresolver raw rcode 0 answer true [1-9]' $O/app.log && grep -q 'SYS net dnsresolver query rcode 0 [1-9][0-9]* addresses' $O/app.log"
chk "the app fetches https://example.org/ over the network with 200" "grep -q 'SYS net https https://example.org/ -> 200 ' $O/app.log"
chk "a Wi-Fi network beside the default one, up for the app's request: the listen gets it" "grep -q 'SYS net listen onAvailable .* wifi=true .* all=2' $O/app.log"
chk "the default network changes to the metered Wi-Fi" "grep -q 'SYS net callback onCapabilitiesChanged wifi=true ethernet=false internet=true validated=true notMetered=false' $O/app.log"
chk "the Wi-Fi network's WifiInfo from NetworkManager's access point (TransportInfo; SSID and BSSID redacted for an app without location)" \
  "grep -q 'SYS net listen onAvailable .* wifi=true .* wifiinfo ssid=<unknown ssid> bssid=02:00:00:00:00:00 rssi=-52 freq=5180 speed=[0-9-]* security=2 all=2' $O/app.log"
# WifiService with FEATURE_WIFI, declared on every desktop; the Wi-Fi device is the fake's wlan0
chk "WifiService runs unchanged (step wifi, no stand-in): the app's WifiManager is there with FEATURE_WIFI" "grep -qx 'wifi ok [0-9]*' $O/steps.txt && grep -q 'SYS wifi manager true feature true' $O/app.log"
chk "a multicast lock of the app is held and released (WifiMulticastLockManager)" "grep -q 'SYS wifi multicast lock held true released true' $O/app.log"
chk "Wi-Fi on as NetworkManager's radio and device (state 3 enabled; WIFI_STATE_CHANGED as sticky broadcast, the state listener)" \
  "grep -q 'SYS wifi state 3 enabled true' $O/app.log && grep -q 'SYS wifi broadcast state 3 previous 1 enabled true' $O/app.log && grep -q 'SYS wifi listener state 3' $O/app.log"
chk "not connected at first: connection info DISCONNECTED, no DHCP info" "grep -q 'SYS wifi nolocation info .* supplicant DISCONNECTED' $O/app.log && grep -q 'SYS wifi nolocation dhcp ip 0.0.0.0 ' $O/app.log"
chk "without location permission: no scan results, no scan (as AOSP)" "grep -qx 'SYS wifi nolocation results:' $O/app.log && grep -q 'SYS wifi nolocation startScan false' $O/app.log"
chk "changes refused as on a managed device: the user restrictions, setWifiEnabled false, a suggestion RESTRICTED_BY_ADMIN (8)" \
  "grep -q 'SYS wifi restrictions change true config true add true setWifiEnabled false' $O/app.log && grep -q 'SYS wifi suggestion add 8 state 3' $O/app.log"
chk "an app cannot report Wi-Fi state or scan results (IWifiManager's calls of the externally managed Wi-Fi: SecurityException), the state stays" \
  "grep -q 'SYS wifi forged state SecurityException scans SecurityException after: state 3' $O/app.log"
chk "NetworkManager's Wi-Fi network connects and goes: NETWORK_STATE_CHANGED CONNECTED, RSSI_CHANGED, DISCONNECTED" \
  "grep -q 'SYS wifi broadcast network CONNECTED' $O/app.log && grep -q 'SYS wifi broadcast rssi -52' $O/app.log && grep -q 'SYS wifi broadcast network DISCONNECTED' $O/app.log"
chk "the desktop's radio switch off: WIFI_STATE_CHANGED 1 (disabled), the listener; on again: 3" \
  "grep -q 'SYS wifi broadcast state 1 previous 3 enabled false' $O/app.log && grep -q 'SYS wifi listener state 1' $O/app.log && grep -q 'SYS wifi broadcast state 3 previous 1 enabled true' $O/app.log"
chk "the Wi-Fi network's NetworkCapabilities have the SSID (dumpsys connectivity), an app does not see it, with location neither (ConnectivityService: NETWORK_SETTINGS)" \
  "grep -q 'SSID: \"ahl-test\"' $O/connectivity.txt && grep -q 'SYS net listen onAvailable .* wifi=true .* capsSsid=false' $O/app.log && grep -q 'SYS wifi location caps wifi=true .* capsSsid=false' $O/app.log && ! grep -q 'capsSsid=true' $O/app.log"
chk "with location permission and location: connection info of NetworkManager's access point (SSID, BSSID, RSSI, frequency, speed, IPv4, saved network, no MAC)" \
  "grep -q 'SYS wifiloc location true permission true' $O/app.log && grep -q 'SYS wifi location info ssid \"ahl-test\" bssid 02:00:00:00:01:01 rssi -52 freq 5180 speed 433 ip 198.51.100.20 id 2 supplicant COMPLETED mac 02:00:00:00:00:00' $O/app.log"
chk "... the DHCP info (address, gateway, DNS, DHCP server, lease)" "grep -q 'SYS wifi location dhcp ip 198.51.100.20 gw 198.51.100.1 dns [1-9][0-9.]* server 198.51.100.1 lease 86400' $O/app.log"
chk "... the scan results with the capabilities as the Wi-Fi module builds them" \
  "grep -q 'SYS wifi location results: \[\"ahl-test\" 02:00:00:00:01:01 -52 5180 \[WPA2-PSK-CCMP-128\]\[RSN-PSK-CCMP-128\]\[ESS\] width 2\] \[\"ahl-open\" 02:00:00:00:01:02 -76 2437 \[ESS\] width 0\]' $O/app.log"
chk "... a scan: NetworkManager's RequestScan, SCAN_RESULTS_AVAILABLE updated" "grep -q 'SYS wifi location startScan true' $O/app.log && grep -q '^scan requested' $O/nmfake.log && sed -n '/SYS wifi location startScan/,\$p' $O/app.log | grep -q 'SYS wifi broadcast scan updated true'"
chk "no network: onLost, then ethernet again as a new network" "grep -q 'SYS net after onLost .* all=0 active=null' $O/app.log && [ \$(grep -c 'SYS net callback onAvailable' $O/app.log) -ge 3 ] \
  && grep 'SYS net callback on\(Lost\|Available\)' $O/app.log | tail -1 | grep -q onAvailable"
chk "the same network becomes metered at run time (NetworkManager's Metered): onCapabilitiesChanged without NOT_METERED" \
  "grep -q 'SYS net callback onCapabilitiesChanged wifi=false ethernet=true internet=true validated=true notMetered=false' $O/app.log"
chk "a captive portal (NetworkManager's connectivity PORTAL): CAPTIVE_PORTAL, not validated, as NetworkMonitor reports one" \
  "grep -q 'SYS net callback onCapabilitiesChanged wifi=false ethernet=true internet=true validated=false notMetered=true portal=true' $O/app.log && grep -q 'NetworkManager connectivity 2 -> validation result 0 portal' $O/broker.log"
chk "... and validated again after the login (FULL)" "grep 'SYS net callback onCapabilitiesChanged' $O/app.log | tail -1 | grep -q 'ethernet=true internet=true validated=true notMetered=true portal=false'"
chk "the netd stand-in refuses what it does not do: no idle timer on the Wi-Fi network, no data saver" \
  "grep -q 'stand-in: netd idletimerAddInterface from uid 1000: refused' $O/broker.log && grep -q '^Restrict background status: disabled' $O/datasaver.txt"
touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
grep -o 'stand-in: [^ ]* [^ ]*' $O/broker.log | sort -u > $O/standins.txt
kill -KILL -- -$BW 2>/dev/null; kill $NM 2>/dev/null; wait $NM 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done   # up to 10 s: under load a killed process takes a while to end (A1-1)
chk "every process ended with the broker" "! pgrep -s $BW > /dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H $H.outside
cat $O/summary.txt; exit $ok

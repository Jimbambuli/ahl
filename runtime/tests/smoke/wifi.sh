#!/bin/bash
# Smoke test "wifi": the desktop's Wi-Fi in WifiService beyond what sysnet checks (its state, connection, scans), on the
# device world (world.sh), headless, with a fake NetworkManager on a bus of the test's own (nmfake.py "both": ethernet and
# a Wi-Fi network "ahl-test" beside it, a saved connection for each), never the machine's:
#  - saved networks: NetworkManager's saved Wi-Fi connections are WifiService's saved networks (packages-modules-Wifi-0001
#    updateExternalSavedNetworks, ahl.HostWifi): `cmd netpolicy list wifi-networks` (NetworkPolicyManagerService reads them
#    as JobScheduler's CTS does), an app of target 28 with the location permission sees them (getConfiguredNetworks, as
#    before Q); an app of target Q and later sees none (part net2);
#  - an app of target 28 switches Wi-Fi off: refused (the user restrictions of a managed device), the state stays enabled;
#  - a request for a local network by its SSID (WifiNetworkSpecifier, an IoT device's setup): unavailable at once (AOSP's
#    WifiNetworkFactory without a primary ClientModeManager: Android does not connect the desktop's Wi-Fi elsewhere);
#  - the module's switch config_wifiExternallyManaged off (a static overlay of its resources in /product/overlay, as a
#    product would set it, tests/apps/wifioff) at a second start of the same world: the broker clears the user restrictions
#    it set while the switch was on, WifiService runs without the desktop's Wi-Fi.
# First a desktop without a Wi-Fi device (nmfake.py "ethernet+nowifi": no wlan0, its saved connection kept), a device whose
# Wi-Fi is off (android.hardware.wifi on every desktop: a named deviation of AHL 8.3 §8, F-R24): WifiManager there, disabled,
# no connection, no scan results, no scan, no saved networks; switching it on is refused and it stays off, by an app (target
# Q+ and 28), by the shell as Settings' switch would (`cmd wifi set-wifi-enabled enabled`, NETWORK_SETTINGS) and by the Wi-Fi
# panel (Settings.Panel.ACTION_WIFI: Settings shows it); no crash and no loop of the state.
# Settings' Wi-Fi page and data usage page (their Wi-Fi data usage from NetworkStatsManager: a session of the netstats
# stand-in, nothing recorded) open without a crash: without a Wi-Fi device, with one connected, wired with one beside it.
# usage: wifi.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $0)/world.sh; world_init "$1" "$2"
WORLD_MAX_S=200 P=io.github.jimbambuli.ahl.systest P28=io.github.jimbambuli.ahl.systest28
python3 -I $B/nmfake.py $O/nm.ctl host > $O/nmfake.log 2>&1 & NM=$!
for i in $(seq 50); do grep -q '^bus ' $O/nmfake.log && break; sleep 0.1; done
export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^bus //p' $O/nmfake.log)
app() { sed -n 's/.* System\.\(out\|err\): \(SYS .*\)$/\2/p' $L; applog $P; applog $P28; }
pages() {   # STEP: Settings anew, its Wi-Fi page, then its data usage page, each with the activity resumed after it
  local u='WifiDataUsagePreference: wifiDataUsage=0 ' n; sh activity force-stop com.android.settings; n=$(grep -c "$u" $L)
  sh activity start-activity -W -n 'com.android.settings/.Settings$WifiSettingsActivity' > $O/$1-wifipage.txt 2>&1; sleep 3
  dumpsys activity activities 2>&1 | grep -m1 ResumedActivity >> $O/$1-wifipage.txt
  echo "wifi data usage read $(( $(grep -c "$u" $L) - n ))" >> $O/$1-wifipage.txt   # 0: nothing counted (the netstats stand-in)
  sh activity start-activity -W -a android.settings.DATA_USAGE_SETTINGS > $O/$1-usagepage.txt 2>&1; sleep 3
  dumpsys activity activities 2>&1 | grep -m1 ResumedActivity >> $O/$1-usagepage.txt
}
pageschk() {   # STEP LOGCAT WHAT
  chk "$3: Settings' Wi-Fi page and data usage page open (resumed), the Wi-Fi data usage read (0, nothing counted), no crash" \
    "grep -q '^Status: ok' $O/$1-wifipage.txt && grep -q 'ResumedActivity.*Settings\$WifiSettingsActivity' $O/$1-wifipage.txt && grep -q '^wifi data usage read 1' $O/$1-wifipage.txt && grep -q '^Status: ok' $O/$1-usagepage.txt && grep -q 'ResumedActivity.*Settings\$DataUsageSummaryActivity' $O/$1-usagepage.txt && ! grep -q 'FATAL EXCEPTION' $2"
}
urs() { sed -n '/^    Restrictions:/,/^    Device policy restrictions:/p' $1; }   # the system user's own restrictions (dumpsys user)
# a desktop without a Wi-Fi device: Wi-Fi off
echo ethernet+nowifi > $O/nm.ctl; sleep 1
world_start
install_apks $B/systest.apk $B/systest28.apk
for i in $(seq 300); do grep -q 'broker: wifi: saved networks [0-9]' $O/broker.log && break; sleep 0.1; done
sh package list features > $O/off-features.txt 2>&1
sh netpolicy list wifi-networks > $O/off-netpolicy.txt 2>&1
sh package grant $P android.permission.ACCESS_FINE_LOCATION > $O/off-grant.txt 2>&1
sh package grant $P28 android.permission.ACCESS_FINE_LOCATION >> $O/off-grant.txt 2>&1
sh location set-location-enabled true >> $O/off-grant.txt 2>&1
start off $P/.Main --es io.github.jimbambuli.ahl.steps wifioff
waitfor 'SYS (wifioff enable|wifioff FAILED|wifioff manager false)' 60
start offold $P28/$P.Main --es io.github.jimbambuli.ahl.steps wifiold
waitfor 'SYS (wifiold target|wifiold FAILED|wifiold manager null)' 60
sh wifi status > $O/off-status1.txt 2>&1
sh wifi set-wifi-enabled enabled > $O/off-enable.txt 2>&1; echo "rc $?" >> $O/off-enable.txt
sleep 5; sh wifi status > $O/off-status2.txt 2>&1
sh activity start-activity -W -a android.settings.panel.action.WIFI > $O/off-panel.txt 2>&1
sleep 3; sh wifi status > $O/off-status3.txt 2>&1
pages off
dumpsys user > $O/off-user.txt 2>&1
app > $O/off-app.log
world_stop
cp $O/broker.log $O/broker0.log; cp $L $O/logcat0.txt
A=$O/off-app.log
chk "no Wi-Fi device: android.hardware.wifi all the same (F-R24), the app's WifiManager there" "grep -qx 'feature:android.hardware.wifi' $O/off-features.txt && grep -q 'SYS wifioff manager true feature true' $A"
chk "... Wi-Fi off: state 1 (disabled), isWifiEnabled false; the broker found no device" "grep -q 'SYS wifioff state 1 enabled false' $A && grep -q 'broker: wifi: state 1 connection null' $O/broker0.log && ! grep -q 'broker: wifi: device true' $O/broker0.log"
chk "... no connection, no DHCP info (with the location permission)" "grep -q 'SYS wifi off info .* id -1 supplicant UNINITIALIZED' $A && grep -q 'SYS wifi off dhcp ip 0.0.0.0 ' $A"
chk "... no scan results, no scan" "grep -qx 'SYS wifi off results:' $A && grep -q 'SYS wifi off startScan false' $A && ! grep -q '^scan requested' $O/nmfake.log"
chk "... no saved networks (NetworkManager's saved Wi-Fi connection is no network of this device): WifiService, an app of target 28" \
  "grep -q 'broker: wifi: saved networks 0\$' $O/broker0.log && ! grep -q 'ahl-test' $O/off-netpolicy.txt && grep -q 'SYS wifiold target 28 .* saved\$' $A"
chk "an app (target Q+) switches it on: false, it stays off" "grep -q 'SYS wifioff enable false state 1 enabled false' $A"
chk "an app of target 28 switches it off and on: refused (the user restrictions), it stays off" "grep -q 'SYS wifiold target 28 setWifiEnabled false state 1 enable false state 1 enabled false saved' $A"
chk "Settings' switch (cmd wifi set-wifi-enabled, NETWORK_SETTINGS): Wi-Fi stays off" "grep -q 'Wifi is disabled' $O/off-status2.txt && grep -q 'Wifi is disabled' $O/off-status3.txt"
chk "the Wi-Fi panel (Settings.Panel.ACTION_WIFI): Settings shows it, no crash" "grep -q '^Status: ok' $O/off-panel.txt && ! grep -q 'FATAL EXCEPTION' $O/logcat0.txt"
pageschk off $O/logcat0.txt "no Wi-Fi device"
chk "... the data usage from a session of the netstats stand-in" "grep -q 'stand-in: netstats openSessionForUsageStats .*: a session without traffic' $O/broker0.log"
chk "no loop: the Wi-Fi state changed at most once, the broker reported it once" "[ \$(grep -c 'ExternallyManagedWifi: Wi-Fi state' $O/logcat0.txt) -le 1 ] && [ \$(grep -c 'broker: wifi: state ' $O/broker0.log) = 1 ]"
# a desktop with a Wi-Fi device (wlan0)
echo both > $O/nm.ctl; sleep 1
world_start
install_apks $B/systest.apk $B/systest28.apk
for i in $(seq 300); do grep -q 'broker: wifi: saved networks [0-9]' $O/broker.log && break; sleep 0.1; done
sh netpolicy list wifi-networks > $O/netpolicy.txt 2>&1
sh package grant $P28 android.permission.ACCESS_FINE_LOCATION > $O/grant.txt 2>&1
sh location set-location-enabled true >> $O/grant.txt 2>&1
start old $P28/$P.Main --es io.github.jimbambuli.ahl.steps wifiold
waitfor 'SYS (done|wifiold FAILED)' 60
start spec $P/.Main --es io.github.jimbambuli.ahl.steps wifispec
waitfor 'SYS (wifispec|done)' 60; waitfor 'SYS wifispec (result|request)' 20
dumpsys user > $O/user1.txt 2>&1
pages wifi
echo ethernet > $O/nm.ctl; for i in $(seq 50); do [ "$(grep '^state ' $O/nmfake.log | tail -1)" = 'state ethernet' ] && break; sleep 0.2; done; sleep 2
pages wired
echo both > $O/nm.ctl; for i in $(seq 50); do [ "$(grep '^state ' $O/nmfake.log | tail -1)" = 'state both' ] && break; sleep 0.2; done
app > $O/app.log
WKEEP=1 world_stop
cp $O/broker.log $O/broker1.log; cp $L $O/logcat1.txt
A=$O/app.log
chk "NetworkManager's saved Wi-Fi connection is WifiService's saved network (cmd netpolicy list wifi-networks: its SSID)" "grep -qx 'ahl-test;none' $O/netpolicy.txt && grep -q 'broker: wifi: saved networks 1\$' $O/broker1.log"
chk "an app of target 28 with the location permission sees the saved network (getConfiguredNetworks before Q: SSID, NetworkManager's number)" \
  "grep -q 'SYS wifiold target 28 .* saved \"ahl-test\"/2\$' $A"
chk "an app of target 28 cannot switch Wi-Fi off (setWifiEnabled false: the user restriction), the state stays enabled (3)" "grep -q 'SYS wifiold target 28 setWifiEnabled false state 3 ' $A"
chk "a request for a local network by its SSID (WifiNetworkSpecifier): unavailable at once, as WifiNetworkFactory answers without a Wi-Fi interface of its own (Android connects the desktop's Wi-Fi to no other network)" "grep -q 'SYS wifispec result unavailable after [0-2] s state 3' $A"
pageschk wifi $O/logcat1.txt "a Wi-Fi device, connected"
pageschk wired $O/logcat1.txt "wired, the Wi-Fi device beside it"
chk "while the module takes the desktop's Wi-Fi: the user restrictions DISALLOW_CHANGE_WIFI_STATE, CONFIG_WIFI, ADD_WIFI_CONFIG" \
  "urs $O/user1.txt | grep -q no_change_wifi_state && urs $O/user1.txt | grep -q no_config_wifi && urs $O/user1.txt | grep -q no_add_wifi_config"
# the same world again, the module's switch off (a static overlay of a product)
mkdir -p $O/product; cp -rs $T/device/system/product/. $O/product/ 2>/dev/null || cp -rs $(readlink -f $T/device)/system/product/. $O/product/
mkdir -p $O/product/overlay; cp $B/wifioff.apk $O/product/overlay/AhlTestWifiOff.apk
WH=$H world_start --ro-bind $O/product /app/ahl/device/system/product
sleep 3
dumpsys user > $O/user2.txt 2>&1
sh overlay list com.android.wifi.resources > $O/overlay2.txt 2>&1
WKEEP=0 world_stop
chk "the module's switch off (a product's overlay): WifiService does not take the desktop's Wi-Fi" "grep -q 'io.github.jimbambuli.ahl.wifioff' $O/overlay2.txt && grep -q \"broker: wifi: WifiService does not take the desktop's Wi-Fi\" $O/broker.log"
chk "... and the user restrictions the broker set are gone" "urs $O/user2.txt | grep -q Restrictions && ! urs $O/user2.txt | grep -q 'no_change_wifi_state\|no_config_wifi\|no_add_wifi_config'"
kill $NM; wait $NM 2>/dev/null
world_end

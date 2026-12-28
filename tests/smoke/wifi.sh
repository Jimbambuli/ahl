#!/bin/bash
# Smoke test "wifi": the desktop's Wi-Fi in WifiService beyond sysnet, on the device world headless with a fake NetworkManager (nmfake.py: ethernet + Wi-Fi "ahl-test", saved connections).
# Saved NetworkManager connections are WifiService's saved networks (visible to a target-28 app with location, not to Q+); target-28 switch-off refused; local-network request by SSID unavailable; with config_wifiExternallyManaged off (static overlay, tests/apps/wifioff) the broker clears its user restrictions.
# First a desktop without a Wi-Fi device: Wi-Fi off and switching on refused (app, shell, panel), no crash or state loop; Settings' Wi-Fi and data usage pages open without a crash in all cases.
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
chk "no Wi-Fi device: android.hardware.wifi all the same, the app's WifiManager there" "grep -qx 'feature:android.hardware.wifi' $O/off-features.txt && grep -q 'SYS wifioff manager true feature true' $A"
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
# Android's own switches start no Wi-Fi of its own beside the desktop's: a scan goes to NetworkManager after each (cmd wifi start-scan: "STEP SCANS")
scans() { grep -c '^scan requested' $O/nmfake.log; }
scan() { local n=$(scans); sh wifi start-scan > /dev/null 2>&1; for i in $(seq 30); do [ $(scans) -gt $n ] && break; sleep 0.1; done; echo "$1 $(( $(scans) - n ))" >> $O/scans.txt; }
rm -f $O/scans.txt; scan before
sh wifi set-scan-always-available enabled > $O/switches.txt 2>&1; sleep 2; scan scan-always-on
sh location set-location-enabled false >> $O/switches.txt 2>&1; sleep 1; sh location set-location-enabled true >> $O/switches.txt 2>&1; sleep 2; scan location-off-on
sh connectivity airplane-mode enable >> $O/switches.txt 2>&1; sleep 2; scan airplane-on
sh connectivity airplane-mode disable >> $O/switches.txt 2>&1; sleep 2; scan airplane-off
sh wifi set-wifi-enabled disabled >> $O/switches.txt 2>&1; sleep 1; sh wifi set-wifi-enabled enabled >> $O/switches.txt 2>&1; sleep 2; scan wifi-off-on
sh wifi set-scan-always-available disabled >> $O/switches.txt 2>&1; sleep 2; scan scan-always-off
sh wifi status > $O/switches-status.txt 2>&1
pages wifi
echo ethernet > $O/nm.ctl; for i in $(seq 50); do [ "$(grep '^state ' $O/nmfake.log | tail -1)" = 'state ethernet' ] && break; sleep 0.2; done; sleep 2
pages wired
echo both > $O/nm.ctl; for i in $(seq 50); do [ "$(grep '^state ' $O/nmfake.log | tail -1)" = 'state both' ] && break; sleep 0.2; done
app > $O/app.log
WKEEP=1 world_stop
cp $O/broker.log $O/broker1.log; cp $L $O/logcat1.txt
A=$O/app.log
chk "NetworkManager's saved Wi-Fi connection is WifiService's saved network (cmd netpolicy list wifi-networks: its SSID)" "grep -qx 'ahl-test;none' $O/netpolicy.txt && grep -q 'broker: wifi: saved networks 1\$' $O/broker1.log"
chk "an app of target 28 with the location permission: no saved networks to it either (getConfiguredNetworks: since Android 17 for the system, the device owner and the carrier's app alone)" \
  "grep -q 'SYS wifiold target 28 .* saved\$' $A && grep -aq 'WifiService: getConfiguredNetworks not allowed for uid=' $L"
chk "WifiManager's bands are the device's (NetworkManager's WirelessCapabilities: 2.4 and 5 GHz); none beyond Android's default without a device" \
  "grep -q 'SYS wifiold bands 2.4 true 5 true 6 false 60 false' $A && grep -q 'SYS wifiold bands 2.4 [a-z]* 5 false 6 false 60 false' $O/off-app.log"
chk "an app of target 28 cannot switch Wi-Fi off (setWifiEnabled false: the user restriction), the state stays enabled (3)" "grep -q 'SYS wifiold target 28 setWifiEnabled false state 3 ' $A"
chk "an app's scan goes to the desktop after each of Android's switches: Wi-Fi scanning, location, airplane mode, Wi-Fi ($(tr '\n' ',' < $O/scans.txt))" "[ \$(grep -c ' 1\$' $O/scans.txt) = 7 ] && [ \$(grep -c . $O/scans.txt) = 7 ]"
chk "... no ClientModeManager of Android's own started, Wi-Fi stays on" "! grep -q 'Starting primary ClientModeManager' $O/logcat1.txt && grep -q 'Wifi is enabled' $O/switches-status.txt"
chk "a request for a local network by its SSID (WifiNetworkSpecifier): unavailable at once, as WifiNetworkFactory answers without a Wi-Fi interface of its own (Android connects the desktop's Wi-Fi to no other network)" "grep -q 'SYS wifispec result unavailable after [0-2] s state 3' $A"
pageschk wifi $O/logcat1.txt "a Wi-Fi device, connected"
pageschk wired $O/logcat1.txt "wired, the Wi-Fi device beside it"
chk "while the module takes the desktop's Wi-Fi: the user restrictions DISALLOW_CHANGE_WIFI_STATE, CONFIG_WIFI, ADD_WIFI_CONFIG" \
  "urs $O/user1.txt | grep -q no_change_wifi_state && urs $O/user1.txt | grep -q no_config_wifi && urs $O/user1.txt | grep -q no_add_wifi_config"
# the same world again, the module's switch off (a static overlay)
mkdir -p $O/product; cp -rL --reflink=auto $T/device/system/product/. $O/product/   # (no links: PackageManager reads no APK through one, and without the product's packages the services do not get ready)
mkdir -p $O/product/overlay; cp $B/wifioff.apk $O/product/overlay/AhlTestWifiOff.apk
WH=$H world_start --ro-bind $O/product /app/ahl/device/system/product
sleep 3
dumpsys user > $O/user2.txt 2>&1
sh overlay list com.android.wifi.resources > $O/overlay2.txt 2>&1
WKEEP=0 world_stop
chk "the module's switch off (a product's overlay): WifiService does not take the desktop's Wi-Fi" "grep -q 'io.github.jimbambuli.ahl.wifioff' $O/overlay2.txt && grep -q \"broker: wifi: WifiService does not take the desktop's Wi-Fi\" $O/broker.log"
chk "... and the user restrictions the broker set are gone" "urs $O/user2.txt | grep -q Restrictions && ! urs $O/user2.txt | grep -q 'no_change_wifi_state\|no_config_wifi\|no_add_wifi_config'"
kill $NM; wait $NM 2>/dev/null; rm -rf $O/product
world_end

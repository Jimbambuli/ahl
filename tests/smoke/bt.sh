#!/bin/bash
# Smoke test "bt": Bluetooth in the device world (AHL 8.3 §8, named exception Bluetooth), on the driver world.sh in a desktop
# session of the test's own. The desktop's BlueZ is a fake one (btfake.py) on a bus of the test's own as the world's system
# bus; never the machine's system bus, never its adapter.
#  - BluetoothManagerService (unchanged, service-bluetooth of the APEX com.android.bt) binds AHL's stack app in the place of
#    AOSP's Bluetooth app (aosp/vendor/ahl/bluetooth), which reaches BlueZ through the service ahl.bluetooth and the
#    Bluetooth helper (aosp/vendor/ahl/hal/bluetooth, native/bluetooth.c);
#  - world a, the adapter on at the start: the apps bttest (io.github.jimbambuli.ahl.bt: target SDK 36, BLUETOOTH_SCAN with
#    neverForLocation), .bt2 (without neverForLocation) and .bt3 (target SDK 30, the permissions of before Android 12), public
#    SDK only: the features and the adapter, its state, name and bonded devices; discovery with its broadcasts; LE scans with a
#    filter, with a PendingIntent, the beacons an app without location does not get; what the desktop changes as broadcasts;
#    without the permissions; without location; no way to the system bus or the helper for an app or the shell, no
#    Bluetooth socket; an app that ends in the middle of its scan; the adapter switched off and on by the desktop, bluetoothd
#    gone and back, Android's own off and on (the desktop's adapter stays on);
#  - world b, no BlueZ at the start: no feature, no service, no adapter for an app;
#  - world c, the adapter off at the start: Android's Bluetooth is off; it follows the desktop's switch; an app of a target
#    SDK before 33 may switch it on, as on a device (decision of 15.12.2026), and the user's answer to ACTION_REQUEST_ENABLE
#    does; nothing ever switches the desktop's adapter off.
# usage: bt.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
export WORLD_MAX_S=280
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.bt; P2=$P"2"; P3=$P"3"; N=android.permission
HCI=/org/bluez/hci0; AD=org.bluez.Adapter1; DEV=org.bluez.Device1; LE=$HCI/dev_C0_00_00_00_00_01; CL=$HCI/dev_00_00_00_00_00_02
rm -rf $O/steps.txt $O/fake*.log $O/[abc]-*.txt $O/[abc]-log
fake() {   # LOG: the fake BlueZ on the bus OUTDIR/sysbus; its commands through c
  rm -f $O/ctl $O/sysbus; mkfifo $O/ctl; FL=$O/$1
  python3 -I $B/btfake.py $O/sysbus < $O/ctl > $FL 2>&1 & FP=$!
  exec 7> $O/ctl
  for i in $(seq 100); do grep -q '^bus ' $FL && break; sleep 0.1; done
}
c() { echo "$*" >&7; sleep 0.3; }   # a command of the fake
fake_end() { kill $FP 2>/dev/null; exec 7>&-; wait $FP 2>/dev/null; }
bt() { applog $1 | grep -a 'BT ' | sed 's/.*\(BT .*\)/\1/'; }   # PACKAGE: its lines
mark() { MP=$1; N0=$(bt $1 | wc -l); }                          # PACKAGE: from here
remark() { MP=$1; N0=$2; }                                      # PACKAGE LINES: from an earlier mark of it (N0 then)
since() { bt $MP | tail -n +$((N0 + 1)); }
step() {   # NAME REGEX [S]: a line of the marked app since the mark comes within S seconds (default 10); the result in OUTDIR/steps.txt
  for i in $(seq $(( ${3:-10} * 10 ))); do since | grep -qE "$2" && { echo "$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done
  echo "$1 missing" >> $O/steps.txt; return 1
}
none() { sleep ${3:-2}; if since | grep -qE "$2"; then echo "$1 came" >> $O/steps.txt; else echo "$1 ok" >> $O/steps.txt; fi; }   # NAME REGEX [S]: no such line
stepped() { grep -qx "$1 ok" $O/steps.txt; }
run() {   # NAME PACKAGE COMMANDS [S] [INTENT-ARGS]: the app runs the commands (a new activity of it); until the last one is done
  local n=$1 p=$2 cmds=$3 s=${4:-20}; shift 3; shift 2> /dev/null
  mark $p; start $n $p/$P.Main --es url "$cmds" "$@"; step $n "BT done ${cmds##*,}\$" $s
}
fakecalls() { grep -cE "^[0-9]+ $1" $FL; }   # REGEX: calls of BlueZ's clients so far

# ---- world a: the adapter there and on
fake fake-a.log
world_start --setenv DBUS_SYSTEM_BUS_ADDRESS unix:path=$O/sysbus
INSTALL_ARGS=-g install_apks $B/bt.apk $B/bt2.apk $B/bt3.apk
run a-state $P state 30; since > $O/a-state.txt
dumpsys bluetooth_manager > $O/a-dumpsys-manager.txt 2>&1; dumpsys ahl.bluetooth > $O/a-dumpsys-helper.txt 2>&1
sh package list features > $O/a-features.txt 2>&1
# discovery: its broadcasts, the devices in range, its end by itself
run a-recv $P recv; mark $P; run a-disc $P disc
step disc-started 'recv DISCOVERY_STARTED'; step disc-le 'recv FOUND C0:00:00:00:00:01 name Puls rssi -6[01]'; step disc-classic 'recv FOUND 00:00:00:00:00:02 name Kopfhörer rssi -7[01] class 240404'
step disc-finished 'recv DISCOVERY_FINISHED' 20; since > $O/a-disc.txt
# what the desktop changes, as broadcasts
mark $P; c set $HCI $AD Alias "'Neu'"; step name-changed 'recv LOCAL_NAME_CHANGED'
c link $CL true; step acl-connected 'recv ACL_CONNECTED 00:00:00:00:00:02'
c link $CL false; step acl-disconnected 'recv ACL_DISCONNECTED 00:00:00:00:00:02'
c set $LE $DEV Bonded false; c set $LE $DEV Paired false; step unbonded 'recv BOND_STATE_CHANGED C0:00:00:00:00:01 12 10'
c set $LE $DEV Paired true; c set $LE $DEV Bonded true; step bonded 'recv BOND_STATE_CHANGED C0:00:00:00:00:01 10 12'
since > $O/a-broadcasts.txt
# LE scans: a filter (the heart rate service), neverForLocation (no beacons), a PendingIntent
run a-scan $P scan,3000,scanstop; since > $O/a-scan.txt
run a-scan2 $P2 scan,3000,scanstop; since > $O/a-scan2.txt
run a-scanpi $P scanpi,3000,pistop; since > $O/a-scanpi.txt
s0=$(fakecalls StopDiscovery); sleep 1; c state; grep '^state ' $FL | tail -1 > $O/a-state-after-scans.txt
# an app of a target SDK before 31, with the permissions of then
run a-legacy $P3 state 30; since > $O/a-legacy.txt
# no way around the Bluetooth API: the system bus, the helper's service, a Bluetooth socket
run a-reach $P reach 20 --es paths "$O/sysbus:/run/dbus/system_bus_socket:/var/run/dbus/system_bus_socket"; since > $O/a-reach.txt
# without location (and without neverForLocation): no results
sh package revoke $P2 $N.ACCESS_FINE_LOCATION >> $O/drive.txt 2>&1; sh package revoke $P2 $N.ACCESS_COARSE_LOCATION >> $O/drive.txt 2>&1
run a-nolocation $P2 recv,disc,scan,3000,scanstop; since > $O/a-nolocation.txt
sh package grant $P2 $N.ACCESS_FINE_LOCATION >> $O/drive.txt 2>&1; sh package grant $P2 $N.ACCESS_COARSE_LOCATION >> $O/drive.txt 2>&1
# without the Bluetooth permissions: SecurityException
for p in BLUETOOTH_SCAN BLUETOOTH_CONNECT BLUETOOTH_ADVERTISE; do sh package revoke $P $N.$p >> $O/drive.txt 2>&1; done
run a-perm $P perm; since > $O/a-perm.txt
for p in BLUETOOTH_SCAN BLUETOOTH_CONNECT BLUETOOTH_ADVERTISE; do sh package grant $P $N.$p >> $O/drive.txt 2>&1; done
# an app ends in the middle of its scan: its discovery at BlueZ ends, another client's goes on
python3 -I -c 'import sys
from gi.repository import Gio
c = Gio.DBusConnection.new_for_address_sync("unix:path=" + sys.argv[1], Gio.DBusConnectionFlags.AUTHENTICATION_CLIENT | Gio.DBusConnectionFlags.MESSAGE_BUS_CONNECTION, None, None)
c.call_sync("org.bluez", "/org/bluez/hci0", "org.bluez.Adapter1", "StartDiscovery", None, None, 0, -1, None)
print("discovering", flush=True); sys.stdin.read()' $O/sysbus < <(sleep 30) > $O/other-client.txt 2>&1 & OC=$!
for i in $(seq 50); do grep -q discovering $O/other-client.txt && break; sleep 0.1; done
c state; grep '^state ' $FL | tail -1 > $O/a-other-before.txt
s1=$(fakecalls StopDiscovery); mark $P; start a-kill $P/$P.Main --es url scan,1500,kill; step kill-scanning 'BT scan C0:00:00:00:00:01' 15
for i in $(seq 100); do [ $(fakecalls StopDiscovery) -gt $s1 ] && break; sleep 0.1; done
s2=$(fakecalls StopDiscovery); c state; grep '^state ' $FL | tail -1 > $O/a-other-after.txt
kill $OC 2> /dev/null; wait $OC 2> /dev/null
# the desktop switches the adapter off and on; bluetoothd goes and comes back
run a-recv2 $P2 recv; mark $P2
c set $HCI $AD Powered false; step desktop-off 'recv STATE_CHANGED 13 10' 20; run a-off $P2 state 30; since > $O/a-off.txt
mark $P2; c set $HCI $AD Powered true; step desktop-on 'recv STATE_CHANGED 11 12' 20
mark $P2; c die; step bluez-gone 'recv STATE_CHANGED 13 10' 20
mark $P2; c back; step bluez-back 'recv STATE_CHANGED 11 12' 20; run a-back $P2 state 30; since > $O/a-back.txt
# Android's own off and on (the shell's cmd bluetooth_manager): the world's session ends, the desktop's adapter stays as it is
mark $P2; sh bluetooth_manager disable > $O/a-disable.txt 2>&1; step android-off 'recv STATE_CHANGED 13 10' 20
mark $P2; sh bluetooth_manager enable > $O/a-enable.txt 2>&1; step android-on 'recv STATE_CHANGED 11 12' 20
world_stop
cp $O/logcat.txt $O/a-logcat.txt; cp $O/broker.log $O/a-broker.log; mv $O/log $O/a-log
fake_end

# ---- world b: no BlueZ (no system bus at all)
world_start
INSTALL_ARGS=-g install_apks $B/bt.apk
run b-state $P state 30; since > $O/b-state.txt
dumpsys bluetooth_manager > $O/b-dumpsys-manager.txt 2>&1
world_stop
cp $O/broker.log $O/b-broker.log; mv $O/log $O/b-log

# ---- world c: the adapter off at the start
fake fake-c.log
c set $HCI $AD Powered false
world_start --setenv DBUS_SYSTEM_BUS_ADDRESS unix:path=$O/sysbus
INSTALL_ARGS=-g install_apks $B/bt.apk $B/bt3.apk
run c-state $P recv,state 30; since > $O/c-state.txt
sh settings get global bluetooth_on > $O/c-setting.txt 2>&1
mark $P; c set $HCI $AD Powered true; step c-desktop-on 'recv STATE_CHANGED 11 12' 20
mark $P; c set $HCI $AD Powered false; step c-desktop-off 'recv STATE_CHANGED 13 10' 20
# an app of a target SDK before 33 switches Bluetooth on, as on a device: the desktop's adapter goes on
mark $P; n0=$N0; run c-legacy $P3 legacyon; since > $O/c-legacy.txt
remark $P $n0; step c-legacy-on 'recv STATE_CHANGED 11 12' 20
grep -c "^Set $HCI Powered True" $FL > $O/c-legacy-set.txt; grep -c 'Powered' $FL > $O/c-legacy-sets.txt
mark $P; c set $HCI $AD Powered false; step c-desktop-off2 'recv STATE_CHANGED 13 10' 20
# ACTION_REQUEST_ENABLE: the Settings app asks the user; the answer "Allow" switches it on
# (the other app's window, which may lie over the dialog, goes first: the tap is the display's)
run c-finish $P3 finish; sleep 1
mark $P; start c-enable $P/$P.Main --es url enable; sleep 2; dumpsys activity activities 2> /dev/null | grep -m3 -E 'ResumedActivity|topResumedActivity' > $O/c-enable-activity.txt
tap id/button1 >> $O/drive.txt 2>&1; step c-enable-result 'BT result 1 -1' 20; step c-enable-on 'recv STATE_CHANGED 11 12' 20
world_stop
cp $O/logcat.txt $O/c-logcat.txt; cp $O/broker.log $O/c-broker.log; mv $O/log $O/c-log
fake_end

A=$O/a-state.txt
chk "BluetoothManagerService (unchanged) runs with the feature and binds AHL's stack app, which holds the role SYSTEM_BLUETOOTH_STACK; AOSP's Bluetooth app is not in the world" "grep -q 'feature:android.hardware.bluetooth\$' $O/a-features.txt && grep -q 'feature:android.hardware.bluetooth_le\$' $O/a-features.txt && grep -q 'Bluetooth Status' $O/a-dumpsys-manager.txt && grep -aq 'AhlBluetooth: state BLE_TURNING_ON -> BLE_ON' $O/a-logcat.txt && ! grep -aq 'Registering com.android.bluetooth as' $O/a-logcat.txt"
chk "the stack reaches BlueZ through the service ahl.bluetooth, started through the Bluetooth helper" "grep -q 'hals: started ahl_bluetooth ' $O/a-broker.log && grep -aq 'ahl_bluetooth: adapter /org/bluez/hci0' $O/a-log/ahl_bluetooth.log"
chk "an app has the adapter: on, the desktop's name, its bonded device (LE, bonded)" "grep -q 'BT features true true adapter true' $A && grep -q 'BT state 12 enabled true' $A && grep -q 'BT try name = Rechner' $A && grep -qE 'BT try bonded = \[C0:00:00:00:00:01 Puls type 2 .* bond 12 uuids 1\]' $A"
chk "... its address, as BluetoothManagerService hands it to an app (the fixed one, without LOCAL_MAC_ADDRESS), and its scan mode" "grep -q 'BT try address = 02:00:00:00:00:00' $A && grep -q 'BT try scanmode = 21' $A"
chk "... no profile proxies (audio is the desktop's), a profile's state is disconnected" "grep -q 'BT try proxy 2 = true' $A && grep -q 'BT try profile 2 = NullPointerException' $A && grep -q 'BT try profilestate = 0' $A"
chk "discovery: ACTION_DISCOVERY_STARTED, ACTION_FOUND for the LE and the BR/EDR device in range (name, RSSI, class), ACTION_DISCOVERY_FINISHED by itself" "stepped disc-started && stepped disc-le && stepped disc-classic && stepped disc-finished"
chk "... BlueZ discovered on both transports for it, and stopped" "grep -q \"SetDiscoveryFilter  {'Transport': 'auto', 'DuplicateData': False}\" $O/fake-a.log && [ $(grep -c ' StopDiscovery' $O/fake-a.log) -ge 1 ]"
chk "what the desktop changes arrives as broadcasts: the adapter's name, a device connected and disconnected, unpaired and paired" "stepped name-changed && stepped acl-connected && stepped acl-disconnected && stepped unbonded && stepped bonded"
chk "an LE scan with a filter: the device with the service, its scan record put together again (name, service UUID, manufacturer and service data); not the device without the service" "grep -qE 'BT scan C0:00:00:00:00:01 rssi -6[01] name Puls uuids \[0000180d-0000-1000-8000-00805f9b34fb\] manufacturer \[1, 2, 3\] data \[9\] type 1 legacy true' $O/a-scan.txt && ! grep -q 'BT scan C0:00:00:00:00:03' $O/a-scan.txt"
chk "... BlueZ discovered LE with every advertisement for it" "grep -q \"SetDiscoveryFilter  {'Transport': 'le', 'DuplicateData': True}\" $O/fake-a.log"
chk "an app with neverForLocation does not get the beacon (AOSP's location denylist: iBeacon); an app with location does" "! grep -q 'BT scan C0:00:00:00:00:04' $O/a-scan.txt && grep -q 'BT scan C0:00:00:00:00:04' $O/a-scan2.txt && grep -q 'BT scan C0:00:00:00:00:01' $O/a-scan2.txt"
chk "a scan with a PendingIntent delivers to the app's receiver" "grep -q 'BT scanpi 0' $O/a-scanpi.txt && grep -qE 'BT pending scan pid [0-9]+ C0:00:00:00:00:0[14]' $O/a-scanpi.txt"
chk "when the scans are over the world discovers no more at BlueZ" "grep -q '^state discovery 0 ' $O/a-state-after-scans.txt"
chk "an app of a target SDK before 31 with the permissions of then has the adapter, its name and bonded devices" "grep -q 'BT state 12 enabled true' $O/a-legacy.txt && grep -q 'BT try name = Neu' $O/a-legacy.txt && grep -q 'BT try bonded = \[C0:00:00:00:00:01 ' $O/a-legacy.txt"
chk "an app reaches no system bus (no socket of it in its sandbox) and not the helper's service; neither does the shell" "[ $(grep -c 'BT reach /.* false' $O/a-reach.txt) = 3 ] && ! grep -q 'BT reach /.* true' $O/a-reach.txt && grep -q 'BT try reach service = null' $O/a-reach.txt && grep -q \"Can't find service: ahl.bluetooth\" $O/a-dumpsys-helper.txt"
chk "an app opens no Bluetooth socket (AF_BLUETOOTH)" "[ $(grep -cE 'BT try socket [03] = ErrnoException' $O/a-perm.txt) = 2 ]"
chk "without location and without neverForLocation: discovery is refused, the scan has no results" "grep -q 'BT startDiscovery false' $O/a-nolocation.txt && ! grep -q 'BT scan C0' $O/a-nolocation.txt && ! grep -q 'recv FOUND' $O/a-nolocation.txt"
chk "without the Bluetooth permissions: SecurityException for the name, the bonded devices, discovery and a scan" "grep -q 'BT try getName = SecurityException' $O/a-perm.txt && grep -q 'BT try bonded = SecurityException' $O/a-perm.txt && grep -q 'BT try startDiscovery = SecurityException' $O/a-perm.txt && grep -q 'BT try scan = SecurityException' $O/a-perm.txt"
chk "an app ends in the middle of its scan: the world's discovery at BlueZ ends, another client's goes on" "stepped kill-scanning && grep -q '^state discovery 1 ' $O/a-other-before.txt && [ $s2 -gt $s1 ] && grep -q '^state discovery 1 ' $O/a-other-after.txt"
chk "the desktop switches the adapter off: Android's Bluetooth goes off (STATE_OFF, broadcast); on: on again" "stepped desktop-off && grep -q 'BT state 10 enabled false' $O/a-off.txt && stepped desktop-on"
chk "bluetoothd ends and comes back: off, then on with name and devices again; no crash of the stack, the system or the helper" "stepped bluez-gone && stepped bluez-back && grep -q 'BT state 12 enabled true' $O/a-back.txt && grep -q 'BT try bonded = \[C0:00:00:00:00:01 ' $O/a-back.txt && ! grep -aqE 'FATAL EXCEPTION|hals: ahl_bluetooth exited' $O/a-logcat.txt $O/a-broker.log"
chk "Android's own off and on: the world's session ends and begins; the desktop's adapter is never switched off" "stepped android-off && stepped android-on && ! grep -qE '^Set $HCI Powered (False|false)' $O/fake-a.log $O/fake-c.log"
chk "no BlueZ at the start: neither feature nor service, no adapter for an app, no helper started" "grep -q 'BT features false false adapter false' $O/b-state.txt && grep -q \"Can't find service: bluetooth_manager\" $O/b-dumpsys-manager.txt && grep -q 'broker: no Bluetooth service' $O/b-broker.log && ! grep -q 'hals: started ahl_bluetooth' $O/b-broker.log"
chk "the adapter off at the start: the feature and the adapter are there, Android's Bluetooth is off (the setting follows the desktop)" "grep -q 'BT features true true adapter true' $O/c-state.txt && grep -q 'BT state 10 enabled false' $O/c-state.txt && grep -qx 0 $O/c-setting.txt"
chk "... the desktop switches it on: Android's Bluetooth goes on; off: off" "stepped c-desktop-on && stepped c-desktop-off"
chk "an app of a target SDK before 33 switches Bluetooth on as on a device: the desktop's adapter goes on (decision of 15.12.2026)" "grep -q 'BT legacy enable true' $O/c-legacy.txt && stepped c-legacy-on && [ \"\$(cat $O/c-legacy-set.txt)\" -ge 1 ] && [ \"\$(cat $O/c-legacy-sets.txt)\" = \"\$(cat $O/c-legacy-set.txt)\" ]"
chk "ACTION_REQUEST_ENABLE: the Settings app's dialog, and the user's answer switches the desktop's adapter and Android's Bluetooth on" "grep -q 'com.android.settings' $O/c-enable-activity.txt && stepped c-enable-result && stepped c-enable-on && [ \"\$(grep -c '^Set $HCI Powered True' $O/fake-c.log)\" -ge 2 ]"
world_end

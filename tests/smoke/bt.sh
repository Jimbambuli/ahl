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
#    gone and back, Android's own off and on (the desktop's adapter stays on); pairing by BlueZ with the desktop's agent,
#    refused and accepted, nothing of it answered by an app, a pairing of the world removed and one of the desktop not; a
#    GATT client (services, MTU, reads, writes, notifications, an attribute's error, a restricted service), on the world's
#    own link and on one the desktop had (which stays when the app goes), two apps on one device, a device that never appears;
#    RFCOMM by a service's UUID through BlueZ's profiles, as a client and as a server (data both ways, an end that closes
#    closes the other; no L2CAP, no channel by its number); advertising (BlueZ's advertisement of an app's data, a set with
#    a duration and new data, none without the adapter's role peripheral); a GATT server (a central's reads and writes
#    answered by the app, its subscription and a notification; the server's own connection to a device and its end); an app
#    that ends leaves nothing of these at BlueZ; the profiles A2DP and Headset with nobody connected (a headset: part btaudio);
#  - world b, no BlueZ at the start: the features and the service all the same (a named deviation as Wi-Fi's, round R27),
#    the adapter off; an app of a target SDK before 33 and the shell switch it on: refused (the user restriction
#    DISALLOW_BLUETOOTH), no state change, the stack never bound, no helper started; the same with bluetoothd there but no
#    adapter (world b2);
#  - world a also: a GATT client with autoConnect, whose link the device drops, is connected again by the stack;
#  - world c, the adapter off at the start: Android's Bluetooth is off; it follows the desktop's switch; an app of a target
#    SDK before 33 may switch it on, as on a device (decision of 15.12.2026), and the user's answer to ACTION_REQUEST_ENABLE
#    does; nothing ever switches the desktop's adapter off. A companion device: CompanionDeviceManagerService and the
#    dialog of an association request, which searches with the world's Bluetooth; the user leaves it, picks a device of its
#    list, allows the single device it asks for: the associations are the app's. The stack's helper service serves the
#    Bluetooth uid alone: an app of another uid that is handed its binder (by .bt4, an app of the Bluetooth uid) is refused.
#    A device's metadata (BluetoothDevice.setMetadata), kept by the stack app over Android's Bluetooth off and on.
# usage: bt.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
export WORLD_MAX_S=600
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.bt; P2=$P"2"; P3=$P"3"; N=android.permission
HCI=/org/bluez/hci0; AD=org.bluez.Adapter1; DEV=org.bluez.Device1; LE=$HCI/dev_C0_00_00_00_00_01; CL=$HCI/dev_00_00_00_00_00_02
rm -rf $O/steps.txt $O/fake*.log $O/[abc]-*.txt $O/[abc]-log
fake() {   # LOG [noadapter]: the fake BlueZ on the bus OUTDIR/sysbus; its commands through c
  rm -f $O/ctl $O/sysbus; mkfifo $O/ctl; FL=$O/$1
  python3 -I $B/btfake.py $O/sysbus $2 < $O/ctl > $FL 2>&1 & FP=$!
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
step disc-started 'recv DISCOVERY_STARTED'; step disc-le 'recv FOUND C0:00:00:00:00:01 name Pulse rssi -6[01]'; step disc-classic 'recv FOUND 00:00:00:00:00:02 name Kopfhörer rssi -7[01] class 240404'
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
# the scan timeout (AOSP's DeviceConfig bluetooth scan_timeout_millis, shortened to 3 s): a scan without a filter becomes
# opportunistic and BlueZ's discovery for it ends while it is still registered; a scan with a filter goes on
# (set by .bt4: the shell may not write the flag)
INSTALL_ARGS=-g install_apks $B/bt4.apk; run a-timeout-set ${P}4 timeout3000; since > $O/a-timeout-set.txt
mark $P; start a-timeout $P/$P.Main --es url scanall,6000,scanstop; step timeout-started 'BT scan started without a filter'
sleep 1.5; c state; grep '^state ' $FL | tail -1 > $O/a-timeout-before.txt
sleep 3; c state; grep '^state ' $FL | tail -1 > $O/a-timeout-after.txt; step timeout-done 'BT done scanstop' 10
mark $P; start a-timeout2 $P/$P.Main --es url scan,6000,scanstop; step timeout2-started 'BT scan started$'
sleep 4.5; c state; grep '^state ' $FL | tail -1 > $O/a-timeout2-after.txt; step timeout2-done 'BT done scanstop' 10
run a-timeout-del ${P}4 timeoutdel,finish
# an app of a target SDK before 31, with the permissions of then
run a-legacy $P3 state 30; since > $O/a-legacy.txt
# pairing: BlueZ pairs and the desktop's agent asks (the fake: "agent asks"); refused once, then accepted; nothing an app
# answers is taken. An app removes the world's own pairing; not the desktop's (the LE device's), nor one the world made and
# the desktop then removed and made anew
BONDS=$H/broker/misc/ahl_bluetooth/bonds
mark $P; c reject; run a-bond-refused $P bond; step bond-bonding 'recv BOND_STATE_CHANGED 00:00:00:00:00:02 10 11$'; step bond-refused 'recv BOND_STATE_CHANGED 00:00:00:00:00:02 11 10 2$'
mark $P; n0=$N0; run a-bond $P bond,pin; since > $O/a-bond.txt; remark $P $n0; step bond-bonded 'recv BOND_STATE_CHANGED 00:00:00:00:00:02 11 12$'; cp $BONDS $O/a-bonds-own.txt 2> /dev/null
mark $P; run a-bond-gone $P bondgone; step bond-gone 'recv BOND_STATE_CHANGED 00:00:00:00:00:99 11 10 4$'; since > $O/a-bond-gone.txt
r0=$(grep -c ' RemoveDevice' $FL); run a-unbond-desktop $P3 unbondle; since > $O/a-unbond-desktop.txt; r1=$(grep -c ' RemoveDevice' $FL)
mark $P; n0=$N0; run a-unbond $P3 unbond; since > $O/a-unbond.txt; remark $P $n0; step unbonded-own 'recv BOND_STATE_CHANGED 00:00:00:00:00:02 12 10 9$'; r2=$(grep -c ' RemoveDevice' $FL); cp $BONDS $O/a-bonds-removed.txt 2> /dev/null
mark $P; n0=$N0; run a-bond-again $P bond; remark $P $n0; step bond-again 'recv BOND_STATE_CHANGED 00:00:00:00:00:02 11 12$'
mark $P; c set $CL $DEV Bonded false; c set $CL $DEV Paired false; step desktop-unpaired 'recv BOND_STATE_CHANGED 00:00:00:00:00:02 12 10 9$'
mark $P; c set $CL $DEV Paired true; c set $CL $DEV Bonded true; step desktop-paired 'recv BOND_STATE_CHANGED 00:00:00:00:00:02 10 12$'
run a-unbond-foreign $P3 unbond; since > $O/a-unbond-foreign.txt; r3=$(grep -c ' RemoveDevice' $FL); cp $BONDS $O/a-bonds-foreign.txt 2> /dev/null
c set $CL $DEV Bonded false; c set $CL $DEV Paired false
# GATT. Meanwhile an app waits for a device that never appears (a direct connection: given up after 30 s)
mark $P3; g0=$N0; start a-gone $P3/$P.Main --es url gattgone
# the world's own link: BlueZ connects for the app and disconnects with it
k0=$(grep -c ' Connect /' $FL); run a-gatt $P gatt 60; since > $O/a-gatt.txt; sleep 0.5; c state; grep '^state ' $FL | tail -1 > $O/a-gatt-after.txt; k1=$(grep -c ' Connect /' $FL)
# a link the desktop has: an app uses it, subscribes, and ends; the device stays connected, the subscription ends
c link $LE true; sleep 0.5; d0=$(grep -c ' Disconnect /' $FL)
run a-desk $P2 gattkeep 30; since > $O/a-desk.txt; mark $P2; step desk-notify 'BT notify count' 10; c state; grep '^state ' $FL | tail -1 > $O/a-desk-used.txt
n0=$(grep -c ' StopNotify' $FL); start a-desk-kill $P2/$P.Main --es url kill
for i in $(seq 100); do [ $(grep -c ' StopNotify' $FL) -gt $n0 ] && break; sleep 0.1; done
sleep 0.5; c state; grep '^state ' $FL | tail -1 > $O/a-desk-after.txt; d1=$(grep -c ' Disconnect /' $FL); k2=$(grep -c ' Connect /' $FL)
c link $LE false; sleep 0.5
# two apps on one device: one link of the world, one subscription; one app ends, the other keeps both; it ends, both end
run a-two1 $P gattkeep 30; run a-two2 $P2 gattkeep 30; c state; grep '^state ' $FL | tail -1 > $O/a-two-both.txt; k3=$(grep -c ' Connect /' $FL)
start a-two-kill1 $P/$P.Main --es url kill; sleep 2; mark $P2; step two-still 'BT notify count' 10; since > $O/a-two-other.txt; c state; grep '^state ' $FL | tail -1 > $O/a-two-one.txt
d2=$(grep -c ' Disconnect /' $FL); start a-two-kill2 $P2/$P.Main --es url kill
for i in $(seq 100); do [ $(grep -c ' Disconnect /' $FL) -gt $d2 ] && break; sleep 0.1; done
sleep 0.5; c state; grep '^state ' $FL | tail -1 > $O/a-two-none.txt
remark $P3 $g0; step gone 'BT gatt gone 147 0' 45; since > $O/a-gone.txt; sleep 1; c state; grep '^state ' $FL | tail -1 > $O/a-gone-after.txt
# RFCOMM by a service's UUID: BlueZ connects and hands the socket over (the fake's peer answers in capitals and closes at "bye");
# the app closes first; a service the device has not; what BlueZ has no socket for
OWN=12345678-0000-4000-8000-000000000001
run a-spp $P spp 30; since > $O/a-spp.txt; sleep 0.5; c state; grep '^state ' $FL | tail -1 > $O/a-spp-after.txt
pc0=$(grep -c '^peer closed' $FL); run a-sppclose $P sppclose 30; since > $O/a-sppclose.txt
for i in $(seq 50); do [ $(grep -c '^peer closed' $FL) -gt $pc0 ] && break; sleep 0.1; done; pc1=$(grep -c '^peer closed' $FL)
run a-sppfail $P sppfail 30; since > $O/a-sppfail.txt
run a-nosock $P nosock 30; since > $O/a-nosock.txt; sleep 0.5; c state; grep '^state ' $FL | tail -1 > $O/a-nosock-after.txt
# a server socket: BlueZ publishes the record and listens; two peers, one after the other; closed
mark $P; start a-srv $P/$P.Main --es url srv; step srv-listening 'BT srv listening' 15; c state; grep '^state ' $FL | tail -1 > $O/a-srv-state.txt
c incoming $OWN one; step srv-one 'BT srv 00:00:00:00:00:02 one'; c incoming $OWN two; step srv-two 'BT srv 00:00:00:00:00:02 two'; step srv-closed 'BT srv closed'
since > $O/a-srv.txt; sleep 1; c state; grep '^state ' $FL | tail -1 > $O/a-srv-after.txt
# advertising: an app's advertisement at BlueZ, stopped; a set with a duration, new data while it runs, its end by itself
run a-adv $P adv; step adv-started 'BT adv started'; since > $O/a-adv.txt; c state; grep '^state ' $FL | tail -1 > $O/a-adv-state.txt
run a-advstop $P advstop; sleep 0.5; c state; grep '^state ' $FL | tail -1 > $O/a-advstop-state.txt
run a-advset $P advset 30; step advset-stopped 'BT advset stopped'; since > $O/a-advset.txt; sleep 0.5; c state; grep '^state ' $FL | tail -1 > $O/a-advset-state.txt
# an adapter without the role peripheral: no advertising (the failure callback)
c set $HCI $AD Roles "['central']"; sleep 0.5; ra0=$(grep -c ' RegisterAdvertisement' $FL); run a-noadv $P adv; step noadv 'BT adv failed 4'; since > $O/a-noadv.txt
ra1=$(grep -c ' RegisterAdvertisement' $FL); c set $HCI $AD Roles "['central', 'peripheral']"; sleep 0.5
# a GATT server: its service at BlueZ; a central (the LE device) connects, reads, writes, reads past the end, subscribes and
# is notified, unsubscribes, disconnects
mark $P; start a-server $P/$P.Main --es url server; step server-added 'BT server added 0 true'; c state; grep '^state ' $FL | tail -1 > $O/a-server-state.txt
c link $LE true; step server-connected 'BT server state C0:00:00:00:00:01 2'
for x in read desc write command offset notify; do c central $x; sleep 0.4; done; step server-sent 'BT server sent 0'
c central unsubscribe; step server-unsubscribed 'BT server config true \[0, 0\]'
c link $LE false; step server-disconnected 'BT server state C0:00:00:00:00:01 0'; since > $O/a-server.txt
# the server connects to the device itself: BlueZ connects for the world; it cancels: the world's link ends
sc0=$(grep -c " Connect ${LE#$HCI}" $FL); mark $P; run a-serverconnect $P serverconnect; step server-own 'BT server state C0:00:00:00:00:01 2'; sc1=$(grep -c " Connect ${LE#$HCI}" $FL)
since > $O/a-steps-server.txt
sd0=$(grep -c " Disconnect ${LE#$HCI}" $FL); mark $P; run a-servercancel $P servercancel; step server-own-gone 'BT server state C0:00:00:00:00:01 0'; sd1=$(grep -c " Disconnect ${LE#$HCI}" $FL)
run a-serverclose $P serverclose; sleep 0.5; c state; grep '^state ' $FL | tail -1 > $O/a-serverclose-state.txt
# an app with an advertisement, a GATT service and a server socket ends: BlueZ is told to drop all three (by the helper, which lives on)
mark $P; start a-all $P/$P.Main --es url adv,server,srv; step all-adv 'BT adv started'; step all-server 'BT server added 0 true'; step all-srv 'BT srv listening' 15
c state; grep '^state ' $FL | tail -1 > $O/a-all-state.txt
u0=$(grep -c ' UnregisterApplication' $FL); g0=$(grep -c '^client 1 gone' $FL); start a-all-kill $P/$P.Main --es url kill
for i in $(seq 100); do [ $(grep -c ' UnregisterApplication' $FL) -gt $u0 ] && break; sleep 0.1; done
sleep 1; c state; grep '^state ' $FL | tail -1 > $O/a-all-after.txt; g1=$(grep -c '^client 1 gone' $FL)
grep -E ' Unregister(Profile|Advertisement|Application) ' $FL | tail -3 > $O/a-all-unregistered.txt
# no way around the Bluetooth API: the system bus, the helper's service, a Bluetooth socket
run a-reach $P reach 20 --es paths "$O/sysbus:/run/dbus/system_bus_socket:/var/run/dbus/system_bus_socket"; since > $O/a-reach.txt
# without location (and without neverForLocation): no results
sh package revoke $P2 $N.ACCESS_FINE_LOCATION >> $O/drive.txt 2>&1; sh package revoke $P2 $N.ACCESS_COARSE_LOCATION >> $O/drive.txt 2>&1
run a-nolocation $P2 recv,disc,scan,3000,scanstop; since > $O/a-nolocation.txt
# ... but a companion app gets the devices it is associated with (an association by the shell, as CDM's tests make one)
sh companiondevice associate 0 $P2 C0:00:00:00:00:01 > $O/a-associate.txt 2>&1
run a-companion $P2 scanall,3000,scanstop; since > $O/a-companion.txt
sh companiondevice disassociate 0 $P2 C0:00:00:00:00:01 >> $O/a-associate.txt 2>&1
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
# a GATT client with autoConnect: connected; the device drops the link (the peer's end, 0x13), the stack connects again
run a-auto $P auto; step auto-up 'auto state 0 2' 15
mark $P; c link $LE false; step auto-lost 'auto state 19 0' 10; step auto-again 'auto state 0 2' 15; since > $O/a-auto.txt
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

# ---- world b: no BlueZ (no system bus at all); world b2: bluetoothd without an adapter at the start. Bluetooth off; an app of
# a target SDK before 33 and the shell switch it on: refused, nothing changes
offworld() {   # W
  INSTALL_ARGS=-g install_apks $B/bt.apk $B/bt3.apk
  run $1-state $P recv,state 30; since > $O/$1-state.txt
  mark $P; local n0=$N0
  run $1-legacy $P3 legacyon; since > $O/$1-legacy.txt
  sh bluetooth_manager enable > $O/$1-enable.txt 2>&1; echo "rc $?" >> $O/$1-enable.txt
  remark $P $n0; none $1-nochange 'recv STATE_CHANGED' 5
  run $1-state2 $P state 30; since > $O/$1-state2.txt
  dumpsys bluetooth_manager > $O/$1-dumpsys-manager.txt 2>&1
  dumpsys user > $O/$1-user.txt 2>&1
  world_stop
  cp $O/logcat.txt $O/$1-logcat.txt; cp $O/broker.log $O/$1-broker.log; mv $O/log $O/$1-log
}
world_start
offworld b

fake fake-b2.log noadapter
world_start --setenv DBUS_SYSTEM_BUS_ADDRESS unix:path=$O/sysbus
offworld b2
fake_end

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
# a switch-on for BLE alone (BluetoothAdapter.enableBLE with the setting ble_scan_always_enabled, by .bt4 of the Bluetooth
# uid: a system API) with the desktop's adapter off: it stays off, and so does Android's Bluetooth
INSTALL_ARGS=-g install_apks $B/bt4.apk
sh settings put global ble_scan_always_enabled 1 >> $O/drive.txt 2>&1; sleep 1
p0=$(grep -c "^Set $HCI Powered True" $FL); mark $P; n0=$N0; run c-ble ${P}4 ble; since > $O/c-ble-app.txt
remark $P $n0; none c-ble-off 'recv STATE_CHANGED 11 12' 4
echo "powered-on $(( $(grep -c "^Set $HCI Powered True" $FL) - p0 ))" > $O/c-ble.txt; sh settings get global bluetooth_on 2>&1 | tail -1 >> $O/c-ble.txt
run c-bleoff ${P}4 bleoff,finish; sh settings put global ble_scan_always_enabled 0 >> $O/drive.txt 2>&1
# ACTION_REQUEST_ENABLE: the Settings app asks the user; the answer "Allow" switches it on
# (the other app's window, which may lie over the dialog, goes first: the tap is the display's)
run c-finish $P3 finish; sleep 1
mark $P; start c-enable $P/$P.Main --es url enable; sleep 2; dumpsys activity activities 2> /dev/null | grep -m3 -E 'ResumedActivity|topResumedActivity' > $O/c-enable-activity.txt
tap id/button1 >> $O/drive.txt 2>&1; step c-enable-result 'BT result 1 -1' 20; step c-enable-on 'recv STATE_CHANGED 11 12' 20
# a companion device: the association request is CompanionDeviceManagerService's, its dialog (the system app
# CompanionDeviceManager) searches with the world's Bluetooth; the user leaves it
sh package list features > $O/c-features.txt 2>&1; dumpsys companiondevice > $O/c-dumpsys-companion.txt 2>&1
s0=$(fakecalls StartDiscovery); run c-cdm $P cdm 20; step cdm-pending 'BT cdm pending' 10
for i in $(seq 100); do [ $(fakecalls StartDiscovery) -gt $s0 ] && break; sleep 0.1; done; s1=$(fakecalls StartDiscovery)
dumpsys activity activities 2> /dev/null | grep -m3 -E 'ResumedActivity|topResumedActivity' > $O/c-cdm-activity.txt
key 4; step cdm-left 'BT result 3 0' 10; since > $O/c-cdm.txt
# ... to the end: a request without a profile, the user picks the device in the dialog's list (picking it is the consent); a
# request for a single device, the dialog asks and the user allows; the app has both associations (CDM's store), and ends them
run c-cdmlist $P cdmlist 20; step cdm-list-pending 'BT cdm pending' 10; tap id/list_item_device
step cdm-list-created 'BT cdm created c0:00:00:00:00:03' 20; step cdm-list-result 'BT result 3 -1 device C0:00:00:00:00:03' 10; since > $O/c-cdmlist.txt
run c-cdmone $P cdmone 20; step cdm-one-pending 'BT cdm pending' 10; tap id/btn_positive
step cdm-one-created 'BT cdm created c0:00:00:00:00:04' 20; step cdm-one-result 'BT result 3 -1 device C0:00:00:00:00:04' 10; since > $O/c-cdmone.txt
dumpsys companiondevice > $O/c-cdm-dumpsys.txt 2>&1
run c-cdmmine $P cdmmine; since > $O/c-cdmmine.txt
# the helper's service: an app of the Bluetooth uid finds it and hands its binder to an app of another uid, whose call the
# service refuses
mark $P; start c-relay ${P}4/$P.Main --es url relay; step c-foreign 'BT try foreign uid' 20; since > $O/c-foreign.txt; applog ${P}4 | grep -a 'BT relay' > $O/c-relay.txt
# what Android keeps of a device (BluetoothDevice.setMetadata, for an app of the Bluetooth uid): set and read back; kept
# over Android's Bluetooth off and on (the stack's process ends with it)
run c-meta ${P}4 meta; since > $O/c-meta.txt
mark $P; sh bluetooth_manager disable > $O/c-disable.txt 2>&1; step c-android-off 'recv STATE_CHANGED 13 10' 20
mark $P; sh bluetooth_manager enable > $O/c-enable.txt 2>&1; step c-android-on 'recv STATE_CHANGED 11 12' 20
run c-meta2 ${P}4 meta; since > $O/c-meta2.txt
world_stop
cp $O/logcat.txt $O/c-logcat.txt; cp $O/broker.log $O/c-broker.log; mv $O/log $O/c-log
fake_end

A=$O/a-state.txt
chk "BluetoothManagerService (unchanged) runs with the feature and binds AHL's stack app, which holds the role SYSTEM_BLUETOOTH_STACK; AOSP's Bluetooth app is not in the world" "grep -q 'feature:android.hardware.bluetooth\$' $O/a-features.txt && grep -q 'feature:android.hardware.bluetooth_le\$' $O/a-features.txt && grep -q 'Bluetooth Status' $O/a-dumpsys-manager.txt && grep -aq 'AhlBluetooth: state BLE_TURNING_ON -> BLE_ON' $O/a-logcat.txt && ! grep -aq 'Registering com.android.bluetooth as' $O/a-logcat.txt"
chk "the stack reaches BlueZ through the service ahl.bluetooth, started through the Bluetooth helper" "grep -q 'hals: started ahl_bluetooth ' $O/a-broker.log && grep -aq 'ahl_bluetooth: adapter /org/bluez/hci0' $O/a-log/ahl_bluetooth.log"
chk "... in a SELinux domain of its own, by init's rule on its executable's label (ahl_bluetooth_service)" "grep -qE 'hals: started ahl_bluetooth .* in u:r:ahl_bluetooth_service:s0' $O/a-broker.log && ! grep -aq 'ahl_bluetooth_service (labeled .*) has no domain transition' $O/a-logcat.txt $O/a-broker.log"
chk "an app has the adapter: on, the desktop's name, its bonded device (LE, bonded)" "grep -q 'BT features true true adapter true' $A && grep -q 'BT state 12 enabled true' $A && grep -q 'BT try name = Computer' $A && grep -qE 'BT try bonded = \[C0:00:00:00:00:01 Pulse type 2 .* bond 12 uuids 1\]' $A"
chk "... its address, as BluetoothManagerService hands it to an app (the fixed one, without LOCAL_MAC_ADDRESS), and its scan mode" "grep -q 'BT try address = 02:00:00:00:00:00' $A && grep -q 'BT try scanmode = 21' $A"
chk "... the profiles A2DP and Headset as a state (audio is the desktop's: part btaudio): their proxies, nobody connected" "grep -q 'BT try proxy 2 = true' $A && grep -q 'BT try profile 2 = \[\]' $A && grep -q 'BT try profile 1 = \[\]' $A && grep -q 'BT try profilestate = 0' $A"
chk "discovery: ACTION_DISCOVERY_STARTED, ACTION_FOUND for the LE and the BR/EDR device in range (name, RSSI, class), ACTION_DISCOVERY_FINISHED by itself" "stepped disc-started && stepped disc-le && stepped disc-classic && stepped disc-finished"
chk "... BlueZ discovered on both transports for it, and stopped" "grep -q \"SetDiscoveryFilter  {'Transport': 'auto', 'DuplicateData': False}\" $O/fake-a.log && [ $(grep -c ' StopDiscovery' $O/fake-a.log) -ge 1 ]"
chk "what the desktop changes arrives as broadcasts: the adapter's name, a device connected and disconnected, unpaired and paired" "stepped name-changed && stepped acl-connected && stepped acl-disconnected && stepped unbonded && stepped bonded"
chk "an LE scan with a filter: the device with the service, its scan record put together again (name, service UUID, manufacturer and service data); not the device without the service" "grep -qE 'BT scan C0:00:00:00:00:01 rssi -6[01] name Pulse uuids \[0000180d-0000-1000-8000-00805f9b34fb\] manufacturer \[1, 2, 3\] data \[9\] type 1 legacy true' $O/a-scan.txt && ! grep -q 'BT scan C0:00:00:00:00:03' $O/a-scan.txt"
chk "... BlueZ discovered LE with every advertisement for it" "grep -q \"SetDiscoveryFilter  {'Transport': 'le', 'DuplicateData': True}\" $O/fake-a.log"
chk "an app with neverForLocation does not get the beacon (AOSP's location denylist: iBeacon); an app with location does" "! grep -q 'BT scan C0:00:00:00:00:04' $O/a-scan.txt && grep -q 'BT scan C0:00:00:00:00:04' $O/a-scan2.txt && grep -q 'BT scan C0:00:00:00:00:01' $O/a-scan2.txt"
chk "a scan with a PendingIntent delivers to the app's receiver" "grep -q 'BT scanpi 0' $O/a-scanpi.txt && grep -qE 'BT pending scan pid [0-9]+ C0:00:00:00:00:0[14]' $O/a-scanpi.txt"
chk "when the scans are over the world discovers no more at BlueZ" "grep -q '^state discovery 0 ' $O/a-state-after-scans.txt"
chk "the scan timeout (AOSP's, DeviceConfig scan_timeout_millis): a scan without a filter discovers at BlueZ, after the timeout it is opportunistic and the world's discovery ends while the scan is registered" "grep -q 'BT deviceconfig scan_timeout_millis 3000 true' $O/a-timeout-set.txt && stepped timeout-started && grep -q '^state discovery 1 ' $O/a-timeout-before.txt && grep -q '^state discovery 0 ' $O/a-timeout-after.txt && stepped timeout-done"
chk "... a scan with a filter goes on past it (no scan modes at BlueZ for its downgrade)" "stepped timeout2-started && grep -q '^state discovery 1 ' $O/a-timeout2-after.txt && stepped timeout2-done"
chk "an app of a target SDK before 31 with the permissions of then has the adapter, its name and bonded devices" "grep -q 'BT state 12 enabled true' $O/a-legacy.txt && grep -q 'BT try name = Neu' $O/a-legacy.txt && grep -q 'BT try bonded = \[C0:00:00:00:00:01 ' $O/a-legacy.txt"
chk "an app reaches no system bus (no socket of it in its sandbox) and not the helper's service; neither does the shell" "[ $(grep -c 'BT reach /.* false' $O/a-reach.txt) = 3 ] && ! grep -q 'BT reach /.* true' $O/a-reach.txt && grep -q 'BT try reach service = null' $O/a-reach.txt && grep -q \"Can't find service: ahl.bluetooth\" $O/a-dumpsys-helper.txt"
chk "an app opens no Bluetooth socket (AF_BLUETOOTH)" "[ $(grep -cE 'BT try socket [03] = ErrnoException' $O/a-perm.txt) = 2 ]"
chk "without location and without neverForLocation: discovery is refused, the scan has no results" "grep -q 'BT startDiscovery false' $O/a-nolocation.txt && ! grep -q 'BT scan C0' $O/a-nolocation.txt && ! grep -q 'recv FOUND' $O/a-nolocation.txt"
chk "... a companion app without location gets its associated device's results (ScanController), no other device's" "grep -q 'BT scan C0:00:00:00:00:01 ' $O/a-companion.txt && ! grep -qE 'BT scan C0:00:00:00:00:0[2-9]' $O/a-companion.txt"
chk "without the Bluetooth permissions: SecurityException for the name, the bonded devices, discovery and a scan" "grep -q 'BT try getName = SecurityException' $O/a-perm.txt && grep -q 'BT try bonded = SecurityException' $O/a-perm.txt && grep -q 'BT try startDiscovery = SecurityException' $O/a-perm.txt && grep -q 'BT try scan = SecurityException' $O/a-perm.txt"
chk "... and for a socket, a server socket and advertising" "grep -q 'BT try socket = SecurityException' $O/a-perm.txt && grep -q 'BT try listen = SecurityException' $O/a-perm.txt && grep -q 'BT try advertise = SecurityException' $O/a-perm.txt"
chk "pairing: BlueZ pairs with the desktop's agent; refused there, the app has BOND_BONDING and BOND_NONE with the reason; accepted, BOND_BONDED" "stepped bond-bonding && stepped bond-refused && stepped bond-bonded && grep -q 'BT createBond true' $O/a-bond.txt && [ \$(grep -c 'agent asks' $O/fake-a.log) -ge 3 ]"
chk "... nothing an app answers of a pairing is taken: setPin false, setPairingConfirmation not for an app; no agent of the world at BlueZ" "grep -q 'BT try setPin = false' $O/a-bond.txt && grep -q 'BT try setPairingConfirmation = SecurityException' $O/a-bond.txt && ! grep -q 'RegisterAgent' $O/fake-a.log"
chk "... a device BlueZ does not know: the pairing begins and fails (BOND_NONE, the device does not answer)" "grep -q 'BT createBond gone true' $O/a-bond-gone.txt && stepped bond-gone"
chk "the world's own pairing is kept as such, and an app removes it (BOND_NONE, removed at BlueZ)" "grep -qx '00:00:00:00:00:02' $O/a-bonds-own.txt && grep -q 'BT removeBond true' $O/a-unbond.txt && stepped unbonded-own && [ $r2 -gt $r1 ] && ! grep -q . $O/a-bonds-removed.txt"
chk "a pairing of the desktop is not removed: removeBond false, the device stays bonded, BlueZ is not asked" "grep -q 'BT removeBond le false state 12' $O/a-unbond-desktop.txt && [ $r1 = $r0 ]"
chk "... nor one the world made and the desktop removed and made anew" "stepped bond-again && stepped desktop-unpaired && stepped desktop-paired && grep -q 'BT removeBond false' $O/a-unbond-foreign.txt && [ $r3 = $r2 ] && ! grep -q . $O/a-bonds-foreign.txt"
G=$O/a-gatt.txt
chk "a GATT client: connected (BlueZ connects for the world), the services BlueZ resolved with their properties, the link's MTU" "grep -q 'BT gatt state 0 2' $G && grep -q 'BT gatt services 0 3' $G && grep -q 'BT gatt properties 18 14' $G && grep -q 'BT gatt mtu 185 0' $G && [ $k1 -gt $k0 ]"
chk "... a read, a write with a response and one without, each read back; an attribute's error as its status; no RSSI of a link" "grep -q 'BT gatt read alt 0' $G && grep -q 'BT gatt write 0' $G && grep -q 'BT gatt read neu 0' $G && grep -q 'BT gatt read cmd 0' $G && grep -q 'BT gatt read  15' $G && grep -q 'BT gatt rssi 0 133' $G && grep -q \"WriteValue .*b'cmd' {'type': 'command'}\" $O/fake-a.log && grep -q \"WriteValue .*b'neu' {'type': 'request'}\" $O/fake-a.log"
chk "... notifications through the client configuration (BlueZ's StartNotify), stopped through it" "[ \$(grep -c 'BT gatt descriptor 0' $G) = 2 ] && grep -q 'BT notify 00002a37-0000-1000-8000-00805f9b34fb \[0, 7[01]\]' $G && grep -q 'BT gatt notifications true' $G"
chk "... disconnected by the app and connected again; a restricted service (FIDO) is not read by an app; the world's link and subscription are gone with it" "grep -q 'BT gatt state 0 0' $G && grep -qE 'BT gatt reconnect after [0-9]+ refusals' $G && [ \$(grep -c 'BT gatt state 0 2' $G) = 2 ] && grep -q 'BT try restricted = SecurityException' $G && grep -q \"notify 0 .* connected \[\]\" $O/a-gatt-after.txt"
chk "a link the desktop has: an app uses it without BlueZ connecting anew, and gets notifications" "grep -q 'BT gatt state 0 2' $O/a-desk.txt && grep -q 'BT gatt services 0 3' $O/a-desk.txt && stepped desk-notify && grep -q \"notify 1 .* connected \['01'\]\" $O/a-desk-used.txt && [ $k2 = $k1 ]"
chk "... the app ends: its subscription ends, the device stays connected (BlueZ is not asked to disconnect)" "grep -q \"notify 0 .* connected \['01'\]\" $O/a-desk-after.txt && [ $d1 = $d0 ]"
chk "two apps on one device: one link of the world and one subscription at BlueZ" "grep -q \"notify 1 .* connected \['01'\]\" $O/a-two-both.txt && [ $k3 = $((k2 + 1)) ]"
chk "... one ends: the other keeps the link and its notifications; it ends: the world's link and subscription end" "stepped two-still && ! grep -q 'kept state' $O/a-two-other.txt && grep -q \"notify 1 .* connected \['01'\]\" $O/a-two-one.txt && grep -q \"notify 0 .* connected \[\]\" $O/a-two-none.txt"
S=$O/a-server.txt
chk "RFCOMM to a service's UUID: BlueZ connects (Profile1, ConnectProfile) and the app has the socket: data both ways, the peer's end ends the app's" "grep -q 'BT spp HELLO connected true to 00:00:00:00:00:02' $O/a-spp.txt && grep -qE 'BT spp (eof|end)' $O/a-spp.txt && grep -q \"RegisterProfile .* 00001101-0000-1000-8000-00805f9b34fb {'Role': 'client'\" $O/fake-a.log && grep -q 'ConnectProfile /dev_00_00_00_00_00_02 00001101' $O/fake-a.log && grep -q 'peer got hello' $O/fake-a.log && grep -q '^state .* profiles 0 ' $O/a-spp-after.txt"
chk "... the app closes: the peer's socket ends" "grep -q 'BT sppclose HELLO closed' $O/a-sppclose.txt && [ $pc1 -gt $pc0 ]"
chk "... a service the device has not: IOException" "grep -q 'BT spp IOException' $O/a-sppfail.txt"
chk "no socket where BlueZ's D-Bus interface has none: an L2CAP channel (client and server) and an RFCOMM channel by its number are an IOException, nothing reaches BlueZ" "grep -qE 'BT try l2cap = (IOException|BluetoothSocketException)' $O/a-nosock.txt && grep -qE 'BT try l2capserver = (IOException|BluetoothSocketException)' $O/a-nosock.txt && ! grep -q 'BT try channel = connected' $O/a-nosock.txt && grep -qE 'BT try channel = [A-Za-z]*Exception' $O/a-nosock.txt && grep -q '^state .* profiles 0 ' $O/a-nosock-after.txt"
chk "an RFCOMM server by a service's UUID: BlueZ has its profile (record, a channel of its choice); two peers one after the other, data both ways" "stepped srv-listening && grep -q \"RegisterProfile .* $OWN {'Role': 'server'.*'Channel': 0, 'Name': 'AHL'}\" $O/fake-a.log && grep -q '^state .* profiles 1 ' $O/a-srv-state.txt && stepped srv-one && stepped srv-two && grep -q 'peer got antwort0' $O/fake-a.log && grep -q 'peer got antwort1' $O/fake-a.log"
chk "... closed by the app: the profile is unregistered at BlueZ" "stepped srv-closed && grep -q '^state .* profiles 0 ' $O/a-srv-after.txt"
chk "advertising: BlueZ has the app's advertisement (connectable, the service, the manufacturer data, the adapter's name), and has it no more when the app stops" "stepped adv-started && grep -q 'BT adv supported true' $O/a-adv.txt && grep -q \"advertisement .*'Includes', \['local-name'\].*'ManufacturerData', {4660: \[7, 8\]}.*'ServiceUUIDs', \['0000180d-0000-1000-8000-00805f9b34fb'\].*'Type', 'peripheral'\" $O/fake-a.log && grep -q '^state .* adverts 1 ' $O/a-adv-state.txt && grep -q '^state .* adverts 0 ' $O/a-advstop-state.txt"
chk "an advertising set with a duration: started, new data registered at BlueZ while it runs, ended by BlueZ after the duration (disabled), stopped" "grep -q 'BT advset started 0 tx .* set true' $O/a-advset.txt && grep -q 'BT advset data 0' $O/a-advset.txt && grep -q \"advertisement .*'ServiceData', {'0000180d-0000-1000-8000-00805f9b34fb': \[5\]}.*'Timeout', 2\" $O/fake-a.log && grep -q 'BT advset enabled false 0' $O/a-advset.txt && grep -q '^advertisement released' $O/fake-a.log && stepped advset-stopped && grep -q '^state .* adverts 0 ' $O/a-advset-state.txt"
chk "an adapter without the role peripheral: no advertising for an app (the failure callback), BlueZ is not asked" "grep -q 'BT adv supported false' $O/a-noadv.txt && stepped noadv && [ $ra1 = $ra0 ]"
chk "a GATT server: the app's service is registered at BlueZ (the characteristic's flags; the client configuration is BlueZ's own)" "stepped server-added && grep -q 'BT server true true' \$S && grep -q \"application .*'UUID': '$OWN', 'Primary': True.*'Flags': \['read', 'write', 'notify'\], 'NotifyAcquired': False.*'UUID': '00002901-\" $O/fake-a.log && ! grep -q \"application .*00002902-\" $O/fake-a.log && grep -q '^state .* apps 1 ' $O/a-server-state.txt"
chk "... a central connects; its reads of the characteristic and a descriptor and its writes are answered by the app, an error of the app is the central's" "stepped server-connected && grep -q 'BT server read C0:00:00:00:00:01 true offset 0' \$S && grep -q \"central read b'value'\" $O/fake-a.log && grep -q \"central desc b'text'\" $O/fake-a.log && grep -q 'BT server write ping response true' \$S && grep -q 'central write ok' $O/fake-a.log && grep -q 'BT server write push ' \$S && grep -q 'central offset .*InvalidOffset' $O/fake-a.log"
chk "... its subscription is the write of the app's configuration descriptor, the app's notification reaches it, and so its unsubscribing; it disconnects" "grep -q 'BT server config true \[1, 0\]' \$S && grep -q 'central notified \[42\]' $O/fake-a.log && stepped server-sent && stepped server-unsubscribed && stepped server-disconnected"
chk "... the server connects to a device itself: BlueZ connects for the world, the server has the device; it cancels: BlueZ disconnects" "grep -q 'BT server connect true' $O/a-steps-server.txt && stepped server-own && [ $sc1 = $((sc0 + 1)) ] && stepped server-own-gone && [ $sd1 = $((sd0 + 1)) ]"
chk "... closed by the app: the service is unregistered at BlueZ" "grep -q '^state .* apps 0 ' $O/a-serverclose-state.txt"
chk "an app with an advertisement, a GATT service and a server socket ends: all three are unregistered at BlueZ, by the helper, which lives on" "stepped all-adv && stepped all-server && stepped all-srv && grep -q '^state .* adverts 1 profiles 1 apps 1 ' $O/a-all-state.txt && grep -q '^state .* adverts 0 profiles 0 apps 0 ' $O/a-all-after.txt && [ \$(grep -c . $O/a-all-unregistered.txt) = 3 ] && [ $g1 = $g0 ]"
chk "a device that never appears: the direct connection is given up after 30 s (GATT_CONNECTION_TIMEOUT), the world's search for it ends" "stepped gone && grep -q '^state discovery 0 ' $O/a-gone-after.txt"
chk "an app ends in the middle of its scan: the world's discovery at BlueZ ends, another client's goes on" "stepped kill-scanning && grep -q '^state discovery 1 ' $O/a-other-before.txt && [ $s2 -gt $s1 ] && grep -q '^state discovery 1 ' $O/a-other-after.txt"
chk "the desktop switches the adapter off: Android's Bluetooth goes off (STATE_OFF, broadcast); on: on again" "stepped desktop-off && grep -q 'BT state 10 enabled false' $O/a-off.txt && stepped desktop-on"
chk "bluetoothd ends and comes back: off, then on with name and devices again; no crash of the stack, the system or the helper" "stepped bluez-gone && stepped bluez-back && grep -q 'BT state 12 enabled true' $O/a-back.txt && grep -q 'BT try bonded = \[C0:00:00:00:00:01 ' $O/a-back.txt && ! grep -aqE 'FATAL EXCEPTION|hals: ahl_bluetooth exited' $O/a-logcat.txt $O/a-broker.log"
chk "Android's own off and on: the world's session ends and begins; the desktop's adapter is never switched off" "stepped android-off && stepped android-on && ! grep -qE '^Set $HCI Powered (False|false)' $O/fake-a.log $O/fake-c.log"
chk "bluetoothd without an adapter at the start: the same as without BlueZ (the fake's adapters were asked for)" "grep -q 'BT features true true adapter true' $O/b2-state.txt && grep -q 'BT state 10 enabled false' $O/b2-state2.txt && grep -q 'BT legacy enable false' $O/b2-legacy.txt && grep -q '^rc 255' $O/b2-enable.txt && stepped b2-nochange && grep -q 'broker: Bluetooth off' $O/b2-broker.log && ! grep -aq 'AhlBluetooth: state' $O/b2-logcat.txt && ! grep -q 'hals: started ahl_bluetooth' $O/b2-broker.log && grep -q 'GetManagedObjects' $O/fake-b2.log"
chk "a switch-on for BLE alone (enableBLE) with the desktop's adapter off: the adapter stays off, Android's Bluetooth too (its setting followed the desktop's switch-off)" "grep -q 'BT enableBLE true' $O/c-ble-app.txt && grep -qx 'powered-on 0' $O/c-ble.txt && grep -qx 0 $O/c-ble.txt && stepped c-ble-off && grep -aq 'a switch-on for BLE alone: the desktop.s Bluetooth adapter stays off' $O/c-logcat.txt"
chk "a GATT client with autoConnect: connected; the device drops the link, the stack connects again" "stepped auto-up && stepped auto-lost && stepped auto-again"
chk "no BlueZ at the start: the features and the service all the same (a named deviation as Wi-Fi's, round R27), the adapter there and off" "grep -q 'BT features true true adapter true' $O/b-state.txt && grep -q 'BT state 10 enabled false' $O/b-state.txt && grep -q 'Bluetooth Status' $O/b-dumpsys-manager.txt && grep -q 'broker: Bluetooth off: the desktop had no Bluetooth adapter' $O/b-broker.log"
chk "... an app of a target SDK before 33 and the shell switch it on: refused before any state change (the user restriction DISALLOW_BLUETOOTH), off still" "grep -q 'BT legacy enable false' $O/b-legacy.txt && grep -q '^rc 255' $O/b-enable.txt && stepped b-nochange && grep -q 'BT state 10 enabled false' $O/b-state2.txt && grep -q 'no_bluetooth' $O/b-user.txt"
chk "... the stack app never bound, no helper started, no crash, no restart of the stack" "! grep -aq 'AhlBluetooth: state' $O/b-logcat.txt && ! grep -aqE 'BLE_TURNING_ON|Recovery [0-9]+ scheduled|FATAL EXCEPTION' $O/b-logcat.txt && ! grep -q 'hals: started ahl_bluetooth' $O/b-broker.log"
chk "the adapter off at the start: the feature and the adapter are there, Android's Bluetooth is off (the setting follows the desktop)" "grep -q 'BT features true true adapter true' $O/c-state.txt && grep -q 'BT state 10 enabled false' $O/c-state.txt && grep -qx 0 $O/c-setting.txt"
chk "... the desktop switches it on: Android's Bluetooth goes on; off: off" "stepped c-desktop-on && stepped c-desktop-off"
chk "an app of a target SDK before 33 switches Bluetooth on as on a device: the desktop's adapter goes on (decision of 15.12.2026)" "grep -q 'BT legacy enable true' $O/c-legacy.txt && stepped c-legacy-on && [ \"\$(cat $O/c-legacy-set.txt)\" -ge 1 ] && [ \"\$(cat $O/c-legacy-sets.txt)\" = \"\$(cat $O/c-legacy-set.txt)\" ]"
chk "ACTION_REQUEST_ENABLE: the Settings app's dialog, and the user's answer switches the desktop's adapter and Android's Bluetooth on" "grep -q 'com.android.settings' $O/c-enable-activity.txt && stepped c-enable-result && stepped c-enable-on && [ \"\$(grep -c '^Set $HCI Powered True' $O/fake-c.log)\" -ge 2 ]"
chk "companion devices: the feature and CompanionDeviceManagerService; an app has no association" "grep -q 'feature:android.software.companion_device_setup' $O/c-features.txt && ! grep -q \"Can't find service\" $O/c-dumpsys-companion.txt && grep -q 'BT cdm true associations 0' $O/c-cdm.txt"
chk "... an association request: the dialog of the system app CompanionDeviceManager, which searches with the world's Bluetooth; the user leaves it" "stepped cdm-pending && grep -q 'com.android.companiondevicemanager' $O/c-cdm-activity.txt && [ $s1 -gt $s0 ] && stepped cdm-left"
chk "... the user picks the device the search found in the dialog's list: the association (onAssociationCreated, the result with the device)" "stepped cdm-list-created && stepped cdm-list-result"
chk "... a request for a single device: the dialog asks for the device the search found, the user allows: the association" "stepped cdm-one-created && stepped cdm-one-result"
chk "... CompanionDeviceManagerService keeps both for the app, which ends them" "grep -q 'cdm mine \[c0:00:00:00:00:03, c0:00:00:00:00:04\]' $O/c-cdmmine.txt && grep -q 'cdm mine after 0' $O/c-cdmmine.txt"
chk "the helper's service serves the Bluetooth uid alone: an app of that uid finds it; an app of another uid with its binder is refused by the service" "grep -q 'BT relay uid 1002 service true' $O/c-relay.txt && grep -qE 'BT try foreign uid 1[0-9]{4} = SecurityException' $O/c-foreign.txt && grep -aqE 'ahl_bluetooth *: refused: uid 1[0-9]{4} ' $O/c-logcat.txt"
chk "a device's metadata is kept by the stack as by the Bluetooth app: set and read back, another key empty; kept over Android's Bluetooth off and on" "grep -q 'BT meta before null' $O/c-meta.txt && grep -q 'BT meta set true get Model 7 other null' $O/c-meta.txt && stepped c-android-off && stepped c-android-on && grep -q 'BT meta before Model 7' $O/c-meta2.txt"
world_end

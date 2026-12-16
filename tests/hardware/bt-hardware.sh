#!/bin/bash
# Bluetooth hardware test, to be run by the machine's owner at the machine: the device world on the machine's own BlueZ and
# adapter (AHL 8.3 §8, named exception Bluetooth), against a second device that runs bt-peer.py (a Linux phone with BlueZ).
# It pairs (BlueZ's pairing: the DESKTOP'S OWN DIALOG appears in the owner's session and waits for the owner), is a GATT
# client of the peer, an RFCOMM client of the peer's serial port service and an RFCOMM server the peer connects to, advertises
# and is a GATT server the peer uses as a central, and removes the pairing again. While it advertises (about a minute) the
# machine is visible as an LE peripheral with the test's service. The desktop's other devices, pairings and connections are
# only read: the test fails if one of them changed. The adapter is never switched.
#   1. on the peer:    python3 bt-peer.py          (it prints its address; it must stay near and awake)
#   2. on the machine: I_AM_AT_THE_MACHINE=1 bash bt-hardware.sh TREE OUTDIR PEER-ADDRESS
#   3. when the desktop asks whether to pair with "AHL test peer" (within 2 minutes): accept; should it ask once more for
#      the RFCOMM connection (a pairing of the other transport), accept that too
#   4. on the peer:    Ctrl-C when this script is done (it removes the pairing on its side)
# The world runs in a desktop session of the test's own (world.sh), as the smoke tests; of the owner's session it uses the
# system bus alone. Should the test end before it removed the pairing, it removes it by BlueZ at its end, if the peer was no
# device of the machine before.
# usage: bt-hardware.sh TREE OUTDIR PEER-ADDRESS    exit 0 if all checks hold (OUTDIR/summary.txt)
# env HW_SYSTEM_BUS: another bus than the machine's system bus (a test of this script against tests/smoke/btfake.py)
PEER=$(echo "$3" | tr a-f A-F); SB=${HW_SYSTEM_BUS:-/run/dbus/system_bus_socket}
[[ $PEER =~ ^([0-9A-F]{2}:){5}[0-9A-F]{2}$ ]] || { sed -n '2,16p' "$0"; exit 2; }
[ "$I_AM_AT_THE_MACHINE" = 1 ] || { echo "This test pairs a device with this machine and shows the desktop's pairing dialog: run it at the machine, with I_AM_AT_THE_MACHINE=1."; exit 3; }
export WORLD_MAX_S=900
. "$(readlink -f "$1")"/broker/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.bt; P3=$P"3"; DP=/org/bluez/hci0/dev_${PEER//:/_}
rm -rf $O/steps.txt $O/hw-*.txt
bz() { busctl --address=unix:path=$SB "$@"; }                    # BlueZ, read only but for the removal at the end
paired() { bz get-property org.bluez $DP org.bluez.Device1 Paired 2> /dev/null | grep -q 'b true'; }
others() {   # the desktop's devices (paired or connected ones; not what a discovery has merely seen) but the peer: path, paired, connected
  bz call org.bluez / org.freedesktop.DBus.ObjectManager GetManagedObjects --json=short 2> /dev/null | python3 -I -c '
import json, sys
for p, d in sorted(json.load(sys.stdin)["data"][0].items()):
    x = d.get("org.bluez.Device1")
    if x and p != sys.argv[1] and (x["Paired"]["data"] or x["Connected"]["data"]): print(p, x["Paired"]["data"], x["Connected"]["data"])' $DP
}
bt() { applog $1 | grep -a 'BT ' | sed 's/.*\(BT .*\)/\1/'; }
mark() { MP=$1; N0=$(bt $1 | wc -l); }
remark() { MP=$1; N0=$2; }
since() { bt $MP | tail -n +$((N0 + 1)); }
step() { for i in $(seq $(( ${3:-10} * 10 ))); do since | grep -qE "$2" && { echo "$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done; echo "$1 missing" >> $O/steps.txt; return 1; }
stepped() { grep -qx "$1 ok" $O/steps.txt; }
run() { local n=$1 p=$2 cmds=$3 s=${4:-20}; mark $p; start $n $p/$P.Main --es url "$cmds" --es le $PEER --es classic $PEER; step $n "BT done ${cmds##*,}\$" $s; }
advertising() { bz get-property org.bluez /org/bluez/hci0 org.bluez.LEAdvertisingManager1 ActiveInstances 2> /dev/null | sed 's/^y //'; }   # BlueZ's advertisements now

env DBUS_SYSTEM_BUS_ADDRESS=unix:path=$SB $T/own/bin/ahl_bluetooth > $O/hw-adapter.txt 2>&1
grep -qx powered $O/hw-adapter.txt && grep -qx le $O/hw-adapter.txt || { echo "no LE adapter that is on: nothing done" | tee $O/summary.txt; exit 3; }
paired && { echo "$PEER is paired with this machine already: that pairing is the desktop's, the test does not touch it. Nothing done." | tee $O/summary.txt; exit 3; }
bz get-property org.bluez $DP org.bluez.Device1 Address > /dev/null 2>&1 && KNOWN=1 || KNOWN=   # a device of the machine before the test
others > $O/hw-others-before.txt
bz get-property org.bluez /org/bluez/hci0 org.bluez.Adapter1 Powered > $O/hw-powered-before.txt 2>&1
cleanup() {   # the pairing the test made does not outlive it
  paired && { echo "the test ended with the pairing in place: removing it at BlueZ" >> $O/summary.txt
    [ -z "$KNOWN" ] && bz call org.bluez /org/bluez/hci0 org.bluez.Adapter1 RemoveDevice o $DP >> $O/hw-cleanup.txt 2>&1; }
}
trap cleanup EXIT

world_start --ro-bind $SB $SB --setenv DBUS_SYSTEM_BUS_ADDRESS unix:path=$SB
INSTALL_ARGS=-g install_apks $B/bt.apk $B/bt3.apk
run hw-state $P state 30; since > $O/hw-state.txt
# the peer advertises: an LE scan with the filter of its service finds it
run hw-scan $P scan,8000,scanstop 40; since > $O/hw-scan.txt
# pairing: the desktop's dialog, answered by the owner
echo; echo ">>> The desktop asks now whether to pair with \"AHL test peer\" ($PEER): accept it (2 minutes)."; echo
run hw-recv $P recv; mark $P; n0=$N0; run hw-bond $P bondle; remark $P $n0
step hw-bonding "recv BOND_STATE_CHANGED $PEER 10 11\$"; step hw-bonded "recv BOND_STATE_CHANGED $PEER 11 12\$" 120; since > $O/hw-bond.txt
paired && echo yes > $O/hw-paired.txt; cp $H/broker/misc/ahl_bluetooth/bonds $O/hw-bonds.txt 2> /dev/null
# a GATT client of the peer: the world's own link
run hw-gatt $P gatt 90; since > $O/hw-gatt.txt; sleep 2
bz get-property org.bluez $DP org.bluez.Device1 Connected > $O/hw-connected-after.txt 2>&1
# RFCOMM by a service's UUID: the app connects to the peer's serial port service (the peer answers in capitals and closes
# at "bye"); then the peer connects twice to the app's server socket
run hw-spp $P sppinsecure 90; since > $O/hw-spp.txt
mark $P; start hw-srv $P/$P.Main --es url srv --es le $PEER --es classic $PEER; step hw-srv-listening 'BT srv listening' 20
step hw-srv-one "BT srv $PEER eins" 60; step hw-srv-two "BT srv $PEER zwei" 60; step hw-srv-closed 'BT srv closed' 30; since > $O/hw-srv.txt
# advertising and a GATT server: the peer finds the advertisement, connects as a central, reads and writes the app's
# characteristic and subscribes to it; the app notifies
a0=$(advertising); mark $P; start hw-server $P/$P.Main --es url adv,server --es le $PEER --es classic $PEER
step hw-adv 'BT adv started' 20; step hw-server-added 'BT server added 0 true' 20; a1=$(advertising)
step hw-server-connected "BT server state $PEER 2" 90; step hw-server-read "BT server read $PEER true" 60; step hw-server-write 'BT server write hin' 20
step hw-server-config 'BT server config true \[1, 0\]' 20; step hw-server-sent 'BT server sent 0' 20; since > $O/hw-server.txt
run hw-stop $P advstop,serverclose 20; sleep 1; a2=$(advertising)
# the world's own pairing is removed by an app (removeBond is no API of an app of today: the app of target SDK 30 calls it)
mark $P; n0=$N0; run hw-unbond $P3 unbondle; since > $O/hw-unbond.txt; remark $P $n0; step hw-unbonded "recv BOND_STATE_CHANGED $PEER 12 10 9\$" 20
sleep 1; paired && echo yes > $O/hw-paired-after.txt
world_stop
others > $O/hw-others-after.txt
bz get-property org.bluez /org/bluez/hci0 org.bluez.Adapter1 Powered > $O/hw-powered-after.txt 2>&1
bz get-property org.bluez /org/bluez/hci0 org.bluez.Adapter1 Discovering > $O/hw-discovering-after.txt 2>&1

G=$O/hw-gatt.txt
chk "the machine's adapter: an app has it, on" "grep -q 'BT features true true adapter true' $O/hw-state.txt && grep -q 'BT state 12 enabled true' $O/hw-state.txt"
chk "an LE scan with a filter finds the peer by its advertised service" "grep -q 'BT scan $PEER ' $O/hw-scan.txt"
chk "pairing: createBond, BOND_BONDING, the desktop's dialog, BOND_BONDED; BlueZ has the pairing, the world keeps it as its own" "grep -q 'BT createBond le true' $O/hw-bond.txt && stepped hw-bonding && stepped hw-bonded && [ -e $O/hw-paired.txt ] && grep -qx '$PEER' $O/hw-bonds.txt"
chk "a GATT client: connected, the peer's services with their properties, the link's MTU" "grep -q 'BT gatt state 0 2' $G && grep -qE 'BT gatt services 0 [0-9]+' $G && grep -q 'BT gatt properties 18 14' $G && grep -qE 'BT gatt mtu [0-9]+ 0' $G"
chk "... a read, a write with a response and one without, each read back; a refused read as an attribute error" "grep -q 'BT gatt read alt 0' $G && grep -q 'BT gatt read neu 0' $G && grep -q 'BT gatt read cmd 0' $G && grep -qE 'BT gatt read  [1-9][0-9]*' $G"
chk "... notifications, stopped again; disconnected by the app and connected again; a restricted service is not read by an app" "grep -q 'BT gatt notifications true' $G && grep -q 'BT gatt state 0 0' $G && [ \$(grep -c 'BT gatt state 0 2' $G) = 2 ] && grep -q 'BT try restricted = SecurityException' $G"
chk "... when the app has closed its client the world's link is closed: the peer is not connected" "grep -q 'b false' $O/hw-connected-after.txt"
chk "RFCOMM to the peer's serial port service: BlueZ connects, the app has the socket: data both ways, the peer's end ends the app's" "grep -q 'BT spp HALLO connected true to $PEER' $O/hw-spp.txt && grep -qE 'BT spp (eof|end)' $O/hw-spp.txt"
chk "an RFCOMM server socket of the app: the peer connects twice, data both ways; closed" "stepped hw-srv-listening && stepped hw-srv-one && stepped hw-srv-two && stepped hw-srv-closed"
chk "advertising: BlueZ has one advertisement more while the app advertises, and no more of them afterwards than before" "stepped hw-adv && [ -n \"$a0\" ] && [ \"$a1\" = \"\$(( $a0 + 1 ))\" ] && [ \"$a2\" = \"$a0\" ]"
chk "a GATT server: the peer connects as a central; its read and its write reach the app and are answered, it subscribes and the app's notification is sent" "stepped hw-server-added && stepped hw-server-connected && stepped hw-server-read && stepped hw-server-write && stepped hw-server-config && stepped hw-server-sent"
chk "the world's own pairing is removed by an app: removeBond true, BOND_NONE, BlueZ has it no more" "grep -q 'BT removeBond le true' $O/hw-unbond.txt && stepped hw-unbonded && [ ! -e $O/hw-paired-after.txt ]"
chk "the desktop's other devices are as before (paired, connected); the adapter is on as before, the world's discovery is over" "cmp -s $O/hw-others-before.txt $O/hw-others-after.txt && grep -q 'b true' $O/hw-powered-before.txt && grep -q 'b true' $O/hw-powered-after.txt && grep -q 'b false' $O/hw-discovering-after.txt"
world_end

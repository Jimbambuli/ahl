#!/bin/bash
# Smoke test "usb": USB host devices in the device world (AHL 8.3 §8: USB portal), on the driver world.sh. The desktop's USB
# portal is a fake one (usbfake.py portal) on a session bus of the test's own; its devices' descriptors are files whose
# reads give what usbfs gives (no device of the machine; transfers are not tested: they need a real device).
#  - UsbService (FEATURE_USB_HOST: the portal has devices at the world's start) has its host devices from the portal through
#    the broker's ahl.HostUsb (frameworks-base-0038: UsbHostManager without /dev/bus/usb); before the user's yes an app sees
#    what the portal tells (vendor, product, names, version), no class, no configurations; hubs (the portal's parents of other
#    devices, a root hub: no parent) are not there, as AOSP leaves hubs out;
#  - the app usbtest (public SDK): openDevice without permission is refused (no question at the portal); requestPermission
#    is the portal's dialog (AcquireDevices, writable as the portal says the device is), its answer the app's: no -> not
#    granted; yes -> granted with the device's descriptors (configurations, interfaces, endpoints), openDevice hands the
#    app the portal's descriptor (getRawDescriptors reads it), the serial number, no second question;
#  - a HID boot keyboard (AOSP's deny list, known only from its descriptors): yes at the portal, refused by Android, the
#    device detached and released at the portal;
#  - devices that come and go at the portal: ATTACHED, DETACHED;
#  - world 2: the machine's xdg-desktop-portal (unchanged) natively with the fake's dialog: it lets a program of the host
#    enumerate the machine's devices (1.22.1: "all"): the feature, the machine's devices without root hubs (only listed: no
#    request, no device opened).
# usage: usb.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.usbtest
rm -rf $O/steps.txt $O/fake*.log $O/[ab]-*.txt $O/a-log $O/b-log $O/portals $O/dev
mark() { N0=$(applog $P | wc -l); }
since() { applog $P | tail -n +$((N0 + 1)) | grep -a 'USB ' | sed 's/.*\(USB .*\)/\1/'; }
step() {   # NAME REGEX [S]: a line of the app since mark comes within S seconds (default 20); the result in OUTDIR/steps.txt
  for i in $(seq $(( ${3:-20} * 10 ))); do since | grep -qE "$2" && { echo "$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done
  echo "$1 missing" >> $O/steps.txt; return 1
}
c() { local n=$(grep -c '^done ' $FL); echo "$*" >&7; for i in $(seq 50); do [ $(grep -c '^done ' $FL) -gt $n ] && break; sleep 0.1; done; }   # a command, done
app() { sh activity start-activity -n $P/.Main --es url "$1" >> $O/drive.txt 2>&1; }   # the running app's commands (a new intent)
run() { mark; app "$2"; step "$1" "USB done ${2##*,}\$" ${3:-30}; since > $O/a-$1.txt; }   # NAME COMMANDS [S]: until the last is done
calls() { grep -c "^call $1" $FL; }
stepped() { grep -qx "$1 ok" $O/steps.txt; }
has() { grep -qE -- "$2" $O/a-$1.txt; }

# the descriptors: device, configuration, interface (A, Z, Y: vendor class 0xff with 2 bulk endpoints; K: HID boot keyboard)
DA=12010002000000400912017a0001010203010902200001010080320904000002ff0000000705810240000007050202400000
DK=12010002000000080912027a00010102000109022200010100a032090400000103010100092111010001223f000705810308000a
DZ=12010002000000400912037a0001010200010902200001010080320904000002ff0000000705810240000007050202400000
DY=12010002000000400912047a0001010200010902200001010080320904000002ff0000000705810240000007050202400000
DH=12010002090000400000000000000000000109021900010100e000090400000109000000070581030100ff   # never read: hubs are not acquired
U=/dev/bus/usb/001
dev() { echo "add $1 $2 device-file=$U/$3 readable=true ${@:4}"; }   # ID DESCRIPTORS NUMBER KEY=VALUE...

# ---- world 1: the test's USB portal with a root hub, an external hub with a device, a device, a keyboard
dbus-daemon --config-file=$T/data/bus.conf --nofork --print-address=1 --address=unix:path=$O/bus > $O/bus.txt 2>&1 & WBD=$!
for i in $(seq 50); do [ -s $O/bus.txt ] && break; sleep 0.1; done
export DBUS_SESSION_BUS_ADDRESS=$(head -1 $O/bus.txt)
rm -f $O/ctl; mkfifo $O/ctl; FL=$O/fake.log; mkdir -p $O/dev
python3 -I $B/usbfake.py portal $O/dev < $O/ctl > $FL 2>&1 & FP=$!
exec 7> $O/ctl
for i in $(seq 100); do grep -q '^own ' $FL && break; sleep 0.1; done
c $(dev R $DH 001 writable=false ID_VENDOR_ID=1d6b ID_MODEL_ID=0002 ID_REVISION=0612 'ID_VENDOR_ENC=Linux\x20Foundation')
c $(dev H $DH 002 writable=false parent=R ID_VENDOR_ID=05e3 ID_MODEL_ID=0608 ID_REVISION=8537)
c $(dev A $DA 003 writable=true parent=R ID_VENDOR_ID=1209 ID_MODEL_ID=7a01 ID_REVISION=0100 'ID_VENDOR_ENC=AHL\x20Test' 'ID_MODEL_ENC=Testgeraet\x20A' ID_SERIAL_SHORT=AHL0001)
c $(dev K $DK 004 writable=true parent=R ID_VENDOR_ID=1209 ID_MODEL_ID=7a02 ID_REVISION=0100 'ID_VENDOR_ENC=AHL\x20Test' 'ID_MODEL_ENC=Tastatur')
c $(dev Y $DY 005 writable=false parent=H ID_VENDOR_ID=1209 ID_MODEL_ID=7a04 ID_REVISION=0100 'ID_VENDOR_ENC=AHL\x20Test' 'ID_MODEL_ENC=Testgeraet\x20Y')
world_start
install_apks $B/usbtest.apk
mark; start list $P/.Main --es url watch,list; step list 'USB done list' 30; since > $O/a-list.txt
# without permission: openDevice refused, the portal not asked
run open0 open:1209:7a01; calls AcquireDevices > $O/a-open0-calls.txt
# the request: the portal's dialog; no, yes
c answer no; run reqno request:1209:7a01,has:1209:7a01 90
c answer yes; run reqyes request:1209:7a01,has:1209:7a01,list 90
run open1 open:1209:7a01,open:1209:7a01
# the keyboard: yes at the portal, AOSP's deny list of its descriptors
c answer yes; run reqkbd request:1209:7a02,list 90
# a device the portal gives read only
c answer yes; run reqro request:1209:7a04 90
# devices that go and come
mark; c remove A; step detached 'USB detached 1209:7a01'
c $(dev Z $DZ 006 writable=true parent=R ID_VENDOR_ID=1209 ID_MODEL_ID=7a03 ID_REVISION=0100 'ID_VENDOR_ENC=AHL\x20Test' 'ID_MODEL_ENC=Testgeraet\x20Z')
step attached 'USB attached 1209:7a03'; since > $O/a-hotplug.txt
run after list
dumpsys usb > $O/a-dumpsys-usb.txt 2>&1
world_stop
cp $O/logcat.txt $O/a-logcat.txt; cp $O/broker.log $O/a-broker.log; mv $O/log $O/a-log
exec 7>&-; for i in $(seq 50); do kill -0 $FP 2>/dev/null || break; sleep 0.1; done; kill $FP 2>/dev/null; wait $FP 2>/dev/null

# ---- world 2: the machine's xdg-desktop-portal natively (its USB portal with the fake's dialog): the machine's devices, listed only
for d in /sys/bus/usb/devices/*; do [ -f $d/idVendor ] && echo "$(cat $d/idVendor):$(cat $d/idProduct)"; done > $O/b-sysfs.txt
dbus-daemon --config-file=$T/data/bus.conf --nofork --print-address=1 --address=unix:path=$O/bus > $O/bus.txt 2>&1 & WBD=$!
for i in $(seq 50); do [ -s $O/bus.txt ] && break; sleep 0.1; done
export DBUS_SESSION_BUS_ADDRESS=$(head -1 $O/bus.txt)
rm -f $O/ctl; mkfifo $O/ctl; FL=$O/fake2.log
python3 -I $B/usbfake.py impl $O/dev < $O/ctl > $FL 2>&1 & FP=$!
exec 7> $O/ctl
for i in $(seq 100); do grep -q '^own ' $FL && break; sleep 0.1; done
mkdir -p $O/portals
printf '[portal]\nDBusName=org.freedesktop.impl.portal.desktop.ahltest\nInterfaces=org.freedesktop.impl.portal.Usb\n' > $O/portals/ahltest.portal
printf '[preferred]\ndefault=ahltest\n' > $O/portals/portals.conf
XDG_DESKTOP_PORTAL_DIR=$O/portals /usr/libexec/xdg-desktop-portal -v > $O/portal.log 2>&1 & XP=$!
for i in $(seq 100); do gdbus call --session -d org.freedesktop.DBus -o /org/freedesktop/DBus -m org.freedesktop.DBus.NameHasOwner org.freedesktop.portal.Desktop 2>/dev/null | grep -q true && break; sleep 0.1; done
gdbus introspect --session -d org.freedesktop.portal.Desktop -o /org/freedesktop/portal/desktop > $O/b-introspect.txt 2>&1
world_start
install_apks $B/usbtest.apk
mark; start list2 $P/.Main --es url list; step list2 'USB done list' 30; since > $O/b-list.txt
world_stop
cp $O/logcat.txt $O/b-logcat.txt; cp $O/broker.log $O/b-broker.log; mv $O/log $O/b-log
kill $XP 2>/dev/null; wait $XP 2>/dev/null
exec 7>&-; for i in $(seq 50); do kill -0 $FP 2>/dev/null || break; sleep 0.1; done; kill $FP 2>/dev/null; wait $FP 2>/dev/null

DESC=$(echo $DA | tr A-F a-f); FL=$O/fake.log   # world 1's fake
chk "world 1: the feature usb.host, UsbManager" "has list 'USB feature host true manager true'"
chk "world 1: the portal's devices without the hubs (root hub, external hub), before the user's yes no class and no configurations" \
  "has list 'USB devices 3' && has list 'USB device 1209:7a01 name $U/003 class 0 mfg \"AHL Test\" product \"Testgeraet A\" version 1.00 configs 0 interfaces 0 endpoints 0' && has list 'USB device 1209:7a02 name $U/004 ' && has list 'USB device 1209:7a04 name $U/005 ' && ! has list '1d6b:0002|05e3:0608'"
chk "without permission: openDevice refused (UsbManager: null after the service's SecurityException), the portal not asked" "has open0 'USB open 1209:7a01 null' && grep -aq 'SecurityException: User has not given [0-9]*/$P permission to access device $U/003' $O/a-logcat.txt && [ \$(cat $O/a-open0-calls.txt) = 0 ]"
chk "the request asks the portal (its dialog), writable as the portal says: no -> not granted" \
  "grep -q '^call AcquireDevices A writable true' $FL && grep -q '^dialog A no' $FL && has reqno 'USB permission 1209:7a01 granted false' && has reqno 'USB has 1209:7a01 false'"
chk "yes -> granted, the answer's device with its descriptors (1 configuration, 1 interface, 2 endpoints)" \
  "grep -q '^dialog A yes' $FL && grep -q '^call FinishAcquireDevices A' $FL && has reqyes 'USB permission 1209:7a01 granted true device 1209:7a01 name $U/003 class 0 mfg \"AHL Test\" product \"Testgeraet A\" version 1.00 configs 1 interfaces 1 endpoints 2' && has reqyes 'USB has 1209:7a01 true'"
chk "after the yes the list has the device's descriptors" "has reqyes 'USB device 1209:7a01 .* configs 1 interfaces 1 endpoints 2'"
chk "openDevice: the portal's descriptor (getRawDescriptors reads it), the serial number, no second question" \
  "[ \$(grep -c 'USB open 1209:7a01 fd true descriptors $DESC serial AHL0001' $O/a-open1.txt) = 2 ] && [ \$(calls 'AcquireDevices A') = 2 ]"
chk "a HID boot keyboard: yes at the portal, refused by Android (AOSP's deny list), detached, released at the portal" \
  "grep -q '^dialog K yes' $FL && has reqkbd 'USB permission 1209:7a02 granted false' && has reqkbd 'USB detached 1209:7a02' && ! has reqkbd 'USB device 1209:7a02' && grep -q '^call ReleaseDevices K' $FL"
chk "a device the portal gives read only: asked read only, granted" "grep -q '^call AcquireDevices Y writable false' $FL && has reqro 'USB permission 1209:7a04 granted true device 1209:7a04 .* configs 1 interfaces 1 endpoints 2'"
for s in list open0 reqno reqyes open1 reqkbd reqro detached attached after; do chk "step $s" "stepped $s"; done
chk "devices that go and come: DETACHED, ATTACHED, the list" "has after 'USB devices 2' && has after 'USB device 1209:7a03 .* configs 0' && ! has after '1209:7a01|1209:7a02'"
chk "world 2: the machine's portal has its USB portal" "grep -q 'org.freedesktop.portal.Usb' $O/b-introspect.txt"
chk "world 2: the machine's portal lets a host program enumerate the machine's devices: the feature, devices of sysfs, no root hub, no dialog" \
  "grep -q 'USB feature host true' $O/b-list.txt && grep -q '^USB device ' $O/b-list.txt && ! grep -q '^USB device 1d6b:' $O/b-list.txt && [ -z \"\$(sed -n 's/^USB device \([0-9a-f:]*\) .*/\1/p' $O/b-list.txt | grep -vxFf $O/b-sysfs.txt)\" ] && ! grep -q '^dialog' $O/fake2.log"
world_end

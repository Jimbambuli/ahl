#!/bin/bash
# Smoke test "phone": the desktop's modem in the device world (AHL 8.3 §8: ModemManager), first step: SIM, network, signal and
# the own number, on the driver world.sh in a desktop session of the test's own. ModemManager is a fake one (devfake.py mm,
# ModemManager 1.24's interfaces) on a bus of the test's own as the world's system bus, never the machine's.
#  - the phone process (AOSP's TeleService, unchanged) has the modem through AHL's radio HAL (aosp/vendor/ahl/hal/radio on
#    AOSP's libminradio), which gets ModemManager's state from the modem helper (native/modem.c);
#  - world 1, a modem with a SIM: the features telephony, radio access, subscription and messaging (no calling or data; SMS:
#    the part sms), the device's abilities SMS only (owner's decision P4 of 18.12.2026: the product's first API level 35); the
#    app dev (public SDK) sees the SIM ready with its operator (MCC/MNC from the IMSI and the SIM's files, the service provider's
#    name), the network's operator and name, in service on LTE, the signal from ModemManager's measurements, the own number
#    (READ_PHONE_NUMBERS), one active subscription; the signal and the registration change as ModemManager's do (callbacks);
#    an app without READ_PHONE_STATE (dev2) gets neither the number nor the identifiers; no app holds the SMS role, though dev
#    qualifies (owner's decision P3 of 18.12.2026: the user chooses); the HAL's log never names the numbers;
#  - world 2, a modem without a SIM: the features, the device's abilities as in world 1, the SIM absent, no subscription (a listener of the default subscription
#    hears no service state then: TelephonyRegistry.idMatch, as on a device);
#  - world 3, ModemManager without a modem: no telephony feature, as a device without telephony (no SMS, no SMS role); the packages of the uid radio
#    (TeleService and TelephonyProvider) hidden at its start, no phone process (owner's decision P2 of 18.12.2026);
#    it runs first, world 1 starts on its data: there they are shown again;
#  - the phone process sets telephony's properties at the property service of the system's packages (owner's decision P1 of
#    18.12.2026; refused to other uids: the part starter), it does not crash.
# usage: phone.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.dev; HL=vendor.radio-ahl.log
rm -rf $O/steps.txt $O/fake*.log $O/[abc]-*.txt $O/[abc]-log
fake() {   # LOG SERVICE: the fake ModemManager (devfake.py SERVICE) on the bus OUTDIR/sysbus; its commands through c
  rm -f $O/ctl $O/sysbus; mkfifo $O/ctl; FL=$O/$1
  python3 -I $B/devfake.py $O/sysbus $2 < $O/ctl > $FL 2>&1 & FP=$!
  exec 7> $O/ctl
  await 30 grep -q '^bus ' $FL
}
c() { echo "$*" >&7; sleep 0.3; }   # a command of the fake (devfake.py runs it on its main loop)
mark() { N0=$(applog $P | wc -l); }
since() { applog $P | tail -n +$((N0 + 1)) | grep -a 'DEV '; }
step() {   # NAME REGEX [S]: a line of the app since mark comes within S seconds (default 10); the result in OUTDIR/steps.txt
  for i in $(seq $(( ${3:-10} * 10 ))); do since | grep -qE "$2" && { echo "$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done
  echo "$1 missing" >> $O/steps.txt; return 1
}
stepped() { grep -qx "$1 ok" $O/steps.txt; }
# COMMANDS: a new activity runs them (Main), in a task of its own (one that watches stays)
run() { sh activity start-activity -f 0x18000000 -n $P/io.github.jimbambuli.ahl.dev.Main --es url "$1" >> $O/drive.txt 2>&1; }
# state NAME FILE: the app's telephony state (Tel "state") into OUTDIR/FILE
state() { mark; run telstate; step $1 'DEV done telstate' 30; since > $O/$2; }
WENV="--setenv DBUS_SYSTEM_BUS_ADDRESS unix:path=$O/sysbus"

# ---- world 3: ModemManager without a modem; its data stays for world 1
fake fake3.log mmnone
world_start $WENV
install_apks $B/dev.apk
state state3 c-state.txt
mark; run telrole; step role3 'DEV tel role = ' 30; since > $O/c-role.txt
dumpsys activity processes > $O/c-processes.txt 2>&1
sh package list packages -U > $O/c-installed.txt 2>&1; sh package list packages -u -U > $O/c-all.txt 2>&1
WKEEP=1 world_stop
cp $O/logcat.txt $O/c-logcat.txt; cp $O/broker.log $O/c-broker.log; mv $O/log $O/c-log
kill $FP 2>/dev/null; exec 7>&-; wait $FP 2>/dev/null

# ---- world 1: a modem with a SIM, registered at home on LTE, on world 3's data
fake fake1.log mm
WH=$H world_start $WENV
install_apks $B/dev.apk
# the operator's names and the cell need the location (ServiceState without it: sanitized, as AOSP gives it to apps)
for p in READ_PHONE_STATE READ_PHONE_NUMBERS ACCESS_FINE_LOCATION; do sh package grant $P android.permission.$p >> $O/drive.txt 2>&1; done
sh location set-location-enabled true >> $O/drive.txt 2>&1
# the SIM's records are loaded and the network registered: the app's callbacks (watch) say so
mark; run telwatch; step watch 'DEV tel watch = ok' 30
step in-service 'DEV tel cb service 0 Testnet, Switzerland ' 90
step signal-first 'DEV tel cb signal [1-4] ' 30
step loaded 'DEV tel subs changed [0-9]+' 60
sleep 2; state state a-state.txt
# ModemManager's signal and registration change
mark; c rsrp -125; step signal-weak 'DEV tel cb signal 1 .*rsrp=-125' 30
mark; c gpp RegistrationState 0; step out-of-service 'DEV tel cb service 1 ' 30
mark; c gpp RegistrationState 5; step roaming 'DEV tel cb service 0 .* roaming true' 30
# an app without READ_PHONE_STATE: dev2 (no permissions); dev qualifies for the SMS role and holds it not (P3)
install_apks $B/dev2.apk
P1=$P; P=$P1"2"; state state-noperm a-noperm.txt; P=$P1
sh role get-role-holders android.app.role.SMS > $O/a-smsrole.txt 2>&1
# ModemManager goes (its bus name released) and comes back: the HAL keeps serving, out of service meanwhile
c die org.freedesktop.ModemManager1; sleep 5; c back org.freedesktop.ModemManager1; sleep 5
dumpsys telephony.registry > $O/a-registry.txt 2>&1
dumpsys activity processes > $O/a-processes.txt 2>&1
sh package list packages -U > $O/a-installed.txt 2>&1
world_stop
cp $WL/$HL $O/a-hal.log 2>/dev/null; cp $O/logcat.txt $O/a-logcat.txt; cp $O/broker.log $O/a-broker.log; mv $O/log $O/a-log
kill $FP 2>/dev/null; exec 7>&-; wait $FP 2>/dev/null

# ---- world 2: a modem without a SIM
fake fake2.log mmnosim
world_start $WENV
install_apks $B/dev.apk
for p in READ_PHONE_STATE READ_PHONE_NUMBERS ACCESS_FINE_LOCATION; do sh package grant $P android.permission.$p >> $O/drive.txt 2>&1; done
sh location set-location-enabled true >> $O/drive.txt 2>&1
mark; run telwatch; step watch2 'DEV tel watch = ok' 30
sleep 10; state state2 b-state.txt
world_stop
cp $WL/$HL $O/b-hal.log 2>/dev/null; cp $O/logcat.txt $O/b-logcat.txt; mv $O/log $O/b-log
kill $FP 2>/dev/null; exec 7>&-; wait $FP 2>/dev/null

A=$O/a-state.txt
chk "world 1: features telephony and messaging, no calling or CDMA" "grep -q 'DEV tel features true false true false false' $A"
chk "world 1: the device's abilities: SMS, no calls, no mobile data (P4)" "grep -q 'DEV tel capable = true false false' $A && grep -q 'DEV tel legacy = true false' $A"
for s in watch in-service signal-first loaded state signal-weak out-of-service roaming state-noperm role3; do chk "step $s" "stepped $s"; done
chk "world 1: SIM ready" "grep -q 'DEV tel sim = 5' $A"
chk "world 1: the SIM's operator from IMSI and SIM files, its name" "grep -q 'DEV tel simop = 22801/Testnet SIM/ch' $A"
chk "world 1: the network's operator and name" "grep -q 'DEV tel netop = 22801/Testnet, Switzerland/ch' $A"
chk "world 1: in service on LTE (the voice network's type is the feature calling's: unsupported without it, P4)" \
  "grep -q 'DEV tel service = 0 22801' $A && grep -q 'DEV tel cells = CellInfoLte true ' $A && grep -q 'DEV tel voicetype = UnsupportedOperationException .*telephony.calling' $A"
chk "world 1: the own number" "grep -q 'DEV tel line1 = +41790000001' $A"
chk "world 1: the signal from ModemManager's LTE values" "grep -qE 'DEV tel signal = [1-4] \\[CellSignalStrengthLte: rssi=-7[01] rsrp=-95 rsrq=-10 rssnr=12 ' $A"
chk "world 1: one active subscription in slot 0" "grep -qE 'DEV tel subs = [0-9]+ 0 ' $A"
chk "world 1: an app without READ_PHONE_STATE gets no own number and no identifiers" "grep -q 'DEV tel line1 = SecurityException' $O/a-noperm.txt && grep -q 'DEV tel imei = SecurityException' $O/a-noperm.txt && grep -q 'DEV tel imsi = SecurityException' $O/a-noperm.txt"
chk "world 1: the SMS role: no holder, though dev qualifies (P3: the user chooses)" "! grep -q 'io.github' $O/a-smsrole.txt"
chk "world 1: the phone process runs (uid radio)" "grep -q 'com.android.phone/1001' $O/a-processes.txt"
chk "world 1: the HAL served and its log names no number, ICCID or IMSI" "grep -aq 'ahl_radio: serving' $O/a-logcat.txt && ! grep -aE 'ahl_radio|ahl_modem' $O/a-logcat.txt $O/a-hal.log | grep -qE '41790000001|8941000000000000001|228010000000001'"
# the radio HAL never aborts (R12D b1-b4: an empty cell identity out of service, libminradio's CHECK, a restart loop): one start
# per world, also out of service, without a SIM and while ModemManager is gone
chk "the radio HAL: no abort, one start in world 1 (ModemManager gone and back) and in world 2 (no SIM)" \
  "! grep -aq 'F ahl_radio\|>>> /vendor/bin/hw/android.hardware.radio-service.ahl <<<' $O/a-logcat.txt $O/b-logcat.txt && [ \$(grep -ac 'ahl_radio: serving' $O/a-logcat.txt) = 1 ] && [ \$(grep -ac 'ahl_radio: serving' $O/b-logcat.txt) = 1 ] && ! grep -q 'hals: vendor.radio-ahl exited' $O/a-broker.log"
chk "world 2: features telephony" "grep -q 'DEV tel features true false true ' $O/b-state.txt && grep -q 'DEV tel capable = true false false' $O/b-state.txt && grep -q 'DEV tel legacy = true false' $O/b-state.txt"
chk "world 2: no SIM" "grep -q 'DEV tel sim = 1' $O/b-state.txt"
chk "world 2: no subscription" "grep -qE 'DEV tel subs = ?\$' $O/b-state.txt"
chk "world 3: no telephony feature, no SMS, calls or mobile data, no SMS role (P4)" "grep -q 'DEV tel features false ' $O/c-state.txt && grep -q 'DEV tel capable = false false false' $O/c-state.txt && grep -q 'DEV tel legacy = false false' $O/c-state.txt && grep -q 'DEV tel role = false false null' $O/c-role.txt"
chk "world 3: the packages of the uid radio hidden at its start (not installed for the user, kept), no phone process" \
  "grep -q '^package:com.android.phone uid:1001' $O/c-all.txt && ! grep -q 'uid:1001$' $O/c-installed.txt && grep -q 'system services: com.android.phone hidden: the world has no modem' $O/c-broker.log && ! grep -q 'com.android.phone/1001' $O/c-processes.txt"
chk "world 1: on world 3's data, shown again" \
  "grep -q 'system services: com.android.phone shown: the world has a modem' $O/a-broker.log && grep -q '^package:com.android.phone uid:1001' $O/a-installed.txt"
chk "world 1: the phone process sets telephony's properties: none refused, it does not crash" \
  "grep -aq 'ahl_property_area: serving /dev/socket/property_service_apps' $O/a-log/device.log && ! grep -aq 'permission denied to set .* from uid 1001 ' $O/a-log/device.log && ! grep -aq 'Process: com.android.phone' $O/a-logcat.txt"
world_end

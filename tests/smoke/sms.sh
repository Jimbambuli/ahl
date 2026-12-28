#!/bin/bash
# Smoke test "sms": SMS through the desktop's modem in the device world, on world.sh in a test desktop session with a fake ModemManager (devfake.py mm) on the test's own bus; TeleService sends/receives through AHL's radio HAL and the modem helper.
# Device is SMS-capable but not voice/data capable; no app holds the SMS role until the user chooses, so dev (qualifies) sees no identifiers or number; sending (extended alphabet, long text, status report, data SMS refused, failure) and receiving (long, UCS-2, delayed parts); after the role is given, SMS_DELIVER and TelephonyProvider storage; the HAL's log names no number or text.
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.dev; HL=vendor.radio-ahl.log; FL=$O/fake.log
rm -rf $O/steps.txt $O/fake.log $O/[a-z]*-*.txt
rm -f $O/ctl $O/sysbus; mkfifo $O/ctl
python3 -I $B/devfake.py $O/sysbus mm < $O/ctl > $FL 2>&1 & FP=$!
exec 7> $O/ctl
await 30 grep -q '^bus ' $FL
c() { echo "$*" >&7; sleep 0.3; }   # a command of the fake (devfake.py runs it on its main loop)
mark() { N0=$(applog $P | wc -l); }
since() { applog $P | tail -n +$((N0 + 1)) | grep -a 'DEV '; }
step() {   # NAME REGEX [S]: a line of the app since mark comes within S seconds (default 20); the result in OUTDIR/steps.txt
  for i in $(seq $(( ${3:-20} * 10 ))); do since | grep -qE "$2" && { echo "$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done
  echo "$1 missing" >> $O/steps.txt; return 1
}
stepped() { grep -qx "$1 ok" $O/steps.txt; }
# COMMANDS: a new activity runs them (Main), in a task of its own
run() { sh activity start-activity -f 0x18000000 -n $P/io.github.jimbambuli.ahl.dev.Main --es url "$1" >> $O/drive.txt 2>&1; }
app() { applog $P | grep -a 'DEV '; }

world_start --setenv DBUS_SYSTEM_BUS_ADDRESS unix:path=$O/sysbus
install_apks $B/dev.apk
# the permissions of sending and receiving only (READ_SMS would give the number)
for p in SEND_SMS RECEIVE_SMS; do sh package grant $P android.permission.$p >> $O/drive.txt 2>&1; done
# the SIM's records are loaded and the network registered: the app's callbacks say so (cell and service state callbacks need the location)
mark; run telwatch; step watch 'DEV tel listen = ok' 30; step inservice 'DEV tel listener service 0' 90; step loaded 'DEV tel subs changed [0-9]+' 60
sleep 2
sh role get-role-holders android.app.role.SMS > $O/a-role.txt 2>&1
mark; run telstate,telrole,telhal; step state 'DEV done telhal' 60; since > $O/a-state.txt

# ---- sending
mark; run telsend; step send 'DEV tel answer one result' 60
mark; run telmulti; step multi 'DEV tel answer part1 result' 60
mark; run telreport; step report 'DEV tel report handedover' 60
mark; run teldatasms; step data 'DEV tel answer data result' 60
c fail 1; mark; run telsend; step fail 'DEV tel answer one result' 60; c fail 0
since > $O/b-failed.txt; app > $O/b-send.txt

# ---- receiving (dev is not the default SMS app: SMS_RECEIVED; without one SMS_DELIVER goes to every receiver, whose storing needs READ_SMS, given now)
sh package grant $P android.permission.READ_SMS >> $O/drive.txt 2>&1
mark; c sms +12025550109 beforehand; step recv 'DEV tel received .* text beforehand' 60
mark; c sms +12025550109 "$(printf 'long%.0s' $(seq 60))"; step recv7 'DEV tel received .* length 240' 60
mark; c sms SenderCo "Ελλάδα 😀 $(printf 'ж%.0s' $(seq 80))"; step recvucs2 'DEV tel received .* from SenderCo' 60
mark; c smsparts +12025550109 "in pieces"; step recvparts 'DEV tel received .* text in pieces' 60
app > $O/c-received.txt

# ---- the user chooses dev as the SMS app (Settings' default apps; the role's request dialog is the same RoleManager call)
sh role add-role-holder android.app.role.SMS $P >> $O/drive.txt 2>&1
mark; run telrole,telstate; step chosen 'DEV done telstate' 60; since > $O/d-chosen.txt
mark; c sms +12025550109 handedover; step delivered 'DEV tel delivered = ' 60
sleep 2; mark; run telinbox; step inbox 'DEV tel inbox = ' 30; since > $O/d-inbox.txt
c messages; sleep 1
dumpsys activity processes > $O/processes.txt 2>&1
world_stop
cp $WL/$HL $O/hal.log 2>/dev/null; cp $O/logcat.txt $O/e-logcat.txt
kill $FP 2>/dev/null; exec 7>&-; wait $FP 2>/dev/null

A=$O/a-state.txt S=$O/b-send.txt R=$O/c-received.txt
for s in watch inservice loaded state send multi report data fail recv recv7 recvucs2 recvparts chosen delivered inbox; do chk "step $s" "stepped $s"; done
chk "features telephony and messaging, no calling (no CDMA)" "grep -q 'DEV tel features true false true false false' $A"
chk "the device sends and receives SMS, has no calls and no mobile data (P4: first API level 35)" "grep -q 'DEV tel capable = true false false' $A"
chk "the SMS role: there, no holder though dev qualifies (P3)" "grep -q 'DEV tel role = true false null' $A && ! grep -q 'io.github' $O/a-role.txt"
chk "... dev gets neither the identifiers nor the number" \
  "grep -q 'DEV tel imei = SecurityException' $A && grep -q 'DEV tel imsi = SecurityException' $A && grep -q 'DEV tel iccid = SecurityException' $A && grep -q 'DEV tel line1 = SecurityException' $A && grep -q 'DEV tel number = SecurityException' $A"
chk "... nor the radio HAL's services (the phone process' alone)" "grep -q 'DEV tel hal = none none' $A"
chk "sent: a text with the default alphabet's extension to ModemManager, answered" \
  "grep -q \"^sms Send .* +12025550123 'Café €'\" $FL && grep -q 'DEV tel answer one result -1 3gpp next false' $S"
chk "a long text: one message of 200 characters to ModemManager, both of Android's parts answered" \
  "grep -q \"^sms Send .* +12025550123 '$(printf 'x%.0s' $(seq 200))'\" $FL && grep -q 'DEV tel answer part0 result -1 ' $S && grep -q 'DEV tel answer part1 result -1 ' $S && [ \$(grep -c '^sms Send .* +12025550123 .xxx' $FL) = 1 ]"
chk "a status report: the delivery intent gets the SMS-STATUS-REPORT (TP-Status 0: received)" \
  "grep -q \"Messaging Create .*'delivery-report-request': True\" $FL && grep -q 'DEV tel report handedover result -1 status 0 report true' $S"
chk "a data SMS fails clearly: ModemManager sends no port (RESULT_RIL_REQUEST_NOT_SUPPORTED)" "grep -q 'DEV tel answer data result 114 ' $S && ! grep -q \"'data': b'.\" $FL"
chk "ModemManager failing: a failure (RESULT_RIL_GENERIC_ERROR)" "grep -q 'DEV tel answer one result 124 ' $O/b-failed.txt"
chk "every sent SMS object deleted at ModemManager" "[ \$(grep -c '^Messaging Create' $FL) = \$(grep -c '^Messaging Delete' $FL) ]"
chk "received: sender, SMSC and time as ModemManager has them" \
  "grep -qE 'DEV tel received $P pid [0-9]+ parts 1 from \\+12025550109 at 1796036400000 length 10 sub [0-9]+ smsc \\+447700900900 text beforehand' $R"
chk "... a long one in the default alphabet in two parts" "grep -qE 'DEV tel received .* parts 2 from \\+12025550109 .* length 240 .* text (long){60}\$' $R"
chk "... one in UCS-2 from a name in two parts" "grep -qE 'DEV tel received .* parts 2 from SenderCo .* text Ελλάδα 😀 (ж){80}\$' $R"
chk "... one whose parts ModemManager receives over a second, once complete" "[ \$(grep -c 'text in pieces' $R) = 1 ]"
# (Telephony.Sms.getDefaultSmsPackage in the app stays null for dev: SmsApplication finds its WAP push and cell broadcast app ops not allowed; the role's holder is RoleManager's)
chk "the user's choice: dev holds the SMS role, its app ops give it the identifiers (AOSP's role)" "grep -q 'DEV tel role = true true ' $O/d-chosen.txt && grep -q 'DEV tel imei = 350000000000006' $O/d-chosen.txt"
chk "... it gets SMS_DELIVER and stores the message in TelephonyProvider" \
  "applog $P | grep -qE 'DEV tel delivered = \\+12025550109 handedover content://sms/(inbox/)?[1-9]' && grep -q '1 +12025550109 handedover' $O/d-inbox.txt"
chk "the HAL's log names no number or text, the phone process does not crash" \
  "grep -aq 'ahl_radio: SMS [0-9]* to ModemManager' $O/e-logcat.txt && ! grep -aE 'ahl_radio|ahl_modem' $O/e-logcat.txt $O/hal.log | grep -qE '4477009|1202555|Café|beforehand|handedover|SenderCo' && ! grep -aq 'Process: com.android.phone' $O/e-logcat.txt"
world_end

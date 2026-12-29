#!/bin/bash
# Smoke test "nfc": the desktop's contactless reader in the device world on world.sh: AOSP's NFC app on AHL's NFC HAL on a pcscd of the test's own with
# virtual readers and made-up cards (pcscfake.py, AHL_TEST_PCSC: tools/test-pcscd.sh's directory). Never the machine's pcscd.
# World 1 has a contactless reader (reader mode, dispatch, technologies, NDEF written, the reader left alone), world 2 a contact reader alone,
# world 3 is world 2's next start with a contactless reader.
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.dev; rm -rf $O/steps.txt $O/fake*.log $O/[abc]-*.txt $O/[abc]-log
fake() {   # LOG [NAME]: pcscfake.py; its commands through c
  rm -f $O/ctl; mkfifo $O/ctl; FL=$O/$1
  python3 -I $B/pcscfake.py $O $AHL_TEST_PCSC $2 < $O/ctl > $FL 2>&1 & FP=$!
  exec 7> $O/ctl
  await 30 grep -q '^ready' $FL; sleep 1
}
fake_end() { exec 7>&-; wait $FP 2>/dev/null; }
c() {   # a command of the fake; its answer in ANSWER
  local n=$(grep -c '^state' $FL); echo "$*" >&7
  for i in $(seq 50); do [ $(grep -c '^state' $FL) -gt $n ] && break; sleep 0.1; done; ANSWER=$(grep '^state' $FL | tail -1)
}
note() { echo "$1 ok" >> $O/steps.txt; }
alone() { c alone; [[ $ANSWER = *" $2" ]] && note $1; }   # NAME CODE: what an exclusive connection to the card gets (00000000: nobody holds it)
mark() { N0=$(applog $P | wc -l); }
since() { applog $P | tail -n +$((N0 + 1)) | grep -a 'DEV '; }
step() {   # NAME REGEX [S]: a line of the app since mark comes within S seconds (default 10); the result in OUTDIR/steps.txt
  for i in $(seq $(( ${3:-10} * 10 ))); do since | grep -qE "$2" && { note $1; return 0; }; sleep 0.1; done
  echo "$1 missing" >> $O/steps.txt; return 1
}
stepped() { grep -qx "$1 ok" $O/steps.txt; }
stop() { sh activity force-stop $P; sleep 0.5; }   # its windows' reader mode and dispatch end with it (a window beside another stays resumed)
run() { sh activity start-activity -f 0x18000000 -n $P/$P.Main --es url "$1" >> $O/drive.txt 2>&1; }
gone() { c untag; sleep 1; }
adapter() { for i in $(seq 200); do sh nfc status 2>/dev/null | grep -qw $1 && return 0; sleep 0.1; done; return 1; }   # enabled|disabled
WENV="--setenv PCSCLITE_CSOCK_NAME $O/pcscd.comm"

fake fake1.log
WORLD_MAX_S=420 world_start $WENV
install_apks $B/dev.apk
adapter enabled; sh nfc status > $O/a-status.txt 2>&1
c tag ntag; sleep 1; alone alone-before 00000000; gone   # no window yet
mark; run nfcstate; step state 'DEV done nfcstate' 30; since > $O/a-state.txt
mark; run nfcreaderall; step readerall 'DEV done nfcreaderall'
for k in ntag desfire typeb mfc icode blank; do
  mark; c tag $k; step reader-$k 'nfc techs done' 20; since > $O/a-reader-$k.txt; c text $k; echo "$ANSWER" > $O/a-text-$k.txt
  [ $k = ntag ] && alone shared 8010000b
  gone
done
stop; mark; run nfcfg; step fg 'DEV done nfcfg'; c tag ntag; step fg-tag 'nfc new (TAG|NDEF)_DISCOVERED'; sleep 1; since > $O/a-fg.txt; gone
stop; mark; run nfcfgmime; step fgmime 'DEV done nfcfgmime'; c tag ntag; step fgmime-manifest 'nfc manifest .* NDEF_DISCOVERED'; gone
for k in ntag desfire typeb blank; do
  stop; mark; run 0; step plain-$k 'DEV done 0'; c tag $k; step manifest-$k "nfc manifest $P [A-Z]*_DISCOVERED"; sleep 1.5; since > $O/a-manifest-$k.txt; gone
  [ $k = ntag ] && { mark; run nfcagain; step again 'nfc again = '; since > $O/a-again.txt; }
done
sh activity force-stop $P; for i in $(seq 100); do grep 'nfc: .*window is shown' $O/broker.log | tail -1 | grep -q "no app's" && break; sleep 0.1; done; sleep 0.5
c tag ntag; sleep 1; alone alone-after 00000000
c hold 1; mark; run nfcreaderall; step held-app 'DEV done nfcreaderall'; sleep 2; since | grep -q 'nfc reader tag' || note held-none
c hold 0; step held-freed 'nfc reader tag' 5
c lock 1; sleep 7; mark; c lock 0; step lock-freed 'nfc reader tag' 10; gone   # the stack's presence checks have no answer meanwhile
sh nfc disable-nfc >> $O/drive.txt 2>&1; adapter disabled; c tag ntag; sleep 2; alone off-alone 00000000
mark; run nfcstate; step off 'nfc enabled = false'
sh nfc enable-nfc >> $O/drive.txt 2>&1; adapter enabled; gone; stop; mark; run nfcreaderall; step on-app 'DEV done nfcreaderall'; c tag ntag; step on 'nfc reader tag' 15; gone
c down; sleep 2; c up; mark; c tag ntag; step pcscd-back 'nfc reader tag' 15; gone
dumpsys nfc > $O/a-dumpsys.txt 2>&1; dumpsys activity processes > $O/a-procs.txt 2>&1
world_stop
cp $O/logcat.txt $O/a-logcat.txt; cp $O/broker.log $O/a-broker.log; mv $O/log $O/a-log; fake_end

fake fake2.log -
world_start $WENV
install_apks $B/dev.apk
mark; run nfcstate; step none 'DEV done nfcstate' 30; since > $O/b-state.txt
dumpsys activity processes > $O/b-procs.txt 2>&1; sh package list packages > $O/b-packages.txt 2>&1
WKEEP=1 world_stop
cp $O/logcat.txt $O/b-logcat.txt; cp $O/broker.log $O/b-broker.log; mv $O/log $O/b-log; fake_end

fake fake3.log
WH=$H world_start $WENV
adapter enabled && note later; mark; run nfcreaderall; step later-app 'DEV done nfcreaderall'; c tag ntag; step later-tag 'nfc reader tag'
helper_box ahl_nfc > $O/c-box.txt; helper_end ahl_nfc vendor.nfc-ahl; HE=$?
world_stop
cp $O/logcat.txt $O/c-logcat.txt; cp $O/broker.log $O/c-broker.log; mv $O/log $O/c-log; fake_end

r() { grep -qE "$2" $O/a-reader-$1.txt; }   # KIND REGEX: a line of the reader mode's
hex() { printf "$1" | od -An -tx1 | tr -d ' \n'; }
chk "a contactless reader: the feature nfc, NfcAdapter, on" "stepped state && grep -q 'nfc feature true adapter true' $O/a-state.txt && grep -q 'nfc enabled = true' $O/a-state.txt"
for k in ntag desfire typeb mfc icode blank; do chk "reader mode: a tag of the kind $k" "stepped reader-$k"; done
chk "... NTAG: NfcA, MifareUltralight, Ndef, its message" "r ntag 'tag 04a1b2c3d4e580 .NfcA, MifareUltralight, Ndef. ndef ahldev://one.x=1' && r ntag 'nfca atqa 4400 sak 0'"
chk "... a page written and read, the version by the reader's transparent exchange" "r ntag 'ultralight = . 01020304 version 0004040201000f03'"
chk "... DESFire: IsoDep and its message; an APDU, 256 bytes, historical bytes" "r desfire 'IsoDep' && r desfire 'ndef ahldev://desfire' && r desfire 'isodep = 07089000 long 258 max 261 history 80'"
chk "... no command of an app reaches the reader (class FF)" "r desfire 'command = 6e00'"
chk "... type B: IsoDep, NfcB" "r typeb 'IsoDep' && r typeb 'NfcB' && r typeb 'nfcb application 00112233 protocol 778181'"
chk "... MIFARE Classic: its message, a wrong key, the right one, a block written and read" "r mfc 'ndef ahldev://mfc' && r mfc 'classic wrong key = false' && r mfc 'classic = 1024 true 55000000000000000000000000000000'"
chk "... ISO 15693: NfcV, its message, a block" "r icode 'NfcV' && r icode 'ndef ahldev://icode' && r icode 'nfc v = 00e1400e00'"
for k in ntag desfire mfc icode; do chk "... NDEF written to $k is on the card" "r $k 'write new = ahldev://written text/plain:.enby Android' && grep -q $(hex ahldev://written) $O/a-text-$k.txt"; done
chk "... a blank tag formatted" "r blank 'format = formatted' && grep -q $(hex ahldev://formatted) $O/a-text-blank.txt"
chk "foreground dispatch: the app on top alone" "stepped fg-tag && ! grep -q 'nfc manifest' $O/a-fg.txt"
chk "... with a filter that does not match: the manifest's activity" "stepped fgmime-manifest"
chk "NDEF_DISCOVERED by the manifest, with the message" "grep -q 'NDEF_DISCOVERED ahldev://one?x=1 null messages 1' $O/a-manifest-ntag.txt && grep -q 'NDEF_DISCOVERED ahldev://desfire' $O/a-manifest-desfire.txt"
chk "TECH_DISCOVERED (IsoDep), TAG_DISCOVERED (any)" "grep -q 'TECH_DISCOVERED' $O/a-manifest-typeb.txt && grep -q 'TAG_DISCOVERED' $O/a-manifest-blank.txt"
chk "a tag that left cannot be read" "grep -qE 'nfc again = (TagLost|IOException|SecurityException)' $O/a-again.txt"
chk "no app's window: the card is free for another program alone; with one it is shared" "stepped alone-before && stepped shared && stepped alone-after"
chk "a card another program holds alone: none for Android, there once it is free" "stepped held-none && stepped held-freed"
chk "a card another program is in a transaction with for longer than a card takes: given up, there again once it is free" "grep -q 'ahl_nfc: no answer for 5 s: the card is given up' $O/a-log/vendor.nfc-ahl.log && stepped lock-freed"
chk "NFC off: the reader is left alone; on again: tags" "stepped off && stepped off-alone && stepped on"
chk "pcscd and its readers gone and back: tags again" "stepped pcscd-back"
chk "nothing sent to the contact reader's card" "! grep -q '^apdu contact' $O/fake1.log $O/fake2.log"
chk "the NFC helper's sandbox: no privilege, no network, of the desktop pcscd's socket alone, no file of the user's or the world's" \
  "grep -qE '^CapPrm=0+ CapBnd=0+ NoNewPrivs=1 Seccomp=2 net=lo, mounts $O/pcscd.comm +strays usr *$' $O/c-box.txt"
chk "the NFC helper ends: the HAL with it, both start again" "[ $HE = 0 ]"
chk "the NFC HAL and the NFC app: one start each, no crash" \
  "[ \$(grep -c 'hals: started vendor.nfc-ahl ' $O/a-broker.log) = 1 ] && [ \$(grep -c 'Start proc .*com.android.nfc/' $O/a-logcat.txt) = 1 ] && ! grep -aqE 'FATAL EXCEPTION|Fatal signal|>>> .*nfc.* <<<' $O/a-logcat.txt"
chk "no contactless reader: no feature, NfcAdapter null, no NFC app and no HAL" \
  "stepped none && grep -q 'nfc feature false adapter false' $O/b-state.txt && ! grep -q 'com.android.nfc' $O/b-procs.txt $O/b-packages.txt && ! grep -q 'started vendor.nfc-ahl' $O/b-broker.log && ! grep -q 'Start proc .*com.android.nfc/' $O/b-logcat.txt"
chk "its next start with one: NFC is on, its app persistent, a tag" "stepped later && stepped later-tag && grep -q 'Start proc .*com.android.nfc/1027 for added application' $O/c-logcat.txt"
world_end

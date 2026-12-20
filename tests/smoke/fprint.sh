#!/bin/bash
# Smoke test "fprint": the desktop's fingerprint reader in the device world (AHL 8.3 §8: fprintd), on the driver world.sh in a
# desktop session of the test's own. fprintd is a fake one (devfake.py fprint, fprintd 1.94's interfaces: one device, the
# user's fingers right index and left thumb) on a bus of the test's own as the world's system bus, never the machine's.
#  - FingerprintService (unchanged but for frameworks-base-0041) has the reader through AHL's fingerprint HAL
#    (aosp/vendor/ahl/hal/fingerprint, IFingerprint/default), which gets fprintd's answers from the fingerprint helper
#    (native/fprint.c);
#  - world 1, a reader: the feature fingerprint (only with a reader of fprintd, as telephony with a modem); the fingers
#    enrolled at the desktop are Android's (owner's decision F1 of 18.12.2026: the HAL's enrollments are taken, none removed
#    at fprintd); FingerprintManager without a CryptoObject (decision F2): no match, a help, a match; while Android verifies
#    the device is claimed (Device.Claim, decision F3), released after a match and a cancel; a device another program of the
#    desktop holds: the sensor unavailable; fprintd ends while verifying, the device goes: the sensor unavailable, the HAL
#    keeps serving; an app without USE_BIOMETRIC gets nothing;
#    The sensor is WEAK (coordinator's decision of 18.12.2026: the match is the host's): canAuthenticate(BIOMETRIC_STRONG)
#    is HW_NOT_PRESENT (12), BIOMETRIC_WEAK 0.
#    BiometricPrompt (owner's decision F4 a of 18.12.2026): its dialog is AhlDesktopFiles' DesktopBiometricPrompt, an
#    Android dialog in a window of its own (SystemUI's AuthController on a device; its dump: what it shows). The sensor
#    starts once the dialog shows (fprintd asked only then); AOSP's texts (the app's title, subtitle, description,
#    negative button; "Touch the fingerprint sensor", "Not recognized"); a match: succeeded, the dialog gone, the device
#    released; the app's negative button: its listener; Cancel (no negative button of the app), Back and the desktop
#    closing the dialog's window (DesktopTasks' close: the task removed): the user cancelled (10); the app cancels: the
#    dialog goes (5); BIOMETRIC_STRONG only: 12 at once, no dialog, fprintd not asked; five failures in the dialog: its
#    lockout message, then the lockout (7), and while locked out 7 at once without a dialog, for FingerprintManager too,
#    and still after 30 s (a weak sensor's lockout ends with a strong authentication only, AOSP; this world has no screen
#    lock: until the world's next start); an app cannot start the dialog itself (SecurityException: not exported);
#  - world 2, on world 1's data: the left thumb removed at the desktop: Android has one finger left; world 1's lockout
#    ended with it; FingerprintManager: five failures lock out (released), a request meanwhile gets the lockout;
#  - world 3, a system bus without fprintd: no feature, no sensor, as a device without a reader (BiometricPrompt: 12 at
#    once, no dialog); the HAL started with the others does not crash.
# usage: fprint.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.dev; HL=vendor.fingerprint-ahl.log
rm -rf $O/steps.txt $O/fake*.log $O/[abc]-*.txt $O/[abc]-log
fake() {   # LOG [SERVICE]: the fake fprintd (devfake.py SERVICE; none: a bus without it) on the bus OUTDIR/sysbus; its commands through c
  rm -f $O/ctl $O/sysbus; mkfifo $O/ctl; FL=$O/$1
  python3 -I $B/devfake.py $O/sysbus $2 < $O/ctl > $FL 2>&1 & FP=$!
  exec 7> $O/ctl
  for i in $(seq 100); do grep -q '^bus ' $FL && break; sleep 0.1; done
}
c() { echo "$*" >&7; sleep 0.3; }   # a command of the fake (devfake.py runs it on its main loop)
mark() { N0=$(applog $P | wc -l); F0=$(wc -l < $FL); }
since() { applog $P | tail -n +$((N0 + 1)) | grep -a 'DEV '; }
fsince() { tail -n +$((F0 + 1)) $FL; }   # the fake's lines since mark
step() {   # NAME REGEX [S]: a line of the app since mark comes within S seconds (default 10); the result in OUTDIR/steps.txt
  for i in $(seq $(( ${3:-10} * 10 ))); do since | grep -qE "$2" && { echo "$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done
  echo "$1 missing" >> $O/steps.txt; return 1
}
fstep() {   # NAME REGEX [N [S]]: the fake's Nth line (default 1) since mark matching REGEX comes within S seconds (default 10)
  for i in $(seq $(( ${4:-10} * 10 ))); do [ $(fsince | grep -cE "$2") -ge ${3:-1} ] && { echo "$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done
  echo "$1 missing" >> $O/steps.txt; return 1
}
stepped() { grep -qx "$1 ok" $O/steps.txt; }
free() { mark; c state; fstep "$1" '^state claimed False verifying False' 1 5; }   # NAME: the device is neither claimed nor verifying
# COMMANDS: a new activity of the app P runs them (Main), in a task of its own (one that waits for a callback stays);
# "1000,biofp": FingerprintService takes a request of an app on top only (Utils.isForeground), not from its activity's
# onCreate before it resumed (an app asks after the user's action)
run() { sh activity start-activity -f 0x18000000 -n $P/io.github.jimbambuli.ahl.dev.Main --es url "$1" >> $O/drive.txt 2>&1; }
caps() { local P0=$P; P=${3:-$P}; mark; run biocaps; step $1 'DEV done biocaps' 30; since > $O/$2; P=$P0; }   # NAME FILE [PACKAGE]: Bio "caps"
count() { for i in $(seq 300); do dumpsys fingerprint 2>&1 | grep -q "\"count\":$1" && return 0; sleep 0.1; done; return 1; }   # N: Android's fingers of user 0 within 30 s
WENV="--setenv DBUS_SYSTEM_BUS_ADDRESS unix:path=$O/sysbus"

# ---- world 1: a reader, the user's fingers right index and left thumb
fake fake1.log fprint
WORLD_MAX_S=360 world_start $WENV
install_apks $B/dev.apk $B/dev2.apk
caps caps0 a-caps0.txt   # an app's process: the world does not end after 30 s without one (ahl.DeviceLife)
count 2 && echo "enrolled ok" >> $O/steps.txt
caps caps a-caps.txt
caps caps-noperm a-noperm.txt $P"2"
dumpsys fingerprint > $O/a-dumpsys.txt 2>&1
# FingerprintManager: no match (fprintd verifies again), a help, a match: released
mark; run 1000,biofp; fstep claim '^fprint Claim' && fstep verify '^fprint VerifyStart any'
c finger verify-no-match; step fp-failed 'DEV bio fp failed' && fstep verify-again '^fprint VerifyStart any' 2
c finger verify-swipe-too-short; step fp-help 'DEV bio fp help 5 '
c finger verify-match; step fp-match 'DEV bio fp succeeded'; sleep 0.5; free free-match
# cancelled while verifying: released
mark; run 1000,biofp; fstep verify-cancel '^fprint VerifyStart any'; run biocancel; step fp-cancel 'DEV bio fp error 5 '; sleep 0.5; free free-cancel
# another program of the desktop holds the device (decision F3, the other way round): unavailable
c other 1; mark; run 1000,biofp; step fp-busy 'DEV bio fp error 1 '; c other 0
# fprintd ends while verifying (its name goes), and comes back
mark; run 1000,biofp; fstep verify-die '^fprint VerifyStart any'; c die net.reactivated.Fprint; step fp-gone 'DEV bio fp error 1 '; c back net.reactivated.Fprint
mark; run 1000,biofp; fstep verify-back '^fprint VerifyStart any'; c finger verify-match; step fp-back 'DEV bio fp succeeded'
# the device goes
c reader 0; mark; run 1000,biofp; step fp-noreader 'DEV bio fp error 1 '; c reader 1
dumpsys fingerprint > $O/a-dumpsys2.txt 2>&1
# BiometricPrompt: the dialog (its dump: "BiometricPrompt request N shown true authenticated false ended false", its texts)
DLG=io.github.jimbambuli.ahl.desktopfiles/.DesktopBiometricPrompt
dlg() { dumpsys activity $DLG 2>/dev/null | grep -aE '^ *(BiometricPrompt request|title:|subtitle:|description:|negative button:|message:)'; }
open_dlg() {   # NAME: the dialog shows within 15 s (OUTDIR/a-dlg-NAME.txt)
  for i in $(seq 150); do dlg > $O/a-dlg-$1.txt; grep -q 'shown true authenticated false ended false' $O/a-dlg-$1.txt && { echo "dlg-$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done
  echo "dlg-$1 missing" >> $O/steps.txt; return 1
}
gone_dlg() { for i in $(seq 100); do dlg | grep -q 'ended false' || { echo "$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done; echo "$1 missing" >> $O/steps.txt; return 1; }
# TEXT NAME: the dialog showed the error TEXT (OUTDIR/a-dlg-NAME.txt); from its log, it shows an error for 2 s only (HIDE_DIALOG_DELAY)
shown() { waitfor "biometric prompt: error shown \(request [0-9]+\): $1" 15; grep -a "biometric prompt: error shown .*: $1" $L | sed 's/.*shown (request [0-9]*): /message: /' > $O/a-dlg-$2.txt; }
dlgtask() { dumpsys activity activities | grep -aE '^ *\* Task\{.*biometricprompt' | grep -oE '#[0-9]+' | head -1 | tr -d '#'; }
# 1. a match after no match: the sensor only once the dialog shows, AOSP's texts
mark; run 1000,bioweak; open_dlg match && fstep p-verify '^fprint VerifyStart any'
for i in $(seq 30); do dlg | grep -q 'message: Touch the fingerprint sensor' && break; sleep 0.1; done; dlg > $O/a-dlg-help.txt
c finger verify-no-match; step p-failed 'DEV bio failed'; shown 'Not recognized' nomatch
c finger verify-match; step p-match 'DEV bio succeeded 2'; gone_dlg p-gone; sleep 0.5; free p-free
# 2. the app's negative button
mark; run 1000,bioweak; open_dlg negative && fstep p-verify2 '^fprint VerifyStart any' && tap id/button2 BiometricPrompt; step p-negative 'DEV bio negative'; gone_dlg p-gone2; sleep 0.5; free p-free2
# 3. Cancel (no negative button of the app: BIOMETRIC_WEAK or the device credential, which this world has not)
mark; run 1000,bioweakcancel; open_dlg cancel && fstep p-verify3 '^fprint VerifyStart any' && tap id/button2 BiometricPrompt; step p-cancel 'DEV bio error 10 '; sleep 0.5; free p-free3
# 4. Back
mark; run 1000,bioweak; open_dlg back && fstep p-verify4 '^fprint VerifyStart any' && { dumpsys window > $O/a-window-back.txt 2>&1; key BACK; }; step p-back 'DEV bio error 10 '; sleep 0.5; free p-free4
# 5. the desktop closes the dialog's window (DesktopTasks' close, as the bridge's: the task removed)
mark; run 1000,bioweak; open_dlg close && fstep p-verify5 '^fprint VerifyStart any' && { DT=$(dlgtask); echo "dialog task $DT" >> $O/drive.txt; sh ahl.desktop_tasks request $DT close >> $O/drive.txt 2>&1; }
step p-close 'DEV bio error 10 '; gone_dlg p-gone5; sleep 0.5; free p-free5
# 6. the app cancels: the dialog goes
mark; run 1000,bioweak; open_dlg appcancel && fstep p-verify6 '^fprint VerifyStart any' && run biocancel; step p-appcancel 'DEV bio error 5 '; gone_dlg p-gone6; sleep 0.5; free p-free6
# 7. BIOMETRIC_STRONG only: the sensor is weak (12 at once), no dialog, fprintd not asked
mark; run 1000,bioprompt; step p-strong 'DEV bio error 12 ' && sleep 1 && ! fsince | grep -q '^fprint Claim' && ! dlg | grep -q 'ended false' && echo "p-strong-nothing ok" >> $O/steps.txt
# 8. an app starts the dialog itself: refused
mark; run biodialog; step p-dialog 'DEV bio dialog = SecurityException'
# 9. five failures in the dialog: its lockout message, then the lockout (7); while locked out 7 at once, no dialog
mark; run 1000,bioweak; open_dlg lockout && for i in 1 2 3 4 5; do fstep p-lock-verify$i '^fprint VerifyStart any' $i; c finger verify-no-match; done
shown 'Too many attempts' lockout
step p-lockout 'DEV bio error 7 '; gone_dlg p-gone9; sleep 0.5; free p-free9
mark; run 1000,bioweak; step p-locked 'DEV bio error 7 ' && sleep 1 && ! fsince | grep -q '^fprint Claim' && ! dlg | grep -q 'ended false' && echo "p-locked-nothing ok" >> $O/steps.txt
# FingerprintManager too; after 30 s still (the sensor is weak: AOSP ends a weak sensor's lockout only with a strong
# authentication, AuthSessionCoordinator.resetLockoutFor; this world has no screen lock: until the world's next start),
# though the HAL's own lockout ended (canAuthenticate: what BiometricManager says then, a-caps-locked.txt)
mark; run 1000,biofp; step fp-locked 'DEV bio fp error 7 ' && ! fsince | grep -q '^fprint Claim' && echo "locked-nofprintd ok" >> $O/steps.txt
sleep 31; mark; run 1000,biofp; step weak-locked 'DEV bio fp error 7 ' && sleep 1 && ! fsince | grep -q '^fprint Claim' && echo "weak-locked-nofprintd ok" >> $O/steps.txt
caps caps-locked a-caps-locked.txt
WKEEP=1 world_stop
cp $WL/$HL $O/a-hal.log 2>/dev/null; cp $O/logcat.txt $O/a-logcat.txt; cp $O/broker.log $O/a-broker.log; mv $O/log $O/a-log
kill $FP 2>/dev/null; exec 7>&-; wait $FP 2>/dev/null

# ---- world 2: on world 1's data, the left thumb removed at the desktop
fake fake2.log fprint; c enrolled right-index-finger
WH=$H world_start $WENV
caps caps20 b-caps0.txt
count 1 && echo "enrolled2 ok" >> $O/steps.txt
caps caps2 b-caps.txt
dumpsys fingerprint > $O/b-dumpsys.txt 2>&1
# FingerprintManager: five failures: the lockout, released; while locked out a request ends at once with it, fprintd not asked
mark; run 1000,biofp; for i in 1 2 3 4 5; do fstep lock-verify$i '^fprint VerifyStart any' $i; c finger verify-no-match; done
step fp-lockout 'DEV bio fp error 7 '; sleep 0.5; free free-lockout
mark; run 1000,biofp; step fp-locked2 'DEV bio fp error 7 ' && ! fsince | grep -q '^fprint Claim' && echo "locked2-nofprintd ok" >> $O/steps.txt
world_stop
cp $O/logcat.txt $O/b-logcat.txt; cp $O/broker.log $O/b-broker.log; mv $O/log $O/b-log
kill $FP 2>/dev/null; exec 7>&-; wait $FP 2>/dev/null

# ---- world 3: a system bus without fprintd
fake fake3.log
world_start $WENV
install_apks $B/dev.apk
caps caps3 c-caps.txt
mark; run 1000,bioweak; step p-nohw 'DEV bio error 12 ' && sleep 1 && ! dlg | grep -q 'BiometricPrompt request' && echo "p-nohw-nodialog ok" >> $O/steps.txt
world_stop
cp $O/logcat.txt $O/c-logcat.txt; cp $O/broker.log $O/c-broker.log; mv $O/log $O/c-log
kill $FP 2>/dev/null; exec 7>&-; wait $FP 2>/dev/null

A=$O/a-caps.txt
chk "world 1: the feature fingerprint, FingerprintManager and BiometricManager" "grep -q 'DEV bio feature true manager true fingerprint true' $A"
chk "world 1: the fingers enrolled at the desktop are Android's (two), taken from the HAL (decision F1)" "stepped enrolled && grep -q 'bio detected = true' $A && grep -q 'bio enrolled = true' $A && grep -aq 'Adding unknown HAL template: 7' $O/a-logcat.txt && grep -aq 'Adding unknown HAL template: 1' $O/a-logcat.txt"
chk "world 1: the sensor is weak: canAuthenticate weak 0, strong 12 (no screen lock: credential 11)" "grep -q 'bio can strong = 12' $A && grep -q 'bio can weak = 0' $A && grep -q 'bio can credential = 11' $A"
chk "world 1: an app without USE_BIOMETRIC gets nothing" "grep -q 'bio detected = SecurityException' $O/a-noperm.txt && grep -q 'bio enrolled = SecurityException' $O/a-noperm.txt && grep -q 'bio can strong = SecurityException' $O/a-noperm.txt"
for s in caps caps-noperm claim verify fp-failed verify-again fp-help fp-match free-match verify-cancel fp-cancel free-cancel fp-busy verify-die fp-gone verify-back fp-back fp-noreader; do chk "step $s" "stepped $s"; done
for s in dlg-match p-verify p-failed p-match p-gone p-free dlg-negative p-verify2 p-negative p-gone2 p-free2 dlg-cancel p-verify3 p-cancel p-free3 \
  dlg-back p-verify4 p-back p-free4 dlg-close p-verify5 p-close p-gone5 p-free5 dlg-appcancel p-verify6 p-appcancel p-gone6 p-free6 \
  p-strong p-strong-nothing p-dialog dlg-lockout p-lock-verify5 p-lockout p-gone9 p-free9 p-locked p-locked-nothing fp-locked locked-nofprintd \
  weak-locked weak-locked-nofprintd lock-verify5 fp-lockout free-lockout fp-locked2 locked2-nofprintd p-nohw p-nohw-nodialog; do chk "step $s" "stepped $s"; done
chk "BiometricPrompt's dialog: AOSP's texts (the app's title, subtitle, description and negative button; Touch the fingerprint sensor, Not recognized)" \
  "grep -q 'title: Title' $O/a-dlg-match.txt && grep -q 'subtitle: Subtitle' $O/a-dlg-match.txt && grep -q 'description: Description' $O/a-dlg-match.txt && grep -q 'negative button: Password' $O/a-dlg-match.txt && grep -q 'message: Touch the fingerprint sensor' $O/a-dlg-help.txt && grep -q 'message: Not recognized' $O/a-dlg-nomatch.txt"
chk "... Cancel without a negative button of the app; the lockout's message" "grep -q 'negative button: Cancel' $O/a-dlg-cancel.txt && grep -q 'message: Too many attempts' $O/a-dlg-lockout.txt"
chk "world 1: Android verifies with the device claimed (decision F3): Claim, VerifyStart any, VerifyStop, Release" \
  "awk '/^fprint Claim/ {c=1} c && /^fprint VerifyStart any/ {v=1} v && /^fprint VerifyStop/ {s=1} s && /^fprint Release/ {r=1} END {exit !r}' $O/fake1.log"
chk "world 1: nothing removed at fprintd (decision F1: removal requests ignored), no enrolling" "! grep -qE '^fprint (Delete|Enroll)' $O/fake1.log"
chk "the fingerprint HAL: no abort, one start in world 1 (fprintd gone and back, the device gone) and in world 3 (no fprintd)" \
  "! grep -aq 'F ahl_fingerprint\|>>> /vendor/bin/hw/android.hardware.biometrics.fingerprint-service.ahl <<<' $O/a-logcat.txt $O/b-logcat.txt $O/c-logcat.txt && [ \$(grep -c 'hals: started vendor.fingerprint-ahl ' $O/a-broker.log) = 1 ] && [ \$(grep -c 'hals: started vendor.fingerprint-ahl ' $O/c-broker.log) = 1 ] && ! grep -q 'hals: vendor.fingerprint-ahl exited' $O/a-broker.log $O/b-broker.log $O/c-broker.log"
chk "world 2: the left thumb removed at the desktop: Android has one finger" "stepped enrolled2 && grep -q 'bio enrolled = true' $O/b-caps.txt"
chk "world 2: the weak sensor's lockout of world 1 ended with it: fprintd verifies again" "stepped lock-verify1"
chk "world 3: no feature fingerprint, no sensor (canAuthenticate 12)" "grep -q 'DEV bio feature false manager true' $O/c-caps.txt && grep -q 'bio can strong = 12' $O/c-caps.txt"
world_end

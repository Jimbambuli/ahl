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
#    the device is claimed (Device.Claim, decision F3), released after a match, a cancel and the lockout; a device another
#    program of the desktop holds: the sensor unavailable; five failures lock out for 30 s (a request meanwhile gets the lockout), then it works again; fprintd
#    ends while verifying, the device goes: the sensor unavailable, the HAL keeps serving; an app without USE_BIOMETRIC
#    gets nothing;
#  - world 2, on world 1's data: the left thumb removed at the desktop: Android has one finger left;
#  - world 3, a system bus without fprintd: no feature, no sensor, as a device without a reader; the HAL
#    started with the others does not crash.
# BiometricPrompt is not part of it: its dialog has no place on the desktop yet (an open design question, R12f).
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
world_start $WENV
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
# five failures: the lockout (30 s), released; it ends by itself
mark; run 1000,biofp; for i in 1 2 3 4 5; do fstep lock-verify$i '^fprint VerifyStart any' $i; c finger verify-no-match; done
step fp-lockout 'DEV bio fp error 7 '; sleep 0.5; free free-lockout
# while locked out a request ends at once with the lockout, fprintd not asked (canAuthenticate stays 0 during a timed
# lockout: AOSP's BiometricService, run b3); after 30 s the HAL verifies again
mark; run 1000,biofp; step fp-locked 'DEV bio fp error 7 ' && ! fsince | grep -q '^fprint Claim' && echo "locked-nofprintd ok" >> $O/steps.txt
sleep 31; mark; run 1000,biofp; fstep after-lockout '^fprint VerifyStart any'; run biocancel; step fp-cancel2 'DEV bio fp error 5 '
# fprintd ends while verifying (its name goes), and comes back
mark; run 1000,biofp; fstep verify-die '^fprint VerifyStart any'; c die net.reactivated.Fprint; step fp-gone 'DEV bio fp error 1 '; c back net.reactivated.Fprint
mark; run 1000,biofp; fstep verify-back '^fprint VerifyStart any'; c finger verify-match; step fp-back 'DEV bio fp succeeded'
# the device goes
c reader 0; mark; run 1000,biofp; step fp-noreader 'DEV bio fp error 1 '; c reader 1
dumpsys fingerprint > $O/a-dumpsys2.txt 2>&1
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
world_stop
cp $O/logcat.txt $O/b-logcat.txt; cp $O/broker.log $O/b-broker.log; mv $O/log $O/b-log
kill $FP 2>/dev/null; exec 7>&-; wait $FP 2>/dev/null

# ---- world 3: a system bus without fprintd
fake fake3.log
world_start $WENV
install_apks $B/dev.apk
caps caps3 c-caps.txt
world_stop
cp $O/logcat.txt $O/c-logcat.txt; cp $O/broker.log $O/c-broker.log; mv $O/log $O/c-log
kill $FP 2>/dev/null; exec 7>&-; wait $FP 2>/dev/null

A=$O/a-caps.txt
chk "world 1: the feature fingerprint, FingerprintManager and BiometricManager" "grep -q 'DEV bio feature true manager true fingerprint true' $A"
chk "world 1: the fingers enrolled at the desktop are Android's (two), taken from the HAL (decision F1)" "stepped enrolled && grep -q 'bio detected = true' $A && grep -q 'bio enrolled = true' $A && grep -aq 'Adding unknown HAL template: 7' $O/a-logcat.txt && grep -aq 'Adding unknown HAL template: 1' $O/a-logcat.txt"
chk "world 1: canAuthenticate strong and weak 0 (no screen lock: credential 11)" "grep -q 'bio can strong = 0' $A && grep -q 'bio can weak = 0' $A && grep -q 'bio can credential = 11' $A"
chk "world 1: an app without USE_BIOMETRIC gets nothing" "grep -q 'bio detected = SecurityException' $O/a-noperm.txt && grep -q 'bio enrolled = SecurityException' $O/a-noperm.txt && grep -q 'bio can strong = SecurityException' $O/a-noperm.txt"
for s in caps caps-noperm claim verify fp-failed verify-again fp-help fp-match free-match verify-cancel fp-cancel free-cancel fp-busy fp-lockout free-lockout fp-locked locked-nofprintd after-lockout fp-cancel2 verify-die fp-gone verify-back fp-back fp-noreader; do chk "step $s" "stepped $s"; done
chk "world 1: Android verifies with the device claimed (decision F3): Claim, VerifyStart any, VerifyStop, Release" \
  "awk '/^fprint Claim/ {c=1} c && /^fprint VerifyStart any/ {v=1} v && /^fprint VerifyStop/ {s=1} s && /^fprint Release/ {r=1} END {exit !r}' $O/fake1.log"
chk "world 1: nothing removed at fprintd (decision F1: removal requests ignored), no enrolling" "! grep -qE '^fprint (Delete|Enroll)' $O/fake1.log"
chk "the fingerprint HAL: no abort, one start in world 1 (fprintd gone and back, the device gone) and in world 3 (no fprintd)" \
  "! grep -aq 'F ahl_fingerprint\|>>> /vendor/bin/hw/android.hardware.biometrics.fingerprint-service.ahl <<<' $O/a-logcat.txt $O/b-logcat.txt $O/c-logcat.txt && [ \$(grep -c 'hals: started vendor.fingerprint-ahl ' $O/a-broker.log) = 1 ] && [ \$(grep -c 'hals: started vendor.fingerprint-ahl ' $O/c-broker.log) = 1 ] && ! grep -q 'hals: vendor.fingerprint-ahl exited' $O/a-broker.log $O/b-broker.log $O/c-broker.log"
chk "world 2: the left thumb removed at the desktop: Android has one finger" "stepped enrolled2 && grep -q 'bio enrolled = true' $O/b-caps.txt"
chk "world 3: no feature fingerprint, no sensor (canAuthenticate 12)" "grep -q 'DEV bio feature false manager true' $O/c-caps.txt && grep -q 'bio can strong = 12' $O/c-caps.txt"
world_end

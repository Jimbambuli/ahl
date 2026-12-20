#!/bin/bash
# Smoke test "lock": the screen lock of the device world (round R61), on the driver world.sh in a desktop session of the
# test's own (KWin): AOSP's gatekeeperd on the non-secure software gatekeeper HAL (vendor APEX com.android.hardware.gatekeeper),
# LockSettingsService with a credential, keys of the AndroidKeyStore bound to it, the user locked from the world's start
# until the credential is confirmed in Android's prompt (AhlDesktopFiles' DesktopKeyguard, Settings' credential confirmation).
#  - world 1: the HAL and gatekeeperd start, no stand-in; an unsecured user unlocks with its synthetic password; keys that need
#    the user's authentication need a screen lock first; a PIN set (lock_settings: its enrolment authenticates the user), the
#    keys made; the key of the user's authentication (30 s) is not usable after its time, a wrong PIN does not verify, the
#    right one does (its authentication token: the key works); the key of the unlocked device works;
#  - world 2, on world 1's data: the user is locked (RUNNING_LOCKED), the keyguard shows, the app does not start; the shell's
#    start of the app shows the prompt (its window: shot-prompt.png), a wrong PIN is refused (shot-wrong.png), the right one
#    unlocks the user, the start goes on, the keys work; BiometricPrompt with the device credential (the key of each use):
#    the credential's view of the desktop's dialog (shot-credential.png), the key works with its token;
#  - world 3: the prompt cancelled (Back): the start ends with "locked", the user stays locked; the credential verified
#    otherwise (lock_settings) unlocks it; the PIN removed: no screen lock, the keys of the user's authentication removed;
#  - world 4: no credential: the user unlocks at the start, no prompt.
# usage: lock.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.dev KG=io.github.jimbambuli.ahl.desktopfiles/.DesktopKeyguard
rm -f $O/steps.txt $O/[abcd]-*.txt
shell() { timeout ${ST:-120} bash $B/box.sh am cmd "$@"; }   # the shell's own commands (start)
mark() { N0=$(applog $P | wc -l); }
since() { applog $P | tail -n +$((N0 + 1)) | grep -a 'DEV '; }
step() {   # NAME REGEX [S]: a line of the app since mark within S seconds (default 20); OUTDIR/steps.txt
  for i in $(seq $(( ${3:-20} * 10 ))); do since | grep -qE "$2" && { echo "$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done
  echo "$1 missing" >> $O/steps.txt; return 1
}
stepped() { grep -qx "$1 ok" $O/steps.txt; }
run() { sh activity start-activity -f 0x18000000 -n $P/io.github.jimbambuli.ahl.dev.Main --es url "$1" >> $O/drive.txt 2>&1; }
ustate() { sh activity get-started-user-state 0 2>&1 | grep -v '^D connected' | tail -1; }   # user 0's state (UserController)
kg() { dumpsys activity service $KG 2>&1 | grep -a '^ *keyguard showing'; }
shot() { spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; }
# the prompt's window: Settings' credential confirmation in the keyguard's task, focused
prompt() { await 60 eval "dumpsys activity activities 2>/dev/null | grep -q 'mCurrentFocus=.*ConfirmLockPassword'"; }

# ---- world 1: no credential, then a PIN
WORLD_MAX_S=200 world_start
install_apks $B/dev.apk
ustate > $O/a-ustate.txt
mark; run keystate,keymake,keyuse; step a-made 'DEV done keyuse' 30; since > $O/a-nolock.txt
sh lock_settings set-pin 1234 > $O/a-setpin.txt 2>&1
sh lock_settings get-disabled > /dev/null 2>&1
mark; run keystate,keymake,keyuse; step a-made2 'DEV done keyuse' 30; since > $O/a-keys.txt
sleep 31   # the key's 30 s since the last authentication (setting the PIN is one) have passed
mark; run keyuse; step a-use-expired 'DEV done keyuse' 30; since > $O/a-keys-expired.txt
sh lock_settings verify --old 0000 > $O/a-verify-wrong.txt 2>&1
mark; run keyuse; step a-use-wrong 'DEV done keyuse' 30; since > $O/a-keys-wrong.txt
sh lock_settings verify --old 1234 > $O/a-verify.txt 2>&1
mark; run keyuse; step a-use 'DEV done keyuse' 30; since > $O/a-keys-verified.txt
dumpsys lock_settings > $O/a-locksettings.txt 2>&1
WKEEP=1 world_stop
cp $O/logcat.txt $O/a-logcat.txt; cp $O/broker.log $O/a-broker.log; mv $O/log $O/a-log

# ---- world 2: locked from the start; the prompt
WH=$H WORLD_MAX_S=240 world_start
for i in $(seq 100); do kg | grep -q 'showing true' && break; sleep 0.1; done
ustate > $O/b-ustate.txt; kg > $O/b-kg.txt
mark; sh activity start-activity -W -n $P/io.github.jimbambuli.ahl.dev.Main > $O/b-start-locked.txt 2>&1
sleep 2; since > $O/b-app-locked.txt
ST=200 shell start $P -- --es url keystate,keyuse > $O/b-shellstart.txt 2>&1 & SS=$!
prompt && echo "b-prompt ok" >> $O/steps.txt; dumpsys activity activities > $O/b-activities.txt 2>&1
sleep 1; shot prompt
text 0000; key ENTER
sleep 1; shot wrong; prompt && echo "b-prompt-wrong ok" >> $O/steps.txt; ustate > $O/b-ustate-wrong.txt
mark; text 1234; key ENTER
wait $SS; echo "rc=$?" >> $O/b-shellstart.txt
step b-keys 'DEV done keyuse' 30; since > $O/b-keys.txt
ustate > $O/b-ustate-unlocked.txt; kg > $O/b-kg-unlocked.txt
# BiometricPrompt with the device credential: its view of the PIN in the desktop's dialog
mark; run keyprompt
await 60 eval "dumpsys activity activities 2>/dev/null | grep -q 'mCurrentFocus=.*BiometricPrompt'" && echo "b-credential ok" >> $O/steps.txt
sleep 1; shot credential; text 1234; key ENTER
step b-prompt-op 'DEV key prompt op = ' 30; since > $O/b-keyprompt.txt
WKEEP=1 world_stop
cp $O/logcat.txt $O/b-logcat.txt; cp $O/broker.log $O/b-broker.log; mv $O/log $O/b-log

# ---- world 3: the prompt cancelled; the credential verified otherwise; the PIN removed
WH=$H WORLD_MAX_S=260 world_start
for i in $(seq 100); do kg | grep -q 'showing true' && break; sleep 0.1; done
ST=200 shell start $P > $O/c-shellstart.txt 2>&1 & SS=$!
prompt && echo "c-prompt ok" >> $O/steps.txt; sleep 1; key BACK
wait $SS; echo "rc=$?" >> $O/c-shellstart.txt
ustate > $O/c-ustate-cancelled.txt; kg > $O/c-kg-cancelled.txt
sh lock_settings verify --old 1234 > $O/c-verify.txt 2>&1
for i in $(seq 100); do [ "$(ustate)" = RUNNING_UNLOCKED ] && break; sleep 0.1; done; ustate > $O/c-ustate.txt
sh lock_settings clear --old 1234 > $O/c-clear.txt 2>&1
mark; run keystate,keyuse; step c-keys 'DEV done keyuse' 30; since > $O/c-keys.txt
WKEEP=1 world_stop
cp $O/logcat.txt $O/c-logcat.txt; cp $O/broker.log $O/c-broker.log; mv $O/log $O/c-log

# ---- world 4: no credential
WH=$H world_start
for i in $(seq 100); do [ "$(ustate)" = RUNNING_UNLOCKED ] && break; sleep 0.1; done; ustate > $O/d-ustate.txt; kg > $O/d-kg.txt
mark; ST=60 shell start $P -- --es url keystate > $O/d-shellstart.txt 2>&1; step d-start 'DEV done keystate' 30; since > $O/d-keys.txt
world_stop
cp $O/logcat.txt $O/d-logcat.txt; cp $O/broker.log $O/d-broker.log

A=$O/a-broker.log
chk "world 1: the gatekeeper HAL (AOSP's non-secure one, vendor APEX) and gatekeeperd started, no stand-in of IGateKeeperService" \
  "grep -q 'hals: started vendor.gatekeeper_nonsecure ' $A && grep -q 'hals: started gatekeeperd ' $A && ! grep -q 'stand-in: android.service.gatekeeper' $A"
chk "world 1: keystore2 shares the gatekeeper's secret (ISharedSecret/gatekeeper)" "grep -aq 'android.hardware.security.sharedsecret.ISharedSecret/gatekeeper' $O/a-logcat.txt $A"
chk "world 1: no credential: the user unlocked with its synthetic password (RUNNING_UNLOCKED)" "grep -qx RUNNING_UNLOCKED $O/a-ustate.txt && grep -aq 'Unwrapping synthetic password for unsecured user 0' $O/a-logcat.txt"
chk "world 1: without a screen lock no key of the user's authentication (AOSP: a secure lock screen first); the unlocked device's key is made" \
  "grep -q 'key state secure false locked false' $O/a-nolock.txt && grep -q 'key make auth = InvalidAlgorithmParameterException java.lang.IllegalStateException: Secure lock screen must be enabled' $O/a-nolock.txt && grep -q 'key make udr = made' $O/a-nolock.txt"
chk "world 1: a PIN set (LockSettingsService, gatekeeper enrolled): secure, the keys made" \
  "grep -qi 'pin set' $O/a-setpin.txt && grep -aq 'Enrolling LSKF for user 0 into Gatekeeper' $O/a-logcat.txt && grep -q 'key state secure true locked false' $O/a-keys.txt && grep -q 'key make auth = made' $O/a-keys.txt && grep -q 'key make op = made' $O/a-keys.txt"
chk "world 1: the key of the user's authentication usable after setting the PIN (an authentication, AOSP), not after its 30 s; the unlocked device's key usable" \
  "grep -q 'key use auth = ok 32' $O/a-keys.txt && grep -q 'key use auth = UserNotAuthenticatedException' $O/a-keys-expired.txt && grep -q 'key use udr = ok 32' $O/a-keys-expired.txt"
chk "world 1: a wrong PIN does not verify (and gives no token)" "! grep -qi 'verified successfully' $O/a-verify-wrong.txt && grep -q 'key use auth = UserNotAuthenticatedException' $O/a-keys-wrong.txt"
chk "world 1: the right PIN verifies: its token (gatekeeper's, KeyMint takes its MAC) authorizes the key" \
  "grep -qi 'verified successfully' $O/a-verify.txt && grep -q 'key use auth = ok 32' $O/a-keys-verified.txt"
chk "world 2: the user is locked at the start (RUNNING_LOCKED), the keyguard shows" "grep -qx RUNNING_LOCKED $O/b-ustate.txt && grep -q 'keyguard showing true secure true' $O/b-kg.txt"
chk "world 2: while locked the app does not start (not direct boot aware)" "! grep -q 'Status: ok' $O/b-start-locked.txt && ! [ -s $O/b-app-locked.txt ]"
chk "world 2: the shell's start shows Android's credential prompt (Settings' ConfirmLockPassword) in the keyguard's task" \
  "stepped b-prompt && grep -q 'Status: locked, confirming the credential' $O/b-shellstart.txt && grep -q 'DesktopKeyguardPrompt' $O/b-activities.txt"
chk "world 2: a wrong PIN refused: the prompt stays, the user still locked (shot-wrong.png: Wrong PIN)" "stepped b-prompt-wrong && grep -qx RUNNING_LOCKED $O/b-ustate-wrong.txt"
chk "world 2: the right PIN unlocks the user, the keyguard goes, the start goes on" \
  "grep -qx RUNNING_UNLOCKED $O/b-ustate-unlocked.txt && grep -q 'keyguard showing false' $O/b-kg-unlocked.txt && grep -q 'Status: ok' $O/b-shellstart.txt && grep -q '^rc=0' $O/b-shellstart.txt"
chk "world 2: after the prompt the keys work (its token), the device is not locked" \
  "grep -q 'key state secure true locked false' $O/b-keys.txt && grep -q 'key use auth = ok 32' $O/b-keys.txt && grep -q 'key use udr = ok 32' $O/b-keys.txt"
chk "world 2: BiometricPrompt with the device credential: the PIN in the desktop's dialog, the key of each use works with its token" \
  "stepped b-credential && grep -q 'key prompt succeeded 1' $O/b-keyprompt.txt && grep -q 'key prompt op = 32' $O/b-keyprompt.txt"
chk "world 3: the prompt cancelled: the start ends locked, the user stays locked" \
  "stepped c-prompt && grep -q 'Error: the device is locked: the credential was not confirmed' $O/c-shellstart.txt && grep -q '^rc=1' $O/c-shellstart.txt && grep -qx RUNNING_LOCKED $O/c-ustate-cancelled.txt && grep -q 'keyguard showing true' $O/c-kg-cancelled.txt"
chk "world 3: the credential verified otherwise unlocks the user" "grep -qi 'verified successfully' $O/c-verify.txt && grep -qx RUNNING_UNLOCKED $O/c-ustate.txt"
chk "world 3: the PIN removed: no screen lock, the keys of the user's authentication gone (AOSP), the unlocked device's kept" \
  "grep -qi 'cleared' $O/c-clear.txt && grep -q 'key state secure false' $O/c-keys.txt && grep -q 'key use auth = absent' $O/c-keys.txt && grep -q 'key use op = absent' $O/c-keys.txt && grep -q 'key use udr = ok 32' $O/c-keys.txt"
chk "world 4: no credential: unlocked at the start, no prompt" \
  "grep -qx RUNNING_UNLOCKED $O/d-ustate.txt && grep -q 'keyguard showing false secure false' $O/d-kg.txt && ! grep -q 'Status: locked' $O/d-shellstart.txt && stepped d-start"
chk "no crash of gatekeeperd, the HAL or the keyguard's process" \
  "! grep -aqE '>>> /system/bin/gatekeeperd <<<|>>> /apex/com.android.hardware.gatekeeper/bin/hw/android.hardware.gatekeeper-service.nonsecure <<<|FATAL EXCEPTION.*desktopfiles' $O/[abcd]-logcat.txt && ! grep -qE 'hals: (gatekeeperd|vendor.gatekeeper_nonsecure) exited' $O/[abcd]-broker.log"
world_end

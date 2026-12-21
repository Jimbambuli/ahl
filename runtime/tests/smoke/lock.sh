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
# The desktop's key (owner's decision of 21.12.2026, ahl.DesktopKey): the world's session bus is deskfake.py's (kde: its screen
# saver, xdg-desktop-portal's Secret with the secret of a test keyring), its system bus devfake.py's fprintd (fake, one
# reader, the user's fingers), never the machine's buses or the user's keyring:
#  - world 5, new data: no screen lock, the keyring's secret: the lock is set as the desktop's key, no prompt, the keys of the
#    user's authentication made and usable; the desktop locked (its screen saver): Android's display sleeps, the keyguard
#    locks (the device locked, the key of the unlocked device refused); the desktop unlocked: Android unlocked without a
#    prompt (the keys usable again, gatekeeper's new token); BiometricPrompt with the device credential: the desktop's reader
#    confirms it (its fingerprint), the key of each use works with the broker's token (shot-key-prompt.png);
#  - world 6, its data: locked at the start, unlocked with the desktop's key without a prompt; the shell's start of the app
#    goes on without a prompt, the keys work;
#  - world 7, its data, the keyring without a secret: the world stays locked, the shell's start shows the recovery code's
#    window (DesktopKeyguardRecovery), cancelled: the start ends locked;
#  - world 8, new data, no secret: no desktop's key; a PIN of the user's own; world 9, its data, the secret there: the user's
#    PIN stays, locked at the start as before (Android's prompt), not unlocked by the desktop.
# Round R65 (owner's decisions of 21.12.2026):
#  - world 5: the recovery code made with the key (the shell's `am config desktopkey`); no Safety Center
#    (config_enableSafetyCenter), Settings' own Security page without Screen lock (shot-security.png; Settings' overlay
#    config_show_unlock_set_or_change);
#  - world 6, without a fingerprint reader (the fake fprintd has none at the start): BiometricPrompt's device credential
#    confirmed by the desktop's password (devfake.py's polkit as the desktop's: AHL's action, the broker's own connection
#    as the subject, user interaction): first without AHL's action (the dialog says how to set it up), then the agent's
#    answer no (Try again), then yes: the key of each use works (shot-password.png);
#  - world 10, world 5's data, the keyring with another secret (a new keyring): the recovery code's window at the start of an
#    app (shot-recovery.png), a wrong code refused, the right one unlocks, the start goes on, the lock is a new desktop's key
#    with the same code; world 11, its data, AHL Settings as the world's starter: unlocked at the start with the new key,
#    the page Privacy shows the code (shot-code.png).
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

# ---- the desktop's key: the desktop's buses of the test's own
rm -f $O/desk.ctl $O/sysbus; mkfifo $O/desk.ctl
python3 -I $B/deskfake.py kde $O/desk < $O/desk.ctl > $O/deskfake.log 2>&1 & DF=$!
exec 8> $O/desk.ctl
await 30 grep -q '^session ' $O/deskfake.log
desk() { echo "$*" >&8; sleep 0.3; }
desk secret test keyring secret
mkfifo $O/fp.ctl; python3 -I $B/devfake.py $O/sysbus fprint polkit < $O/fp.ctl > $O/fpfake.log 2>&1 & FPF=$!
exec 7> $O/fp.ctl
await 30 grep -q '^bus ' $O/fpfake.log
c() { echo "$*" >&7; sleep 0.3; }
KENV=(--setenv DBUS_SESSION_BUS_ADDRESS "$(sed -n 's/^session //p' $O/deskfake.log)" --setenv DBUS_SYSTEM_BUS_ADDRESS unix:path=$O/sysbus)
bl() { grep -a 'desktop key' $O/broker.log; }
dk() { timeout 60 bash $B/box.sh am config desktopkey - 2>&1 | grep -E '^(state|code)='; }   # the broker's state of the lock, the code
pl() { grep -a '^polkit' $O/fpfake.log; }
kstate() { mark; run keystate,keyuse; step $1 'DEV done keyuse' 30; since > $O/$2; }   # NAME FILE: the device's state, the keys

# ---- world 5: new data; the lock set as the desktop's key; the desktop locked and unlocked; BiometricPrompt
WH= WORLD_MAX_S=320 world_start "${KENV[@]}"
install_apks $B/dev.apk
await 60 eval "grep -aq 'desktop key: the screen lock of user 0 is the desktop.s key now' $O/broker.log"
ustate > $O/e-ustate.txt; kg > $O/e-kg.txt; dk > $O/e-key.txt
sh activity start-activity -W -a android.settings.SECURITY_SETTINGS > $O/e-security.txt 2>&1
sleep 3; shot security; dumpsys activity activities > $O/e-activities-security.txt 2>&1
sh activity force-stop com.android.settings >> $O/drive.txt 2>&1
mark; run keystate,keymake,keyuse; step e-made 'DEV done keyuse' 30; since > $O/e-keys.txt
desk saver true
await 30 eval "kg | grep -q 'showing true'" && echo "e-locked ok" >> $O/steps.txt; kg > $O/e-kg-locked.txt
kstate e-keys-locked e-keys-locked.txt
dumpsys activity activities > $O/e-activities-locked.txt 2>&1
desk saver false
await 30 eval "kg | grep -q 'showing false'" && echo "e-unlocked ok" >> $O/steps.txt; kg > $O/e-kg-unlocked.txt
kstate e-keys-unlocked e-keys-unlocked.txt
dumpsys activity activities > $O/e-activities-unlocked.txt 2>&1
F0=$(wc -l < $O/fpfake.log)
mark; run keyprompt
await 60 eval "dumpsys activity activities 2>/dev/null | grep -q 'mCurrentFocus=.*BiometricPrompt'" && echo "e-dialog ok" >> $O/steps.txt
await 30 eval "tail -n +$((F0 + 1)) $O/fpfake.log | grep -q '^fprint VerifyStart'" && echo "e-verify ok" >> $O/steps.txt
sleep 1; shot key-prompt; dumpsys activity activities > $O/e-dialog.txt 2>&1
c finger verify-match
step e-prompt-op 'DEV key prompt op = ' 30; since > $O/e-keyprompt.txt
WKEEP=1 world_stop
cp $O/logcat.txt $O/e-logcat.txt; cp $O/broker.log $O/e-broker.log; mv $O/log $O/e-log
HK=$H

# ---- world 6: its data; unlocked with the desktop's key at the start; the shell's start without a prompt; no fingerprint
# reader: the desktop's password through polkit
c reader 0; c pkanswer unregistered
WH=$HK WORLD_MAX_S=320 world_start "${KENV[@]}"
ST=120 shell start $P -- --es url keystate,keyuse > $O/f-shellstart.txt 2>&1; echo "rc=$?" >> $O/f-shellstart.txt
await 60 eval "[ \"\$(ustate)\" = RUNNING_UNLOCKED ]"; ustate > $O/f-ustate.txt; kg > $O/f-kg.txt
dumpsys activity activities > $O/f-activities.txt 2>&1
mark; run keystate,keyuse; step f-keys 'DEV done keyuse' 30; since > $O/f-keys.txt
bp() { dumpsys activity activities 2>/dev/null | grep -q 'mCurrentFocus=.*BiometricPrompt'; }
bpmsg() { dumpsys activity top 2>/dev/null | grep -a -m1 '^ *message: '; }
mark; run keyprompt   # without AHL's action on the host: the dialog says how to set it up
await 60 bp && echo "f-dialog-none ok" >> $O/steps.txt
await 30 eval "pl | grep -q CheckAuthorization" && await 10 eval "bpmsg | grep -q 'ahl --setup-auth'" && echo "f-none ok" >> $O/steps.txt
bpmsg > $O/f-msg-none.txt; key BACK
step f-none-end 'DEV key prompt (error|succeeded)' 30; since > $O/f-keyprompt-none.txt
c pkanswer wait; P0=$(pl | wc -l)
mark; run keyprompt   # the agent asks the password: no, then yes
await 60 bp && echo "f-dialog ok" >> $O/steps.txt
await 30 eval "pl | tail -n +$((P0 + 1)) | grep -q CheckAuthorization" && echo "f-asked ok" >> $O/steps.txt
sleep 1; shot password; bpmsg > $O/f-msg-asking.txt
c pkreply no
await 10 eval "bpmsg | grep -q 'not confirmed'" && echo "f-not-confirmed ok" >> $O/steps.txt; bpmsg > $O/f-msg-no.txt
P1=$(pl | wc -l); tap id/button1 ' BiometricPrompt$'
await 30 eval "pl | tail -n +$((P1 + 1)) | grep -q CheckAuthorization" && echo "f-again ok" >> $O/steps.txt
c pkreply yes
step f-prompt-op 'DEV key prompt op = ' 30; since > $O/f-keyprompt.txt; pl > $O/f-polkit.txt
WKEEP=1 world_stop
cp $O/logcat.txt $O/f-logcat.txt; cp $O/broker.log $O/f-broker.log; mv $O/log $O/f-log
c reader 1

# ---- world 7: its data, the keyring without a secret: locked, the recovery code's window, cancelled
desk secret -
WH=$HK WORLD_MAX_S=200 world_start "${KENV[@]}"
recovery() { await 60 eval "dumpsys activity activities 2>/dev/null | grep -q 'mCurrentFocus=.*DesktopKeyguardRecovery'"; }
ST=120 shell start $P > $O/g-shellstart.txt 2>&1 & SS=$!
recovery && echo "g-recovery ok" >> $O/steps.txt; dumpsys activity activities > $O/g-activities.txt 2>&1
sleep 1; key BACK
wait $SS; echo "rc=$?" >> $O/g-shellstart.txt
ustate > $O/g-ustate.txt; kg > $O/g-kg.txt; dk > $O/g-key.txt
WKEEP=1 world_stop
cp $O/logcat.txt $O/g-logcat.txt; cp $O/broker.log $O/g-broker.log; mv $O/log $O/g-log

# ---- world 8: new data, no secret: a PIN of the user's own; world 9: its data, the secret there: the PIN stays
WH= WORLD_MAX_S=200 world_start "${KENV[@]}"
sh lock_settings set-pin 1234 > $O/h-setpin.txt 2>&1
WKEEP=1 world_stop
cp $O/broker.log $O/h-broker.log; rm -rf $O/log
HP=$H; desk secret test keyring secret
WH=$HP WORLD_MAX_S=200 world_start "${KENV[@]}"
await 30 eval "grep -aq 'desktop key: the user.s own screen lock' $O/broker.log"
ustate > $O/i-ustate.txt; kg > $O/i-kg.txt
sh lock_settings verify --old 1234 > $O/i-verify.txt 2>&1
world_stop
cp $O/logcat.txt $O/i-logcat.txt; cp $O/broker.log $O/i-broker.log

# ---- world 10: world 5's data (after 6, 7), a new keyring: the recovery code, a new desktop's key
CODE=$(sed -n 's/^code=//p' $O/e-key.txt); desk secret another keyring secret
WH=$HK WORLD_MAX_S=240 world_start "${KENV[@]}"
await 30 eval "grep -aq 'desktop key: the keyring.s secret is not the key.s' $O/broker.log"
ST=200 shell start $P -- --es url keystate,keyuse > $O/j-shellstart.txt 2>&1 & SS=$!
recovery && echo "j-recovery ok" >> $O/steps.txt
sleep 1; text WRONGCODE0WRONGCODE0WRON; key ENTER
await 30 eval "dumpsys activity top 2>/dev/null | grep -aq 'message: Wrong recovery code'" && echo "j-wrong ok" >> $O/steps.txt
ustate > $O/j-ustate-wrong.txt
text "$(echo $CODE | tr 'A-Z' 'a-z')"; sleep 1; shot recovery
mark; key ENTER
wait $SS; echo "rc=$?" >> $O/j-shellstart.txt
step j-keys 'DEV done keyuse' 30; since > $O/j-keys.txt
ustate > $O/j-ustate.txt; kg > $O/j-kg.txt; dk > $O/j-key.txt
WKEEP=1 world_stop
cp $O/logcat.txt $O/j-logcat.txt; cp $O/broker.log $O/j-broker.log; mv $O/log $O/j-log

# ---- world 11: its data, the new keyring; AHL Settings as the world's starter: the page Privacy with the code
if [ -f "${AHL_SETTINGS_APK:-}" ]; then
  SP=io.github.jimbambuli.ahl.settings
  WH=$HK WORLD_MAX_S=200 world_start "${KENV[@]}" --ro-bind $(readlink -f $AHL_SETTINGS_APK) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk
  await 60 eval "grep -aq 'desktop key: the world.s start: Android unlocked with the desktop.s key' $O/broker.log"
  ustate > $O/k-ustate.txt; dk > $O/k-key.txt
  timeout 60 bash $B/box.sh am config put $SP size 1100x1000 >> $O/drive.txt 2>&1   # wide: the list beside the page
  sh activity start-activity -W -n $SP/.MainActivity >> $O/drive.txt 2>&1
  tap id/page_privacy $SP/ && await 30 eval "views $SP/ | grep -q ' id/recovery_code '" && echo "k-code ok" >> $O/steps.txt
  sleep 1; shot code; views $SP/ > $O/k-views.txt
  world_stop
  cp $O/broker.log $O/k-broker.log
else echo "k: no AHL_SETTINGS_APK" > $O/k-key.txt; rm -rf $HK; fi
exec 7>&- 8>&-; kill $FPF $DF 2>/dev/null; wait $FPF $DF 2>/dev/null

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
chk "world 2: the prompts' windows have their own titles on the desktop (Screen lock, the app's title), not the package's label" \
  "grep -q 'desktop tasks: told app [0-9]* [^ ]*desktopfiles Screen lock ' $O/b-broker.log && grep -q 'desktop tasks: told app [0-9]* [^ ]*desktopfiles Key ' $O/b-broker.log"
chk "world 3: the prompt cancelled: the start ends locked, the user stays locked" \
  "stepped c-prompt && grep -q 'Error: the device is locked: the credential was not confirmed' $O/c-shellstart.txt && grep -q '^rc=1' $O/c-shellstart.txt && grep -qx RUNNING_LOCKED $O/c-ustate-cancelled.txt && grep -q 'keyguard showing true' $O/c-kg-cancelled.txt"
chk "world 3: the credential verified otherwise unlocks the user" "grep -qi 'verified successfully' $O/c-verify.txt && grep -qx RUNNING_UNLOCKED $O/c-ustate.txt"
chk "world 3: the PIN removed: no screen lock, the keys of the user's authentication gone (AOSP), the unlocked device's kept" \
  "grep -qi 'cleared' $O/c-clear.txt && grep -q 'key state secure false' $O/c-keys.txt && grep -q 'key use auth = absent' $O/c-keys.txt && grep -q 'key use op = absent' $O/c-keys.txt && grep -q 'key use udr = ok 32' $O/c-keys.txt"
chk "world 4: no credential: unlocked at the start, no prompt" \
  "grep -qx RUNNING_UNLOCKED $O/d-ustate.txt && grep -q 'keyguard showing false secure false' $O/d-kg.txt && ! grep -q 'Status: locked' $O/d-shellstart.txt && stepped d-start"
E=$O/e-broker.log
chk "world 5: no screen lock, the keyring's secret (Secret portal): the lock is set as the desktop's key, the user stays unlocked, no prompt" \
  "grep -q 'call RetrieveSecret secret given' $O/deskfake.log && grep -aq 'desktop key: the screen lock of user 0 is the desktop.s key now' $E && grep -qx RUNNING_UNLOCKED $O/e-ustate.txt && grep -q 'keyguard showing false secure true' $O/e-kg.txt"
chk "world 5: a recovery code made with the key: 24 characters of Crockford's base32 in groups of four (the broker's state)" \
  "grep -qx 'state=desktop' $O/e-key.txt && grep -qE '^code=([0-9A-HJKMNP-TV-Z]{4}-){5}[0-9A-HJKMNP-TV-Z]{4}\$' $O/e-key.txt && grep -aq 'desktop key: the screen lock of user 0 is the desktop.s key now, with a recovery code' $E"
chk "world 5: no Safety Center (config_enableSafetyCenter); Settings' own Security page opens, without Screen lock (shot-security.png)" \
  "grep -aq 'Device does not support Safety Center, it will be disabled' $O/e-logcat.txt && grep -q 'com.android.settings' $O/e-activities-security.txt && ! grep -qi 'ChooseLockGeneric\\|permissioncontroller' $O/e-activities-security.txt"
chk "world 5: the keys of the user's authentication made and usable (setting the lock authenticates), the device not locked" \
  "grep -q 'key state secure true locked false' $O/e-keys.txt && grep -q 'key make auth = made' $O/e-keys.txt && grep -q 'key make op = made' $O/e-keys.txt && grep -q 'key use auth = ok 32' $O/e-keys.txt"
chk "world 5: the desktop locked (screen saver): Android's display sleeps, the keyguard locks, the device locked: the key of the unlocked device refused" \
  "stepped e-locked && grep -q 'relocked true' $O/e-kg-locked.txt && grep -q 'key state secure true locked true' $O/e-keys-locked.txt && ! grep -q 'key use udr = ok' $O/e-keys-locked.txt"
chk "world 5: ... no prompt of Android while the desktop is locked" "! grep -q 'DesktopKeyguardPrompt' $O/e-activities-locked.txt"
chk "world 5: the desktop unlocked: Android unlocked with the desktop's key, no prompt, the keys usable (gatekeeper's new token)" \
  "stepped e-unlocked && grep -aq 'desktop key: the desktop is unlocked: Android unlocked with the desktop.s key' $E && grep -q 'key state secure true locked false' $O/e-keys-unlocked.txt && grep -q 'key use udr = ok 32' $O/e-keys-unlocked.txt && grep -q 'key use auth = ok 32' $O/e-keys-unlocked.txt && ! grep -q 'DesktopKeyguardPrompt' $O/e-activities-unlocked.txt"
chk "world 5: BiometricPrompt with the device credential: the desktop's reader confirms the desktop's key, the key of each use works with its token (shot-key-prompt.png)" \
  "stepped e-dialog && stepped e-verify && grep -aq 'biometric prompt: the desktop.s key: fingerprint matched' $O/e-logcat.txt && grep -aq 'desktop key: the device credential confirmed' $E && grep -q 'key prompt succeeded 1' $O/e-keyprompt.txt && grep -q 'key prompt op = 32' $O/e-keyprompt.txt"
chk "world 6: locked at the start, unlocked with the desktop's key without a prompt; the shell's start goes on, the keys work" \
  "grep -aq 'desktop key: .*Android unlocked with the desktop.s key' $O/f-broker.log && grep -qx RUNNING_UNLOCKED $O/f-ustate.txt && grep -q 'keyguard showing false' $O/f-kg.txt && grep -q 'Status: ok' $O/f-shellstart.txt && grep -q '^rc=0' $O/f-shellstart.txt && ! grep -q 'DesktopKeyguardPrompt' $O/f-activities.txt && grep -q 'key use auth = ok 32' $O/f-keys.txt"
chk "world 6: no fingerprint reader, no AHL action of polkit: the desktop's password asked, the dialog says how to set it up" \
  "stepped f-dialog-none && stepped f-none && grep -aq 'polkit: no password of the desktop here' $O/f-broker.log && ! grep -q 'key prompt op = 32' $O/f-keyprompt-none.txt"
chk "world 6: polkit's check: AHL's action, the broker's own connection as the subject, user interaction (flags 1)" \
  "grep -q \"^polkit CheckAuthorization system-bus-name name :[0-9.]* is sender True action io.github.jimbambuli.ahl.confirm-credential flags 1 \" $O/f-polkit.txt"
chk "world 6: the agent's no: not confirmed, Try again asks again (no token without the password)" "stepped f-asked && stepped f-not-confirmed && stepped f-again && grep -aq 'polkit: the desktop.s password not confirmed' $O/f-broker.log"
chk "world 6: the desktop's password confirmed: the key of each use works with the broker's token (shot-password.png)" \
  "grep -aq 'polkit: the desktop.s password confirmed' $O/f-broker.log && grep -aq 'desktop key: the device credential confirmed' $O/f-broker.log && grep -q 'key prompt succeeded 1' $O/f-keyprompt.txt && grep -q 'key prompt op = 32' $O/f-keyprompt.txt"
chk "world 7: the keyring without a secret: locked, the recovery code's window; cancelled, the start ends locked" \
  "grep -q 'call RetrieveSecret secret none' $O/deskfake.log && stepped g-recovery && grep -qx RUNNING_LOCKED $O/g-ustate.txt && grep -q 'Error: the device is locked' $O/g-shellstart.txt && grep -q '^rc=1' $O/g-shellstart.txt && grep -qx state=recover $O/g-key.txt && ! grep -q '^code=' $O/g-key.txt"
chk "world 10: another keyring's secret: known without a failed attempt, the recovery code's window at the app's start" \
  "grep -aq 'desktop key: the keyring.s secret is not the key.s: the recovery code unlocks' $O/j-broker.log && ! grep -aq 'does not match the screen lock' $O/j-broker.log && stepped j-recovery"
chk "world 10: a wrong code refused, the user stays locked" "stepped j-wrong && grep -qx RUNNING_LOCKED $O/j-ustate-wrong.txt && grep -aq 'recovery: a wrong code' $O/j-broker.log"
chk "world 10: the right code (typed in small letters) unlocks, the start goes on, the keys bound to the lock stay (shot-recovery.png)" \
  "grep -aq 'recovery: Android unlocked with the recovery code' $O/j-broker.log && grep -q '^rc=0' $O/j-shellstart.txt && grep -qx RUNNING_UNLOCKED $O/j-ustate.txt && grep -q 'key use auth = ok 32' $O/j-keys.txt"
chk "world 10: the lock is a new desktop's key with the same code" \
  "grep -aq 'recovery: the screen lock is a new desktop.s key now (the same recovery code)' $O/j-broker.log && grep -qx state=desktop $O/j-key.txt && [ \"\$(grep '^code=' $O/j-key.txt)\" = \"code=$CODE\" ]"
chk "world 11: the new keyring's secret unlocks at the start; AHL Settings shows the code on the page Privacy (shot-code.png)" \
  "grep -qx RUNNING_UNLOCKED $O/k-ustate.txt && [ \"\$(grep '^code=' $O/k-key.txt)\" = \"code=$CODE\" ] && stepped k-code && grep -q ' id/recovery_copy ' $O/k-views.txt"
chk "worlds 8, 9: a PIN of the user's own stays: locked at the start, not unlocked by the desktop's key, Android's PIN verifies" \
  "grep -qi 'pin set' $O/h-setpin.txt && ! grep -aq 'desktop.s key now' $O/h-broker.log && grep -qx RUNNING_LOCKED $O/i-ustate.txt && grep -q 'keyguard showing true' $O/i-kg.txt && ! grep -aq 'Android unlocked with the desktop' $O/i-broker.log && grep -qi 'verified successfully' $O/i-verify.txt"
chk "no crash of gatekeeperd, the HAL or the keyguard's process" \
  "! grep -aqE '>>> /system/bin/gatekeeperd <<<|>>> /apex/com.android.hardware.gatekeeper/bin/hw/android.hardware.gatekeeper-service.nonsecure <<<|FATAL EXCEPTION.*desktopfiles' $O/[abcdefgij]-logcat.txt && ! grep -qE 'hals: (gatekeeperd|vendor.gatekeeper_nonsecure) exited' $O/[abcdefgij]-broker.log"
world_end

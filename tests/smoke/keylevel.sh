# Smoke test "keylevel" (sourced by pkg.sh): the keys of AndroidKeyStore say that software keeps them, and each kind stays usable: after the next start, and after the world was
# killed in the middle of their use. The screen lock's PIN goes on, a wrong one does not.
# With AHL_TEST_OLD, the program of an older AHL (its AppImage), that one makes the keys, the PIN and a backup: what a user has who updates. Its keys may state another level;
# the new KeyMint moves each to its own at its first use (KEY_REQUIRES_UPGRADE), so the kill falls between moved keys and others.
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
P=io.github.jimbambuli.ahl.backup PIN=2468 NEW=$CLI OLD=${AHL_TEST_OLD:-$CLI} KINDS="aes rsa ec hmac imported-aes imported-hmac attested unlocked auth" MANY=150
s() { timeout 60 $CLI shell "$@" < /dev/null 2>&1; }
user() { s dumpsys activity users | grep -oE 'RUNNING_(UN)?LOCK[A-Z]*' | head -1; }
verify() { s cmd lock_settings verify --old $1; }
# app FILE make|look NAMES: the app's lines of this run
app() {
  local l=$AHL_HOME/log/$P.log n; n=$(cat $l 2> /dev/null | wc -l)
  s cmd activity start-activity -W -n $P/.Main --activity-single-top --es do keys-$2 --es names $3 > $O/$1-start.txt
  for i in $(seq 600); do tail -n +$((n + 1)) $l 2> /dev/null | grep -aq "BACKUP done keys-$2" && break; sleep 0.1; done
  tail -n +$((n + 1)) $l | grep -ao 'KEYS .*' | cut -c6- > $O/$1.txt
}
# start NAME: the world, whose user the PIN unlocks at Android's prompt
start() {
  local q; rm -f $AHL_HOME/log/$P.log; $CLI $P > $O/$1-world.txt 2>&1 < /dev/null & q=$!
  for i in $(seq 200); do s dumpsys activity activities | grep topResumed | grep -q ConfirmLock && break; kill -0 $q 2> /dev/null || break; sleep 0.3; done; sleep 1
  { user; s cmd input text $PIN; sleep 0.5; s cmd input keyevent ENTER; for i in $(seq 60); do user | grep -q UNLOCKED && break; sleep 0.3; done; user; } > $O/$1-user.txt
  for i in $(seq 300); do kill -0 $q 2> /dev/null || break; sleep 0.1; done; kill $q 2> /dev/null; wait $q
}
# levels NAME: what keystore2 has stored, by security level (0 software, 1 trusted environment): the parameters of its keys, the key blobs KeyMint made (sealed: under the screen lock's key as well)
levels() {
  rm -rf $O/db; cp -r $AHL_HOME/broker/misc/keystore $O/db
  python3 -I - $O/db/persistent.sqlite > $O/$1-levels.txt 2>&1 <<'PY'
import collections, sqlite3, sys
d = sqlite3.connect(sys.argv[1]); n = collections.Counter()
for level, count in d.execute("SELECT security_level, count(*) FROM keyparameter GROUP BY 1"): n["parameters%d" % level] = count
for blob, sealed in d.execute("SELECT blob, id IN (SELECT blobentryid FROM blobmetadata WHERE tag = 1) FROM blobentry WHERE subcomponent_type = 0 AND state = 0"):
    # [version, [[[level, ...], ...], ...]] in CBOR
    n["sealed" if sealed or blob[:3] != b"\x82\x00\x85" else "blobs%d" % blob[5]] += 1
for k in "parameters0", "parameters1", "blobs0", "blobs1", "sealed": print(k, n[k])
PY
  rm -rf $O/db
}
lv() { sed -n "s/^$2 //p" $O/$1-levels.txt; }
all_ok() { local k; for k in $KINDS; do [ $k = "$2" ] || grep -qx "$k ok ${3:-0}" $O/$1.txt || return 1; done; }
stop() { $CLI stop > /dev/null 2>&1; }

CLI=$OLD
$CLI --install $T/broker/backuptest.apk > $O/install.txt 2>&1
s cmd lock_settings set-pin $PIN > $O/old-pin.txt; verify $PIN > $O/old-verify.txt
app old-make make all; app old-many make many:1:$MANY
verify $PIN >> $O/old-verify.txt; app old look all; stop; levels old
chk "$($CLI --version | head -1): a PIN and a key of each kind, all usable ($(cut -d' ' -f1,3 $O/old.txt | tr '\n' ',')); stored: $(tr '\n' ' ' < $O/old-levels.txt)" \
  "all_ok old '' '[012]' && [ \$(grep -c 'made true' $O/old-many.txt) = $MANY ]"
[ -z "$AHL_TEST_OLD" ] || { mkdir -p $O/saved; $CLI backup $O/saved > $O/backup.txt 2>&1; }

CLI=$NEW; start new
chk "the next start: Android asks for the PIN and unlocks the user with it ($(tr '\n' ' ' < $O/new-user.txt))" "head -1 $O/new-user.txt | grep -q RUNNING_LOCKED && tail -n 1 $O/new-user.txt | grep -q UNLOCKED"
sleep 16; verify 1111 > $O/wrong.txt; app wrong look all
chk "a wrong PIN is refused and gives the key that needs the PIN nothing ($(grep '^auth' $O/wrong.txt))" "! grep -qi 'verified successfully' $O/wrong.txt && grep -qx 'auth UserNotAuthenticatedException 0' $O/wrong.txt"
verify $PIN > $O/right.txt; app new look all
chk "the PIN verifies; then every key is usable and says software: $(tr '\n' ',' < $O/new.txt)" "grep -qi 'verified successfully' $O/right.txt && all_ok new"
# half of the others used, then the world killed while they go on
app half look many:1:20
chk "... 20 more keys" "[ \$(grep -c '^many[0-9]* ok 0\$' $O/half.txt) = 20 ]"
W=$(mine 'keystore2|keymint|bwrap')
s cmd activity start-activity -n $P/.Main --activity-single-top --es do keys-look --es names many:21:$MANY > $O/kill-start.txt
for i in $(seq 200); do grep -aq 'KEYS many25 ' $AHL_HOME/log/$P.log && break; sleep 0.02; done
kill -KILL $W 2> /dev/null; sleep 1; stop; levels killed
chk "killed with SIGKILL while keys were in use; stored then: $(tr '\n' ' ' < $O/killed-levels.txt)" "grep -aq 'KEYS many25 ' $AHL_HOME/log/$P.log && ! grep -aq 'KEYS many$MANY ' $AHL_HOME/log/$P.log && [ \$(lv killed parameters1) = 0 ]"
[ "$(lv old blobs1)" = 0 ] || chk "... the kill fell between keys moved to the new level and others" "[ \$(lv killed blobs1) -gt 0 ] && [ \$(lv killed blobs1) -lt \$(lv old blobs1) ]"

start again; verify $PIN > $O/again-verify.txt; app again look all; app again-many look many:1:$MANY
chk "the start after it: the PIN unlocks ($(tr '\n' ' ' < $O/again-user.txt)), every key is usable: $(tr '\n' ',' < $O/again.txt)" "tail -n 1 $O/again-user.txt | grep -q UNLOCKED && all_ok again"
chk "... and all $MANY others" "[ \$(grep -c '^many[0-9]* ok 0\$' $O/again-many.txt) = $MANY ]"
stop; start third; verify $PIN > $O/third-verify.txt; app third look all; stop; levels third
chk "one more start: the same; stored: $(tr '\n' ' ' < $O/third-levels.txt)" "tail -n 1 $O/third-user.txt | grep -q UNLOCKED && all_ok third && [ \$(lv third parameters1) = 0 ]"
if [ -n "$AHL_TEST_OLD" ] && grep -q 'not installed: backup' $O/backup.txt; then echo "note the older AHL has no backup" >> $O/summary.txt
elif [ -n "$AHL_TEST_OLD" ]; then
  export AHL_HOME=$O/run/second APPSLOG=$O/run/second/log APPS=$O/run/second/apps
  $CLI restore $O/saved/*.tar > $O/restore.txt 2>&1; echo "rc $?" >> $O/restore.txt
  start back; verify $PIN > $O/back-verify.txt; app back look all; stop
  chk "the older AHL's backup in a new directory: the PIN unlocks, every key is usable: $(tr '\n' ',' < $O/back.txt)" "grep -qx 'rc 0' $O/restore.txt && tail -n 1 $O/back-user.txt | grep -q UNLOCKED && all_ok back"
  rm -f $O/saved/*.tar
fi
cat $O/summary.txt; [ $ok = 0 ]

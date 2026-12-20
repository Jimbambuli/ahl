# Smoke test "starterplus" (sourced by pkg.sh, AHL_STARTER_APK: the starter's stand-in): what the starter app and the command
# line need beyond startertest.sh (SA6): a recording of a start (debug: ahl.Recording), a web link to the desktop's browser
# (AhlDesktopFiles' DesktopOpen, OpenURI portal), the desktop entry of a pinned shortcut (DesktopEntries.shortcuts, the
# command line's `shortcut PACKAGE ID`). Results in $O/summary.txt.
ok=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
rm -f $O/summary.txt
P=io.github.jimbambuli.ahl.st S=io.github.jimbambuli.ahl.settings B=$T/broker BL=$AHL_HOME/log/broker.log L=$APPSLOG/io.github.jimbambuli.ahl.st.log SL=$APPSLOG/io.github.jimbambuli.ahl.settings.log
python3 -I $B/portalfake.py $O/no > $O/portal.log 2>&1 & PP=$!
rc() { "$@" > $O/last.txt 2>&1 < /dev/null; echo $?; }
new() { wc -l < $1 2> /dev/null || echo 0; }
since() { tail -n +$(($2 + 1)) $1 2> /dev/null; }
swait() { for i in $(seq $(($4 * 10))); do since $1 $2 | grep -qaE "$3" && return 0; sleep 0.1; done; echo "timeout: $3"; return 1; }
$CLI $B/st.apk > $O/install.txt 2>&1; swait $L 0 "ST create" 20
$CLI $S > /dev/null 2>&1; swait $SL 0 'ST starter up' 20
# --- debug: every start of the app recorded (AppConfig debug), here one that crashes: a snapshot 1.5 s after its activity is
# in the foreground, the zip after its process ended
$CLI shell config put $P debug debug > /dev/null; $CLI shell cmd activity force-stop $P > /dev/null 2>&1
n=$(new $L); $CLI $P > /dev/null; swait $L $n "ST create" 20; BN=$(new $BL); swait $BL $BN "recording .*: 00-Main" 10
$CLI $P -- --es cmd crash > /dev/null
# the recording once it is written whole (a busy machine: the file is there before its directory), 30 s at most
Z=; t=$((SECONDS + 30)); while [ -z "$Z" ] && [ $SECONDS -lt $t ]; do
  for z in $(ls $AHL_HOME/log/debug/$P-*.zip 2> /dev/null); do unzip -tq $z > /dev/null 2>&1 && unzip -l $z | grep -q Main/activity && Z=$z && break; done
  [ -n "$Z" ] || sleep 0.2; done
chk "debug: a recording of the start" '[ -n "$Z" ] && unzip -l $Z | grep -q manifest.json && unzip -l $Z | grep -qE "0[0-9]-Main/activity.txt" && unzip -p $Z "*/log*.txt" | grep -q "ST intent" && unzip -p $Z "*Main/activity.txt" | grep -q "View Hierarchy"'
chk "debug: personal data removed" '! unzip -p $Z "*/log*.txt" "*/activity.txt" | grep -qF "$HOME/" && unzip -p $Z "*/CONTENTS.txt" | grep -q Removed'
chk "debug: listed" '[ -n "$Z" ] && $CLI debug $P | grep -q "$(basename "$Z")"'
$CLI shell config put $P debug > /dev/null
n=$(new $L); chk "a web link of an app: the desktop's browser" '$CLI $P -- --es cmd web > /dev/null; for i in $(seq 50); do grep -q "OpenURI https://example.org/web" $O/portal.log && break; sleep 0.1; done; grep -q "OpenURI https://example.org/web" $O/portal.log'
# --- pinned shortcuts (DesktopEntries.shortcuts): the app asks, the default launcher (the starter) confirms, the shortcut gets a desktop entry that starts it
n=$(new $L); SN=$(new $SL); ES=$DATA/applications/io.github.Jimbambuli.AHL.$P.shortcut.pinned.desktop
chk "requestPinShortcut: the starter confirms, the app gets the result" '$CLI $P -- --es cmd pin > /dev/null; swait $L $n "ST pin supported true requested true" 20 && swait $SL $SN "ST pin shortcut pinned Pinned one valid true accepted true" 20 && swait $L $n "ST pin result 1" 20'
chk "... its desktop entry starts the shortcut" 'for i in $(seq 50); do [ -f $ES ] && break; sleep 0.1; done; grep -qx "Name=Pinned one" $ES && grep -q "^Exec=.* shortcut $P pinned$" $ES && n=$(new $L) && eval "$(sed -n "s/^Exec=//p" $ES)" > /dev/null 2>&1 && swait $L $n "ST intent android.intent.action.VIEW data ahlst://pinned" 10'
kill $PP
cat $O/summary.txt
[ $ok = 0 ]

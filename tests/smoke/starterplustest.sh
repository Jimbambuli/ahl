# Smoke test "starterplus" (sourced by pkg.sh): what the starter app and command line need beyond startertest.sh: a recording of a start (ahl.Recording), a web link to the desktop's browser (OpenURI portal), the desktop entry of a pinned shortcut (`shortcut PACKAGE ID`).
ok=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
rm -f $O/summary.txt
P=io.github.jimbambuli.ahl.st S=io.github.jimbambuli.ahl.settings B=$T/broker BL=$AHL_HOME.outside/log/broker.log L=$APPSLOG/io.github.jimbambuli.ahl.st.log SL=$APPSLOG/io.github.jimbambuli.ahl.settings.log
python3 -I $B/portalfake.py $O/no > $O/portal.log 2>&1 & PP=$!
rc() { "$@" > $O/last.txt 2>&1 < /dev/null; echo $?; }
new() { wc -l < $1 2> /dev/null || echo 0; }
since() { tail -n +$(($2 + 1)) $1 2> /dev/null; }
swait() { for i in $(seq $(($4 * 10))); do since $1 $2 | grep -qaE "$3" && return 0; sleep 0.1; done; echo "timeout: $3"; return 1; }
$CLI $B/st.apk > $O/install.txt 2>&1; swait $L 0 "ST create" 20
$CLI $S > /dev/null 2>&1; swait $SL 0 'ST starter up' 20
# --- debug: every start of the app recorded, here one that crashes: a snapshot 1.5 s after its activity is in the foreground, the zip after its process ended
$CLI shell config put $P debug debug > /dev/null; $CLI shell cmd activity force-stop $P > /dev/null 2>&1
n=$(new $L); $CLI $P > /dev/null; swait $L $n "ST create" 20; BN=$(new $BL); swait $BL $BN "recording .*: 00-Main" 10
$CLI $P -- --es cmd crash > /dev/null
# the recording once it is written whole (the file is there before its directory), 30 s at most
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
# an id and a label of several lines: one entry with one command, which starts that shortcut
ID=$'two "$HOME"\nExec=/usr/bin/false\nX-Rest=ü'; HEX=x$(printf %s "$ID" | od -An -v -tx1 | tr -d ' \n'); EH=$DATA/applications/io.github.Jimbambuli.AHL.$P.shortcut.$HEX.desktop
# as GLib reads it, the last of equal keys
key() { python3 -I -c 'import sys; from gi.repository import GLib; k = GLib.KeyFile(); k.load_from_file(sys.argv[1], 0); print(k.get_string("Desktop Entry", sys.argv[2]))' "$1" $2; }
one() { key $EH Exec | grep -q " shortcut $P $HEX$" && [ $(grep -c "^Exec" $EH) = 1 ] && ! grep -q "^X-Rest" $EH; }
n=$(new $L); $CLI $P -- --es cmd pin --es id "$ID" > /dev/null; swait $L $n "ST pin result" 20; for i in $(seq 50); do [ -f $EH ] && break; sleep 0.1; done
chk "a shortcut whose id and label have several lines: its entry has one command" 'one && [ "$(key $EH Name)" = "Pinned two \"\$HOME\" Exec=/usr/bin/false X-Rest=ü" ]'
chk "... which starts it" 'n=$(new $L) && eval "$(key $EH Exec)" > /dev/null 2>&1 && swait $L $n "ST intent android.intent.action.VIEW data ahlst://pinned" 10'
# an entry with another command: written again at the next start of the world, the others stay
sed -i 's|^Exec=.*|Exec=/usr/bin/false\nX-Rest=1|' $EH; M=$(stat -c %i $ES)
$CLI stop > /dev/null 2>&1; $CLI $P > /dev/null 2>&1
chk "the world's next start writes an entry with another command again, only that one" 'for i in $(seq 100); do one && break; sleep 0.1; done; one && [ $M = $(stat -c %i $ES) ]'
kill $PP
cat $O/summary.txt
[ $ok = 0 ]

# Smoke test "picker" (sourced by pkg.sh in its KWin session): Android's file picker is the desktop's file dialog (R73). The
# system's document manager is AhlDesktopFiles' picker (role SYSTEM_DOCUMENT_MANAGER, OPEN_DOCUMENT resolves to it, no
# DocumentsUI), GET_CONTENT of images stays Android's photo picker. The test app picker (tests/apps/pickertest) asks, a fake
# FileChooser portal (pickportal.py) answers as the user: a text file opened (read, written back, persistable), two files
# at once (EXTRA_ALLOW_MULTIPLE, the types as the dialog's filter), GET_CONTENT (read only), a folder (OPEN_DOCUMENT_TREE:
# listed, read, a file and a folder made, renamed, deleted; no way out of it), a new file (CREATE_DOCUMENT: the proposed
# name, the dialog starts in the picked folder), the dialog cancelled (RESULT_CANCELED); after the world's restart the kept
# grants still open the file and the folder. Files of the test's home only. Then, for a look (not checked), the dialog of
# KDE's portal backend (xdg-desktop-portal-kde) for the app's «Open» on the test session's desktop (shot-kde.png).
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
P=io.github.jimbambuli.ahl.picker B=$T/broker BL=$AHL_HOME/log/broker.log L=$APPSLOG/io.github.jimbambuli.ahl.picker.log
new() { wc -l < $1 2> /dev/null || echo 0; }
since() { tail -n +$(($2 + 1)) $1 2> /dev/null; }
swait() { for i in $(seq $(($4 * 10))); do since $1 $2 | grep -qaE "$3" && return 0; sleep 0.1; done; echo "timeout: $3"; return 1; }
D=$HOME/Desk; mkdir -p $D/folder; printf 'hello a\n' > $D/a.txt; printf 'hello b\n' > $D/b.txt; python3 -I $B/openfiles.py $D; printf 'hello x\n' > $D/folder/x.txt; printf 'bye\n' > $D/folder/gone.txt
A=$O/answers; : > $A
python3 -I $B/pickportal.py $A > $O/portal.txt 2>&1 & PP=$!
for i in $(seq 50); do grep -q ready $O/portal.txt && break; sleep 0.1; done
cmd() { local n=$(new $L) c=$(new $O/portal.txt); echo "$2" >> $A; $CLI $P -- --es cmd $1 > $O/start-$1.txt 2>&1; swait $L $n "PK $1 " 60; since $L $n | grep -a "PK $1 " | tail -1 > $O/res-$1.txt; since $O/portal.txt $c > $O/call-$1.txt; }
res() { grep -qaE "$2" $O/res-$1.txt; }
call() { grep -qaE "$2" $O/call-$1.txt; }
U='content://io\.github\.jimbambuli\.ahl\.desktopfiles\.documents'

chk "installed: the test app" '$CLI --install $B/picker.apk > $O/install.txt 2>&1'
$CLI shell cmd role get-role-holders --user 0 android.app.role.SYSTEM_DOCUMENT_MANAGER > $O/role.txt 2>&1
$CLI shell cmd package resolve-activity --brief --user 0 -a android.intent.action.OPEN_DOCUMENT -c android.intent.category.OPENABLE -t '*/*' > $O/resolve-open.txt 2>&1
$CLI shell cmd package resolve-activity --brief --user 0 -a android.intent.action.OPEN_DOCUMENT_TREE > $O/resolve-tree.txt 2>&1
$CLI shell cmd package resolve-activity --brief --user 0 -a android.intent.action.GET_CONTENT -c android.intent.category.OPENABLE -t 'image/*' > $O/resolve-image.txt 2>&1
$CLI shell cmd package list packages > $O/packages.txt 2>&1
chk "the system's document manager (role SYSTEM_DOCUMENT_MANAGER) is AhlDesktopFiles, not DocumentsUI (not in the world)" 'grep -qx io.github.jimbambuli.ahl.desktopfiles $O/role.txt && grep -q "^package:io.github.jimbambuli.ahl.desktopfiles$" $O/packages.txt && ! grep -q documentsui $O/packages.txt'
chk "OPEN_DOCUMENT and OPEN_DOCUMENT_TREE resolve to its picker" 'grep -qx "io.github.jimbambuli.ahl.desktopfiles/.DesktopPicker" $O/resolve-open.txt && grep -qx "io.github.jimbambuli.ahl.desktopfiles/.DesktopPicker" $O/resolve-tree.txt'
chk "GET_CONTENT of images stays Android's photo picker (MediaProvider)" 'tail -1 $O/resolve-image.txt | grep -q "^com.android.providers.media.module/"'

cmd open1 "file://$D/a.txt"
chk "OPEN_DOCUMENT text/plain: the desktop's dialog (OpenFile, its title, the type as its filter, one file)" "call open1 \"^OpenFile '[^']+' \\{'filters': \\[\\('text/plain', \\[\\(1, 'text/plain'\\)\\]\\)\\]\\}\$\""
chk "... the app gets a document of AhlDesktopFiles (its name and type), reads it" "res open1 \"PK open1 $U/document/p[0-9]+ name a.txt type text/plain read hello a written\""
chk "... writes it back into the desktop's file" '[ "$(cat $D/a.txt)" = "hello a edited by Android" ]'
chk "... takes the grant persistable (takePersistableUriPermission)" "res open1 'persisted 1\$'"
cmd openmulti "file://$D/a.txt file://$D/picture.png"
chk "two files at once (EXTRA_ALLOW_MULTIPLE): the dialog with multiple, the types (EXTRA_MIME_TYPES) as its filter" "call openmulti \"^OpenFile '[^']+' \\{'filters': \\[\\('text/plain, image/png', \\[\\(1, 'text/plain'\\), \\(1, 'image/png'\\)\\]\\)\\], 'multiple': True\\}\""
chk "... both in the result's ClipData, read" "res openmulti 'PK openmulti n 2 a.txt:26,picture.png:[0-9]+$'"
cmd get "file://$D/b.txt"
chk "GET_CONTENT */*: the dialog (no filter), the file read" "call get \"^OpenFile '[^']+' \\{\\}\$\" && res get \"PK get $U/document/p[0-9]+ read hello b \""
chk "... read only, not persistable (as DocumentsUI gives it)" "res get 'write denied persistable false$'"
cmd tree "file://$D/folder"
chk "OPEN_DOCUMENT_TREE: the dialog for a folder (OpenFile directory)" "call tree \"^OpenFile '[^']+' \\{'directory': True\\}\$\""
chk "... the folder's tree: listed, a file read" "res tree \"PK tree $U/tree/t[0-9]+%3A before gone.txt,x.txt read hello x \""
chk "... a file and a folder made, a file in it, one renamed, one deleted" "res tree 'made renamed.txt deep.txt deleted true after renamed.txt,sub/,x.txt in sub deep.txt '"
chk "... on the desktop's folder" '[ "$(cat $D/folder/renamed.txt)" = "tree file" ] && [ "$(cat $D/folder/sub/deep.txt)" = "deep file" ] && [ ! -e $D/folder/gone.txt ] && [ ! -e $D/folder/new.txt ]'
chk "... a document id out of the folder (..) is refused" "res tree 'escape refused persisted 2$'"
cmd save "file://$D/folder/made.txt"
chk "CREATE_DOCUMENT: the dialog (SaveFile) with the proposed name and its type's extension, in the picked folder (EXTRA_INITIAL_URI)" "call save \"^SaveFile '[^']+' \\{'current_folder': '$D/folder', 'current_name': 'made.txt'\\}\$\""
chk "... the new file written, persistable" "res save \"PK save $U/document/p[0-9]+ name made.txt written persisted 3\$\" && [ \"\$(cat $D/folder/made.txt)\" = 'saved by Android' ]"
cmd cancel cancel
chk "the dialog cancelled: RESULT_CANCELED" "res cancel 'PK cancel result 0\$' && call cancel '^OpenFile'"
kill $PP; wait $PP 2> /dev/null

# UriGrantsManagerService writes the persisted grants 10 s after a change (schedulePersistUriGrants), as on a device
G=$AHL_HOME/broker/system/urigrants.xml; uris() { for c in open1 tree save; do grep -ao "content://[^ ]*" $O/res-$c.txt | head -1; done; }
written() { local u; for u in $(uris); do grep -qaF "$u" $G 2> /dev/null || return 1; done; }
for i in $(seq 300); do written && break; sleep 0.1; done
chk "the persisted grants written (/data/system/urigrants.xml: the file, the folder, the new file)" 'written'
$CLI stop > $O/stop.txt 2>&1
$CLI $P -- --es cmd again > $O/start-again.txt 2>&1; swait $L 0 "PK again " 120 > /dev/null; grep -a "PK again " $L | tail -1 > $O/res-again.txt
chk "after the world's restart: the kept grants (3) open the file and the folder, a file made in it" "res again 'PK again persisted 3 one hello a edited by Android tree after.txt,made.txt,renamed.txt,sub/,x.txt\$' && [ \"\$(cat $D/folder/after.txt)\" = 'after restart' ]"

# for a look: KDE's file dialog (xdg-desktop-portal with its KDE backend on this session) for the app's «Open file»
if [ -x /usr/libexec/xdg-desktop-portal-kde ]; then
  mkdir -p $XDG_CONFIG_HOME/xdg-desktop-portal; printf '[preferred]\ndefault=kde\n' > $XDG_CONFIG_HOME/xdg-desktop-portal/portals.conf
  ( export XDG_CURRENT_DESKTOP=KDE QT_QPA_PLATFORM=wayland; cd $D   # the dialog starts in its backend's directory: the test's files
    /usr/libexec/xdg-permission-store > $O/kde-store.log 2>&1 &
    /usr/libexec/xdg-desktop-portal-kde > $O/kde-backend.log 2>&1 &
    sleep 2; /usr/libexec/xdg-desktop-portal > $O/kde-xdp.log 2>&1 &
    sleep 3; $CLI $P -- --es cmd openmulti > /dev/null 2>&1; sleep 6
    # KIO's notice of a worker it cannot start here (its places' "tags", baloo) comes first: Return closes it
    F=$(readlink -f $T/own)/bin/fakein
    for k in 1 2; do spectacle -b -n -f -o $O/shot-kde-$k.png > /dev/null 2>&1; $F key 28 1 key 28 0; sleep 2; done
    spectacle -b -n -f -o $O/shot-kde.png > /dev/null 2>&1
    kill $(jobs -p) 2> /dev/null; wait ) > $O/kde.txt 2>&1
fi
cat $O/summary.txt
[ $ok = 0 ]

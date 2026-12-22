#!/bin/bash
# Smoke test "files": the shared storage and MediaStore of AOSP's MediaProvider in the device world (world.sh), with
# io.github.jimbambuli.ahl.files (saves an own picture and download, its own directory) and io.github.jimbambuli.ahl.files2
# (another app: what it sees of them, without and with READ_MEDIA_IMAGES). The desktop's folders of the test (XDG_*_DIR in
# OUTDIR/home, never the user's): Download, Pictures (with desktop.png), Music and Videos, read and written as the world's
# (R37, R74). The file picker (DocumentsUI, ExternalStorageProvider): a text file of Download picked at that folder, changed,
# saved, its access kept; the world anew on its data: opened again with the kept access only. The picture picker (Gallery2). Free space as an app store asks.
# DownloadManager into Download is part download's; what the removed path's files.sh did besides is named in new-path-open.txt
# (files-other, files-web, files-download: its gui.sh drove DocumentsUI by the views' texts, which the world's view dump has not).
# usage: files.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" -- "$@"
F1=io.github.jimbambuli.ahl.files F2=io.github.jimbambuli.ahl.files2
X=$O/home; DL=$X/Desk-Download PIC=$X/Desk-Pictures MUS=$X/Desk-Music VID=$X/Desk-Videos
rm -rf $DL $PIC $MUS $VID; mkdir -p $DL $PIC $MUS $VID
export XDG_DOWNLOAD_DIR=$DL XDG_PICTURES_DIR=$PIC XDG_MUSIC_DIR=$MUS XDG_VIDEOS_DIR=$VID
base64 -d <<< iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg== > $PIC/desktop.png
echo hello > $DL/note.txt
mark() { echo $(cat $WL/$F1.log 2> /dev/null | wc -l):$(cat $WL/$F2.log 2> /dev/null | wc -l); }   # the apps' log lines so far
since() { { tail -n +$((${1%:*} + 1)) $WL/$F1.log; tail -n +$((${1#*:} + 1)) $WL/$F2.log; } > $2 2> /dev/null; }   # MARK FILE: the lines after it
# MARK REGEX S FILE: the apps' lines after MARK into FILE once one matches, within S seconds (waitfor counts the world's logcat too: each line twice)
until_since() { for i in $(seq $(( $3 * 10 ))); do since $1 $4; grep -qaE "$2" $4 && return 0; sleep 0.1; done; return 1; }

WH=$(mktemp -d /tmp/ahl-world.XXXXXX)
WORLD_MAX_S=500 world_start
install_apks $B/files.apk $B/files2.apk
# the file picker at Download (first: the note is its only file): the note tapped (a list's row), read, changed, saved, its access kept
m=$(mark); start pick $F1/.Main -S --es url "pick:primary:Download"
for i in $(seq 100); do views com.android.documentsui > $O/picker-views.txt 2>&1; grep -q ' id/item_root ' $O/picker-views.txt && break; sleep 0.3; done; sleep 2
views com.android.documentsui > $O/picker-views.txt 2>&1
v=$(awk '$3 == "id/item_root" {print $4 + int($6 / 2), $5 + int($7 / 2); exit}' $O/picker-views.txt); echo "pick: tap at $v" >> $O/drive.txt
[ -n "$v" ] && sh input tap $v >> $O/drive.txt 2>&1; waitfor "FILES pick (content|nothing)" 30; since $m $O/pick.log
# the access kept is written to the world's urigrants.xml (UriGrantsManagerService, 10 s after the grant)
await 60 grep -q 'note.txt' $H/broker/system/urigrants.xml; cp $H/broker/system/urigrants.xml $O/urigrants.xml 2> /dev/null
# the picker of pictures (ACTION_PICK, Gallery2), before the app makes pictures: one album, then its one picture, each in the window's middle
m=$(mark); start media $F1/.Main -S --es url media
for i in 1 2; do sleep 3; tap id/gl_root_view com.android.gallery3d; done; waitfor "FILES media (content|nothing|error)" 30; since $m $O/media.log
sh package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER > $O/launcher.txt 2>&1
for t in image/png video/mp4 audio/mpeg; do for u in content://media/external/file/1 file:///storage/emulated/0/a http://example.com/a https://example.com/a; do
  echo "$t $u $(sh package query-activities --brief -a android.intent.action.VIEW -d $u -t $t 2> /dev/null | grep -E '^ *[a-z0-9.]+/' | xargs)"; done; done > $O/viewers.txt
sh activity start-activity -a android.intent.action.VIEW -d file:///storage/emulated/0/Pictures/desktop.png -t image/png >> $O/drive.txt 2>&1; waitfor 'desktop open: file' 20
# MediaStore: the own picture and download, Pictures, the own directory; the other app without, then with READ_MEDIA_IMAGES
m=$(mark); start deny $F1/.Main -S --es url "own,ro,ext,next:$F2,probe:@URI"; until_since $m "FILES done $F2" 120 $O/deny.log
sh activity force-stop $F2 >> $O/drive.txt 2>&1; sh package grant $F2 android.permission.READ_MEDIA_IMAGES >> $O/install.txt 2>&1
m=$(mark); start grant $F1/.Main -S --es url "own,next:$F2,probe:@URI"; until_since $m "FILES done $F2" 120 $O/grant.log
# free space
m=$(mark); start space $F1/.Main -S --es url space; waitfor "FILES (space|space:.*error)" 30; since $m $O/space.log; df -B1 --output=avail $WH | tail -1 > $O/df.txt
# the world anew on its data: the kept access alone opens it
WKEEP=1 world_stop; world_start
m=$(mark); start reopen $F1/.Main -S --es url reopen; waitfor "FILES reopen" 30; since $m $O/reopen.log
grep -a 'FATAL EXCEPTION' -A3 $L > $O/fatal.txt
world_stop

c() { if grep -qE -- "$2" $3 2> /dev/null; then echo "ok   $1: $(grep -m1 -oE -- "$2" $3 | cut -c1-160)"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
D=$O/deny.log G=$O/grant.log
# the internal volume (UUID_DEFAULT) for the app's cache; StatFs within 64 MB of df of the data dir, allocatable that less
# the low reserve (StorageManager.getStorageLowBytes: at most 500 MB); its files dir in the shared storage: the same volume
sed -n 's/.*FILES space //p' $O/space.log | awk -v df=$(cat $O/df.txt) '$2 == "41217664-9172-527a-b3d5-edabb50a7d69" && $8 == $2 && $6-df < 67108864 && df-$6 < 67108864 && $4 <= $6 && $4 > $6-536870912 { print "true" }' > $O/space-ok.txt
c "free space: the volume of the app's cache and external files dir, allocatable and StatFs as df of the data dir" true $O/space-ok.txt
c "insert a pending picture" 'FILES own image insert content://media/external_primary/images/media/[0-9]+' $D
c "publish it" 'FILES own image publish 1' $D
c "read back: name, size, folder, owner, decoded width" 'FILES own image row io.github.jimbambuli.ahl.files.png [1-9][0-9]* DCIM/AhlFiles/ owner io.github.jimbambuli.ahl.files width 1' $D
c "a download" 'FILES own download content://media/external_primary/downloads/[0-9]+ path /storage/emulated/0/Download/io.github.jimbambuli.ahl.files.txt' $D
c "rename the download" 'FILES own download rename 1 path /storage/emulated/0/Download/io.github.jimbambuli.ahl.files-2.txt' $D
chk "... it is in the desktop's Downloads" "test -s $DL/io.github.jimbambuli.ahl.files-2.txt"
c "delete an own picture: row and file" 'FILES own delete 1 file gone true' $D
c "Pictures (the desktop's): an own picture written" 'FILES ro written content://media/external_primary/images/media/[0-9]+' $D
chk "... it is in the desktop's Pictures" "test -s $PIC/AhlFiles/io.github.jimbambuli.ahl.files-ro.png"
c "its own directory by path" 'FILES ext /storage/emulated/0/Android/data/io.github.jimbambuli.ahl.files/files/own.txt 3 media dir true' $D
c "without READ_MEDIA_IMAGES: no picture of another app or the desktop, no download of another app" 'FILES probe images visible 0 downloads visible 0' $D
c "... its picture not readable" 'FILES probe read refused' $D
c "... not writable" 'FILES probe write refused' $D
c "... not deletable" 'FILES probe delete (refused|0)' $D
c "... by path (AHL 8.3 §15, MediaProvider decides): the other app's picture not readable, the volume's folders listed" 'FILES probe path exists (true|false) readable false list \[[^]]*DCIM' $D
c "with READ_MEDIA_IMAGES: the desktop's picture (volume scan)" 'FILES probe desktop picture visible 1' $G
c "... and the other app's picture, still no download of another app" 'FILES probe images visible [2-9] downloads visible 0' $G
c "... readable" 'FILES probe read ok [1-9][0-9]*' $G
c "... not writable" 'FILES probe write refused' $G
# AHL 8.3 §15: MediaProvider's descriptor "r" of another app's picture and of the desktop's stays read only in the app (RoFd)
c "... its descriptor \"r\" read only in the app: written, truncated, chmod, utimes, setxattr, opened again for writing refused, the file as before" 'FILES RO media-other result PASS' $G
c "... the desktop's picture likewise" 'FILES RO desktop result PASS' $G
echo "note read-only descriptors (RoFd, median of 5, us): media-other $(sed -n 's/.*FILES RO media-other open-us //p' $G | head -1) desktop $(sed -n 's/.*FILES RO desktop open-us //p' $G | head -1)" >> $O/summary.txt
c "... not deletable" 'FILES probe delete (refused|0)' $G
c "... by path, read only: its media folders (DCIM, Pictures)" 'FILES probe path exists true readable true' $G
c "both runs to the end" 'FILES done io.github.jimbambuli.ahl.files2' $G
# AHL 8.3 §15: the volume's FUSE session, MediaProvider's daemon on the vold stand-in's socket; the volume scanned once mounted (3ab)
c "MediaProvider's FUSE daemon on the volume's session (a socket, vold stand-in)" 'FuseDaemon: FUSE session over a socket' $L
chk "... the volume mounted with it" "grep -aq 'FuseDaemon: Starting fuse' $L && ! grep -q 'no FUSE session' $O/broker.log && ! grep -aq 'Failed to mount volume' $L"
c "... MediaProvider scans the volume once it is mounted" 'MediaServiceV2: Starting scan volume for external_primary' $L
c "file picker: a file of the desktop's Download picked (a tap on its row), read, saved, its access kept" 'FILES pick content://[^ ]+ read hello saved persisted 1' $O/pick.log
c "... ExternalStorageProvider's descriptor \"r\" of it stays read only in the app (RoFd, AHL 8.3 §15)" 'FILES RO saf result PASS' $O/pick.log
chk "... the change is in the desktop's file" "printf 'hello\n+edited\n' | cmp -s - $DL/note.txt"
c "... the world anew on its data: opened again with the kept access" 'FILES reopen kept true read hello\|\+edited\|' $O/reopen.log
c "a picture picked with ACTION_PICK (Gallery2), read by the app with the pick's grant alone" 'FILES media content://media/[^ ]+ image 1x1' $O/media.log
chk "... Gallery2 has no icon" "grep -q '/' $O/launcher.txt && ! grep -q gallery3d $O/launcher.txt"
chk "VIEW of a picture, a video, a sound (content, file, http, https): the desktop's programs alone, no question" \
  "[ \$(grep -c ' io.github.jimbambuli.ahl.desktopfiles/.DesktopOpen\$' $O/viewers.txt) = 12 ] && [ \$(wc -w < $O/viewers.txt) = 36 ]"
c "... a picture by its path (file:) is read and handed over" 'desktop open: file desktop.png' $O/log/io.github.jimbambuli.ahl.desktopfiles.log
chk "no app crashed" "[ ! -s $O/fatal.txt ]"
world_end

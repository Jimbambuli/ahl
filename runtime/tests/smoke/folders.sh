#!/bin/bash
# Smoke test "folders": the desktop's folders Download, Documents, Pictures, Music and Videos as the shared storage's Download,
# Documents, Pictures, Music and Movies (ahl world), on the test's own home with its own folders
# (XDG_DOWNLOAD_DIR, ...: OUTDIR/home/Desk-Download, Desk-Documents, Desk-Pictures, Desk-Music, Desk-Videos; never the user's).
# A data directory of an earlier world with a file in its own Documents, Pictures and Movies. env FOLDERS_BIG=N: N more pictures
# in a directory of Pictures (the time of the scan, not part of the part's run).
#  - all five are the desktop's: the storage's folders are links to them, the world's own Documents, Pictures and Movies are
#    kept aside (storage/.world/0);
#  - an app's download (systest, DownloadManager from a local server) is in the desktop's Download, its owner the desktop's
#    user;
#  - a picture of the desktop's Documents from before the start and one written while the world runs are in MediaStore: an
#    app with READ_MEDIA_IMAGES (files2) sees and reads both, an app without (files) sees neither, nor the other app's
#    download; the picture deleted on the desktop is gone from MediaStore; a song of Music and a clip of Videos likewise
#    (READ_MEDIA_AUDIO, READ_MEDIA_VIDEO), the picture of Pictures;
#  - AHL Settings' switches (AppConfig: the starter's documents, pictures and videos off, through the shell's config) count
#    from the next start: then Documents, Pictures and Movies are the world's own again with their files, the desktop's files
#    are where they were, MediaStore has their pictures and clip no more; Download and Music are still the desktop's.
# usage: folders.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" -- "$@"
P=io.github.jimbambuli.ahl.systest F1=io.github.jimbambuli.ahl.files F2=io.github.jimbambuli.ahl.files2 ST=io.github.jimbambuli.ahl.settings
DL=$O/home/Desk-Download DOC=$O/home/Desk-Documents PIC=$O/home/Desk-Pictures MUS=$O/home/Desk-Music VID=$O/home/Desk-Videos
rm -rf $DL $DOC $PIC $MUS $VID; mkdir -p $DL $DOC $PIC $MUS $VID; ln -s . $MUS/round; ln -s . $MUS/again   # links in a circle: followed without end they would take every watch
export XDG_DOWNLOAD_DIR=$DL XDG_DOCUMENTS_DIR=$DOC XDG_PICTURES_DIR=$PIC XDG_MUSIC_DIR=$MUS XDG_VIDEOS_DIR=$VID
png() { python3 -I -c 'import struct, sys, zlib
c = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
sys.stdout.buffer.write(b"\x89PNG\r\n\x1a\n" + c(b"IHDR", struct.pack(">IIBBBBB", 2, 2, 8, 2, 0, 0, 0)) + c(b"IDAT", zlib.compress(b"\0" + b"\xff\0\0" * 2 + b"\0" + b"\0\xff\0" * 2)) + c(b"IEND", b""))' > "$1"; }
png $DOC/desk-before.png; echo "desktop note" > $DOC/desk-note.txt; png $PIC/pic-before.png
python3 -I -c 'import struct, sys
sys.stdout.buffer.write(b"RIFF" + struct.pack("<I", 36 + 1600) + b"WAVEfmt " + struct.pack("<IHHIIHH", 16, 1, 1, 8000, 16000, 2, 16) + b"data" + struct.pack("<I", 1600) + bytes(1600))' > $MUS/desk-song.wav
python3 -I -c 'import sys
sys.stdout.buffer.write(b"\0\0\0\x18ftypmp42\0\0\0\0mp42isom" + bytes(2000))' > $VID/desk-clip.mp4
if [ -n "$FOLDERS_BIG" ]; then mkdir $PIC/big; for i in $(seq $FOLDERS_BIG); do ln $PIC/pic-before.png $PIC/big/b$i.png; done; fi
WH=$(mktemp -d /tmp/ahl-world.XXXXXX); mkdir -p $WH/storage/0/Documents $WH/storage/0/Pictures $WH/storage/0/Movies
for d in Documents Pictures Movies; do echo "world own" > $WH/storage/0/$d/world-own.txt; done
mkdir -p $O/www; W="AHL folders $$-$RANDOM"; echo "$W" > $O/www/file.txt
python3 -I -u -m http.server 0 --bind 127.0.0.1 --directory $O/www > $O/http.log 2>&1 & HS=$!
for i in $(seq 50); do PORT=$(sed -n 's/.* port \([0-9]*\).*/\1/p' $O/http.log | head -1); [ -n "$PORT" ] && break; sleep 0.1; done
NMC=$(mktemp -u /tmp/ahl-nm.XXXXXX)
python3 -I $(dirname $(readlink -f $0))/nmfake.py $NMC host > $O/nmfake.log 2>&1 & NM=$!
for i in $(seq 50); do grep -q '^bus ' $O/nmfake.log && break; sleep 0.1; done
export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^bus //p' $O/nmfake.log)
cfg() { timeout 60 $T/own/bin/ahl sandbox am config "$@"; }

WORLD_MAX_S=400 world_start
S=$AHL_STORE/0; L1=$(readlink $S/Download); L2=$(readlink $S/Documents); K=$(cat $AHL_STORE/.world/0/Documents/world-own.txt 2>/dev/null)
L4=$(readlink $S/Pictures); L5=$(readlink $S/Music); L6=$(readlink $S/Movies)
KP=$(cat $AHL_STORE/.world/0/Pictures/world-own.txt 2>/dev/null); KM=$(cat $AHL_STORE/.world/0/Movies/world-own.txt 2>/dev/null)
install_apks $B/systest.apk $B/files.apk $B/files2.apk
for r in IMAGES AUDIO VIDEO; do sh package grant $F2 android.permission.READ_MEDIA_$r >> $O/install.txt 2>&1; done
computer $P > $O/computer.txt 2>&1   # (the server is one of this computer's own)
start dl $P/.Main --es io.github.jimbambuli.ahl.steps download --es io.github.jimbambuli.ahl.url http://127.0.0.1:$PORT/file.txt
waitfor "SYS download content|SYS download FAILED|SYS download row" 120
for i in $(seq 300); do grep -q "desktop folders: Documents is the desktop's" $O/broker.log && break; sleep 0.1; done; grep 'folders' $O/broker.log > $O/folders-log.txt
png $DOC/desk-live.png   # while the world runs: the broker's watch, MediaProvider's scan
start f2 $F2/$F1.Main --es url "seek:desk-before.png:60,seek:desk-live.png:60,seek:desk-note.txt:5,seek:pic-before.png:60,seek:desk-song.wav:60,seek:desk-clip.mp4:60"; waitfor "FILES seek desk-clip.mp4" 150
start f1 $F1/.Main --es url "seek:desk-before.png:5,seek:desk-live.png:5,seek:pic-before.png:5,seek:desk-song.wav:5,seek:desk-clip.mp4:5,seek:ahl-download.txt:5"; waitfor "FILES seek ahl-download.txt" 60
# the file picker (DocumentsUI, the system's document manager): at the storage's top folder it lists every entry (the five folders
# too, links as they are), and in each of the five folders the file of the desktop is picked and read (ExternalStorageProvider)
dui() {   # FILE [N]: the views of DocumentsUI in FILE once at least N (default 1) of its items are shown (30 s at most), a moment later
  local i n; for i in $(seq 100); do views com.android.documentsui > $1 2>&1; n=$(grep -cE ' id/(item_root|thumbnail) ' $1); [ "$n" -ge ${2:-1} ] && break; sleep 0.3; done
  sleep 2; views com.android.documentsui > $1 2>&1; grep -cE ' id/(item_root|thumbnail) ' $1 > ${1%.txt}.n
}
# an item tapped as a user does: a list's row anywhere; a grid's thumbnail below its check box (top left: selects it) and its
# preview icon (top right, a picture's or a video's: previews it), as DocumentsUI's GridDocumentHolder tells the regions apart
itemat() { awk '$3 == "id/item_root" && !g {v = ($4 + int($6 / 2)) " " ($5 + int($7 / 2))} $3 == "id/thumbnail" {v = ($4 + int($6 / 4)) " " ($5 + int($7 * 3 / 4)); g = 1} END {print v}' $1; }   # (the last: the one the type is for)
picker() {   # N DOCUMENT_ID MIME: the picker of files at the folder, its last item tapped (a list's row, in a folder of media a grid's thumbnail)
  start pk$1 $F1/.Main -S --es url "pickat:$2:$3"; dui $O/picker-views-$1.txt
  local v=$(itemat $O/picker-views-$1.txt); echo "picker $1: tap at $v" >> $O/drive.txt; sh input tap $v >> $O/drive.txt 2>&1
  waitfor "FILES pickat $2 .* bytes" 20
}
start pk0 $F1/.Main -S --es url "pickat:primary::*/*"; dui $O/picker-views-0.txt 13; key KEYCODE_BACK; sleep 2
ls -A $S | grep -vc '^\.' > $O/storage-entries.txt; ls -A $S > $O/storage-list.txt
picker 2 primary:Documents text/plain; picker 3 primary:Download text/plain
# a tap on a picture's preview icon (the middle of a small thumbnail) previews it and picks nothing, as on a device
start pk4p $F1/.Main -S --es url "pickat:primary:Pictures:image/png"; dui $O/picker-views-4p.txt; n0=$(grep -ac 'START u0' $L)
v=$(awk '$3 == "id/preview_icon" {print $4 + int($6 / 2), $5 + int($7 / 2); exit}' $O/picker-views-4p.txt); echo "preview icon at $v" >> $O/drive.txt
[ -n "$v" ] && sh input tap $v >> $O/drive.txt 2>&1; sleep 4
{ echo "picked $(cat $L $WL/*.log 2>/dev/null | grep -c 'FILES pickat primary:Pictures')"; tail -n +$((n0 + 1)) <(grep -a 'START u0' $L) | grep -o 'act=[^ ]*' ; } > $O/preview-tap.txt
key KEYCODE_BACK; sleep 1; key KEYCODE_BACK; sleep 1
for f in 4:Pictures:image/png 5:Music:audio/x-wav 6:Movies:video/mp4; do IFS=: read n d t <<< "$f"; picker $n primary:$d $t; done
rm $DOC/desk-live.png   # a file of the test's own folder
start f2b $F2/$F1.Main -S --es url "gone:desk-live.png:60"; waitfor "FILES gone desk-live.png" 90
cfg get $ST > $O/config-1.txt 2>&1; cfg put $ST documents off > $O/config-put.txt 2>&1; cfg put $ST pictures off >> $O/config-put.txt 2>&1; cfg put $ST videos off >> $O/config-put.txt 2>&1; cfg get $ST > $O/config-2.txt 2>&1
WKEEP=1 world_stop; applog $F1 > $O/files1.log; applog $F2 > $O/files2.log; applog $P > $O/app.log; cp $L $O/logcat-1.txt; cp $O/broker.log $O/broker-1.log
U=$(stat -c %u $DL/ahl-download.txt 2>/dev/null); D=$(cat $DL/ahl-download.txt 2>/dev/null)

WORLD_MAX_S=240 WH=$H world_start; await 60 storage_mounted
L3=$(readlink $S/Download); [ -d $S/Documents ] && [ ! -L $S/Documents ] && K2=$(cat $S/Documents/world-own.txt 2>/dev/null); KW2=$(ls -A $AHL_STORE/.world/0 2>/dev/null)
L7=$(readlink $S/Music); for d in Pictures Movies; do [ -d $S/$d ] && [ ! -L $S/$d ] && eval "K$d=\$(cat $S/$d/world-own.txt 2>/dev/null)"; done
start f2c $F2/$F1.Main --es url "seek:desk-song.wav:60,gone:desk-before.png:60,gone:pic-before.png:60,gone:desk-clip.mp4:60"; waitfor "FILES gone desk-clip.mp4" 150
cfg get $ST > $O/config-3.txt 2>&1
world_stop
kill $HS $NM 2>/dev/null; wait $HS $NM 2>/dev/null; rm -f $NMC $NMC.bus
applog $F2 > $O/files2-2.log   # (each world has the app's log anew)
chk "links in a circle in Music: its directories are watched once" "grep -qE 'desktop folders: Music is the desktop.s, 1 directories watched' $O/broker*.log && ! grep -q 'desktop folders: more than' $O/broker*.log"
chk "all five folders are the desktop's at the start: the storage's Download, Documents, Pictures, Music and Movies link to them (broker: $(tr '\n' ';' < $O/folders-log.txt))" "[ '$L1' = '$DL' ] && [ '$L2' = '$DOC' ] && [ '$L4' = '$PIC' ] && [ '$L5' = '$MUS' ] && [ '$L6' = '$VID' ] && grep -q 'Download is the desktop.s' $O/folders-log.txt && grep -q 'Movies is the desktop.s' $O/folders-log.txt"
chk "... the world's own Documents, Pictures and Movies kept aside with their files (storage/.world/0)" "[ '$K' = 'world own' ] && [ '$KP' = 'world own' ] && [ '$KM' = 'world own' ]"
chk "what was there before the start MediaProvider's scan of the volume finds once mounted, the broker scans no folder at the boot, no limit of inotify reached" "grep -aq 'MediaServiceV2: Starting scan volume for external_primary' $O/logcat-1.txt && ! grep -q 'desktop folders: [A-Za-z]* scanned in' $O/broker-1.log && ! grep -q 'inotify watches' $O/broker-1.log"
chk "the desktop's picture, song and clip (Pictures, Music, Movies): in MediaStore for an app with READ_MEDIA_IMAGES, AUDIO and VIDEO, which reads them" "grep -q 'FILES seek pic-before.png visible 1 in Pictures/ type 1 read ok [1-9]' $O/files2.log && grep -q 'FILES seek desk-song.wav visible 1 in Music/ type 2 read ok [1-9]' $O/files2.log && grep -q 'FILES seek desk-clip.mp4 visible 1 in Movies/ type 3 read ok [1-9]' $O/files2.log"
chk "... an app without those permissions sees none of them" "grep -q 'FILES seek pic-before.png visible 0' $O/files1.log && grep -q 'FILES seek desk-song.wav visible 0' $O/files1.log && grep -q 'FILES seek desk-clip.mp4 visible 0' $O/files1.log"
chk "an app's download (DownloadManager) is in the desktop's Download, owned by the desktop's user ($U, $(id -u))" "[ '$D' = '$W' ] && [ '$U' = '$(id -u)' ] && grep -q 'SYS download status 8 reason 0 bytes [1-9][0-9]* uri [^ ]*/Download/ahl-download.txt' $O/app.log"
chk "... DownloadProvider's descriptor of it stays read only in the app (RoFd: written, truncated, chmod, utimes, setxattr, opened again for writing refused)" "grep -q 'SYS RO download result PASS' $O/app.log"
chk "the desktop's picture from before the start: in MediaStore (Documents), an app with READ_MEDIA_IMAGES sees and reads it" "grep -q 'FILES seek desk-before.png visible 1 in Documents/ type 1 read ok [1-9]' $O/files2.log"
chk "... the one written while the world runs as well (the broker's watch, MediaProvider's scan)" "grep -q 'FILES seek desk-live.png visible 1 in Documents/ type 1 read ok [1-9]' $O/files2.log"
chk "... a text file of the desktop is no media: not for that app" "grep -q 'FILES seek desk-note.txt visible 0' $O/files2.log"
chk "an app without the permission sees neither picture, nor the other app's download" "grep -q 'FILES seek desk-before.png visible 0' $O/files1.log && grep -q 'FILES seek desk-live.png visible 0' $O/files1.log && grep -q 'FILES seek ahl-download.txt visible 0' $O/files1.log"
chk "the picture deleted on the desktop is gone from MediaStore" "grep -q 'FILES gone desk-live.png visible 0' $O/files2.log"
chk "the switches documents, pictures and videos off (AppConfig, the shell's config): set, the folders shown still the desktop's until the next start" "grep -qx 'desktop_pictures=$PIC' $O/config-1.txt && grep -qx 'shown_videos=$VID' $O/config-1.txt && grep -qx 'pictures=off' $O/config-2.txt && grep -qx 'videos=off' $O/config-2.txt && grep -qx 'shown_music=$MUS' $O/config-2.txt && grep -qx 'desktop_documents=$DOC' $O/config-1.txt && grep -qx 'shown_documents=$DOC' $O/config-1.txt && ! grep -q '^documents=off' $O/config-1.txt && grep -qx 'documents=off' $O/config-2.txt && grep -qx 'shown_documents=$DOC' $O/config-2.txt"
chk "next start: Documents, Pictures and Movies are the world's own again with their files, Download and Music still the desktop's" "[ '$K2' = 'world own' ] && [ '$KPictures' = 'world own' ] && [ '$KMovies' = 'world own' ] && [ '$L7' = '$MUS' ] && grep -qx 'shown_pictures=null' $O/config-3.txt && grep -qx 'shown_videos=null' $O/config-3.txt && grep -qx 'shown_music=$MUS' $O/config-3.txt && [ '$L3' = '$DL' ] && [ -z '$KW2' ] && grep -qx 'documents=off' $O/config-3.txt && grep -qx 'shown_documents=null' $O/config-3.txt && grep -qx 'desktop_documents=$DOC' $O/config-3.txt && grep -qx 'shown_downloads=$DL' $O/config-3.txt"
chk "... the desktop's files stay where they were, the desktop's picture is no more in MediaStore" "[ -f $DOC/desk-before.png ] && [ -f $DOC/desk-note.txt ] && [ '$(cat $DL/ahl-download.txt 2>/dev/null)' = '$W' ] && grep -q 'FILES gone desk-before.png visible 0' $O/files2-2.log && [ -f $PIC/pic-before.png ] && [ -f $VID/desk-clip.mp4 ] && grep -q 'FILES gone pic-before.png visible 0' $O/files2-2.log && grep -q 'FILES gone desk-clip.mp4 visible 0' $O/files2-2.log && grep -q 'FILES seek desk-song.wav visible 1 in Music/' $O/files2-2.log"
chk "the file picker (DocumentsUI) at the storage's top folder lists all its $(cat $O/storage-entries.txt) entries, the five folders among them ($(cat $O/picker-views-0.n) items)" "[ \"\$(cat $O/picker-views-0.n)\" = \"\$(cat $O/storage-entries.txt)\" ] && for d in Download Documents Pictures Music Movies; do grep -qx \$d $O/storage-list.txt || exit 1; done"
chk "... in Download, Documents, Pictures, Music and Movies the desktop's file is picked by a tap (a list's row; the picker's grid in the three of media: on the thumbnail below its check box and preview icon) and read through ExternalStorageProvider" "grep -q 'FILES pickat primary:Documents content://[^ ]* read 13 bytes' $O/files1.log && for d in Download Pictures Music Movies; do grep -q \"FILES pickat primary:\$d content://[^ ]* read [1-9][0-9]* bytes\" $O/files1.log || exit 1; done"
chk "... a tap on a picture's preview icon (the middle of its thumbnail) picks nothing, as DocumentsUI on a device (what it started: $(tr '\n' ' ' < $O/preview-tap.txt))" "grep -qx 'picked 0' $O/preview-tap.txt"
chk "no app crashed, no provider reported as crashing" "! grep -q 'FATAL EXCEPTION' $O/logcat-1.txt $L && ! grep -q 'is crashing' $O/logcat-1.txt $L"
world_end

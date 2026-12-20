#!/bin/bash
# Smoke test "folders": the desktop's folders Download and Documents as the shared storage's (device-world.sh, R37), on the
# test's own home with its own folders (XDG_DOWNLOAD_DIR, XDG_DOCUMENTS_DIR: OUTDIR/home/Desk-Download, Desk-Documents;
# never the user's). A data directory of an earlier world with a file in its own Documents.
#  - both folders are the desktop's: the storage's Download and Documents are links to them, the world's own Documents is
#    kept aside (storage/.world/0);
#  - an app's download (systest, DownloadManager from a local server) is in the desktop's Download, its owner the desktop's
#    user;
#  - a picture of the desktop's Documents from before the start and one written while the world runs are in MediaStore: an
#    app with READ_MEDIA_IMAGES (files2) sees and reads both, an app without (files) sees neither, nor the other app's
#    download; the picture deleted on the desktop is gone from MediaStore;
#  - AHL Settings' switch (AppConfig: the starter's documents off, through the shell's config) counts from the next start:
#    then Documents is the world's own again with its file, the desktop's files are where they were, MediaStore has the
#    desktop's picture no more; Download is still the desktop's.
# usage: folders.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" -- "$@"
P=io.github.jimbambuli.ahl.systest F1=io.github.jimbambuli.ahl.files F2=io.github.jimbambuli.ahl.files2 ST=io.github.jimbambuli.ahl.settings
DL=$O/home/Desk-Download DOC=$O/home/Desk-Documents; rm -rf $DL $DOC; mkdir -p $DL $DOC
export XDG_DOWNLOAD_DIR=$DL XDG_DOCUMENTS_DIR=$DOC
png() { python3 -I -c 'import struct, sys, zlib
c = lambda t, d: struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))
sys.stdout.buffer.write(b"\x89PNG\r\n\x1a\n" + c(b"IHDR", struct.pack(">IIBBBBB", 2, 2, 8, 2, 0, 0, 0)) + c(b"IDAT", zlib.compress(b"\0" + b"\xff\0\0" * 2 + b"\0" + b"\0\xff\0" * 2)) + c(b"IEND", b""))' > "$1"; }
png $DOC/desk-before.png; echo "desktop note" > $DOC/desk-note.txt
WH=$(mktemp -d /tmp/ahl-world.XXXXXX); mkdir -p $WH/storage/0/Documents; echo "world own" > $WH/storage/0/Documents/world-own.txt
mkdir -p $O/www; W="AHL folders $$-$RANDOM"; echo "$W" > $O/www/file.txt
python3 -I -u -m http.server 0 --bind 127.0.0.1 --directory $O/www > $O/http.log 2>&1 & HS=$!
for i in $(seq 50); do PORT=$(sed -n 's/.* port \([0-9]*\).*/\1/p' $O/http.log | head -1); [ -n "$PORT" ] && break; sleep 0.1; done
NMC=$(mktemp -u /tmp/ahl-nm.XXXXXX)
python3 -I $(dirname $(readlink -f $0))/nmfake.py $NMC host > $O/nmfake.log 2>&1 & NM=$!
for i in $(seq 50); do grep -q '^bus ' $O/nmfake.log && break; sleep 0.1; done
export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^bus //p' $O/nmfake.log)
cfg() { timeout 60 bash $B/box.sh am config "$@"; }

WORLD_MAX_S=400 world_start
S=$AHL_STORE/0; L1=$(readlink $S/Download); L2=$(readlink $S/Documents); K=$(cat $AHL_STORE/.world/0/Documents/world-own.txt 2>/dev/null)
install_apks $B/systest.apk $B/files.apk $B/files2.apk
sh package grant $F2 android.permission.READ_MEDIA_IMAGES >> $O/install.txt 2>&1
start dl $P/.Main --es io.github.jimbambuli.ahl.steps download --es io.github.jimbambuli.ahl.url http://127.0.0.1:$PORT/file.txt
waitfor "SYS download content|SYS download FAILED|SYS download row" 120
for i in $(seq 300); do grep -q "desktop folders: Documents is the desktop's" $O/broker.log && break; sleep 0.1; done; grep 'folders' $O/broker.log > $O/folders-log.txt
png $DOC/desk-live.png   # while the world runs: the broker's watch, MediaProvider's scan
start f2 $F2/$F1.Main --es url "seek:desk-before.png:60,seek:desk-live.png:60,seek:desk-note.txt:5"; waitfor "FILES seek desk-note.txt" 150
start f1 $F1/.Main --es url "seek:desk-before.png:5,seek:desk-live.png:5,seek:ahl-download.txt:5"; waitfor "FILES seek ahl-download.txt" 60
rm $DOC/desk-live.png   # a file of the test's own folder
start f2b $F2/$F1.Main -S --es url "gone:desk-live.png:60"; waitfor "FILES gone desk-live.png" 90
cfg get $ST > $O/config-1.txt 2>&1; cfg put $ST documents off > $O/config-put.txt 2>&1; cfg get $ST > $O/config-2.txt 2>&1
WKEEP=1 world_stop; applog $F1 > $O/files1.log; applog $F2 > $O/files2.log; applog $P > $O/app.log; cp $L $O/logcat-1.txt; cp $O/broker.log $O/broker-1.log
U=$(stat -c %u $DL/ahl-download.txt 2>/dev/null); D=$(cat $DL/ahl-download.txt 2>/dev/null)

WORLD_MAX_S=240 WH=$H world_start
L3=$(readlink $S/Download); [ -d $S/Documents ] && [ ! -L $S/Documents ] && K2=$(cat $S/Documents/world-own.txt 2>/dev/null); KW2=$(ls -A $AHL_STORE/.world/0 2>/dev/null)
start f2c $F2/$F1.Main --es url "gone:desk-before.png:60"; waitfor "FILES gone desk-before.png" 90
cfg get $ST > $O/config-3.txt 2>&1
world_stop
kill $HS $NM 2>/dev/null; wait $HS $NM 2>/dev/null; rm -f $NMC $NMC.bus
applog $F2 > $O/files2-2.log; sed -i "1,$(wc -l < $O/files2.log)d" $O/files2-2.log
chk "both folders are the desktop's at the start: the storage's Download and Documents link to them (broker: $(tr '\n' ';' < $O/folders-log.txt))" "[ '$L1' = '$DL' ] && [ '$L2' = '$DOC' ] && grep -q 'Download is the desktop.s' $O/folders-log.txt"
chk "... the world's own Documents kept aside with its file (storage/.world/0)" "[ '$K' = 'world own' ]"
chk "an app's download (DownloadManager) is in the desktop's Download, owned by the desktop's user ($U, $(id -u))" "[ '$D' = '$W' ] && [ '$U' = '$(id -u)' ] && grep -q 'SYS download status 8 reason 0 bytes [1-9][0-9]* uri [^ ]*/Download/ahl-download.txt' $O/app.log"
chk "the desktop's picture from before the start: in MediaStore (Documents), an app with READ_MEDIA_IMAGES sees and reads it" "grep -q 'FILES seek desk-before.png visible 1 in Documents/ type 1 read ok [1-9]' $O/files2.log"
chk "... the one written while the world runs as well (the broker's watch, MediaProvider's scan)" "grep -q 'FILES seek desk-live.png visible 1 in Documents/ type 1 read ok [1-9]' $O/files2.log"
chk "... a text file of the desktop is no media: not for that app" "grep -q 'FILES seek desk-note.txt visible 0' $O/files2.log"
chk "an app without the permission sees neither picture, nor the other app's download" "grep -q 'FILES seek desk-before.png visible 0' $O/files1.log && grep -q 'FILES seek desk-live.png visible 0' $O/files1.log && grep -q 'FILES seek ahl-download.txt visible 0' $O/files1.log"
chk "the picture deleted on the desktop is gone from MediaStore" "grep -q 'FILES gone desk-live.png visible 0' $O/files2.log"
chk "the switch documents off (AppConfig, the shell's config): set, the folder shown still the desktop's until the next start" "grep -qx 'desktop_documents=$DOC' $O/config-1.txt && grep -qx 'shown_documents=$DOC' $O/config-1.txt && ! grep -q '^documents=off' $O/config-1.txt && grep -qx 'documents=off' $O/config-2.txt && grep -qx 'shown_documents=$DOC' $O/config-2.txt"
chk "next start: Documents is the world's own again with its file, Download still the desktop's" "[ '$K2' = 'world own' ] && [ '$L3' = '$DL' ] && [ -z '$KW2' ] && grep -qx 'documents=off' $O/config-3.txt && grep -qx 'shown_documents=null' $O/config-3.txt && grep -qx 'desktop_documents=$DOC' $O/config-3.txt && grep -qx 'shown_downloads=$DL' $O/config-3.txt"
chk "... the desktop's files stay where they were, the desktop's picture is no more in MediaStore" "[ -f $DOC/desk-before.png ] && [ -f $DOC/desk-note.txt ] && [ '$(cat $DL/ahl-download.txt 2>/dev/null)' = '$W' ] && grep -q 'FILES gone desk-before.png visible 0' $O/files2-2.log"
chk "no app crashed, no provider reported as crashing" "! grep -q 'FATAL EXCEPTION' $O/logcat-1.txt $L && ! grep -q 'is crashing' $O/logcat-1.txt $L"
world_end

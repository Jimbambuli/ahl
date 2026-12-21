#!/bin/bash
# Smoke test "fuse": the shared storage by path through the broker's FUSE client and the service ahl.storage (AHL 8.3 §15,
# round 3). The vold stand-in hands the kernel's end of the volume's session to the broker's client (ahl.Fuse), MediaProvider's
# FuseDaemon has the other. Apps call ahl.storage (no library in their processes yet: the test app's transactions by hand,
# St.java); the broker puts each caller's uid and pid from its session into the requests, MediaProvider decides. A is
# io.github.jimbambuli.ahl.files (its pictures, one with GPS in its EXIF, a text file, 65 MiB of data), B
# io.github.jimbambuli.ahl.files2, at the stages none, pictures (READ_MEDIA_IMAGES; then ACCESS_MEDIA_LOCATION), revoked,
# partial access (READ_MEDIA_VISUAL_USER_SELECTED with a grant of one picture), all READ_MEDIA_*, MANAGE_EXTERNAL_STORAGE and
# its revocation. MediaProvider's daemon killed once: the volume mounted anew, ahl.storage serves again. Read-only descriptors
# are copies over READ (no passthrough yet), large ones the reader's view of a copy; a file of the broker's own (a DropBox
# entry) a copy as well. MediaProvider's memory after the start.
# usage: fuse.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" -- "$@"
F1=io.github.jimbambuli.ahl.files F2=io.github.jimbambuli.ahl.files2 MP=com.android.providers.media.module V=/storage/emulated/0
mark() { cat $L $WL/*.log 2> /dev/null | grep -c "FILES done"; }
# run NAME PKG COMMANDS: the app with COMMANDS (Main's), until it is done; its lines in OUTDIR/NAME.log
run() {
  local n=$(mark); start $1 $2/$F1.Main -S --es url "$3"; waitfor "FILES done" 180 $((n + 1))
  grep -ah "FILES " $WL/$2.log | awk -v k="$(cat $O/.lines-$2 2> /dev/null || echo 0)" 'NR > k' > $O/$1.log
  grep -ach "FILES " $WL/$2.log > $O/.lines-$2
}
D=$V/DCIM/AhlFuse DL=$V/Download/AhlFuse
WORLD_MAX_S=560 world_start
install_apks $B/files.apk $B/files2.apk
# MediaProvider's memory, started with the volume's mount (R79): dumpsys, and its smaps_rollup where readable
await 60 pgrep -s $BW -f "^$MP\$" > /dev/null; await 60 grep -aq 'MediaServiceV2: Starting scan volume for external_primary' $L
dumpsys meminfo $MP > $O/mp-meminfo.txt 2>&1; cat /proc/$(pgrep -s $BW -f "^$MP\$" | head -1)/smaps_rollup > $O/mp-smaps.txt 2>&1
sh package grant $F1 android.permission.READ_LOGS >> $O/install.txt 2>&1; sh appops set $F1 GET_USAGE_STATS allow >> $O/install.txt 2>&1
# A: its files through MediaStore, then by path through ahl.storage
run own $F1 "fuseown,dropbox,st:stat:$D/gps.jpg,st:list:$D,st:open:$D/gps.jpg,st:open:$DL/a.txt,st:open:$DL/big.bin,st:mkdir:$D/sub,st:rename:$D/sub:$D/sub2,st:stat:$D/sub2,st:rmdir:$D/sub2,st:stat:$D/sub2,st:unlink:$D/del.png,st:stat:$D/del.png,st:openw:$D/new.png,st:statfs:$V,st:access:$D/a.png:4,st:bench:$D"
B0="st:list:$D,st:stat:$D/a.png,st:open:$D/a.png,st:open:$D/gps.jpg,st:open:$DL/a.txt,st:list:$DL"
# B without a permission
run none $F2 "$B0,st:stat:$V/Android/data/$F1,st:unlink:$D/a.png"
# B with READ_MEDIA_IMAGES, without and with ACCESS_MEDIA_LOCATION
sh package grant $F2 android.permission.READ_MEDIA_IMAGES >> $O/install.txt 2>&1
run images $F2 "$B0,crgps:gps.jpg,st:unlink:$D/a.png,st:rename:$D/a.png:$D/b.png"
sh package grant $F2 android.permission.ACCESS_MEDIA_LOCATION >> $O/install.txt 2>&1
run location $F2 "st:open:$D/gps.jpg,crgps:gps.jpg"
# revoked while MediaProvider runs on
sh package revoke $F2 android.permission.READ_MEDIA_IMAGES >> $O/install.txt 2>&1; sh package revoke $F2 android.permission.ACCESS_MEDIA_LOCATION >> $O/install.txt 2>&1
run revoked $F2 "$B0"
# partial access: READ_MEDIA_VISUAL_USER_SELECTED and a grant of A's a.png (MediaProvider's grant_media_read_for_package, as the shell may)
U=$(sed -n "s|.*FILES fuseown DCIM/AhlFuse/a.png \(content://[^ ]*\) .*|\1|p" $O/own.log | head -1); echo "a.png $U" > $O/grant.txt
sh package grant $F2 android.permission.READ_MEDIA_VISUAL_USER_SELECTED >> $O/install.txt 2>&1
timeout 60 bash $B/box.sh am content call --uri content://media --method grant_media_read_for_package --extra "uri:s:$U" --extra android.intent.extra.PACKAGE_NAME:s:$F2 >> $O/grant.txt 2>&1
run partial $F2 "$B0"
sh package revoke $F2 android.permission.READ_MEDIA_VISUAL_USER_SELECTED >> $O/install.txt 2>&1
# all of READ_MEDIA_*; MANAGE_EXTERNAL_STORAGE (an app op) and its revocation
for p in READ_MEDIA_IMAGES READ_MEDIA_VIDEO READ_MEDIA_AUDIO; do sh package grant $F2 android.permission.$p >> $O/install.txt 2>&1; done
run all $F2 "$B0"
sh appops set $F2 MANAGE_EXTERNAL_STORAGE allow >> $O/install.txt 2>&1
run manage $F2 "$B0,st:unlink:$D/a.png,st:stat:$D/a.png"
sh appops set $F2 MANAGE_EXTERNAL_STORAGE default >> $O/install.txt 2>&1
run unmanaged $F2 "st:open:$DL/a.txt,st:list:$DL"
# MediaProvider's daemon ends (its process killed): StorageManagerService mounts the volume anew, the broker's client takes the new session
MPID=$(pgrep -s $BW -f "^$MP\$" | head -1); echo "mediaprovider pid $MPID" > $O/kill.txt; [ -n "$MPID" ] && kill -KILL $MPID
await 60 bash -c "[ \$(grep -c 'FUSE session, MediaProvider' $O/broker.log) -ge 2 ]"
run again $F2 "st:list:$D,st:open:$D/gps.jpg"
grep -a 'FATAL EXCEPTION' -A3 $L > $O/fatal.txt
world_stop

c() { if grep -qE -- "$2" $3 2> /dev/null; then echo "ok   $1: $(grep -m1 -oE -- "$2" $3 | cut -c1-160)"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
X=$O/broker.log; E="err -?[0-9]+"
# the session: vold stand-in -> the broker's client; INIT 7.39 without passthrough
c "the vold stand-in hands the volume's session to the broker's FUSE client, which sends INIT: MediaProvider's daemon answers" 'stand-in: vold emulated;0: FUSE session, MediaProvider.s daemon 7\.[0-9]+, flags 0x[0-9a-f]+, max_write 131072' $X
c "MediaProvider's FUSE daemon runs on it, over the socket" 'FuseDaemon: FUSE session over a socket' $L
chk "... no error about it" "! grep -aqE 'FuseDaemon: ERROR|failed to stat source|source is not a directory|Failed to start FUSE|Failed to mount volume' $L && ! grep -q 'no FUSE session' $X"
c "3ab: MediaProvider scans the volume once it is mounted" 'MediaServiceV2: Starting scan volume for external_primary' $L
c "A's files through MediaStore (DCIM/AhlFuse: a.png, gps.jpg with GPS; Download/AhlFuse/a.txt; 65 MiB big.bin)" 'fuseown Download/AhlFuse/big.bin content://[^ ]+ size 68157440' $O/own.log
A_JPG=$(sed -n 's/.*fuseown DCIM\/AhlFuse\/gps.jpg .* sha \([0-9a-f]*\) gps 47.377,8.542.*/\1/p' $O/own.log)
A_PNG=$(sed -n 's/.*fuseown DCIM\/AhlFuse\/a.png .* sha \([0-9a-f]*\).*/\1/p' $O/own.log)
echo "note A's gps.jpg ${A_JPG:-?}, a.png ${A_PNG:-?}" >> $O/summary.txt
# A, the owner
c "A by path (ahl.storage): stat of its picture" "st stat $D/gps.jpg ok mode 100[0-7]+ size [1-9]" $O/own.log
c "... its directory listed" "st list $D ok \[a.png del.png gps.jpg\]" $O/own.log
c "... its picture opened: read only (a sealed copy over READ), unredacted (its own)" "st open $D/gps.jpg ok size [1-9][0-9]* sha $A_JPG gps 47.377,8.542 readonly true view copy" $O/own.log
c "... its text file" "st open $DL/a.txt ok size 9 sha [0-9a-f]+ readonly true" $O/own.log
c "... 65 MiB: the reader's view of a copy in a file (above 64 MiB), read only" "st open $DL/big.bin ok size 68157440 sha [0-9a-f]+ readonly true view reader" $O/own.log
c "... mkdir, rename, rmdir in its directory" "st rmdir $D/sub2 ok" $O/own.log
chk "... ... each done (the renamed there, then gone)" "grep -q 'st mkdir $D/sub ok' $O/own.log && grep -q 'st rename $D/sub ok' $O/own.log && grep -q 'st stat $D/sub2 ok mode 40' $O/own.log && grep -q 'st stat $D/sub2 err 2\$' $O/own.log"
c "... unlink of its picture, then not found (the client's cache follows)" "st stat $D/del.png err 2$" $O/own.log
c "... opened for writing: EROFS until passthrough (round 4)" "st openw $D/new.png err 30" $O/own.log
c "... statfs, access" "st statfs $V ok blocks [1-9]" $O/own.log
c "... access R_OK" "st access $D/a.png ok" $O/own.log
echo "note metadata over ahl.storage (median of 20, us): $(sed -n "s|.*FILES st bench $D ok ||p" $O/own.log)" >> $O/summary.txt
echo "note open (copy) of the 65 MiB file: $(sed -n "s|.*FILES st open $DL/big.bin ok .* us \([0-9]*\).*|\1|p" $O/own.log) us; of gps.jpg: $(sed -n "s|.*FILES st open $D/gps.jpg ok .* us \([0-9]*\).*|\1|p" $O/own.log) us" >> $O/summary.txt
c "a file of the broker's own (a DropBox entry, /data/system): a private copy, read only in the app (RoFd)" 'RO broker result PASS' $O/own.log
chk "... a copy (the reader has no view of the broker's data)" "grep -q 'RO broker copy true' $O/own.log"
# B: the stages
c "B without a permission: no picture in the list" "st list $D ok \[\]" $O/none.log
c "... A's picture not opened" "st open $D/a.png $E" $O/none.log
c "... A's text file not opened" "st open $DL/a.txt $E" $O/none.log
c "... A's private directory not found" "st stat $V/Android/data/$F1 err 2$" $O/none.log
c "... A's picture not removed" "st unlink $D/a.png $E" $O/none.log
c "B with READ_MEDIA_IMAGES: both pictures listed" "st list $D ok \[a.png gps.jpg\]" $O/images.log
c "... A's a.png opened: its bytes, read only" "st open $D/a.png ok size [1-9][0-9]* sha $A_PNG readonly true" $O/images.log
c "... P2: gps.jpg without ACCESS_MEDIA_LOCATION by path: redacted by MediaProvider (no GPS, other bytes, same size)" "st open $D/gps.jpg ok size [1-9][0-9]* sha [0-9a-f]+ gps none readonly true" $O/images.log
chk "... ... not A's bytes" "[ -n '$A_JPG' ] && grep -q 'st open $D/gps.jpg ok' $O/images.log && ! grep -q 'st open $D/gps.jpg ok .*sha $A_JPG' $O/images.log"
echo "note P2 through ContentResolver \"r\" (MediaStore): $(sed -n 's/.*FILES crgps //p' $O/images.log | head -1)" >> $O/summary.txt
c "... A's text file not opened (no picture)" "st open $DL/a.txt $E" $O/images.log
c "... A's picture not removed, not renamed" "st rename $D/a.png $E" $O/images.log
chk "... ... (unlink refused)" "grep -qE 'st unlink $D/a.png $E' $O/images.log"
c "B with ACCESS_MEDIA_LOCATION as well: gps.jpg by path with its GPS, A's bytes" "st open $D/gps.jpg ok size [1-9][0-9]* sha $A_JPG gps 47.377,8.542 readonly true" $O/location.log
echo "note ... through ContentResolver \"r\": $(sed -n 's/.*FILES crgps //p' $O/location.log | head -1)" >> $O/summary.txt
c "revoked (READ_MEDIA_IMAGES, ACCESS_MEDIA_LOCATION) while MediaProvider runs: no picture in the list" "st list $D ok \[\]" $O/revoked.log
c "... A's picture not opened" "st open $D/a.png $E" $O/revoked.log
c "partial access (READ_MEDIA_VISUAL_USER_SELECTED, a.png granted): the granted picture alone listed" "st list $D ok \[a.png\]" $O/partial.log
c "... it opened" "st open $D/a.png ok size [1-9]" $O/partial.log
c "... the other not" "st open $D/gps.jpg $E" $O/partial.log
c "all READ_MEDIA_*: both pictures" "st list $D ok \[a.png gps.jpg\]" $O/all.log
c "... still no text file of A" "st open $DL/a.txt $E" $O/all.log
c "MANAGE_EXTERNAL_STORAGE: A's text file listed and opened" "st open $DL/a.txt ok size 9" $O/manage.log
c "... A's picture removed" "st stat $D/a.png err 2$" $O/manage.log
chk "... ... (unlink done)" "grep -q 'st unlink $D/a.png ok' $O/manage.log"
c "MANAGE_EXTERNAL_STORAGE revoked: the text file no more" "st open $DL/a.txt $E" $O/unmanaged.log
# the daemon anew
c "MediaProvider's daemon killed: the broker's client sees its end" 'fuse emulated;0: the daemon.s end of the session closed' $X
chk "... the volume mounted anew, a new session with INIT ($(grep -c 'FUSE session, MediaProvider' $X) sessions)" "[ \$(grep -c 'FUSE session, MediaProvider' $X) -ge 2 ]"
c "... ahl.storage serves again" "st open $D/gps.jpg ok size [1-9]" $O/again.log
# MediaProvider's memory (once, after the start)
echo "note MediaProvider after the start (R79: started with the mount; before R79 not running at that time): dumpsys $(grep -m1 -E 'TOTAL PSS|TOTAL:' $O/mp-meminfo.txt | tr -s ' ' | cut -c1-100); smaps_rollup $(grep -E '^(Rss|Pss):' $O/mp-smaps.txt | tr -s ' ' | tr '\n' ' ')" >> $O/summary.txt
chk "no app crashed" "[ ! -s $O/fatal.txt ]"
world_end

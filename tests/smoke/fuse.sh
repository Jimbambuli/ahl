#!/bin/bash
# Smoke test "fuse": MediaProvider's FUSE daemon on the session of the vold stand-in (AHL 8.3 §15, round 2: the transport).
# The world's vold stand-in hands the kernel's end of the session to this test (AHL_TEST_FUSE, never set otherwise), whose
# client fusec.py speaks FUSE in the kernel's role with an app's uid in each request, as the broker will: INIT with
# passthrough, then lookup, getattr, list, mkdir, create, open and read as io.github.jimbambuli.ahl.files (A) and
# io.github.jimbambuli.ahl.files2 (B), without and with READ_MEDIA_IMAGES. Every decision is MediaProvider's; the test checks
# that its answers arrive: A's picture is A's, B sees it only with the permission and never writes it, a text file is not
# a picture, a descriptor comes with the reply of an open (passthrough) and is the lower file. Pendenz 3ab: the volume
# scanned once it is mounted.
# usage: fuse.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" -- "$@"
F1=io.github.jimbambuli.ahl.files F2=io.github.jimbambuli.ahl.files2
base64 -d <<< iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg== > $O/fuse.png
echo "AHL fuse $$" > $O/fuse-text.txt
python3 -I -u $B/fusec.py serve $O > $O/fusec.log 2>&1 & FC=$!
await 10 test -S $O/fusectl.sock
WORLD_MAX_S=400 world_start --setenv AHL_TEST_FUSE $O/fuse.sock
await 30 grep -q 'fusec: INIT' $O/fusec.log
install_apks $B/files.apk $B/files2.apk
UA=$(uidof $F1) UB=$(uidof $F2); echo "uids $F1 $UA $F2 $UB" > $O/uids.txt
q() { timeout 90 python3 -I $B/fusec.py ask $O "$@" >> $O/fuse.txt 2>&1; }
P=0/DCIM/AhlFuse/fuse.png T=0/Documents/AhlFuse.txt
# A makes its picture and a text file; a text file among the pictures MediaProvider refuses
q mkdir $UA 0/DCIM; q mkdir $UA 0/Documents; q mkdir $UA 0/DCIM/AhlFuse
q create $UA $P $O/fuse.png; q create $UA $T $O/fuse-text.txt; q create $UA 0/DCIM/AhlFuse/fuse.txt $O/fuse-text.txt
LP=$AHL_STORE/$P LT=$AHL_STORE/$T
q open $UA $P r $LP; q open $UA $P rw $LP; q list $UA 0/DCIM/AhlFuse
# B without READ_MEDIA_IMAGES; then with it
q list $UB 0/DCIM/AhlFuse; q open $UB $P r $LP; q lookup $UB 0/Android/data/$F1
echo "-- grant" >> $O/fuse.txt; sh package grant $F2 android.permission.READ_MEDIA_IMAGES >> $O/install.txt 2>&1
q list $UB 0/DCIM/AhlFuse; q getattr $UB $P; q open $UB $P r $LP; q open $UB $P rw $LP; q open $UB $T r $LT
grep -a 'FATAL EXCEPTION' -A3 $L > $O/fatal.txt; grep -ac 'FuseDaemon: Ending fuse' $L > $O/ended.txt
python3 -I $B/fusec.py ask $O quit > /dev/null 2>&1; wait $FC
world_stop
sed '/^-- grant/,$d' $O/fuse.txt > $O/fuse-before.txt; sed -n '/^-- grant/,$p' $O/fuse.txt > $O/fuse-grant.txt

c() { if grep -qE -- "$2" $3 2> /dev/null; then echo "ok   $1: $(grep -m1 -oE -- "$2" $3 | cut -c1-160)"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
X=$O/fuse.txt N=$O/fuse-before.txt G=$O/fuse-grant.txt
c "the vold stand-in hands the volume's session over (a SEQPACKET socket, AHL_TEST_FUSE)" 'fusec: session of emulated;0: SOCK_SEQPACKET' $O/fusec.log
c "MediaProvider's FUSE daemon runs on it, over the socket" 'FuseDaemon: FUSE session over a socket' $L
c "... it sees its lower file system (/storage/emulated)" 'FuseDaemon: Starting fuse' $L
chk "... no error about it" "! grep -aqE 'FuseDaemon: ERROR|failed to stat source|source is not a directory|Failed to start FUSE|Failed to mount volume' $L"
c "INIT: the daemon answers, passthrough agreed, at most 128 KiB a request" 'INIT err 0 daemon 7\.[0-9]+ flags 0x[0-9a-f]+ max_write 131072 passthrough true' $O/fusec.log
c "StorageManagerService mounts the volume with the session (onVolumeChecking)" 'StorageSessionController: Creating and starting session with id: emulated;0' $L
c "3ab: MediaProvider scans the volume once it is mounted" 'MediaServiceV2: Starting scan volume for external_primary' $L
c "A makes a directory in DCIM" 'mkdir 0/DCIM/AhlFuse err (0|-17)' $X
c "A creates its picture: the descriptor comes with the reply, writable" 'create 0/DCIM/AhlFuse/fuse.png err 0 descriptor rw' $X
c "A creates a text file in Documents" 'create 0/Documents/AhlFuse.txt err 0' $X
c "... not among the pictures: MediaProvider refuses it" 'create 0/DCIM/AhlFuse/fuse.txt err -[0-9]+' $X
c "A opens its picture to read: the lower file's descriptor, read only, its bytes; READ over the socket likewise" 'open 0/DCIM/AhlFuse/fuse.png r err 0 descriptor ro lower inode true bytes equal true read err 0 equal true' $N
c "... and to write" 'open 0/DCIM/AhlFuse/fuse.png rw err 0 descriptor rw' $N
c "A lists its directory" 'list 0/DCIM/AhlFuse err 0 \[fuse.png\]' $N
c "B without READ_MEDIA_IMAGES: the directory without A's picture" 'list 0/DCIM/AhlFuse err 0 \[\]' $N
c "... A's picture not opened" 'open 0/DCIM/AhlFuse/fuse.png r err -[0-9]+' $N
c "... A's private directory not found" "lookup 0/Android/data/$F1 err -2" $N
c "B with READ_MEDIA_IMAGES: the directory with A's picture" 'list 0/DCIM/AhlFuse err 0 \[fuse.png\]' $G
c "... its attributes" 'getattr 0/DCIM/AhlFuse/fuse.png err 0 mode 100[0-7]+ size [1-9]' $G
c "... A's picture opened to read: the lower file's descriptor, read only, its bytes" 'open 0/DCIM/AhlFuse/fuse.png r err 0 descriptor ro lower inode true bytes equal true read err 0 equal true' $G
c "... not to write" 'open 0/DCIM/AhlFuse/fuse.png rw err -[0-9]+' $G
c "... A's text file not opened (not a picture)" 'open 0/Documents/AhlFuse.txt r err -[0-9]+' $G
chk "the daemon's session lasts while the world runs" "[ \"\$(cat $O/ended.txt)\" = 0 ]"
chk "no app crashed" "[ ! -s $O/fatal.txt ]"
world_end

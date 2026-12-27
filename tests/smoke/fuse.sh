#!/bin/bash
# Smoke test "fuse": the shared storage by path through the broker's FUSE client and the service ahl.storage (passthrough, /mnt/user of the system's packages). The vold stand-in hands the kernel's end of the volume's session to the broker's client (ahl.Fuse), MediaProvider's
# FuseDaemon has the other. Apps call ahl.storage, by hand (St.java) and by path through the library in their processes
# (libahl_d_storage: Java's File API, the NDK's fopen, a program the app runs; Pa.java); the broker puts each
# caller's uid and pid from its session into the requests, MediaProvider decides. A is
# io.github.jimbambuli.ahl.files (its pictures, one with GPS in its EXIF, a text file, 65 MiB of data), B
# io.github.jimbambuli.ahl.files2, at the stages none, pictures (READ_MEDIA_IMAGES; then ACCESS_MEDIA_LOCATION), revoked,
# partial access (READ_MEDIA_VISUAL_USER_SELECTED with a grant of one picture), all READ_MEDIA_*, MANAGE_EXTERNAL_STORAGE and
# its revocation. MediaProvider stopped once: the volume mounted anew, ahl.storage serves again. With passthrough an open's
# descriptor is the daemon's lower file (read only: the reader's view of it), a redacted one a copy over READ; ContentResolver
# opens go through /mnt/user (MediaProvider's openWithFuse with its thread's id). MediaProvider's memory after the start.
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
A_UID=$(sh package list packages -U $F1 2>&1 | sed -n "s/.*$F1 uid:\([0-9]*\).*/\1/p" | head -1); echo "A uid $A_UID" > $O/uid.txt
# MediaProvider's memory, started with the volume's mount, once it scanned
await 60 grep -aq 'MediaServiceV2: Starting scan volume for external_primary' $L; dumpsys meminfo $MP > $O/mp-meminfo.txt 2>&1
# A: its files through MediaStore, then by path through ahl.storage
# a default folder missing (removed in the volume): MediaProvider's insert there touches the volume's root through /mnt/user (touchFusePath: utimes, the library)
rmdir $AHL_STORE/0/Podcasts 2> /dev/null; ls -a $AHL_STORE/0 > $O/root-before.txt
run own $F1 "fuseown,msaudio:Podcasts/AhlFuse,nd:fork:$D/a.png,st:stat:$D/gps.jpg,st:list:$D,st:open:$D/gps.jpg,st:open:$DL/a.txt,st:open:$DL/big.bin,st:mkdir:$D/sub,st:rename:$D/sub:$D/sub2,st:stat:$D/sub2,st:rmdir:$D/sub2,st:stat:$D/sub2,st:unlink:$D/del.png,st:stat:$D/del.png,st:create:$DL/new.png,st:create:$DL/new.png,st:stat:$DL/new.png,st:write:$DL/new.png,st:open:$DL/new.png,st:create:$D/t.txt,st:statfs:$V,st:access:$D/a.png:4,st:bench:$D"
stat -c %y $AHL_STORE/0 > $O/root-mtime.txt 2>&1
# A by path (the library): Java, the NDK, a program it runs; its own directory stays the sandbox' bind; a gallery of 1000 pictures
run ownpath $F1 "nd:walk:$D:nftw,nd:walk:$D:fts,nd:walk:$D:ftschdir,nd:walk:$D:dirfd,nd:walk:$D:fdopendir,nd:walk:$D:chdir,pa:walk:$D,ex:ls:$D,pa:make:$V/Android/media/$F1/AhlMedia:1,pa:list:$V/Android/media/$F1/AhlMedia,pa:list:$D,pa:read:$D/gps.jpg,nd:fopen:/sdcard/DCIM/AhlFuse/a.png,pa:exists:/sdcard/DCIM/AhlFuse/a.png,pa:canon:/sdcard/DCIM/AhlFuse/a.png,pa:mkdir:$D/pdir,pa:rename:$D/pdir:$D/pdir2,pa:delete:$D/pdir2,pa:exists:$D/pdir2,pa:write:$DL/pa.txt,pa:read:$DL/pa.txt,pa:mtime:$DL/pa.txt,pa:chmod:$DL/pa.txt,pa:space:$V,pa:list:$V,nd:fork:$D/a.png,ex:cat:$D/a.png,ex:stat:$D/a.png,pa:write:$V/Android/data/$F1/pa.txt,pa:read:$V/Android/data/$F1/pa.txt,pa:make:$V/DCIM/AhlBench:1000,pa:gallery:$V/DCIM/AhlBench"
run script $F1 "ex:sh:$DL/sh.txt"
# the shell (a test's executeShellCommand, uid 2000): the volume's Android/data and obb themselves, as vold binds them for a device's shell
install_apks $B/shell.apk
shrun() { echo "$1 $(timeout 120 bash $B/box.sh am cmd instrument -w --no-hidden-api-checks -e run "$2" io.github.jimbambuli.ahl.shell/.Shell 2>&1 | sed -n 's/^INSTRUMENTATION_RESULT: //p')"; }
{ shrun data "ls $V/Android/data"; shrun obb "ls $V/Android/obb"; shrun cat "cat $V/Android/data/$F1/pa.txt"; shrun touch "touch $V/Android/data/$F1/shell.txt"
  echo "lower $(ls $AHL_STORE/0/Android/data/$F1/shell.txt 2>&1)"; } > $O/shell.txt
B0="st:list:$D,st:stat:$D/a.png,st:open:$D/a.png,st:open:$D/gps.jpg,st:open:$DL/a.txt,st:list:$DL,pa:list:$D,pa:read:$D/a.png,nd:fopen:$D/a.png,pa:exists:$D/a.png,pa:read:$D/gps.jpg,pa:read:$DL/a.txt"
# B without a permission
run none $F2 "nd:fork:$D/a.png,$B0,pa:list:$V/Android/media,pa:exists:$V/Android/media/$F1,pa:list:$V/Android/media/$F1/AhlMedia,pa:list:$V/Android/data,st:stat:$V/Android/data/$F1,st:stat:$V/Android/obb/$F1,st:unlink:$D/a.png,ex:cat:$D/a.png"
# B with READ_MEDIA_IMAGES, without and with ACCESS_MEDIA_LOCATION
sh package grant $F2 android.permission.READ_MEDIA_IMAGES >> $O/install.txt 2>&1
run images $F2 "$B0,pa:list:$V/Android/media/$F1/AhlMedia,crgps:gps.jpg,st:unlink:$D/a.png,st:rename:$D/a.png:$D/b.png,st:write:$D/a.png,pa:write:$D/a.png,pa:delete:$D/a.png,ex:cat:$D/a.png,nd:fork:$D/a.png"
sh package grant $F2 android.permission.ACCESS_MEDIA_LOCATION >> $O/install.txt 2>&1
run location $F2 "st:open:$D/gps.jpg,crgps:gps.jpg,pa:read:$D/gps.jpg"
# revoked while MediaProvider runs on
sh package revoke $F2 android.permission.READ_MEDIA_IMAGES >> $O/install.txt 2>&1; sh package revoke $F2 android.permission.ACCESS_MEDIA_LOCATION >> $O/install.txt 2>&1
run revoked $F2 "$B0"
# partial access: READ_MEDIA_VISUAL_USER_SELECTED and a grant of A's a.png (MediaProvider's grant_media_read_for_package, as the shell may)
U=$(sed -n "s|.*FILES fuseown DCIM/AhlFuse/a.png content://media/external_primary/images/media/\([0-9]*\) .*|content://media/picker/0/com.android.providers.media.photopicker/media/\1|p" $O/own.log | head -1); echo "a.png $U" > $O/grant.txt   # the picker's URI, as the photo picker grants
sh package grant $F2 android.permission.READ_MEDIA_VISUAL_USER_SELECTED >> $O/install.txt 2>&1
timeout 60 bash $B/box.sh am content call --uri content://media --method grant_media_read_for_package --extra "uri:s:$U" --extra android.intent.extra.PACKAGE_NAME:s:$F2 >> $O/grant.txt 2>&1
run partial $F2 "$B0"
sh package revoke $F2 android.permission.READ_MEDIA_VISUAL_USER_SELECTED >> $O/install.txt 2>&1
# all of READ_MEDIA_*; MANAGE_EXTERNAL_STORAGE (an app op) and its revocation
for p in READ_MEDIA_IMAGES READ_MEDIA_VIDEO READ_MEDIA_AUDIO; do sh package grant $F2 android.permission.$p >> $O/install.txt 2>&1; done
run all $F2 "$B0"
sh appops set $F2 MANAGE_EXTERNAL_STORAGE allow >> $O/install.txt 2>&1
run manage $F2 "$B0,st:stat:$V/Android/data/$F1,st:stat:$V/Android/obb/$F1,pa:exists:$V/Android/data/$F1,st:stat:$V/Android/.uid-$A_UID/data/$F1,pa:exists:$V/Android/.uid-$A_UID/data/$F1,st:unlink:$D/a.png,st:stat:$D/a.png"
# the directories whose names tell the apps' own: moved, replaced or removed by nobody; a directory beside them moves
run mounts $F2 "st:rename:$V/Android/data:$DL/moved,st:rename:$V/Android/./media:$DL/moved,st:rename:$V/Download/../Android/obb:$DL/moved,st:mkdir:$DL/new,st:rename:$DL/new:$V/Android/obb,st:rmdir:$V/Android/data,pa:rename:$V/Android:$V/Moved,st:rename:$V/Android:$V/Moved,st:stat:$V/Moved/.uid-$A_UID/data/$F1,st:mkdir:$V/Android/other,st:rename:$V/Android/other:$DL/other,st:rmdir:$DL/other,st:rmdir:$DL/new"
sh appops set $F2 MANAGE_EXTERNAL_STORAGE default >> $O/install.txt 2>&1
run unmanaged $F2 "st:open:$DL/a.txt,st:list:$DL,pa:read:$DL/a.txt"
# B installs packages (REQUEST_INSTALL_PACKAGES, an app op): the other apps' obb directories, never their data; an obb there before its app is
OB=$V/Android/obb
sh appops set $F2 REQUEST_INSTALL_PACKAGES allow >> $O/install.txt 2>&1
run installer $F2 "pa:write:$OB/$F1/main.obb,pa:read:$OB/$F1/main.obb,pa:list:$OB/$F1,pa:write:$V/Android/data/$F1/obb.txt,pa:exists:$V/Android/data/$F1,st:stat:$V/Android/data/$F1,st:stat:$V/Android/.uid-$A_UID/obb/$F1,st:stat:$V/Android/.uid-$A_UID/data/$F1,pa:list:$V/Android/data,pa:list:$OB"
run obbown $F1 "pa:read:$OB/$F1/main.obb,pa:delete:$OB/$F1/main.obb,pa:exists:$OB/$F2,pa:list:$OB"
sh package uninstall $F1 >> $O/install.txt 2>&1
run before $F2 "pa:mkdir:$OB/$F1,pa:write:$OB/$F1/main.obb"
install_apks $B/files.apk
run after $F1 "pa:read:$OB/$F1/main.obb"
sh appops set $F2 REQUEST_INSTALL_PACKAGES deny >> $O/install.txt 2>&1
waitfor "Killing .*$F2.*REQUEST_INSTALL_PACKAGES changed" 20
run uninstaller $F2 "pa:read:$OB/$F1/main.obb,st:stat:$OB/$F1,pa:mkdir:$OB/$F2.other,pa:delete:$OB/$F1/main.obb"
run kept $F1 "pa:read:$OB/$F1/main.obb"
# MediaProvider's daemon ends (its process stopped): StorageManagerService mounts the volume anew, the broker's client takes the new session
sh activity force-stop $MP > $O/kill.txt 2>&1
await 60 bash -c "[ \$(grep -c 'FUSE session, MediaProvider' $O/broker.log) -ge 2 ]"
run again $F2 "st:list:$D,st:open:$D/gps.jpg"
# openProxyFileDescriptor (AppFuse, a FUSE mount of vold the sandbox cannot make): IOException; what the calls leave in system_server
SSP=$(for p in $(pgrep -s $BW); do tr '\0' ' ' < /proc/$p/cmdline | grep -q '^/system/bin/app_process64.*ahl.D broker\|^system_server' && echo $p; done 2> /dev/null | head -1)
held() { echo "$1 bridges $(cat /proc/$SSP/task/*/comm 2> /dev/null | grep -c '^AppFuseBridge') eventpoll $(ls -l /proc/$SSP/fd 2> /dev/null | grep -c eventpoll)" >> $O/proxy-held.txt; }
rm -f $O/proxy-held.txt; held before; run proxy $F1 "proxy,proxy:50,proxyatonce:8"; sleep 2; held after
grep -a 'FATAL EXCEPTION' -A3 $L > $O/fatal.txt
world_stop

c() { if grep -qE -- "$2" $3 2> /dev/null; then echo "ok   $1: $(grep -m1 -oE -- "$2" $3 | cut -c1-160)"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
X=$O/broker.log; E="err -?[0-9]+"
# the session: vold stand-in -> the broker's client; INIT 7.39 with Android's passthrough, which the daemon agrees to (persist.sys.fuse.passthrough.enable)
c "the vold stand-in hands the volume's session to the broker's FUSE client, which sends INIT: MediaProvider's daemon answers, passthrough agreed" 'stand-in: vold emulated;0: FUSE session, MediaProvider.s daemon 7\.[0-9]+, flags 0x[0-9a-f]+, max_write 131072, passthrough true' $X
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
c "... its picture opened: the daemon's descriptor (passthrough) as the reader's view, read only, unredacted (its own)" "st open $D/gps.jpg ok size [1-9][0-9]* sha $A_JPG gps 47.377,8.542 readonly true view reader" $O/own.log
A_INO=$(sed -n "s|.*FILES st stat $D/gps.jpg ok .* ino \([0-9]*\).*|\1|p" $O/own.log)
chk "... ... the file itself, not a copy (the inode of its stat, $A_INO)" "[ -n '$A_INO' ] && grep -q 'st open $D/gps.jpg ok .* view reader ino $A_INO ' $O/own.log"
c "... its text file" "st open $DL/a.txt ok size 9 sha [0-9a-f]+ readonly true view reader" $O/own.log
c "... 65 MiB: passthrough as well, the reader's view, read only" "st open $DL/big.bin ok size 68157440 sha [0-9a-f]+ readonly true view reader" $O/own.log
c "... mkdir, rename, rmdir in its directory" "st rmdir $D/sub2 ok" $O/own.log
chk "... ... each done (the renamed there, then gone)" "grep -q 'st mkdir $D/sub ok' $O/own.log && grep -q 'st rename $D/sub ok' $O/own.log && grep -q 'st stat $D/sub2 ok mode 40' $O/own.log && grep -q 'st stat $D/sub2 err 2\$' $O/own.log"
c "... unlink of its picture, then not found (the client's cache follows)" "st stat $D/del.png err 2$" $O/own.log
c "... a new picture created (O_CREAT|O_EXCL): the daemon's descriptor, writable, written" "st create $DL/new.png ok wrote 19 access wronly ino [0-9]+" $O/own.log
c "... ... created again: EEXIST" "st create $DL/new.png err 17$" $O/own.log
c "... ... its stat: the size written" "st stat $DL/new.png ok mode 100[0-7]+ size 19 " $O/own.log
c "... opened for writing (O_RDWR|O_TRUNC): written, read back through the same descriptor" "st write $DL/new.png ok wrote 18 back 18 access rdwr" $O/own.log
W_SHA=$(printf 'AHL write new.png\n' | sha256sum | cut -c1-16)
c "... ... opened again: what was written" "st open $DL/new.png ok size 18 sha $W_SHA readonly true" $O/own.log
c "... a text file in DCIM not created: MediaProvider refuses it" "st create $D/t.txt $E" $O/own.log
c "... statfs, access" "st statfs $V ok blocks [1-9]" $O/own.log
c "... access R_OK" "st access $D/a.png ok" $O/own.log
echo "note metadata over ahl.storage (median of 20, us): $(sed -n "s|.*FILES st bench $D ok ||p" $O/own.log)" >> $O/summary.txt
echo "note open of the 65 MiB file (passthrough): $(sed -n "s|.*FILES st open $DL/big.bin ok .* us \([0-9]*\) read-us \([0-9]*\).*|\1 us, with reading it \2 us|p" $O/own.log)" >> $O/summary.txt
# A by path through the library in its process (libahl_d_storage)
P=$O/ownpath.log
c "A by path (the library): Java's File.list of its folder" "pa list $D ok \[a.png gps.jpg\]" $P
c "... FileInputStream of its picture: its bytes with GPS" "pa read $D/gps.jpg ok size [1-9][0-9]* sha $A_JPG gps 47.377,8.542" $P
c "... the NDK's fopen by /sdcard: its bytes" "nd fopen /sdcard/DCIM/AhlFuse/a.png ok size [1-9][0-9]* sha $A_PNG " $P
c "... File.exists, canRead, canWrite, length by /sdcard" "pa exists /sdcard/DCIM/AhlFuse/a.png exists true readable true writable true dir false length [1-9]" $P
c "... getCanonicalPath of /sdcard: /storage/emulated/0 (realpath)" "pa canon /sdcard/DCIM/AhlFuse/a.png ok $V/DCIM/AhlFuse/a.png$" $P
c "... mkdir, renameTo, delete" "pa delete $D/pdir2 ok true exists false" $P
chk "... ... each done" "grep -q 'pa mkdir $D/pdir ok true dir true' $P && grep -q 'pa rename $D/pdir ok true exists true' $P && grep -q 'pa exists $D/pdir2 exists false' $P"
c "... FileOutputStream of a new file in Download, its length" "pa write $DL/pa.txt ok wrote 14 length 14" $P
c "... ... read back" "pa read $DL/pa.txt ok size 14 sha $(printf 'AHL pa pa.txt\n' | sha256sum | cut -c1-16)" $P
c "... setLastModified (utimes, the daemon's SETATTR), lastModified" "pa mtime $DL/pa.txt ok true mtime 1700000000000" $P
c "... setReadable (chmod: the daemon checks the access, keeps the mode)" "pa chmod $DL/pa.txt ok true" $P
c "... getTotalSpace (statvfs)" "pa space $V ok total [1-9]" $P
c "... the volume's folders listed" "pa list $V ok \[[^]]*DCIM[^]]*Download" $P
c "... a child forked without exec: ENOENT (stat and open), no session of its own" "nd fork $D/a.png child stat 2 open 2$" $P
c "... ... also before the parent used the storage" "nd fork $D/a.png child stat 2 open 2$" $O/own.log
c "P5: a program the app runs (toybox cat, LD_PRELOAD inherited): the picture's bytes" "ex cat $D/a.png rc 0 size [1-9][0-9]* sha $A_PNG" $P
c "... sh: a script's redirections, descriptor 3 its own; the shell ends as on a device" "ex sh $DL/sh.txt rc 0 out one two three$" $O/script.log
c "... toybox stat" "ex stat $D/a.png rc 0 out [1-9][0-9]*$" $P
c "... its own directory (Android/data) stays the sandbox' bind" "pa read $V/Android/data/$F1/pa.txt ok size [1-9]" $P
c "the shell (executeShellCommand, uid 2000): the volume's Android/data itself with the apps' directories, as vold binds it for a device's shell" "^data run=.*$F1" $O/shell.txt
c "... Android/obb itself" "^obb run=.*$F1" $O/shell.txt
c "... another app's file there, read" "^cat run=AHL pa pa.txt$" $O/shell.txt
c "... and made (the volume's lower file)" "^lower $AHL_STORE/0/Android/data/$F1/shell.txt$" $O/shell.txt
c "P4: a gallery of 1000 pictures made by path" "pa make $V/DCIM/AhlBench ok made 1000" $P
c "... its scan: the list, isFile, length, lastModified of each" "pa gallery $V/DCIM/AhlBench ok files 1000 " $P
echo "note P4 gallery (1000 pictures; list + 3 stats each, attributes of the listing; then a stat each 1.1 s later, over ahl.storage): $(sed -n "s|.*FILES pa gallery $V/DCIM/AhlBench ok ||p" $P)" >> $O/summary.txt
echo "note NDK fopen+fread of a.png (us): $(sed -n 's|.*FILES nd fopen /sdcard/DCIM/AhlFuse/a.png ok .* us \([0-9]*\).*|\1|p' $P)" >> $O/summary.txt
c "... the directory tree by nftw (bionic: fts without chdir): the folder and its pictures, each with its stat" "nd walk $D nftw ok 3 [^]]*nostat 0$" $P
c "... fts without chdir" "nd walk $D fts ok 3 .*nostat 0$" $P
c "... fts with chdir (fchdir to the directory's descriptor, relative stats)" "nd walk $D ftschdir ok 3 .*nostat 0$" $P
c "... opendir, dirfd, fstatat by it" "nd walk $D dirfd ok 2 .*nostat 0$" $P
c "... open(O_DIRECTORY), fdopendir, fstat and fstatat by the descriptor" "nd walk $D fdopendir ok 2 .*nostat 0$" $P
c "... chdir, opendir(\".\"), relative stat, getcwd" "nd walk $D chdir ok 2 .* cwd $D nostat 0$" $P
c "... java.nio Files.walk and Files.list (open of the directory, dup, fdopendir)" "pa walk $D ok walk \. a.png gps.jpg list a.png gps.jpg$" $P
c "... toybox ls run by the app (open of the directory, fdopendir, fstatat)" "ex ls $D rc 0 out a.png gps.jpg$" $P
c "... a picture in its own Android/media, through the daemon (FUSE on a device, no bind)" "pa list $V/Android/media/$F1/AhlMedia ok \[img0000.png\]" $P
c "B without a permission: Android/media lists every package's directory, A's among them (the daemon's)" "pa list $V/Android/media ok \[([^]]* )?$F1( |\])" $O/none.log
c "... A's Android/media directory: a directory, as on a device (not the volume's link)" "pa exists $V/Android/media/$F1 exists true readable true writable (true|false) dir true" $O/none.log
c "... its picture not listed" "pa list $V/Android/media/$F1/AhlMedia ok \[\]" $O/none.log
c "... Android/data not listed (MediaProvider: EACCES)" "pa list $V/Android/data null" $O/none.log
c "B with READ_MEDIA_IMAGES: the picture in A's Android/media listed" "pa list $V/Android/media/$F1/AhlMedia ok \[img0000.png\]" $O/images.log
c "touchFusePath: MediaProvider's insert into a missing default folder touches the volume's root through /mnt/user" "Touching FUSE path /mnt/user/0/emulated/0" $L
chk "... ... utimes through the library: the root's mtime has the milliseconds of setLastModified (the daemon's SETATTR), not the nanoseconds of the mkdir before it ($(cat $O/root-mtime.txt))" "grep -q 'msaudio Podcasts/AhlFuse content://' $O/own.log && grep -qE '\.[0-9]{3}000000 ' $O/root-mtime.txt"
chk "MediaProvider's daemon has its device id (lstat of /mnt/user/0/emulated through the library)" "grep -aq 'FuseDaemon' $L && ! grep -aq 'InitializeDeviceId failed' $L"
# B: the stages
c "B without a permission: no picture in the list" "st list $D ok \[\]" $O/none.log
c "... A's picture not opened" "st open $D/a.png $E" $O/none.log
c "... A's text file not opened" "st open $DL/a.txt $E" $O/none.log
c "... A's private directory not found (Android/data: the sandboxes' binds, not the daemon's)" "st stat $V/Android/data/$F1 err 2$" $O/none.log
c "... nor Android/obb" "st stat $V/Android/obb/$F1 err 2$" $O/none.log
c "... A's picture not removed" "st unlink $D/a.png $E" $O/none.log
c "... by path (the library): no picture listed" "pa list $D ok \[\]" $O/none.log
c "... ... FileInputStream refused" "pa read $D/a.png refused" $O/none.log
c "... ... the NDK's fopen refused" "nd fopen $D/a.png err [1-9][0-9]*$" $O/none.log
c "... ... canRead false (MediaProvider's ACCESS)" "pa exists $D/a.png exists (true|false) readable false" $O/none.log
c "... ... a program it runs: refused" "ex cat $D/a.png rc [1-9]" $O/none.log
c "... a forked child: ENOENT" "nd fork $D/a.png child stat 2 open 2$" $O/none.log
c "B with READ_MEDIA_IMAGES: both pictures listed" "st list $D ok \[a.png gps.jpg\]" $O/images.log
c "... A's a.png opened: its bytes, read only, the reader's view (passthrough)" "st open $D/a.png ok size [1-9][0-9]* sha $A_PNG readonly true view reader" $O/images.log
c "... P2: gps.jpg without ACCESS_MEDIA_LOCATION by path: redacted by MediaProvider (no GPS, other bytes, same size), a copy over READ" "st open $D/gps.jpg ok size [1-9][0-9]* sha [0-9a-f]+ gps (none|0.000,0.000) readonly true view copy" $O/images.log
chk "... ... not A's bytes" "[ -n '$A_JPG' ] && grep -q 'st open $D/gps.jpg ok' $O/images.log && ! grep -q 'st open $D/gps.jpg ok .*sha $A_JPG' $O/images.log"
R_SHA=$(sed -n "s|.*FILES st open $D/gps.jpg ok size [0-9]* sha \([0-9a-f]*\) .*|\1|p" $O/images.log | head -1)
c "... ContentResolver \"r\" without ACCESS_MEDIA_LOCATION: redacted (MediaProvider's openWithFuse through /mnt/user)" "crgps gps.jpg size [1-9][0-9]* sha [0-9a-f]+ gps (none|0.000,0.000)" $O/images.log
chk "... ... the bytes redacted by path, not A's: B's uid reached the daemon by MediaProvider's tid" "[ -n '$R_SHA' ] && [ '$R_SHA' != '$A_JPG' ] && grep -q 'crgps gps.jpg size [0-9]* sha $R_SHA ' $O/images.log"
c "... A's picture not opened for writing" "st write $D/a.png $E" $O/images.log
c "... by path (the library): both pictures listed" "pa list $D ok \[a.png gps.jpg\]" $O/images.log
c "... ... FileInputStream of A's a.png: its bytes" "pa read $D/a.png ok size [1-9][0-9]* sha $A_PNG$" $O/images.log
c "... ... the NDK's fopen: its bytes" "nd fopen $D/a.png ok size [1-9][0-9]* sha $A_PNG " $O/images.log
c "... ... canRead true" "pa exists $D/a.png exists true readable true" $O/images.log
c "... ... gps.jpg redacted" "pa read $D/gps.jpg ok size [1-9][0-9]* sha [0-9a-f]+ gps (none|0.000,0.000)" $O/images.log
chk "... ... ... not A's bytes" "grep -q 'pa read $D/gps.jpg ok' $O/images.log && ! grep -q 'pa read $D/gps.jpg ok .*sha $A_JPG' $O/images.log"
c "... ... not written (FileOutputStream refused)" "pa write $D/a.png refused" $O/images.log
c "... ... not deleted" "pa delete $D/a.png ok false exists true" $O/images.log
c "... P5: a program it runs, with B's uid: A's picture" "ex cat $D/a.png rc 0 size [1-9][0-9]* sha $A_PNG" $O/images.log
P_US=$(sed -n "s|.*FILES st open $D/gps.jpg ok .* read-us \([0-9]*\).*|\1|p" $O/own.log); K_US=$(sed -n "s|.*FILES st open $D/gps.jpg ok .* read-us \([0-9]*\).*|\1|p" $O/images.log)
echo "note open and read of gps.jpg: passthrough (A) $P_US us, redacted copy over READ (B) $K_US us" >> $O/summary.txt
c "... A's text file not opened (no picture)" "st open $DL/a.txt $E" $O/images.log
c "... A's picture not removed, not renamed" "st rename $D/a.png $E" $O/images.log
chk "... ... (unlink refused)" "grep -qE 'st unlink $D/a.png $E' $O/images.log"
c "B with ACCESS_MEDIA_LOCATION as well: gps.jpg by path with its GPS, A's bytes, passthrough" "st open $D/gps.jpg ok size [1-9][0-9]* sha $A_JPG gps 47.377,8.542 readonly true view reader" $O/location.log
c "... through ContentResolver \"r\": A's bytes with GPS" "crgps gps.jpg size [1-9][0-9]* sha $A_JPG gps 47.377,8.542" $O/location.log
c "... by path (FileInputStream): A's bytes with GPS" "pa read $D/gps.jpg ok size [1-9][0-9]* sha $A_JPG gps 47.377,8.542" $O/location.log
c "revoked (READ_MEDIA_IMAGES, ACCESS_MEDIA_LOCATION) while MediaProvider runs: no picture in the list" "st list $D ok \[\]" $O/revoked.log
c "... A's picture not opened" "st open $D/a.png $E" $O/revoked.log
c "... by path: none listed, FileInputStream refused" "pa read $D/a.png refused" $O/revoked.log
chk "... ... (the list)" "grep -q 'pa list $D ok \[\]' $O/revoked.log"
c "partial access (READ_MEDIA_VISUAL_USER_SELECTED, a.png granted): the granted picture alone listed" "st list $D ok \[a.png\]" $O/partial.log
c "... it opened" "st open $D/a.png ok size [1-9]" $O/partial.log
c "... the other not" "st open $D/gps.jpg $E" $O/partial.log
c "... by path: the granted picture alone listed" "pa list $D ok \[a.png\]" $O/partial.log
c "... ... read" "pa read $D/a.png ok size [1-9]" $O/partial.log
c "... ... the other refused" "pa read $D/gps.jpg refused" $O/partial.log
c "all READ_MEDIA_*: both pictures" "st list $D ok \[a.png gps.jpg\]" $O/all.log
c "... still no text file of A" "st open $DL/a.txt $E" $O/all.log
c "... by path: both listed, no text file of A" "pa read $DL/a.txt refused" $O/all.log
chk "... ... (the list)" "grep -q 'pa list $D ok \[a.png gps.jpg\]' $O/all.log"
c "MANAGE_EXTERNAL_STORAGE: A's text file listed and opened" "st open $DL/a.txt ok size 9" $O/manage.log
c "... A's Android/data and obb still not found (vold's binds on a device; MANAGE changes nothing there)" "st stat $V/Android/obb/$F1 err 2$" $O/manage.log
chk "... ... (Android/data)" "grep -q 'st stat $V/Android/data/$F1 err 2\$' $O/manage.log"
c "... A's picture removed" "st stat $D/a.png err 2$" $O/manage.log
c "... by path: A's text file read" "pa read $DL/a.txt ok size 9" $O/manage.log
c "... ... A's Android/data not there (B's sandbox shows its own alone)" "pa exists $V/Android/data/$F1 exists false" $O/manage.log
c "... A's directories in the volume's Android/.uid-UID (box.sh) not found either" "st stat $V/Android/.uid-$A_UID/data/$F1 err 2$" $O/manage.log
M_SHA=$(printf 'AHL pa main.obb\n' | sha256sum | cut -c1-16)
c "B with REQUEST_INSTALL_PACKAGES (an app op): a file written into A's Android/obb" "pa write $OB/$F1/main.obb ok wrote 16 length 16" $O/installer.log
c "... ... read, listed" "pa read $OB/$F1/main.obb ok size 16 sha $M_SHA" $O/installer.log
chk "... ... (the list)" "grep -q 'pa list $OB/$F1 ok \[main.obb\]' $O/installer.log"
c "... ... Android/obb listed, as in /mnt/installer" "pa list $OB ok \[([^]]* )?$F1( |\])" $O/installer.log
c "... A reads it in its own directory" "pa read $OB/$F1/main.obb ok size 16 sha $M_SHA" $O/obbown.log
c "... ... and sees no other app's (no installer)" "pa exists $OB/$F2 exists false" $O/obbown.log
c "... ... nor Android/obb's list" "pa list $OB null" $O/obbown.log
c "... never A's Android/data: not written" "pa write $V/Android/data/$F1/obb.txt refused" $O/installer.log
chk "... ... not found, not listed; nor the volume's Android/.uid-UID" "grep -q 'st stat $V/Android/data/$F1 err 2\$' $O/installer.log && grep -q 'pa exists $V/Android/data/$F1 exists false' $O/installer.log && grep -q 'pa list $V/Android/data null' $O/installer.log && [ \$(grep -c 'st stat $V/Android/.uid-$A_UID/[a-z]*/$F1 err 2\$' $O/installer.log) = 2 ]"
c "... an obb written before its app is installed: the app has it" "pa read $OB/$F1/main.obb ok size 16 sha $M_SHA" $O/after.log
c "... taken away: StorageManagerService ends the app" "Killing .*$F2.*REQUEST_INSTALL_PACKAGES changed" $L
c "... ... A's obb gone for it: not read" "pa read $OB/$F1/main.obb refused" $O/uninstaller.log
chk "... ... not found, no directory made there, nothing deleted" "grep -q 'st stat $OB/$F1 err 2\$' $O/uninstaller.log && grep -q 'pa mkdir $OB/$F2.other ok false dir false' $O/uninstaller.log && grep -q 'pa read $OB/$F1/main.obb ok size 16' $O/kept.log"
chk "... ... by path neither" "[ -n '$A_UID' ] && grep -q 'pa exists $V/Android/.uid-$A_UID/data/$F1 exists false' $O/manage.log"
chk "... ... (unlink done)" "grep -q 'st unlink $D/a.png ok' $O/manage.log"
chk "MANAGE_EXTERNAL_STORAGE: Android and its data, media and obb not moved, replaced or removed (EBUSY, as a mount)" "[ \$(grep -cE 'st (rename|rmdir) .* err 16$' $O/mounts.log) = 6 ] && grep -q 'pa rename $V/Android ok false' $O/mounts.log"
c "... A's directories not found below another name" "st stat $V/Moved/.uid-$A_UID/data/$F1 err 2$" $O/mounts.log
chk "... another directory there moves and goes" "grep -q 'st rename $V/Android/other ok' $O/mounts.log && grep -q 'st rmdir $DL/other ok' $O/mounts.log && grep -q 'st rmdir $DL/new ok' $O/mounts.log"
c "MANAGE_EXTERNAL_STORAGE revoked: the text file no more" "st open $DL/a.txt $E" $O/unmanaged.log
c "... by path neither" "pa read $DL/a.txt refused" $O/unmanaged.log
# the daemon anew
chk "MediaProvider stopped (force-stop): the volume mounted anew, a new session with INIT ($(grep -c 'FUSE session, MediaProvider' $X) sessions)" "[ \$(grep -c 'FUSE session, MediaProvider' $X) -ge 2 ]"
c "... ahl.storage serves again" "st open $D/gps.jpg ok size [1-9]" $O/again.log
# MediaProvider's memory (once, after the start)
echo "note MediaProvider after the start (started with the mount): $(grep -m1 -E 'TOTAL PSS|TOTAL:' $O/mp-meminfo.txt | tr -s ' ' | cut -c1-120)" >> $O/summary.txt
for m in r w rw; do c "openProxyFileDescriptor, mode $m: the documented IOException (no FUSE mount here)" "px $m open java.io.IOException" $O/proxy.log; done
c "... 50 calls one after the other: each IOException" "px many 50 \{java.io.IOException=50\}" $O/proxy.log
c "... 8 calls at once, each on a thread and a StorageManager of its own: likewise" "px atonce 8 \{java.io.IOException=8\}" $O/proxy.log
c "... the app goes on" "FILES done $F1" $O/proxy.log
chk "... nothing left in system_server: no bridge thread, no event poll more ($(xargs < $O/proxy-held.txt))" "awk '\$1 == \"before\" {e = \$5} \$1 == \"after\" {ok = e > 0 && \$3 == 0 && \$5 <= e} END {exit !ok}' $O/proxy-held.txt"
chk "no app crashed" "[ ! -s $O/fatal.txt ]"
world_end

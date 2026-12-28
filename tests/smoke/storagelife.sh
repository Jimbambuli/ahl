#!/bin/bash
# Smoke test "storagelife": the shared storage's program (broker/jni/storage.c) in a world. Who reaches the mount of the system's packages
# (/mnt/user/0/emulated: MediaProvider's process alone), MediaProvider's opens of its own mount while its daemon is busy, 1000 files open at once,
# and the program's end: killed, and stopped with its watcher, both while an app has a file open and waits in a call. No call hangs, the sandboxes
# with its mounts end, the world has the storage again and an activity its state.
# usage: storagelife.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" -- "$@"
F1=io.github.jimbambuli.ahl.files F2=io.github.jimbambuli.ahl.files2 MP=com.android.providers.media.module V=/storage/emulated/0 D=/storage/emulated/0/DCIM/AhlFuse
mark() { cat $L $WL/*.log 2> /dev/null | grep -c "FILES done"; }
run() {
  local n=$(mark); start $1 $2/$F1.Main -S --es url "$3"; waitfor "FILES done" ${4:-120} $((n + 1))
  grep -ah "FILES " $WL/$2.log | awk -v k="$(cat $O/.lines-$2 2> /dev/null || echo 0)" 'NR > k' > $O/$1.log; grep -ach "FILES " $WL/$2.log > $O/.lines-$2
}
# the world's processes by their names' beginning
procs() { python3 -I - $BW "$1" <<'P'
import os, sys
def up(p):
    try: return int(open(f"/proc/{p}/stat").read().rpartition(") ")[2].split()[1])
    except OSError: return 0
for p in filter(str.isdigit, os.listdir("/proc")):
    try: c = open(f"/proc/{p}/cmdline", "rb").read().decode(errors="replace").replace("\0", " ")
    except OSError: continue
    if not c.startswith(sys.argv[2]): continue
    q = int(p)
    while q > 1 and q != int(sys.argv[1]): q = up(q)
    if q > 1: print(p)
P
}
stuck() { for p in $(procs ""); do awk '$1 == "State:" && $2 == "D" {print FILENAME}' /proc/$p/status 2> /dev/null; done | wc -l; }
WORLD_MAX_S=560 world_start
install_apks $B/files.apk $B/files2.apk
await 60 grep -aq 'MediaServiceV2: Starting scan volume for external_primary' $L
run own $F1 "fuseown,st:open:$D/gps.jpg,st:map:$D/gps.jpg,st:many:$D/a.png:1000"
cp $(find $AHL_RUN -name 'sys.packages' | head -1) $O/shared-packages.txt
sh package grant $F2 android.permission.READ_MEDIA_IMAGES >> $O/install.txt 2>&1
run images $F2 "crgps:gps.jpg,st:open:$D/gps.jpg,st:map:$D/gps.jpg,st:map:$D/a.png"
run busy $F2 "crmany:64:gps.jpg" 200
# a file one app opens by path and gives another: 4 GiB, and one MediaProvider changes for the giver
run big $F1 "big:$D/big.mp4:4294967296"
run take $F2 "take:$F1:$D/big.mp4,take:$F1:$D/gps.jpg"; run back $F1 "take:$F2:$D/gps.jpg"; rm -f $AHL_STORE/0/DCIM/AhlFuse/big.mp4
# another package of the system's sandbox (the starter's stand-in), and the shell
sh activity start-activity -W -n io.github.jimbambuli.ahl.settings/io.github.jimbambuli.ahl.st.Starter --es storage /mnt/user/0/emulated/0/DCIM/AhlFuse/a.png > $O/other.txt 2>&1; waitfor "STORAGE done" 30
grep -ah 'STORAGE ' $WL/*.log > $O/other.log
install_apks $B/shell.apk
for f in /mnt/user/0/emulated/0 /mnt/user /dev/fuse; do echo "$f $(timeout 60 $T/own/bin/ahl sandbox am cmd instrument -w --no-hidden-api-checks -e run "ls -d $f" io.github.jimbambuli.ahl.shell/.Shell 2>&1 | sed -n 's/^INSTRUMENTATION_RESULT: //p')"; done > $O/shell.txt
echo "storage $(timeout 60 $T/own/bin/ahl sandbox am cmd instrument -w --no-hidden-api-checks -e run "ls /storage/emulated/0/DCIM" io.github.jimbambuli.ahl.shell/.Shell 2>&1 | sed -n 's/^INSTRUMENTATION_RESULT: //p')" >> $O/shell.txt
# the program's end; an app holds a file, another one lists again and again
for how in kill stop; do
  run before-$how $F1 "st:stat:$D/a.png"; app=$(procs $F1 | head -1)
  sh activity start-activity -n $F2/$F1.Main --es url "loop:$D" >> $O/drive.txt 2>&1; sleep 2
  s=($(procs $T/own/bin/storage\ ) $(procs /app/ahl/own/bin/storage\ )); n=$(grep -c 'storage program: started' $O/broker.log); t=$(date +%s%N)
  echo "$how program ${s[*]} app $app" >> $O/life.txt
  [ $how = kill ] && kill -KILL ${s[0]} || kill -STOP ${s[@]}
  await 90 bash -c "[ \$(grep -c 'storage program: started' $O/broker.log) -gt $n ]"; echo "note $how: the program anew after $(( ($(date +%s%N) - t) / 1000000 )) ms" >> $O/times.txt
  await 60 bash -c "[ \$(grep -c 'FUSE session, MediaProvider' $O/broker.log) -gt \$(grep -c 'storage program: ended' $O/broker.log) ]"; echo "note $how: the session anew after $(( ($(date +%s%N) - t) / 1000000 )) ms" >> $O/times.txt
  echo "$how gone $([ -d /proc/$app ] && echo no || echo yes) stuck $(stuck)" >> $O/life.txt
  run after-$how $F1 "st:list:$D,st:open:$D/gps.jpg"
done
grep -a 'FATAL EXCEPTION' -A3 $L > $O/fatal.txt
world_stop

c() { if grep -qE -- "$2" $3 2> /dev/null; then echo "ok   $1: $(grep -m1 -oE -- "$2" $3 | cut -c1-160)"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
c "1000 files open at once, each read" "st many $D/a.png ok open 1000 read 1000" $O/own.log
c "its own picture mapped (MAP_SHARED)" "st map $D/gps.jpg ok mapped" $O/own.log
c "a redacted picture is not (never in the page cache)" "st map $D/gps.jpg err 19$" $O/images.log
c "... another app's unchanged one is" "st map $D/a.png ok mapped" $O/images.log
c "ContentResolver \"r\" without ACCESS_MEDIA_LOCATION: redacted" "crgps gps.jpg size [1-9][0-9]* sha [0-9a-f]+ gps (none|0.000,0.000)" $O/images.log
chk "... the same bytes as by path" "s=\$(sed -n 's/.*crgps gps.jpg size [0-9]* sha \([0-9a-f]*\).*/\1/p' $O/images.log); [ -n \"\$s\" ] && grep -q \"st open $D/gps.jpg ok size [0-9]* sha \$s \" $O/images.log"
c "64 of them at once, 64 opens and listings by path beside: all answered, all redacted" "crmany 64 gps.jpg ok 64 redacted 64 paths 64" $O/busy.log
echo "note $(grep -o 'crmany.* ok .*' $O/busy.log)" >> $O/summary.txt
c "4 GiB one app gives another: at once, no copy, read to its end, opened again for reading and not for writing" "take $D/big.mp4 ok size 4294967296 ms [0-9]{1,2} rdonly true seals (-1|1) ends .* read ok write e30 " $O/take.log
c "a picture without a location for the giver has none for the one it is given to" "take $D/gps.jpg ok size [0-9]+ ms [0-9]+ rdonly false seals -1 .* write e[0-9]+ gps (none|0.000,0.000)\$" $O/back.log
c "... and one the giver sees whole is whole" "take $D/gps.jpg ok .* write e30 gps [1-9]" $O/take.log
for x in open:13 list:13 create:13; do c "another of the system's packages at /mnt/user/0/emulated: ${x%:*} EACCES" "STORAGE ${x%:*} err ${x#*:}$" $O/other.log; done
chk "the shell has no /mnt/user and no /dev/fuse" "grep -q '^storage run=.*AhlFuse' $O/shell.txt && [ \$(grep -cE '^/(mnt|dev)[^ ]* run=\$' $O/shell.txt) = 3 ]"
chk "the packages of the system's sandbox are those of the system's partitions, MediaProvider among them ($(wc -l < $O/shared-packages.txt))" "grep -qx $MP $O/shared-packages.txt && ! grep -q '^$F1' $O/shared-packages.txt"
for i in kill stop; do
  c "$i: the app's process with a dead mount ended, no process hangs in a call" "$i gone yes stuck 0" $O/life.txt
  c "... the storage serves again" "st open $D/gps.jpg ok size [1-9]" $O/after-$i.log
done
c "stopped with its watcher: the broker ended it" "storage program: stopped for [0-9]+ s: ended" $O/broker.log
chk "no app crashed" "[ ! -s $O/fatal.txt ]"
world_end

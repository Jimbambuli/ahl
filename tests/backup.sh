#!/bin/bash
# backup.sh: AHL's backup and restore (rust/backup, its program alone: cargo build -p backup --example backup, or AHL_BACKUP) on a made-up data directory: there and back, a file as
# the first Beta wrote it, by GNU tar, one that tar reads, what is refused, cancelled and interrupted. Files that somebody changed: rust/backup/src/tests.rs. Needs bwrap, python3, GNU tar
R=$(cd "$(dirname "$0")/.." && pwd -P); P=${AHL_BACKUP:-${CARGO_TARGET_DIR:-$R/rust/target}/debug/examples/backup}; [ -x $P ] || { echo "$P is not built"; exit 1; }
D=$(mktemp -d); export HOME=$D/home XDG_RUNTIME_DIR=$D/xr; mkdir $HOME $XDG_RUNTIME_DIR; FAILED=0; cd $D
trap 'chmod -R u+rwx $D; rm -rf --one-file-system $D' EXIT
chk() { if eval "$2" > $D/out 2>&1; then echo "ok   $1"; else echo "FAIL $1"; FAILED=1; sed 's/^/     /' $D/out | head -20; fi; }
run() { local h=$1; shift; mkdir -p $D/$h/run; AHL_HOME=$D/$h $P "$@"; }
val() { sed -n "s/^$2 //p" $D/$1.outside/backup; }   # HOME KEY
python3 -I - $D/one <<'PY'
import os, socket, sys
h = sys.argv[1]
def f(p, data=b'x\n', m=0o600):
    q = h + '/' + p; os.makedirs(os.path.dirname(q), exist_ok=True); open(q, 'wb').write(data); os.chmod(q, m); os.utime(q, ns=(1, 1700000000123456789)); return q
def l(p, t): os.makedirs(os.path.dirname(h + '/' + p), exist_ok=True); os.symlink(t, h + '/' + p)
f('broker/system/packages.list', b'a.b 10057\nc.d 10058\n'); f('broker/system/app-config', b'a.b offered 1\na.b menu off\n', 0o640); f('broker/misc/keystore/db.sqlite', os.urandom(70000))
l('broker/app', h + '/reg'); l('broker/user/0', '../data'); l('broker/data/a.b', h + '/apps/a.b/ce'); l('storage/0/Download', '/home/somebody/Downloads'); l('storage/0/Android/data/a.b', '../.uid-10057/data/a.b')
f('reg/~~x==/a.b-y==/base.apk', os.urandom(300000), 0o644); f('keychain/k'); f('storage/0/DCIM/p.jpg')
for c in 'broker/cache/no', 'broker/anr/no', 'broker/dalvik-cache/no', 'reg/~~x==/a.b-y==/oat/no', 'apps/a.b/gpu/no', 'apps/a.b/ce/cache/no', 'apps/c.d/de/code_cache/no': f(c)
f('apps/a.b/ce/files/f'); f('apps/a.b/ce/files/gpu/of the app'); l('apps/a.b/root/user/0', '/data/data'); f('apps/a.b/prof/p')
f('apps/c.d/ce/a b\nc'); f('apps/c.d/ce/' + 'n' * 200); f('apps/c.d/ce/' + '/'.join(['deep' * 10] * 8) + '/f'); f('apps/c.d/ce/closed/f', b'closed', 0); l('apps/c.d/ce/out', '/etc/passwd'); f('apps/c.d/ce/empty', b'')
open(os.fsencode(h) + b'/apps/c.d/ce/\xff\xfe', 'wb').close(); os.mkfifo(h + '/apps/c.d/ce/pipe'); q = f('apps/c.d/ce/one', b'1' * 6000); os.link(q, h + '/apps/c.d/ce/two')
for n, at in ('sparse', 5 << 20), ('hole', None):
    s = os.open(h + '/apps/c.d/ce/' + n, os.O_WRONLY | os.O_CREAT, 0o600); at and (os.pwrite(s, b'begin', 0), os.pwrite(s, b'mid' * 3000, at)); os.ftruncate(s, 40 << 20); os.close(s)
os.chdir(h + '/apps/c.d/ce'); socket.socket(socket.AF_UNIX).bind('socket')
f('apps/io.github.jimbambuli.ahl.settings/ce/s'); os.chmod(h + '/apps/c.d/ce/closed', 0)
PY
cat > list.py <<'PY'
# every entry with its kind, mode, time (but of directories, and what a restore writes), link and contents
import hashlib, os, stat, sys
h = os.path.realpath(sys.argv[1]).encode(); first = {}
def show(p):
    q = h + b'/' + p; s = os.lstat(q); m = stat.S_IMODE(s.st_mode); e = b''; d = stat.S_ISDIR(s.st_mode)
    if stat.S_ISSOCK(s.st_mode) or p.endswith(b'/no'): return
    if stat.S_ISLNK(s.st_mode): e = os.readlink(q).replace(h, b'HOME')
    if stat.S_ISREG(s.st_mode): os.chmod(q, 0o600); e = hashlib.md5(open(q, 'rb').read()).hexdigest().encode() + b' sparse' * (s.st_blocks * 512 < s.st_size) + b' ' + first.setdefault(s.st_ino, p); os.chmod(q, m)
    if p.endswith(b'app-config'): e = s = None
    if p not in (b'reg/~~x==/a.b-y==/oat', b'apps/a.b/gpu'): print(p, oct(m), None if d or not s else s.st_mtime_ns, e)
    if d: os.chmod(q, 0o700); [show(p + b'/' + n) for n in sorted(os.listdir(q))]; os.chmod(q, m)
for p in b'broker', b'reg', b'keychain', b'apps', b'storage': show(p)
PY
list() { python3 -I list.py $1 > $1.list; }
list one; mkdir saved

chk "a backup in a directory: a file with the day's name, for the user alone" 'run one make $D/saved yes && F=$(ls saved/*) && [ $F = saved/AHL-$(date +%Y-%m-%d).tar ] && [ $(stat -c %a $F) = 600 ] && [ "$(val one state) $(val one size)" = "done $(stat -c %s $F)" ]'
F=$D/$(ls saved/*); tar --quoting-style=escape -tvf $F > tar.list 2> tar.err
chk "... tar reads it; no cache, no code, no path of this computer, no name of the user" '[ ! -s tar.err ] && ! grep -E "/no$" tar.list && ! grep -F $D tar.list && ! grep -w "$(id -un)" tar.list && grep -q " broker/app -> /AHL-HOME/reg" tar.list && [ "$(tar -xOf $F ahl-backup | sed -n "s/^size //p")" = $(stat -c %s $F) ]'
chk "... and back: all as it was" 'run two restore $F && run two delete earlier-1 && list two && diff one.list two.list && grep -qx "a.b menu off" two/broker/system/app-config && ! grep offered two/broker/system/app-config'
chk "tar unpacks the same" 'mkdir three && tar -xpf $F -C three && cmp three/apps/c.d/ce/sparse one/apps/c.d/ce/sparse && cmp three/apps/c.d/ce/hole one/apps/c.d/ce/hole'
# as broker/backup.sh of 1.0.0-beta.1 called it
printf '%s\n' "format 1" "ahl 1.0.0-beta.1" "arch $(uname -m)" "layout AHL 0.9.9 device world" "date 1" "data yes" "parts broker reg keychain apps storage" "size 1000000" > ahl-backup
unshare -r tar -c -f beta1.tar --format=pax --pax-option=delete=atime,delete=ctime --sparse --owner=0 --group=0 --numeric-owner --anchored --wildcards --exclude='*/no' --transform "s|^$D/one/|/AHL-HOME/|RHs" -C $D ahl-backup -C $D/one broker reg keychain apps storage 2> tar.err
chk "a file of the first Beta: the same comes back" 'run four restore $D/beta1.tar && list four && diff one.list four.list'
chk "a file of a build before the versions by date is not newer" 'mkdir dev && sed "s/^ahl .*/ahl 1.0.0-beta.2-dev+afab7cdb/" ahl-backup > dev/ahl-backup && tar -xf beta1.tar -C dev --exclude=ahl-backup && unshare -r tar -c -f dev.tar --format=pax --sparse -C dev ahl-backup broker reg keychain apps storage && run six restore $D/dev.tar'
chk "over what is there: it is kept beside it" 'run two restore $F && [ "$(val two earlier)" = earlier-1 ] && [ -d two/earlier-1/broker/system ] && list two && diff one.list two.list && [ "$(ls two | grep -c restore)" = 0 ]'
chk "... until it is deleted, closed directories too; nothing else is" 'run two delete earlier-1 && [ ! -e two/earlier-1 ] && ! run two delete broker && ! run two delete earlier-1/../broker && [ -d two/broker ]'
chk "without the data: AHL Settings' alone" 'run one make $D/small.tar no && tar -tf small.tar > small && ! grep -E "^(storage|apps/(a.b|c.d))" small && grep -q "^apps/io.github.jimbambuli.ahl.settings/ce/s" small && run five restore $D/small.tar'

no() { run two restore $D/$1; [ $? = 1 ] && [ "$(val two state) $(val two why)" = "failed $2" ] && grep -q "$3" $D/out && list two && diff one.list two.list && [ ! -e two/restore ] && ! ls -d two/earlier-*; }
about() { sed "$1" ahl-backup > about/ahl-backup; tar --format=pax -cf $2 -C about ahl-backup; }; mkdir about
head -c 300000 $F > half.tar; head -c 1536 $F > headonly.tar; tar -cf foreign.tar tar.list; about 's/^ahl .*/ahl 2099.01.01-0001/' newer.tar; about 's/^arch .*/arch pdp11/' arch.tar; about 's/^format .*/format 2/' format.tar; about 's/^parts .*/parts broker ..\/x/' parts.tar; about 's/^size .*/size 999999999999999/' big.tar; about 's/^ahl /ahl \x1b[31m/' escape.tar; : > empty.tar
for x in "half.tar file damaged" "headonly.tar file damaged" "foreign.tar file no.backup" "empty.tar file no.backup" "none.tar file no.backup" "parts.tar file no.backup" "escape.tar file no.backup" "newer.tar newer update.AHL.first" "arch.tar arch pdp11" "format.tar format does.not.know" "big.tar space not.enough.space"; do
  chk "refused, nothing changed: $x" "no $x"; done
chk "no such directory, no right to write: said" '! run one make $D/none/x.tar yes && [ "$(val one why)" = write ] && mkdir closed && chmod 500 closed && ! run one make $D/closed/x.tar yes && [ "$(val one why)" = write ]'

# cancelled: by Ctrl+C, by the button of the notification
head -c 1500000000 /dev/zero > one/storage/0/big; cp $F kept.tar; cp $F again.tar
part() { local i; for i in $(seq 1000); do [ ! -e $1 ] || return 0; sleep 0.01; done; return 1; }
chk "a cancelled backup leaves the file that was there and no other" 'AHL_HOME=$D/one python3 -I -c "import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execv(sys.argv[1], sys.argv[1:])" $P make $D/again.tar yes & p=$!; part again.tar.part && sleep 0.1; kill -INT $p; wait $p; [ $? = 130 ] && [ "$(val one state)" = cancelled ] && cmp again.tar kept.tar && [ ! -e again.tar.part ]'
printf '#!/bin/sh\n[ $1 != shows ] || { cp "$2" %s/work; exec sleep 9; }\n[ "$2" = backup ] && sleep 0.1; exit 10\n' $D > window; chmod 755 window
chk "... by the notification's button" 'WINDOW=$D/window run one make $D/again.tar yes; [ $? = 130 ] && head -1 work | grep -qx backup && [ ! -e one.outside/work ] && cmp again.tar kept.tar'
run one make $D/large.tar yes > /dev/null
chk "a cancelled restore changes nothing" 'AHL_HOME=$D/two python3 -I -c "import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execv(sys.argv[1], sys.argv[1:])" $P restore $D/large.tar & p=$!; part two/restore/storage/0/big; kill -INT $p; wait $p; [ $? = 130 ] && [ ! -e two/restore ] && list two && diff one.list two.list'
chk "no process of it is left" '! pgrep -f "backup-box.*$D"'

# an interrupted change of places goes on
chk "interrupted while the parts changed places: goes on" 'mkdir -p two/restore/reg two/restore/broker/system two/earlier-9 && mv two/reg two/earlier-9/ && echo $D/two/earlier-9 > two/restore/ready && : > two/restore/reg/mark && run two settle && [ -e two/reg/mark ] && [ -d two/broker/system ] && [ -d two/earlier-9/broker/misc ] && [ ! -e two/restore ]'
chk "interrupted before: nothing is changed" 'mkdir -p two/restore/reg && run two settle && [ -e two/reg/mark ] && [ ! -e two/restore ]'
# AHL Settings names a document of the portal, never a file (in its place links in $DOCUMENTS; to write: w...)
export DOCUMENTS=$D/documents; mkdir $DOCUMENTS; ln -s "$D/a sked.tar" $DOCUMENTS/w1; ln -s "$D/a sked.tar" $DOCUMENTS/r1; ln -s $D/mine.txt $DOCUMENTS/w2; echo mine > mine.txt
asked() { run $1 asked "$(printf "$2")"; }
chk "a request of AHL Settings" 'asked one "backup\nno\nw1\n" && [ -s "a sked.tar" ] && asked five "restore\n\nr1\n" && [ "$(val five data) $(val five earlier)" = "no earlier-2" ]'
for x in "a path:backup\nyes\n$D/mine.txt\n" "a path beside the documents:backup\nyes\n../mine.txt\n" "a document that is only to be read:backup\nyes\nr1\n" "none:backup\nyes\n\n" "more than one:backup\nyes\nw2\nw2\n" "another word:erase\nyes\nw2\n"; do
  cp "a sked.tar" before.tar; chk "a request that names ${x%%:*}: nothing is written" 'asked one "${x#*:}"; [ "$(cat mine.txt)" = mine ] && cmp before.tar "a sked.tar" && [ -z "$(ls -d *.part* 2> /dev/null)" ]'; done
chk "... the user is told" '! asked one "backup\nyes\nr1\n" && [ "$(val one state) $(val one why)" = "failed write" ]'
chk "a file that is no backup is not replaced, nor what is beside it" 'echo part > new.tar.part; ! run one make $D/mine.txt no && [ "$(cat mine.txt)" = mine ] && run one make $D/new.tar no && [ "$(cat new.tar.part)" = part ] && tar -tf new.tar > /dev/null'
exit $FAILED

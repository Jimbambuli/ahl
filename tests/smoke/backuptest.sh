# Smoke test "backup" (sourced by pkg.sh): `ahl backup` and `ahl restore` with an app that has files, permissions and keys of AndroidKeyStore (tests/apps/backuptest): all of it comes back in a
# new data directory at another path and over an existing one, whose data are kept; without the apps' data; a cancelled, a damaged and a foreign file change nothing
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
B=$T/broker P=io.github.jimbambuli.ahl.backup H=io.github.jimbambuli.ahl.hello S=io.github.jimbambuli.ahl.split ONE=$AHL_HOME TWO=$O/run/second
export AHL_AUTOSTART=
look() {   # NAME make|look: the app's lines of this run in NAME.txt
  local l=$AHL_HOME/log/$P.log; $CLI stop > /dev/null 2>&1
  $CLI start $P > $O/$1-start.txt 2>&1; $CLI $P -- -e do $2 >> $O/$1-start.txt 2>&1
  waitlog $l "BACKUP done $2" 60; grep -ao 'BACKUP .*' $l | cut -c8- > $O/$1.txt
}
val() { sed -n "s/^$2 //p" $O/$1.txt | tail -1; }   # RUN NAME
$CLI --install $B/hello.apk > $O/install.txt 2>&1; $CLI install $B/backuptest.apk >> $O/install.txt 2>&1; $CLI install $B/split.apk $B/split_de.apk >> $O/install.txt 2>&1
$CLI shell cmd package grant $P android.permission.CAMERA >> $O/install.txt 2>&1
$CLI shell config put $H size 700x500 >> $O/install.txt 2>&1
look one make
chk "the app has files, a permission and keys of its own ($(grep -c . $O/one.txt) lines)" "[ '$(val one aes)$(val one ec)$(val one unlocked)' = keptkeptkept ] && [ '$(val one camera) $(val one contacts)' = 'true false' ]"

mkdir -p $O/saved; (umask 022; $CLI backup $O/saved > $O/backup.txt 2>&1; echo "rc $?" >> $O/backup.txt); F=$(ls $O/saved/*.tar)
tar -tvf $F > $O/list.txt 2>&1; tar -xOf $F ahl-backup > $O/about.txt
chk "ahl backup ends the apps and writes one file in the directory, for the user alone ($(stat -c '%a %s' $F))" "grep -q 'rc 0' $O/backup.txt && [ \$(stat -c %a $F) = 600 ] && flock -n $AHL_HOME/broker.lock true && [ \$(ls $O/saved | wc -l) = 1 ]"
chk "... which says what it is and how large: $(tr '\n' ' ' < $O/about.txt)" "grep -qx 'format 1' $O/about.txt && [ \$(sed -n 's/^size //p' $O/about.txt) -le \$(stat -c %s $F) ]"
chk "... without caches, compiled code and logs" "! grep -qE '/(cache|code_cache|oat|dropbox|tombstones|package_cache)/.' $O/list.txt && grep -q 'apps/$P/' $O/list.txt && grep -q 'broker/misc/keystore/.*sqlite' $O/list.txt"
chk "... without the user's name and home ($(grep -acF "$HOME" $F) home, $(grep -cw "$(id -un)" $O/list.txt) names in the list)" "! grep -qwF '$(id -un)' $O/list.txt && ! grep -qF '$ONE' $O/list.txt"

# a new data directory at another path
export AHL_HOME=$TWO APPSLOG=$TWO/log APPS=$TWO/apps
$CLI restore $F > $O/restore.txt 2>&1; echo "rc $?" >> $O/restore.txt
look two look
for k in file de external shared aes ec unlocked camera contacts channel android-id; do chk "a new data directory: $k ($(val two $k))" "[ -n '$(val one $k)' ] && [ '$(val two $k)' = '$(val one $k)' ]"; done
chk "... not the cache" "[ '$(val two cache)' = false ]"
$CLI shell cmd package list packages > $O/two-list.txt 2>&1; $CLI shell cmd package path $S > $O/two-path.txt 2>&1; $CLI shell config get $H > $O/two-config.txt 2>&1
chk "... the other apps, with split APKs, and AHL's settings" "grep -q $H $O/two-list.txt && [ \$(grep -c '^package:' $O/two-path.txt) = 2 ] && grep -q 700x500 $O/two-config.txt"
$CLI stop > /dev/null 2>&1
chk "... no link into the old directory" "[ -z \"\$(find $TWO -xdev -type l -lname '$ONE*' -print -quit)\" ] && ! find $TWO -xdev -type l -lname '/AHL-HOME*' | grep -q ."
D=$DATA/applications/io.github.Jimbambuli.AHL

# over what is there: an app that is not in the backup goes, with its menu entry; what was there is kept
$CLI install $B/win.apk > $O/install3.txt 2>&1; C=io.github.jimbambuli.ahl.win
for i in $(seq 100); do [ ! -e $D.$C.desktop ] || break; sleep 0.1; done; had=$(ls $D.$C.desktop 2> /dev/null)
$CLI uninstall $P >> $O/install3.txt 2>&1
$CLI restore $F > $O/restore3.txt 2>&1; echo "rc $?" >> $O/restore3.txt; E=$(sed -n 's/^earlier //p' $TWO/backup)
chk "over an existing one: what was there is kept in $E, with its app" "grep -q 'rc 0' $O/restore3.txt && [ -n '$had' ] && [ ! -e $D.$C.desktop ] && grep -q '^$C ' $TWO/$E/broker/system/packages.list"
look three look; $CLI shell cmd package list packages > $O/three-list.txt 2>&1
chk "... the app is back with its keys, the other is gone" "[ '$(val three aes)$(val three ec)$(val three file)' = \"keptkept$(val one file)\" ] && ! grep -q $C $O/three-list.txt"

# what changes nothing: cancelled, damaged, foreign, of a newer AHL
$CLI stop > /dev/null 2>&1; N=$(ls -d $TWO/earlier-* | wc -l) Z=$(stat -c %s $F)
head -c $((Z / 2)) $F > $O/half.tar; tar --sort=name -cf $O/foreign.tar -C $O about.txt
sed 's/^ahl .*/ahl 99.0.0/' $O/about.txt > $O/run/ahl-backup; tar -cf $O/newer.tar -C $O/run ahl-backup
for x in half foreign newer; do $CLI restore $O/$x.tar > $O/bad-$x.txt 2>&1; echo "rc $?" >> $O/bad-$x.txt; done
chk "a damaged, a foreign and a newer file are refused ($(cat $O/bad-*.txt | grep ahl: | cut -c6-90 | tr '\n' ';'))" \
  "[ \$(cat $O/bad-*.txt | grep -c 'rc 1') = 3 ] && grep -q damaged $O/bad-half.txt && grep -q 'no backup' $O/bad-foreign.txt && grep -q 'update AHL first' $O/bad-newer.txt"
chk "... nothing was changed, nothing is left" "[ \$(ls -d $TWO/earlier-* | wc -l) = $N ] && [ ! -e $TWO/restore ] && [ -d $TWO/apps/$P ]"
# cancelled: Ctrl+C goes to the command alone (a slow tar, else it is done too soon)
mkdir -p $O/bin; printf '#!/bin/bash\n[[ " $* " != *" -f - "* ]] || sleep 3\nexec /usr/bin/tar "$@"\n' > $O/bin/tar; chmod 755 $O/bin/tar
cp $F $O/kept.tar; cp $F $O/saved/again.tar
# (a background command of a shell without job control ignores SIGINT, which a script cannot undo)
python3 -I - $O "$CLI" $O/saved/again.tar <<'PY' > $O/cancel.txt 2>&1
import os, signal, subprocess, sys, time
o, cli, f = sys.argv[1:]
p = subprocess.Popen([cli, 'backup', f], env=dict(os.environ, PATH=o + '/bin:' + os.environ['PATH']), start_new_session=True,
                     preexec_fn=lambda: signal.signal(signal.SIGINT, signal.SIG_DFL))
for i in range(600):
    if os.path.exists(f + '.part'): break
    time.sleep(0.05)
time.sleep(1); os.kill(p.pid, signal.SIGINT); print('rc', p.wait())
PY
chk "a cancelled backup leaves the file that was there and no other ($(tr '\n' ' ' < $O/cancel.txt))" "grep -q 'rc 130' $O/cancel.txt && cmp $O/saved/again.tar $F && [ ! -e $O/saved/again.tar.part ]"

# an interrupted change of places goes on at the next command
mkdir -p $TWO/restore/reg $TWO/earlier-9; echo x > $TWO/restore/reg/mark; mv $TWO/reg $TWO/earlier-9/reg; echo $TWO/earlier-9 > $TWO/restore/ready; mkdir -p $TWO/restore/broker; cp -a $TWO/broker/. $TWO/restore/broker/
$CLI --version > /dev/null 2>&1
chk "an interrupted restore goes on at the next command" "[ -e $TWO/reg/mark ] && [ -d $TWO/broker/system ] && [ -d $TWO/earlier-9/reg ] && [ -d $TWO/earlier-9/broker/system ] && [ ! -e $TWO/restore ]"

# without the apps' data
export AHL_HOME=$ONE APPSLOG=$ONE/log APPS=$ONE/apps
$CLI backup --without-data $O/small.tar > $O/small.txt 2>&1; tar -tf $O/small.tar > $O/small-list.txt
export AHL_HOME=$O/run/third APPSLOG=$O/run/third/log APPS=$O/run/third/apps
$CLI restore $O/small.tar >> $O/small.txt 2>&1; look small look; $CLI shell config get $H > $O/small-config.txt 2>&1
chk "without the apps' data: the apps, permissions and settings, no file of theirs" "! grep -qE '^(apps/$P|storage)/' $O/small-list.txt && [ '$(val small de)' != kept ] && [ '$(val small camera) $(val small android-id)' = 'true $(val one android-id)' ] && grep -q 700x500 $O/small-config.txt"

# where the desktop's keyring keeps the key of Android's screen lock (ahl.DesktopKey): the same keyring opens what is restored, another computer's asks for the recovery code
$CLI stop > /dev/null 2>&1; mkfifo $O/desk.ctl; python3 -I $B/deskfake.py kde $O/run/desk < $O/desk.ctl > $O/deskfake.log 2>&1 & DF=$!
exec 8> $O/desk.ctl; for i in $(seq 100); do grep -q '^session ' $O/deskfake.log && break; sleep 0.1; done
export DBUS_SESSION_BUS_ADDRESS=$(sed -n 's/^session //p' $O/deskfake.log)
key() { for i in $(seq 60); do $CLI shell config desktopkey - > $O/$1.txt 2>&1; grep -qx "state=$2" $O/$1.txt && return; sleep 0.5; done; }   # NAME STATE
echo "secret this computer's keyring" >&8; export AHL_HOME=$O/run/key APPSLOG=$O/run/key/log
$CLI boot > /dev/null 2>&1; key key-one desktop; $CLI backup $O/key.tar > $O/key.txt 2>&1
export AHL_HOME=$O/run/key2 APPSLOG=$O/run/key2/log
$CLI restore $O/key.tar >> $O/key.txt 2>&1; $CLI boot > /dev/null 2>&1; key key-same desktop
chk "a screen lock whose key is the keyring's: the backup says that another computer needs the code, this one does not" "grep -qx state=desktop $O/key-one.txt && grep -q 'recovery code' $O/key.txt && grep -qx state=desktop $O/key-same.txt"
$CLI stop > /dev/null 2>&1; echo "secret another computer's keyring" >&8
$CLI restore $O/key.tar >> $O/key.txt 2>&1; $CLI boot > /dev/null 2>&1; key key-other recover
chk "... another computer's keyring: the recovery code is asked for ($(tr '\n' ' ' < $O/key-other.txt))" "grep -qx state=recover $O/key-other.txt"
$CLI stop > /dev/null 2>&1; exec 8>&-; kill $DF
cat $O/summary.txt; [ $ok = 0 ]

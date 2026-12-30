# Smoke test "restore" (sourced by pkg.sh): a backup file that somebody changed (badbackup.py). What AHL does not write itself is left out, and with a link of AHL's own places that leads elsewhere no app starts
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
B=$T/broker P=io.github.jimbambuli.ahl.backup ONE=$AHL_HOME TWO=$O/run/second A=$O/run/music/outside
export XDG_MUSIC_DIR=${A%/*}; mkdir -p $A $O/saved   # (the world sees it, as the desktop's)
do_app() { $CLI start $P > $O/$1-start.txt 2>&1; $CLI $P -- -e do $2 >> $O/$1-start.txt 2>&1; waitlog $AHL_HOME/log/$P.log "BACKUP done $2" ${3:-60}; }
$CLI install $B/backuptest.apk > $O/install.txt 2>&1; do_app one make
S=$(grep -a 'BACKUP suid ' $APPSLOG/$P.log | tail -1 | sed 's/.*BACKUP suid //')
chk "an app makes no set-user-id file ($S)" "[ '$S' = 'open=e1 chmod=e1 fchmod=e1 plain=2755' ]"
$CLI backup $O/saved/good.tar > $O/backup.txt 2>&1
tar -tvf $O/saved/good.tar > $O/list.txt 2>&1
python3 -I $B/badbackup.py $O/saved/good.tar $O/saved/bad.tar $P $A > $O/bad.txt 2>&1
chmod 755 $ONE; (umask 022; $CLI list > /dev/null 2>&1); $CLI stop > /dev/null 2>&1; chk "the data directory is the user's alone ($(stat -c %a $ONE))" "[ \$(stat -c %a $ONE) = 700 ]"

export AHL_HOME=$TWO APPSLOG=$TWO/log APPS=$TWO/apps
$CLI restore $O/saved/bad.tar > $O/restore.txt 2>&1; echo "rc $?" >> $O/restore.txt
( cd $TWO; find broker reg keychain storage apps/*/{ce,de,root} -maxdepth 0 -type l; find broker reg keychain storage -name evil; ls -d apps/$P/root/system ) > $O/links.txt 2> /dev/null
chk "links at AHL's own places are left out ($(paste -sd ' ' $O/links.txt))" "grep -q 'rc 0' $O/restore.txt && [ ! -s $O/links.txt ]"
chk "... and it says so" "grep -q 'left out' $O/restore.txt"
chk "no set-user-id program ($(stat -c %a $TWO/apps/$P/prof/tool))" "[ \$(stat -c %a $TWO/apps/$P/prof/tool) = 755 ]"
chk "no file of AHL's under a second name in an app's directory" "[ ! -e $TWO/apps/$P/prof/key ] || [ \$(stat -c %h $TWO/apps/$P/prof/key) = 1 ]"
( cd $TWO; ls -d reg/hello/oat broker/dalvik-cache/x86_64/boot.art broker/misc/apexdata/com.android.art/dalvik-cache/x86_64 ) > $O/code.txt 2> /dev/null
chk "no compiled code ($(paste -sd ' ' $O/code.txt))" "[ ! -s $O/code.txt ]"
do_app two make; $CLI stop > /dev/null 2>&1; ls -A $A > $O/outside.txt
chk "the app starts, with directories of its own" "[ -d $TWO/apps/$P/ce/files ] && [ ! -L $TWO/apps/$P/ce ]"
chk "... and nothing of it is outside ($(paste -sd ' ' $O/outside.txt))" "[ ! -s $O/outside.txt ]"

# such links by another way than a restore: the sandbox refuses them
for x in "ce $A" "de ../../broker/misc/keystore" "root ../../broker"; do set -- $x; rm -f $APPSLOG/$P.log; mv $APPS/$P/$1 $APPS/$P.$1; ln -s $2 $APPS/$P/$1
  do_app link-$1 make 12 > /dev/null; $CLI stop > /dev/null 2>&1; cp $APPSLOG/$P.log $O/link-$1.log 2> /dev/null
  chk "the app's $1 is a link to $2: it does not start" "! grep -aq 'BACKUP done' $O/link-$1.log && grep -aq 'leads to' $O/link-$1.log && [ -z \"\$(ls -A $A)\" ]"
  rm $APPS/$P/$1; mv $APPS/$P.$1 $APPS/$P/$1; done
do_app again look; chk "... without it, it does" "grep -aq 'BACKUP file kept' $APPSLOG/$P.log"
# data from before 1.0 Beta 1: the system's packages in the directory of their sandbox, linked from apps/ and into its root/
$CLI stop > /dev/null 2>&1; n=0; G=$APPS/sys; mkdir -p $G/pkg
for d in $APPS/*/; do p=$(basename $d); case $p in $P|sys|uid-*) continue;; esac; [ -d $d/de ] && [ ! -L $d/de ] || continue
  echo "$p" > $d/de/before; mv $d $G/pkg/$p; ln -s sys/pkg/$p $APPS/$p; n=$((n + 1))
  for k in ce:data de:user_de/0 prof:misc/profiles/cur/0; do t=$G/root/${k#*:}; mkdir -p $t; chmod 700 $t; [ ! -d $t/$p ] || rmdir $t/$p
    mv $G/pkg/$p/${k%%:*} $t/$p; ln -s ../../root/${k#*:}/$p $G/pkg/$p/${k%%:*}; done; done
rm -f $APPSLOG/$P.log; do_app before look > /dev/null
( cd $APPS; for p in *; do [ "$(cat $p/de/before 2> /dev/null)" = $p ] && [ ! -L $p ] && [ ! -L $p/ce ] && [ ! -L $p/de ] && [ ! -L $p/prof ] && echo $p; done ) > $O/own.txt
chk "data from before 1.0 Beta 1: the $n system packages have their directories with what was in them, the app starts" "[ $n -gt 10 ] && [ \$(wc -l < $O/own.txt) = $n ] && [ ! -e $G/pkg ] && grep -aq 'BACKUP file kept' $APPSLOG/$P.log"
# nor does the package manager's removal follow one
$CLI stop > /dev/null 2>&1; echo mine > $A/mine; rm -r $APPS/$P/ce; ln -s $A $APPS/$P/ce; $CLI uninstall $P > $O/uninstall.txt 2>&1; $CLI stop > /dev/null 2>&1
chk "the app's removal leaves alone what such a link leads to" "[ \"\$(cat $A/mine)\" = mine ]"
cat $O/summary.txt; [ $ok = 0 ]

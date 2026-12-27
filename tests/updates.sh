#!/bin/bash
# updates.sh TOOL RUNTIME ZSYNCMAKE: AHL's updates (broker/update.sh) with the real appimageupdatetool (TOOL: the AppImage's ahl/update), on made-up AppImages (RUNTIME: the
# AppImage runtime, with 20 MB behind it), test keys and a web server, in a network of its own. ZSYNCMAKE: the program. Needs gpg, python3, unshare. Nothing leaves the machine
[ -n "$UPDATES_NET" ] || exec env UPDATES_NET=1 unshare -rnm bash "$0" "$(readlink -f "$1")" "$(readlink -f "$2")" "$(readlink -f "$3")"
R=$(cd "$(dirname "$0")/.." && pwd -P); TOOL=$1 RT=$2 ZM=$3 FAILED=0
D=$(mktemp -d /tmp/ahl-up.XXXX); export HOME=$D/home XDG_RUNTIME_DIR=$D/xr; mkdir -m 700 $HOME $XDG_RUNTIME_DIR; WEB= LOOP=
finish() { kill $LOOP $WEB 2> /dev/null; wait 2> /dev/null; for k in a b; do gpgconf --homedir $D/$k --kill all; done; umount $D/full 2> /dev/null; rm -rf --one-file-system $D; }
trap finish EXIT; ip link set lo up
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; FAILED=1; sed 's/^/     /' $W/updates; tail -5 $D/log | cut -c1-300; }
is() { local n=$1; shift; if "$@"; then ok "$n"; else bad "$n"; fi; }
for k in a b; do mkdir -m 700 $D/$k; gpg --homedir $D/$k --batch -q --passphrase '' --quick-generate-key $k rsa4096 sign never 2> /dev/null; done
fpr() { gpg --homedir $D/$1 --batch --with-colons --list-keys 2> /dev/null | awk -F: '$1 == "fpr" {print $10; exit}'; }
off() { echo $((16#$(readelf -SW $RT | sed -n "s/.*\\$1 *PROGBITS *[0-9a-f]* \\([0-9a-f]*\\) .*/\\1/p"))); }
head -c 20000000 /dev/urandom > $D/p1; { head -c 9000000 $D/p1; head -c 700000 /dev/urandom; tail -c +9000001 $D/p1; } > $D/p2
make() {   # FILE CONTENT [KEY]
  cat $RT $2 > $1; printf %s "zsync|http://127.0.0.1:8099/ahl.AppImage.zsync" | dd of=$1 bs=1 seek=$(off .upd_info) conv=notrunc status=none
  [ -z "$3" ] || bash $R/appimage/sign.sh $1 $D/$3 $(fpr $3) || exit 1; chmod 755 $1
}
mkdir $D/s $D/made; for x in "1a p1 a" "2a p2 a" "2b p2 b" "2none p2"; do set -- $x; make $D/made/$1 $D/$2 $3; done
offer() { cp $D/made/$1 $D/s/ahl.AppImage; [ -z "$2" ] || (cd $D/s; eval "$2"); (cd $D/s; $ZM -u http://127.0.0.1:8099/ahl.AppImage -o ahl.AppImage.zsync ahl.AppImage 2> /dev/null); }
web() { [ -z "$WEB" ] || { kill $WEB; wait $WEB; } 2> /dev/null; WEB=; : > $D/web; [ "$1" = off ] || { python3 -I $R/tests/smoke/updates-server.py $D/s $D/web "$@" & WEB=$!; for i in $(seq 50); do : 2> /dev/null < /dev/tcp/127.0.0.1/8099 && break; sleep 0.1; done; }; }
# as broker/ahl has them
W=$D/w AHL_RUN=$D/w/run AHL_SYS=$D/w/broker T=$D/t STARTER=set.tings CLI=$D/w.AppImage; mkdir -p $AHL_RUN $AHL_SYS/system $T/data $D/app
mkdir $T/update; ln -s $TOOL/bin $TOOL/lib $T/update/; echo key > $T/update/key; ln -s $D/app/ahl.AppImage $CLI
. $R/broker/update.sh
serve() { [ -z "$LOOP" ] || { kill $LOOP; wait $LOOP; } 2> /dev/null; ( updates_serve ) >> $D/log 2>&1 & LOOP=$!; for i in $(seq 30); do [ -p $UPDATE_FIFO ] && break; sleep 0.1; done; }
fresh() { [ -z "$LOOP" ] || { kill $LOOP; wait $LOOP; } 2> /dev/null; rm -rf $D/app; mkdir $D/app; cp $D/made/${1:-1a} $D/app/ahl.AppImage; rm -f $UPDATES; : > $D/web; serve; }
ask() { echo $1 > $UPDATE_FIFO; }
state() { sed -n "s/^$1 //p" $UPDATES 2> /dev/null; }
until_state() { local i; for i in $(seq ${2:-200}); do [[ $(state state) == @($1) ]] && return 0; sleep 0.1; done; return 1; }
same() { cmp -s $D/app/${2:-ahl.AppImage} $D/made/$1; }
alone() { [ "$(ls -A $D/app | tr '\n' ' ')" = "${1:-ahl.AppImage }" ]; }
sent() { awk '$1 == "GET" && $2 == "ahl.AppImage" {n += $5} END {print n + 0}' $D/web; }
loading() { local i; for i in $(seq 100); do [ -n "$(state loaded)" ] && [ "$(state loaded)" -gt 0 ] && return 0; sleep 0.1; done; return 1; }
load() { ask load; sleep 0.3; until_state "ready|failed|current|found" ${1:-300}; }
refused() { is "$1: refused" eval '[ "$(state state) $(state why)" = "failed signature" ]'; is "... AHL's file is as it was, nothing beside it" eval 'same 1a && alone'; }

web 600000; offer 2a; fresh
is "nothing is asked without a choice" eval 'sleep 0.5; [ ! -s $D/web ]'
ask check; is "a look finds the update" until_state found; is "... and its time is kept" eval '[ $(($(date +%s) - $(state checked))) -lt 20 ]'
exec 8< $D/app/ahl.AppImage; load
is "loaded: the new file is in place" eval '[ "$(state state)" = ready ] && same 2a && [ -x $D/app/ahl.AppImage ]'
is "... the old one beside it" eval 'same 1a ahl-old.AppImage && alone "ahl-old.AppImage ahl.AppImage "'
is "... what held the old file still reads it" cmp -s /dev/fd/8 $D/made/1a; exec 8<&-
is "... only the differences: $(sent) of $(stat -c %s $D/made/2a) bytes, shown $(state size)" eval '[ $(sent) -lt 800000 ] && [ $(state size) -lt 900000 ]'
ask check; sleep 1; is "it waits for AHL's next start" eval '[ "$(state state)" = ready ]'
serve; is "... after which it is no news" eval '[ "$(state state)" = idle ]'; ask check; is "... and the newest" until_state current
rm $CLI; ln -s $D/app/ahl-old.AppImage $CLI; serve; ask check; is "back to the old one, which finds the update again" until_state found; rm $CLI; ln -s $D/app/ahl.AppImage $CLI
offer 2none; fresh; load; refused "no signature"
offer 2b; fresh; load; refused "signed with another key"
offer 2a 'printf x | dd of=ahl.AppImage bs=1 seek=5000000 conv=notrunc status=none'; fresh; load; refused "changed after the signing"
offer 2none "dd if=$D/made/1a of=ahl.AppImage bs=1 skip=$(off .sha256_sig) seek=$(off .sha256_sig) count=9216 conv=notrunc status=none"; fresh; load; refused "with the old file's signature"
offer 2b "dd if=$D/made/1a of=ahl.AppImage bs=1 skip=$(off .sig_key) seek=$(off .sig_key) count=8192 conv=notrunc status=none"; fresh; load; refused "another key's signature beside our key"
# two signatures in one: the tool does not come to an end with them
gpg --homedir $D/a --batch -q --passphrase '' --quick-generate-key c ed25519 sign never 2> /dev/null; C=$(gpg --homedir $D/a --batch --with-colons --list-keys c 2> /dev/null | awk -F: '$1 == "fpr" {print $10; exit}')
cp $D/made/2none $D/made/2two; sha256sum $D/made/2two | cut -c1-64 | tr -d '\n' > $D/dg
for i in 1 2; do gpg --homedir $D/a --batch --yes --detach-sign -u $C -o $D/sg$i $D/dg 2> /dev/null; done
cat $D/sg1 $D/sg2 | gpg --homedir $D/a --enarmor 2> /dev/null | sed 's/ARMORED FILE/SIGNATURE/; /^Comment/d' | dd of=$D/made/2two bs=1 seek=$(off .sha256_sig) conv=notrunc status=none
gpg --homedir $D/a --batch --armor --export $C 2> /dev/null | dd of=$D/made/2two bs=1 seek=$(off .sig_key) conv=notrunc status=none
offer 2two; UPDATE_STILL=4; fresh; load; refused "two signatures, ended after no progress"; UPDATE_STILL=300
offer 2a; fresh; mv $T/update/key $T/k; serve; is "an AppImage without update/key has no updates" [ ! -e $UPDATE_FIFO ]; mv $T/k $T/update/key
web off; fresh; ask check; is "no network: said" eval 'until_state failed && [ "$(state why)" = net ] && [ -z "$(state checked)" ]'
echo "$STARTER updates weekly" > $AHL_SYS/system/app-config
fresh; sleep 1; is "... a look nobody asked for says nothing" eval '[ "$(state state)" = idle ] && [ -z "$(state checked)" ]'
web; ask due; is "... and is made up for" until_state found
due() { sed -i "s/^checked .*/checked $(($(date +%s) - $1))/" $UPDATES; : > $D/web; ask due; sleep 0.7; [ -s $D/web ]; }
is "weekly: not after 6 days" eval '! due 518400'; is "... after 7" due 604801; is "... with the clock set back" due -1000
echo "$STARTER updates daily" > $AHL_SYS/system/app-config; is "daily: after a day" due 86401; is "... not after 23 hours" eval '! due 82800'
echo "$STARTER updates monthly" > $AHL_SYS/system/app-config; is "monthly: not after 29 days" eval '! due 2505600'; is "... after 30" due 2592001; rm $AHL_SYS/system/app-config; is "never: not at all" eval '! due 9000000'
web 150000; fresh; ask load; loading; web off; until_state failed 300; is "the connection breaks while it loads: AHL's file stays" eval '[ "$(state state) $(state why)" = "failed net" ] && same 1a'
web; load; is "... the next try completes it" eval '[ "$(state state)" = ready ] && same 2a && alone "ahl-old.AppImage ahl.AppImage "'
web 150000; fresh; ask load; loading; is "it shows how far it is: $(state loaded) of $(state size)" eval '[ "$(state state)" = loading ] && [ $(state loaded) -gt 0 ]'
ask cancel; is "cancelled" eval 'until_state found 30 && same 1a && alone && ! pgrep -f "$D/app" > /dev/null'
ask load; loading; kill $LOOP; wait $LOOP 2> /dev/null; LOOP=; is "AHL ends while it loads: the tool too, the file stays" eval '[ ! -e $UPDATE_FIFO ] && same 1a && ! pgrep -f "$D/app" > /dev/null'
serve; is "... and nothing is going on after the next start" eval '[ "$(state state)" = idle ]'; web; load; is "... which completes it" eval '[ "$(state state)" = ready ] && same 2a'
fresh; mount --bind $D/app $D/app; mount -o remount,ro,bind $D/app; load; is "no right to write there: said" eval '[ "$(state state) $(state why)" = "failed write" ]'; umount $D/app
mkdir $D/full; mount -t tmpfs -o size=30m none $D/full; cp $D/made/1a $D/full/ahl.AppImage; rm $CLI; ln -s $D/full/ahl.AppImage $CLI; serve; load
is "no room: said" eval '[ "$(state state) $(state why)" = "failed space" ] && cmp -s $D/full/ahl.AppImage $D/made/1a'; rm $CLI; ln -s $D/app/ahl.AppImage $CLI
mkdir $D/nogpg; for p in /usr/bin/*; do ln -s $p $D/nogpg/ 2> /dev/null; done; rm -f $D/nogpg/gpg; P=$PATH; PATH=$D/nogpg; fresh; load; PATH=$P; is "without GnuPG: said" eval '[ "$(state state) $(state why)" = "failed gnupg" ] && same 1a'
exit $FAILED

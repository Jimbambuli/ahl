#!/bin/bash
# updates.sh TOOL RUNTIME ZSYNCMAKE: AHL's updates (rust/update; its service alone: cargo build -p update --example updates, or AHL_UPDATES) with the real appimageupdatetool (TOOL: the AppImage's ahl/update/appimageupdatetool), on made-up AppImages (RUNTIME: the
# AppImage runtime, with a version and 20 MB behind it), test keys and a web server, in a network of its own. ZSYNCMAKE: the program. Needs gpg, python3, unshare, openssl, mksquashfs. Nothing leaves the machine
[ -n "$UPDATES_NET" ] || exec env UPDATES_NET=1 unshare -rnm bash "$0" "$(readlink -f "$1")" "$(readlink -f "$2")" "$(readlink -f "$3")"
R=$(cd "$(dirname "$0")/.." && pwd -P); TOOL=$1 RT=$2 ZM=$3 FAILED=0
D=$(mktemp -d /tmp/ahl-up.XXXX); export HOME=$D/home XDG_RUNTIME_DIR=$D/xr; mkdir -m 700 $HOME $XDG_RUNTIME_DIR; WEB= LOOP=
finish() { kill $LOOP $WEB 2> /dev/null; wait 2> /dev/null; for k in a b c d; do gpgconf --homedir $D/$k --kill all; done; umount $D/full 2> /dev/null; rm -rf --one-file-system $D; }
trap finish EXIT; ip link set lo up
ok() { echo "ok   $1"; }; bad() { echo "FAIL $1"; FAILED=1; sed 's/^/     /' $W.outside/updates; tail -5 $D/log | cut -c1-300; }
is() { local n=$1; shift; if "$@"; then ok "$n"; else bad "$n"; fi; }
for k in a:rsa4096 b:rsa4096 c:ed25519 d:ed25519; do mkdir -m 700 $D/${k%:*}; gpg --homedir $D/${k%:*} --batch -q --passphrase '' --quick-generate-key ${k%:*} ${k#*:} sign never 2> /dev/null; done
fpr() { gpg --homedir $D/$1 --batch --with-colons --list-keys 2> /dev/null | awk -F: '$1 == "fpr" {print $10; exit}'; }
off() { echo $((16#$(readelf -SW $RT | sed -n "s/.*\\$1 *PROGBITS *[0-9a-f]* \\([0-9a-f]*\\) .*/\\1/p"))); }
head -c 20000000 /dev/urandom > $D/p1; { head -c 9000000 $D/p1; head -c 700000 /dev/urandom; tail -c +9000001 $D/p1; } > $D/p2
image() { local t=$D/t-$1; mkdir -p $t/ahl/data; echo $2 > $t/ahl/data/version; cp $D/$3 $t/p; mksquashfs $t $D/$1 -comp zstd -Xcompression-level 1 -root-owned -noappend -no-progress -quiet > /dev/null || exit 1; rm -r $t; }
image i0 1.0.0-beta.1 p2; image i1 2026.12.30-0009 p1; image i2 2026.12.30-0010 p2; image i3 2026.12.30-0009 p2
HTTP=http://127.0.0.1:8099
make() {   # FILE CONTENT [KEY]
  cat $RT $2 > $1; printf %s "zsync|$HTTP/ahl.AppImage.zsync" | dd of=$1 bs=1 seek=$(off .upd_info) conv=notrunc status=none
  [ -z "$3" ] || bash $R/appimage/sign.sh $1 $D/$3 $(fpr $3) || exit 1; chmod 755 $1
}
mkdir $D/s $D/made; for x in "0a i0 a" "1a i1 a" "2a i2 a" "2b i2 b" "2none i2" "3a i3 a" "1c i1 c"; do set -- $x; make $D/made/$1 $D/$2 $3; done
offer() { cp $D/made/$1 $D/s/ahl.AppImage; [ -z "$2" ] || (cd $D/s; eval "$2"); (cd $D/s; $ZM -u ${FILES:-$HTTP}/ahl.AppImage -o ahl.AppImage.zsync ahl.AppImage 2> /dev/null); }
web() { [ -z "$WEB" ] || { kill $WEB; wait $WEB; } 2> /dev/null; WEB=; : > $D/web; [ "$1" = off ] || { python3 -I $R/tests/smoke/updates-server.py $D/s $D/web "$@" & WEB=$!; for i in $(seq 50); do : 2> /dev/null < /dev/tcp/127.0.0.1/8099 && break; sleep 0.1; done; }; }
# as ahl has them
W=$D/w AHL_RUN=$D/w/run AHL_SYS=$D/w/broker T=$D/t STARTER=set.tings CLI=$D/w.AppImage; mkdir -p $W.outside $AHL_RUN $AHL_SYS/system $T/data $D/app
mkdir $T/update; ln -s $TOOL $T/update/; echo key > $T/update/key; ln -s $D/app/ahl.AppImage $CLI
UPDATES=$W.outside/updates UPDATE_FIFO=$W.outside/update.fifo UPDATE_STILL=300 PROGRAM=${AHL_UPDATES:-${CARGO_TARGET_DIR:-$R/rust/target}/debug/examples/updates}
[ -x $PROGRAM ] || { echo "$PROGRAM is not built"; exit 1; }
update_older() { $PROGRAM older $1 $2; }
serve() { [ -z "$LOOP" ] || { kill $LOOP; wait $LOOP; } 2> /dev/null; AHL_HOME=$W AHL_TREE=$T AHL_LINK=$CLI $PROGRAM $UPDATE_STILL >> $D/log 2>&1 & LOOP=$!; for i in $(seq 30); do [ -p $UPDATE_FIFO ] && break; sleep 0.1; done; }
fresh() { [ -z "$LOOP" ] || { kill $LOOP; wait $LOOP; } 2> /dev/null; rm -rf $D/app; mkdir $D/app; cp $D/made/${1:-1a} $D/app/ahl.AppImage; rm -f $UPDATES; : > $D/web; serve; }
ask() { echo $1 > $UPDATE_FIFO; }
state() { sed -n "s/^$1 //p" $UPDATES 2> /dev/null; }
until_state() { local i; for i in $(seq ${2:-200}); do [[ $(state state) == @($1) ]] && return 0; sleep 0.1; done; return 1; }
same() { cmp -s $D/app/${2:-ahl.AppImage} $D/made/$1; }
alone() { [ "$(LC_ALL=C ls -A $D/app | tr '\n' ' ')" = "${1:-ahl.AppImage }" ]; }
sent() { awk '$1 == "GET" && $2 == "ahl.AppImage" {n += $5} END {print n + 0}' $D/web; }
loading() { local i; for i in $(seq 100); do [ -n "$(state loaded)" ] && [ "$(state loaded)" -gt 0 ] && return 0; sleep 0.1; done; return 1; }
load() { ask load; sleep 0.3; until_state "ready|failed|current|found" ${1:-300}; }
refused() { is "$1: refused" eval '[ "$(state state) $(state why)" = "failed signature" ]'; is "... AHL's file is as it was, nothing beside it" eval "same ${2:-1a} && alone"; }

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
# a .zsync that names a compressed version of the file: the tool cannot unpack one (appimage/zsync2-without-compressed-downloads.diff)
offer 2a; LC_ALL=C sed -i "0,/^URL:/s//Z-URL: ahl.gz\nURL:/" $D/s/ahl.AppImage.zsync; fresh; load
is "a compressed version of the file: refused" eval '[ "$(state state)" = failed ] && grep -q "unrecognised tag Z-URL" $D/log'; is "... AHL's file is as it was" same 1a
# more than one signature: ours has to be among them, and none may be wrong (short keys: the section has 1 kB)
sig() { gpg --homedir $D/$1 --batch --yes --detach-sign -o $D/sg-$1$3 $2 2> /dev/null; }
cp $D/made/2none $D/unsigned; sha256sum $D/unsigned | cut -c1-64 | tr -d '\n' > $D/dg; echo other > $D/dx; for k in c d; do sig $k $D/dg; sig $k $D/dx x; done
two() {   # NAME KEY SIGNATURE...
  local n=$1 k=$2; shift 2; cp $D/unsigned $D/made/$n; chmod 755 $D/made/$n
  (cd $D; cat "$@") | gpg --homedir $D/a --enarmor 2> /dev/null | sed 's/ARMORED FILE/SIGNATURE/; /^Comment/d' | dd of=$D/made/$n bs=1 seek=$(off .sha256_sig) conv=notrunc status=none
  gpg --homedir $D/$k --batch --armor --export 2> /dev/null | dd of=$D/made/$n bs=1 seek=$(off .sig_key) conv=notrunc status=none
}
two cc c sg-c sg-c; two dd d sg-d sg-d; two cd c sg-c sg-d; two dcx d sg-d sg-cx; two ccx c sg-c sg-cx
offer cc; fresh 1c; load; is "our signature twice: taken" eval '[ "$(state state)" = ready ] && same cc'
offer cd; fresh 1c; load; is "ours and one of an unknown key: taken" eval '[ "$(state state)" = ready ] && same cd'
offer dd; fresh 1c; load; refused "two of another key" 1c
offer dcx; fresh 1c; load; refused "another key's and ours of another file" 1c
offer ccx; fresh 1c; load; refused "ours and ours of another file" 1c
# versions
for x in "1.0.0-beta.1 1.0.0-beta.2-dev+afab7cdb" "1.0.0-beta.1 2026.12.30-0001" "1.0.0-beta.2-dev+afab7cdb 2026.12.30-0001-dev+0a" "2026.12.30-0001-dev+0a 2026.12.30-0001" "2026.12.30-0001 2026.12.30-0002" "2026.12.30-0002 2026.12.30-0010" \
  "2026.12.30-0010 2026.12.31-0001" "2026.12.31-0001 2027.01.02-0001"; do
  set -- $x; is "$1 is older than $2" eval "update_older $1 $2 && ! update_older $2 $1 && ! update_older $1 $1"; done
is "builds of one version are equal" eval '! update_older 2026.12.30-0001-dev+0a 2026.12.30-0001-dev+ff && ! update_older 2026.12.30-0001-dev+ff 2026.12.30-0001-dev+0a'
offer 0a; fresh; load; is "an older AHL with our signature: refused" eval '[ "$(state state) $(state why)" = "failed older" ]'; is "... AHL's file is as it was, nothing beside it" eval 'same 1a && alone'
offer 3a; fresh; load; is "another build of the same version: taken" eval '[ "$(state state)" = ready ] && same 3a'
offer 2a; fresh; mv $T/update/key $T/k; serve; is "an AppImage without update/key has no updates" [ ! -e $UPDATE_FIFO ]; mv $T/k $T/update/key
web 1; UPDATE_STILL=4; fresh; load; is "a server that says nothing more: ended" eval '[ "$(state state) $(state why)" = "failed net" ] && same 1a'; UPDATE_STILL=300
# https with the desktop's certificates, here one of our own in their place: a look is refused already
CA=$(ls /etc/ssl/certs/ca-certificates.crt /etc/pki/tls/certs/ca-bundle.crt /etc/ssl/ca-bundle.pem 2> /dev/null | head -1)
self() { openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 30 -subj "/CN=$2" ${3:+-addext $3} -keyout $D/$1.key -out $D/$1.crt 2> /dev/null; cat $D/$1.crt $D/$1.key > $D/$1.pem; }
cert() {   # NAME CA HOST [FROM TO]
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -subj "/CN=$3" -keyout $D/$1.key -out $D/$1.csr 2> /dev/null; echo "subjectAltName=DNS:$3" > $D/$1.ext
  openssl x509 -req -in $D/$1.csr -CA $D/$2.crt -CAkey $D/$2.key -extfile $D/$1.ext -out $D/$1.crt ${4:+-not_before $4 -not_after $5} 2> /dev/null; cat $D/$1.crt $D/$1.key > $D/$1.pem
}
self known known; self unknown unknown; self self localhost subjectAltName=DNS:localhost
cert good known localhost; cert host known example.org; cert old known localhost 20200101000000Z 20210101000000Z; cert other unknown localhost
mount --bind $D/known.crt $CA; HTTP=https://localhost:8099; make $D/made/1s $D/i1 a; make $D/made/2s $D/i2 a; offer 2s
tls() { export UPDATES_CERT=$D/$1.pem; web; unset UPDATES_CERT; }
is "the test certificates are as they should be" eval 'openssl verify -CAfile $D/known.crt $D/good.crt $D/host.crt > /dev/null && openssl verify -no_check_time -CAfile $D/known.crt $D/old.crt > /dev/null && openssl x509 -noout -enddate -in $D/old.crt | grep -q 2021 && openssl verify -CAfile $D/unknown.crt $D/other.crt > /dev/null && [ -s $D/self.crt ]'
tls good; fresh 1s; load; is "https: loaded" eval '[ "$(state state)" = ready ] && same 2s'
for x in "host:for another host:no alternative certificate subject name" "old:expired:certificate has expired" "self:signed by itself:self-signed certificate" "other:of an unknown authority:unable to get local issuer"; do IFS=: read -r c what why <<< "$x"; tls $c; fresh 1s; : > $D/log; ask check; sleep 0.3; until_state "found|current|failed"
  is "https, a certificate $what: refused" eval '[ "$(state state) $(state why)" = "failed net" ] && [ ! -s $D/web ] && grep -q "$why" $D/log'; done
FILES=https://127.0.0.1:8099 offer 2s; tls good; fresh 1s; load; is "https, the certificate is not for the host of the file itself: refused" eval '[ "$(state state) $(state why)" = "failed net" ] && same 1s && [ $(sent) = 0 ]'
umount $CA; HTTP=http://127.0.0.1:8099; offer 2a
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
# a package's files are replaced below a running AHL: once they are settled the new command is called
kill $LOOP; wait $LOOP 2> /dev/null; rm -f $UPDATES; echo "linux 1" > $T/components.txt; printf '#!/bin/sh\necho "$@" > %s/called\n' $D > $D/newahl; chmod 755 $D/newahl
AHL_HOME=$W AHL_TREE=$T AHL_COMMAND=$D/newahl $PROGRAM >> $D/log 2>&1 & LOOP=$!; sleep 1
is "a package: the system updates it" eval '[ "$(state state)" = system ] && [ ! -e $UPDATE_FIFO ]'
echo "linux 2" > $T/c; mv $T/c $T/components.txt; for i in $(seq 60); do [ ! -e $D/called ] || break; sleep 0.5; done
is "... its files replaced: the new command is called" eval '[ "$(cat $D/called)" = boot ]'
kill $LOOP; wait $LOOP 2> /dev/null; rm -f $UPDATES $D/called; mkdir -p $T/parts; echo "ahl-webview 160 a" > $T/parts/ahl-webview
AHL_HOME=$W AHL_TREE=$T AHL_COMMAND=$D/newahl $PROGRAM >> $D/log 2>&1 & LOOP=$!; sleep 1
echo "ahl-webview 160 a" > $T/c; mv $T/c $T/parts/ahl-webview; sleep 22; is "the same part installed again: nothing is called" eval '[ ! -e $D/called ]'
echo "ahl-webview 161 b" > $T/c; mv $T/c $T/parts/ahl-webview; for i in $(seq 60); do [ ! -e $D/called ] || break; sleep 0.5; done
is "a new WebView alone: the new command is called" eval '[ "$(cat $D/called)" = boot ]'
exit $FAILED

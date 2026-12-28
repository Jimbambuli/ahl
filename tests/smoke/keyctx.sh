#!/bin/bash
# Smoke test "keyctx": keystore2 decides by its caller's SELinux context, which the broker gives with every call (ahl.Broker.context,
# frameworks/native rpc-caller-identity). A process with a system uid is not the system server: apps with the uids of the phone,
# Bluetooth, NFC and the system's apps (isophone, isobluetooth, isonfc, isosystem), an ordinary app (isoapp) and the shell ask for
# what AOSP's policy leaves to the system server (its calls, the keys of vold, Wi-Fi, the screen lock and resume on reboot): refused.
# What they may do goes on: keys of their own, also after the world's next start; the system user's synthetic password.
# usage: keyctx.sh TREE OUTDIR [OLDTREE]    exit 0 if all checks hold (OUTDIR/summary.txt); OLDTREE: the first world is of that tree (what the uid of the
# phone gets is not judged then: only the first world has its app)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2"
P=io.github.jimbambuli.ahl N=$P.isotest.NsProbe APPS="isoapp isophone isobluetooth isonfc isosystem" APK=$B NEW=$T
rm -f $O/keys*.txt
tree() { T=$1 B=$1/broker   # the next world's tree; a user build takes a package into a system uid only by the image's allowlist, which the test's copy fills
  sed 's|</config>|'"$(for u in phone bluetooth nfc system; do echo -n "<allow-package-shareduid package=\"$P.iso$u\" shareduid=\"android.uid.$u\"/>"; done)"'</config>|' \
    $T/device/system/etc/sysconfig/framework-sysconfig.xml > $O/sysconfig.xml
  # the shell's sandbox (ahl sandbox am) with the probe as its program
  mkdir -p $O/probe; cat > $O/probe/bwrap <<EOF
#!/bin/bash
a=(); while [ "\$1" != ahl.D ]; do case \$1 in -Djava.class.path=*) a+=(-Djava.class.path=/data/keyctx.apk);; *) a+=("\$1");; esac; shift; done
PATH=\${PATH#*:} exec bwrap "\${a[@]}" $P.isotest.Keys
EOF
  chmod +x $O/probe/bwrap; }
world() { world_start --ro-bind $O/sysconfig.xml /app/ahl/device/system/etc/sysconfig/framework-sysconfig.xml; }
lines() { cat $WL/$P.$1.log.1 $WL/$P.$1.log 2> /dev/null | grep -a 'NSP ' | sed 's/.*NSP //'; }   # APP: its lines
ask() {   # N: what every app and the shell get in the Nth world, OUTDIR/keysN.txt; the broker hides the packages of the phone's uid at the start of a world without a modem: not in the second
  local a n
  for a in $APPS; do [ $1 = 1 ] || [ $a != isophone ] || continue; n=$(lines $a | wc -l); start $a$1 $P.$a/$N --activity-single-top --es step keys
    await 30 eval "lines $a | tail -n +$((n + 1)) | grep -q '^done keys'" || echo "no 'done keys' of $a" >> $O/keys$1.txt
    lines $a | tail -n +$((n + 1)) >> $O/keys$1.txt; done
  cp $APK/isoapp.apk $AHL_SHELL/keyctx.apk; AHL_TREE=$T PATH=$O/probe:$PATH timeout 60 $T/own/bin/ahl sandbox am cmd >> $O/keys$1.txt 2> $O/shell$1.err
  echo "user-state $(sh activity get-started-user-state 0 2>&1 | tr -d '\r' | tail -1)" >> $O/keys$1.txt; }
tree $(readlink -f ${3:-$T}); world
install_apks $(for a in $APPS; do echo $APK/$a.apk; done)
ask 1
cp $O/broker.log $O/broker1.log; cp $L $O/logcat1.txt; WKEEP=1 world_stop
tree $NEW; WH=$H world   # the next start, on the same data
ask 2
world_stop
K="$O/keys2.txt"; [ -n "$3" ] || K="$O/keys1.txt $K"   # an old tree's answers are not judged
has() { local f; for f in $K; do case $1 in *isophone*) [ $f = $O/keys1.txt ] || continue;; esac; grep -qE "^keys $1\$" $f || return 1; done; }
denied() {   # WHO NAMESPACES: PERMISSION_DENIED for them and for the system server's calls (which an app does not even find)
  local x; for x in $2; do has "$1 list selinux $x error 6" || return 1; done
  for x in pullMetrics clearNamespace getLastAuthTime; do has "$1 call $x (error 6${3:+|$3})" || return 1; done; }
chk "every package installed ($(grep -c '^Success' $O/install.txt))" "[ \$(grep -c '^Success' $O/install.txt) = 5 ]"
chk "an ordinary app: none of the system server's calls, no key of vold, Wi-Fi, the screen lock, resume on reboot" "denied $P.isoapp '100 102 103 120' 'no service'"
for u in ${3:-phone} bluetooth nfc; do [ $u != "$3" ] || continue; chk "the uid of $u: the same, although it finds the services" "denied $P.iso$u '100 102 103 120'"; done
chk "the uid of the system's apps: the same but for the Wi-Fi keys, which Settings manages" "denied $P.isosystem '100 103 120' && has '$P.isosystem list selinux 102 ok .*'"
chk "the shell: the same; its own namespace is its" "denied shell '100 102 103 120' && has 'shell list selinux 1 ok .*'"
for a in ${APPS/isophone/}; do chk "$a: a key of its own, made, found and used after the world's next start" \
  "has '$P.$a aliases \\[.*ns-key-.*' && grep -qx 'keys $P.$a kept made' $O/keys1.txt && grep -qx \"keys $P.$a kept read 'kept text'\" $O/keys2.txt"; done
chk "the system server: the user unlocked by its synthetic password (keystore2's screen lock keys) at both starts" "[ \$(grep -hc '^user-state RUNNING_UNLOCKED' $O/keys1.txt $O/keys2.txt | paste -sd+ | bc) = 2 ]"
world_end

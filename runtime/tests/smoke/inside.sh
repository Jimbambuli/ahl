#!/bin/bash
# Smoke test "inside": what an app's processes have and may, as they find it from within (tests/apps/isotest Inside): an app with INTERNET, one without, a shared user id, one of the system's, an isolated
# process of the first two. Each app starts twice, the second time with a sandbox that was there before its start. Both have to be the same; and the same as those of another
# tree, whose OUTDIR/inside is given (inside.py says what may differ and why).
# usage: inside.sh TREE OUTDIR [OTHER-INSIDE]
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2"
OTHER=$3 I=$O/inside; rm -rf $I; mkdir -p $I
N=io.github.jimbambuli.ahl.isotest.NsProbe K=io.github.jimbambuli.ahl; U=$(id -u)
# (a shared user id of the system's for a test's app, whose domain has other views of /proc and the properties)
sed "s|</config>|<allow-package-shareduid package=\"$K.isobluetooth\" shareduid=\"android.uid.bluetooth\"/></config>|" $T/device/system/etc/sysconfig/framework-sysconfig.xml > $O/sysconfig.xml
WORLD_MAX_S=340 world_start --ro-bind $O/sysconfig.xml /app/ahl/device/system/etc/sysconfig/framework-sysconfig.xml
install_apks $B/isoapp.apk $B/isoapp2.apk $B/isoshare.apk $B/isoshare2.apk $B/isobluetooth.apk
told() { [ "$(tail -n 1 $AHL_APPS/$1/ce/files/$2 2> /dev/null)" = end ]; }
here() { local p; for p in $(world_pids "^$2\$"); do [ "$(sed -n 's/^NSpid://p' /proc/$p/status | awk '{ print $(NF - 1) }')" != "$1" ] || echo $p; done; }   # PID PACKAGE: the app's process with that number in the world
once() {   # APP TIME
  local p f; rm -f $AHL_APPS/$K.$1/ce/files/inside-*
  sh activity start-activity -W -n $K.$1/$N --es step inside > $O/start-$1-$2.txt 2>&1
  await 60 told $K.$1 inside-app; [ $1 != isoapp ] && [ $1 != isoapp2 ] || await 60 told $K.$1 inside-isolated
  for f in app isolated; do ! told $K.$1 inside-$f || cp $AHL_APPS/$K.$1/ce/files/inside-$f $I/$1-$f-$2; done
  p=$(dumpsys activity processes | grep -oE "ProcessRecord\{[^}]* [0-9]+:$K.$1/" | grep -oE '[0-9]+:' | head -1); p=$(here ${p%:} $K.$1); python3 -I $B/sandboxof.py $p $U > $I/$1-outside-$2 2>&1
}
for a in isoapp isoapp2 isoshare isobluetooth; do
  once $a first; sh activity force-stop $K.$a; [ $a != isoshare ] || sh activity force-stop $K.isoshare2
  await 40 eval "[ \$(grep -c 'zygote of uid [0-9]* ended' $O/broker.log) -ge $((++ENDS)) ]"; sleep 6; once $a second
  sh activity force-stop $K.$a; await 40 eval "[ \$(grep -c 'zygote of uid [0-9]* ended' $O/broker.log) -ge $((++ENDS)) ]"
done
world_stop
chk "every process told what it has ($(ls $I | wc -l) of 20)" "[ \$(ls $I | wc -l) = 20 ] && ! grep -L . $I/* | grep -q ."
for f in $(cd $I; ls | sed -n 's/-first$//p'); do
  python3 -I $B/inside.py $I/$f-first $I/$f-second > $O/twice-$f.txt 2>&1; chk "$f: the same at both starts" "[ $? = 0 ]"
  [ -z "$OTHER" ] || { python3 -I $B/inside.py $OTHER/$f-first $I/$f-second > $O/other-$f.txt 2>&1; chk "$f: the same as the other tree's, but for what is named" "[ $? = 0 ]"; }
done
world_end

#!/bin/bash
# roles.sh: in the place of the broker (stub.sh): each role of a sandbox (ahl sandbox, before it box.sh) and each switch the broker sets (ahl.Hals, ahl.SystemZygote), one after the other
S=$AHL_RUN/sock; mkdir -p $S; trap '' INT QUIT   # (as the broker, a background job of ahl world)
[ -e /quiet ] || for i in $(seq 200); do ! grep -qs 'bin/reader' /out/world.bwrap.* || break; /usr/bin/sleep 0.02; done
/usr/bin/sleep 0.5   # (what ahl world still has in the background: the processes are counted)

# role NAME [VARIABLE=VALUE...] box ARG...: one of them; how many processes it takes until its bwrap, without those that only waited
role() {
  local n=$1 e=() a b s; shift
  while [ "$1" != box ]; do e+=("$1"); shift; done; shift
  s=$(wc -l < /out/sleeps); read -r -a a < /proc/loadavg
  env "${e[@]}" S_ROLE=$n "${BOX[@]}" "$@" < /dev/null > /out/$n.out 2>&1 || echo "rc $?" >> /out/$n.out
  [ ! -e /out/forks.$n ] || { b=$(< /out/forks.$n); echo "$n $((b - a[4] - $(wc -l < /out/sleeps) + s))" > /out/forks.$n; }
}
: >> /out/sleeps
BOX=($AHL_N/bin/ahl sandbox); [ -x $AHL_N/bin/ahl ] || BOX=(bash $AHL_B/box.sh)

# --- native services
hal() {
  local n=$1 e=(); shift; while [[ $1 = *=* ]]; do e+=("$1"); shift; done
  ln -f /sock /dev/socket/hal-$n.sock
  role hal-$n "${e[@]}" box hal /dev/socket/hal-$n.sock 1000 "${@:-/vendor/bin/hw/$n}"
}
hal plain
hal system AHL_HAL_DOMAIN=u:r:gatekeeperd:s0 /system/bin/gatekeeperd /data/misc/gatekeeper
hal chown AHL_HAL_CHOWN=1 /system/bin/x
hal data "AHL_HAL_DATA=/data/app /data/misc/keychain /data/vendor/x" /system/bin/x
hal artd AHL_HAL_ALL_DATA=1 AHL_HAL_CHOWN=1 AHL_HAL_DOMAIN=u:r:artd:s0 /apex/com.android.art/bin/artd
hal lmkd AHL_HAL_PIDS=1 "AHL_HAL_SOCKETS=lmkd:seqpacket+passcred:0660:1000:1000" /system/bin/lmkd
hal meminfo AHL_HAL_PIDS=1 AHL_TEST_MEMINFO=/meminfo /system/bin/lmkd
hal net AHL_HAL_NET=1 "AHL_HAL_SOCKETS=dnsproxyd:stream:0660:0:3003 fwmarkd:stream:0660:0:3003" /system/bin/netd
hal gpu AHL_HAL_GPU=1 AHL_HAL_COMPOSES=1 /system/bin/surfaceflinger
hal display AHL_HAL_GPU=1 AHL_HAL_DISPLAY=1
hal display-abs AHL_HAL_DISPLAY=1 WAYLAND_DISPLAY=/run/user/1000/wayland-0
hal vaapi AHL_HAL_VAAPI=1 AHL_HAL_GPU=1
hal audio AHL_HAL_AUDIO=1
hal audio-pulse AHL_HAL_AUDIO=1 AHL_PULSE=/run/user/1000/pulse/native
echo light > $AHL_RUN/device/sensors
for h in CAMERA SENSORS BLUETOOTH LOCATION MODEM FPRINT NFC; do hal ${h,,} AHL_HAL_$h=1; done

# --- the apps' zygotes
for s in 10100 10101 10102 10103 10104 10105 sys.uid; do ln -f /sock $S/$s$([[ $s = *.uid ]] || echo .sock); done
mkdir -p $S/10101.iso $S/sys.iso; for s in dns logdr smaps jdwp; do ln -f /sock $S/10101.$s; done
role neutral box neutral n1
role neutral-world AHL_STORAGE_SYSTEM=/proc/1/root/x AHL_ZYGOTE_PRELOAD=lazy AHL_WEBVIEW_ADDRESS=1 box neutral n1
role neutral-nothing AHL_BOOT_IMAGE= AHL_CGROUP= AHL_FOLDERS= AHL_WEBVIEW_ADDRESS= box neutral n1
role neutral-system AHL_APP_SHARED=1 box neutral n1
role neutral-system-folderless AHL_APP_SHARED=1 AHL_FOLDERS= box neutral n1
# (root/system: ahl.SystemZygote.reportExits; what is made the app's: a sandbox' bwrap 11, its zygote 12)
export AHL_APP_INTO="11 12 n1"
app() { local n=$1 p=$2 u=$3; shift 3; [ -L $AHL_APPS/$p ] || mkdir -p $AHL_APPS/$([[ " $* " = *AHL_APP_PACKAGES* ]] && echo uid-$u || echo $p)/root/system; role app-$n "$@" box appzygote $p $u $S/$u.sock; }
app plain a.plain 10100 AHL_APP_DOMAIN=untrusted_app
app again a.plain 10100 AHL_APP_DOMAIN=untrusted_app
app all a.all 10101 AHL_APP_NET=1 AHL_APP_DNS=$S/10101.dns AHL_APP_LOGDR=$S/10101.logdr AHL_APP_SMAPS=$S/10101.smaps AHL_APP_JDWP=$S/10101.jdwp \
  AHL_APP_DOMAIN=priv_app
app shareduid a.one 10102 "AHL_APP_PACKAGES=a.one a.two a.three" AHL_APP_NET=1
app nodata a.nodata 10103 AHL_APP_NO_DATA=1
app nothing a.nothing 10104 AHL_BOOT_IMAGE= AHL_CGROUP= AHL_FOLDERS=
app nowhere a.plain 10100 AHL_APP_INTO=11
app cts a.cts 10104 AHL_TEST_ADBD=1
# what an app has left: links in the place of its directories, an older layout
O=$AHL_APPS/a.old; mkdir -p $O/root/{user/0/x,misc} $AHL_STORE/0/Android/data/a.old/kept
for l in user_de app-x dalvik-cache resource-cache misc/keychain misc/profiles; do ln -s /etc $O/root/$l; done
app old a.old 10105
# ... and links, a pipe and a directory of its own in the shared storage, then a link out of its own directory
H=$AHL_STORE/0/Android/.uid-10105; rmdir $H/obb/a.old; ln -s /etc $H/obb/a.old; mkdir $H/media/a.old/sub; ln -s /etc $H/media/a.old/sub/l; mkfifo $H/media/a.old/sub/p; : > $H/media/a.old/sub/f; ln -s /etc $H/l
rm -r $O/root/user_de $O/root/misc; ln -s /etc $O/root/misc; ln -s ../../a.all $O/root/user_de; rmdir $O/prof; ln -s root $O/prof
app old-again a.old 10105
rmdir $O/de; ln -s ../a.all/ce $O/de; app stray a.old 10105
printf 'com.android.one\ncom.android.two\n' > /shared; mkdir -p $AHL_APPS/sys
mkdir -p $AHL_APPS/sys/root/system $AHL_APPS/sys/root/root/system; role app-system AHL_APP_SHARED=/shared AHL_APP_DIR=$AHL_APPS/sys/root AHL_APPS=$AHL_APPS/sys/pkg AHL_APP_NET=1 box appzygote sys 1000 $S/sys.uid
role app-system-folderless AHL_APP_SHARED=/shared AHL_FOLDERS= box appzygote sys 1000 $S/sys.uid

unset AHL_APP_INTO

# --- the shell, from the desktop as ahl calls it: nothing of the world's environment; the reader's was ahl world's
sh() { local n=$1 e=(); shift; while [[ $1 = *=* ]]; do e+=("$1"); shift; done
  role $n -i HOME=/home/u PATH=$PATH AHL_TREE=$AHL_TREE AHL_HOME=$AHL_HOME AHL_RUN=$AHL_RUN XDG_RUNTIME_DIR=/run/user/1000 "${e[@]}" box "$@"; }
mkdir -p $AHL_SHELL
sh am-nobroker am cmd package list
ln -f /sock $AHL_SHELL/broker.sock
sh am am cmd package list packages
sh am-start am AHL_START_X start a.b
sh am-size AHL_START_SIZE=800x600 AHL_START_DEBUG=1 AHL_WAIT=5 am start a.b
sh adbd-none adbd
sh adbd AHL_TEST_ADBD=1 adbd
role unknown box nonsense; sed -i /^rc/!d /out/unknown.out   # (what it says is each one's own)

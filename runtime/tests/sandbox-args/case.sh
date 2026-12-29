#!/bin/bash
# case.sh CASE [quiet]: in the sandbox of sandbox-args.sh: a tree of stand-ins (stub.sh) and a desktop, then `ahl broker` as a command starts it.
# The stand-in of the broker goes on with roles.sh. Paths are the same in every run.
# quiet: nothing is recorded but how many processes it takes.
set -e
exec > /out/log 2>&1; for f in /proc/$$/fd/*; do f=${f##*/}; [ $f -le 2 ] || [ $f = 255 ] || exec {f}>&-; done   # (the caller's)
[ -z "$2" ] || : > /quiet
CASE=$1; STUB=/src/test/stub.sh
export XDG_RUNTIME_DIR=/run/user/1000 LANG=de_CH.UTF-8
mkdir -p /home/u /tmp $XDG_RUNTIME_DIR /var /app /run/dbus /run/pcscd /etc
echo "$CASE" > /case

# a socket that stands for all of them, by hard links
python3 -I -c 'import socket; socket.socket(socket.AF_UNIX).bind("/sock")'

# --- the tree: real directories in the packages, links into a store in a native one
case $CASE in
  appimage) export AHL_CLI=/home/u/AHL.AppImage APPIMAGE=/home/u/AHL.AppImage; T=/tmp/.mount_AHLtest/ahl; : > $AHL_CLI;;
  package) T=/opt/ahl/lib/ahl; export AHL_COMMAND=/opt/ahl/bin/ahl;;
  *) T=/w/tree;;
esac
if [[ $T = /w/* ]]; then S=/w/store; else S=$T; fi
mkdir -p $T $S/{own/bin,bin,venus/{bin,lib},update} $S/device/{apex/com.android.art,apex/com.android.wifi,odm,oem,test/adbd,vendor/etc/selinux}
cp -r /src/broker /src/data $S/
grep -v '^#' /src/data/dbus-names.txt > $S/broker/dbus-names   # (components/broker.sh)
[ $S = $T ] || for d in $S/*; do ln -s $d $T/${d##*/}; done
D=$S/device
mkdir -p $D/system/{bin,product/{etc/permissions,priv-app/One,app/Two,media},system_ext/etc} $D/linkerconfig/com.android.art \
  $D/apex/com.android.{art,sdkext,configinfrastructure}/bin
: > $D/system/product/etc/permissions/one.xml; : > $D/system/product/priv-app/One/One.apk
ln -s $STUB $D/system/bin/grep
printf 'ro.build.id=ID\nro.product.system.brand=AHL\nro.ahl.build.tree=t\nro.build.version.sdk=37\nro.build.type=user\nro.build.tags=release-keys\nro.build.version.release_or_codename=17\n' > $D/system/build.prop
printf '# test\nexport ANDROID_ROOT /system\nexport ANDROID_DATA /data\n' > $D/init.environ.rc
for f in $D/linkerconfig/{,com.android.art/}ld.config.txt; do
  printf 'dir.x = /x\nnamespace.default.permitted.paths = /data\nnamespace.default.permitted.paths += /data/app\n' > $f
done
printf '%s\n' '<MediaSettings>' '<EncoderProfile quality="720p">' '<Video width="1280" height="720" />' '</EncoderProfile>' \
  '<EncoderProfile quality="1080p">' '<Video width="1920" height="1080" />' '</EncoderProfile>' '</MediaSettings>' > $D/vendor/etc/media_profiles_V1_0.xml
printf 'dbg=(--ro-bind $AHL_SHELL/local/tmp /data/local/tmp)\n' > $D/test/adbd/app.sh
printf '%s\n' --ro-bind '$SHELL/local/tmp' /data/local/tmp > $D/test/adbd/app.args
printf 'cl=(/system/bin/sh /test/adbd/init.sh)\nxb=(--ro-bind $DV/test /test)\nun=(--unshare-ipc --unshare-uts --hostname localhost --unshare-net --unshare-cgroup-try) pr=(--ro-bind /proc /proc)\n' > $D/test/adbd/box.sh
printf '%s\n' --ro-bind '$DEVICE/test' /test /system/bin/sh /test/adbd/init.sh > $D/test/adbd/adbd.args
echo starter > /starter.apk; mkdir -p $S/starter; cp /starter.apk $S/starter/ahl-settings.apk
for p in ahl_property_area ahl_proc_view logd aconfigd-system ahl_vulkan_features ahl_gles_version setprop getprop relocate_boot_image app_process64; do
  ln -s $STUB $D/system/bin/$p; done
for p in sdkext/bin/derive_sdk sdkext/bin/derive_classpath configinfrastructure/bin/aconfigd-mainline; do
  ln -s $STUB $D/apex/com.android.$p; done
for p in bwrap xdg-dbus-proxy setpriv sleep od uname gdbus busctl sed; do ln -s $STUB $S/bin/$p; done
for p in links discard storagemount reader ahl_vaapi_codec; do ln -s $STUB $S/own/bin/$p; done
[ ! -e /src/program/ahl ] || cp /src/program/ahl $S/own/bin/
[ $CASE != aarch64 ] || [ ! -e /src/program/ahl-aarch64 ] || { printf '#!/bin/bash\nexec qemu-aarch64 -0 "$0" /src/program/ahl-aarch64 "$@"\n' > $S/own/bin/ahl; chmod +x $S/own/bin/ahl; }
ln -s $STUB $S/own/bin/ahl_desktop
[ $CASE = bare ] || for p in audio_pipewire audio_pulse bluetooth camera fprint location modem nfc sensors vaapi; do ln -s $STUB $S/own/bin/ahl_$p; done

# --- the desktop
ln -s /usr/share/zoneinfo/Europe/Zurich /etc/localtime
printf 'u:x:1000:1000::/home/u:/bin/bash\n' > /etc/passwd; printf 'u:x:1000:\n' > /etc/group
ln /sock /run/dbus/system_bus_socket; ln /sock $XDG_RUNTIME_DIR/bus
if [ $CASE = bare ]; then
  echo 'nameserver 192.0.2.1' > /etc/resolv.conf
else
  mkdir -p /run/systemd/resolve $XDG_RUNTIME_DIR/doc/by-app /home/u/{Downloads,Bilder,Musik,.config}
  : > /run/systemd/resolve/stub-resolv.conf; ln -s ../run/systemd/resolve/stub-resolv.conf /etc/resolv.conf
  for s in $XDG_RUNTIME_DIR/{wayland-0,pipewire-0} /run/pcscd/pcscd.comm /run/sensord.sock; do ln /sock $s; done
  export WAYLAND_DISPLAY=wayland-0
  printf 'XDG_DOWNLOAD_DIR="$HOME/Downloads"\nXDG_PICTURES_DIR="$HOME/Bilder"\nXDG_MUSIC_DIR="$HOME/Musik"\n' > /home/u/.config/user-dirs.dirs
  mkdir -p /home/u/.local/share/ahl/broker/system   # one of the folders is switched off
  echo 'io.github.jimbambuli.ahl.settings music off' > /home/u/.local/share/ahl/broker/system/app-config
fi
[ $CASE != gpu ] || { mkdir -p /home/u/.config/ahl; printf '%s\n' '# mine' /dev/vendor0 '/dev/vendor-ctl/*  # both' '/dev/video*' /dev/input/event0 > /home/u/.config/ahl/gpu-devices; export AHL_GPU_DEVICES=/dev/input/event0; }
# a driver the environment names, one the world cannot see, a token no world gets
export VK_ICD_FILENAMES=/usr/bin/env:/home/u/none.json SECRET_TOKEN=x
[ $CASE != package ] || { mkdir $XDG_RUNTIME_DIR/pulse; ln /sock $XDG_RUNTIME_DIR/pulse/native; }   # with a PulseAudio that has the sound

if [ -e $T/broker/ahl ]; then exec bash $T/broker/ahl broker; fi   # (a source before the command was a program)
exec $T/own/bin/ahl broker

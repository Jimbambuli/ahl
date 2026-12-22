#!/bin/bash
# device-world.sh: the Android world and its broker, as ahl starts it, in a sandbox whose root and /dev are a writable tmpfs
# (the Flatpak's; natively the test sandbox of tests/smoke/device.sh); AHL has init's role there. The device world
# (components/device.sh) is read only at $AHL_TREE/device (/app/ahl/device); its fixed paths become symlinks in this
# sandbox's root and /dev. Then init's steps: the property service, logd, derive_classpath, and the broker in the device
# build's ART (app_process64). The sandbox ends with the broker: a Flatpak sandbox lives while any of its processes does.
set -e
T=${AHL_TREE:?}; DV=$(readlink -f $T/device); B=$(readlink -f $T/broker)
# init.rc's "setrlimit nofile 32768 32768", which every process of the world inherits: a desktop session's soft limit is
# 1024, which system_server passes at boot, and at the limit the bionic linker answers EMFILE with "library ... not found"
# (hwui's RenderThread cannot load its EGL wrapper, the broker aborts). The broker also has the sessions of all of them
# (RPC binder: 2 x RpcSession::kConnections descriptors per process)
ulimit -Sn $(h=$(ulimit -Hn); [ "$h" = unlimited ] || [ $h -gt 32768 ] && echo 32768 || echo $h)
# no core files of the world's processes, as on a device (RLIMIT_CORE 0 of init): a crash is reported in the world by
# debuggerd, not to the desktop's crash reporting (a HAL in a crash loop gave the desktop hundreds of reports)
ulimit -c 0
. $B/layout.sh; ahl_layout ${AHL_HOME:?}
# the WebView library's reservation in every zygote (frameworks-base-0043): one address for all of them as on a device,
# chosen anew at each start, 2 MiB aligned in [32 TiB, 34 TiB), below where mmap places libraries
[ "$(uname -m)" != x86_64 ] || export AHL_WEBVIEW_ADDRESS=$(printf '%x' $(( 0x200000000000 + ($(od -An -N4 -tu4 /dev/urandom) % 0x100000) * 0x200000 )))
# the apps' code copies of earlier versions (box.sh appzygote; also what a shared user id's package had before it was
# grouped), which keep removed versions' files
rm -rf $AHL_APPS/*/root/app $AHL_APPS/uid-*/*/root/app
V=$AHL_RUN/device; rm -rf $V ${AHL_VIEW}*; WP=${AHL_VIEW}pub; mkdir -p $V/socket $V/home $V/propviews ${AHL_VIEW}props ${AHL_VIEW}desktop $WP/linkerconfig $WP/product; chmod 700 $V
# WP: what of the world every sandbox reads (box.sh: one view, read only): the linker configuration, /product, init's and
# derive_classpath's environment, aconfigd's flag maps and boot copies. With the property area (V/props) and the broker's
# sockets for the composer (V/socket/desktop) it is a view (layout.sh: AHL_VIEW), the world's paths links to it
ln -s $WP $V/pub; ln -s ${AHL_VIEW}props $V/props; ln -s ${AHL_VIEW}desktop $V/socket/desktop
log() { echo "device-world: $*" >&2; }
# Each of them is a directory (a mount point) on a device: the broker's AHL_PATHS (below, jni/ahlpath.c) names them all
PATHS=
# The world needs a root and /dev of its own sandbox, writable for these links. A Flatpak override with devices=all gives
# the sandbox the host's /dev instead: then a clear error, nothing else is started
world_link() { ln -s $1 $2 2> /dev/null || { local w="the root or /dev of this sandbox is not writable"
  [ "${2#/dev/}" != "$2" ] && [ -f /.flatpak-info ] && grep -q '^devices=.*\ball\b' /.flatpak-info && w="this sandbox has the host's /dev: an override gives it all devices (devices=all; undo: flatpak override --user --nodevice=all $(sed -n 's/^name=//p' /.flatpak-info))"
  log "cannot make $2: $w"; exit 2; }; PATHS=$PATHS${PATHS:+:}$2=$(readlink -f $1); }
for l in "$DV/system /system" "$DV/vendor /vendor" "$DV/apex /apex" "$WP/product /product" "$DV/system/system_ext /system_ext" \
         "$WP/linkerconfig /linkerconfig" "${AHL_VIEW}props /dev/__properties__" "$V/socket /dev/socket"; do world_link $l; done
PATHS=$PATHS:/product=$(readlink -f $DV/system/product)   # /product's files are links into the system's (cp -rs below)
# /product as the device build's, plus the starter app as a privileged app of it (a device's own installer and launcher):
# its privileged permissions come from its privapp-permissions file. The links name the files by their device path
# (/system/product), so an app's sandbox (box.sh appzygote) shows this /product too
cp -rs /system/product/. $WP/product/; S=${AHL_STARTER_APK:-$T/starter/ahl-settings.apk}; SI=
if [ -f $S ]; then mkdir -p $WP/product/priv-app/AhlSettings $WP/product/etc/permissions
  # -p: its time is the same at every start, as a file of an image (another time makes the PackageManager collect its
  # certificates again and its package cache entry stale at every start). Its digest is part of the world's build number
  cp -p $S $WP/product/priv-app/AhlSettings/AhlSettings.apk; SI=$(sha256sum < $S | cut -c1-16)
  cp $B/etc/permissions/privapp-permissions-ahl-settings.xml $WP/product/etc/permissions/; fi
# Sensors: the sensors the desktop has now (iio-sensor-proxy, SensorFW's magnetometer, read by native/sensors.c) are those
# the world starts with: the list of its sensors HAL (V/sensors) and the hardware features of the light, proximity and
# compass sensors (frameworks/native/data/etc/android.hardware.sensor.*.xml), else none, as a device without them. A
# sensor that comes later is a dynamic sensor
N=$(readlink -f $T/own); : > $V/sensors
[ -x $N/bin/ahl_sensors ] && env -u LD_PRELOAD -u LD_LIBRARY_PATH timeout 10 $N/bin/ahl_sensors > $V/sensors 2>> $V/sensors.log || true
for n in light proximity magnetic_field:compass; do
  if grep -qx ${n%:*} $V/sensors; then mkdir -p $WP/product/etc/permissions; n=${n#*:}
    printf '<permissions>\n    <feature name="android.hardware.sensor.%s" />\n</permissions>\n' $n > $WP/product/etc/permissions/android.hardware.sensor.$n.xml; fi
done
# Bluetooth: the adapter is the desktop's, which BlueZ runs. The hardware features android.hardware.bluetooth and
# bluetooth_le are the product's on every desktop (ahl_x86_64.mk, a named deviation as Wi-Fi's); SystemServer starts the
# Bluetooth service, whose stack is AHL's stack app on BlueZ (aosp/vendor/ahl/bluetooth). What the desktop has now (native/
# bluetooth.c) goes to the broker in V/bluetooth: an adapter of BlueZ (without an adapter, bluetoothd, the system bus or the
# right to talk to org.bluez Android's Bluetooth is off) and whether it is powered. An adapter that comes later is there
# with the world's next start.
: > $V/bluetooth
[ -x $N/bin/ahl_bluetooth ] && env -u LD_PRELOAD -u LD_LIBRARY_PATH timeout 10 $N/bin/ahl_bluetooth > $V/bluetooth 2>> $V/bluetooth.log || true
# Location: android.hardware.location and .network are the product's (ahl_desktop.xml): the network provider is AHL
# Settings', with the desktop's location (GeoClue through the location portal) or the place set by hand there (broker:
# ahl.HostLocation, which keeps it in /data/system/ahl-location: mode desktop (the default), manual, gps). The GPS feature
# (and AHL's GNSS HAL, which ahl.Hals declares with it alone) only with mode gps and a place, or with mode desktop where
# GeoClue gave the location of a satellite receiver (gnss 1, noted by the broker); else none, also where the desktop has a
# location portal (mode manual: never, so that the network's place and the GPS's never differ). A change of the mode is
# there with the world's next start
LF=$AHL_SYS/system/ahl-location
if [ -f $LF ] && { { grep -qx 'mode gps' $LF && grep -q '^lat ' $LF && grep -q '^lon ' $LF; } || { ! grep -q '^mode ' $LF && grep -qx 'gnss 1' $LF; }; }; then
  mkdir -p $WP/product/etc/permissions
  printf '<permissions>\n    <feature name="android.hardware.location" />\n    <feature name="android.hardware.location.gps" />\n</permissions>\n' \
    > $WP/product/etc/permissions/android.hardware.location.gps.xml; fi
# Fingerprint: the desktop's reader is fprintd's (native/fprint.c). With a device of fprintd now the world starts with the
# hardware feature android.hardware.fingerprint: FingerprintService then has the reader through AHL's fingerprint HAL
# (aosp/vendor/ahl/hal/fingerprint), with the fingers enrolled at the desktop. Without fprintd, a device or the system
# bus (in a Flatpak: the right to talk to net.reactivated.Fprint): no feature, as a device without a reader. A reader that
# comes later is there with the world's next start
: > $V/fprint
[ -x $N/bin/ahl_fprint ] && env -u LD_PRELOAD -u LD_LIBRARY_PATH timeout 10 $N/bin/ahl_fprint > $V/fprint 2>> $V/fprint.log || true
if grep -qx fingerprint $V/fprint; then mkdir -p $WP/product/etc/permissions
  printf '<permissions>\n    <feature name="android.hardware.fingerprint" />\n</permissions>\n' > $WP/product/etc/permissions/android.hardware.fingerprint.xml; fi
# Cameras: the desktop's cameras are those of PipeWire (native/camera.c). With one now the world starts with the hardware
# features android.hardware.camera and camera.front (the first camera is the device's back and front camera, hal/README.md);
# a desktop without one is a device without a camera. The external camera HAL's features camera.external and camera.any
# stay: a camera that comes later is listed at once, but the two features are there with the world's next start
: > $V/camera
[ -x $N/bin/ahl_camera ] && env -u LD_PRELOAD -u LD_LIBRARY_PATH -u PIPEWIRE_REMOTE ${AHL_PIPEWIRE:+PIPEWIRE_REMOTE=$AHL_PIPEWIRE} timeout 15 $N/bin/ahl_camera --probe > $V/camera 2>> $V/camera.log || true
if grep -qx camera $V/camera; then mkdir -p $WP/product/etc/permissions
  printf '<permissions>\n    <feature name="android.hardware.camera" />\n    <feature name="android.hardware.camera.front" />\n</permissions>\n' > $WP/product/etc/permissions/android.hardware.camera.xml; fi
# Telephony: the desktop's modem is ModemManager's (native/modem.c). With a modem now the world starts with the hardware
# features android.hardware.telephony, its radio access, subscription and messaging: AOSP's TeleService then has the modem
# through AHL's radio HAL (aosp/vendor/ahl/hal/radio): the SIM, the network, the signal and SMS. No feature of calls or
# mobile data (the modem's data connection is the desktop's NetworkManager's). Without ModemManager, a modem, the system
# bus or the right to talk to org.freedesktop.ModemManager1: no feature, as a device without telephony. A modem that comes
# later is there with the world's next start. The device's abilities (TelephonyManager.isDeviceSmsCapable, ...) are these
# features, its first API level being 35 (ahl_x86_64.mk)
: > $V/modem
[ -x $N/bin/ahl_modem ] && env -u LD_PRELOAD -u LD_LIBRARY_PATH timeout 10 $N/bin/ahl_modem > $V/modem 2>> $V/modem.log || true
if grep -qx modem $V/modem; then mkdir -p $WP/product/etc/permissions
  printf '<permissions>\n    <feature name="android.hardware.telephony" />\n    <feature name="android.hardware.telephony.radio.access" />\n    <feature name="android.hardware.telephony.subscription" />\n    <feature name="android.hardware.telephony.messaging" />\n</permissions>\n' \
    > $WP/product/etc/permissions/android.hardware.telephony.xml; fi
# USB host: the devices of the desktop's USB portal (ahl.HostUsb). With a device of the portal now (a root hub counts: the
# machine has USB) the world starts with the hardware feature android.hardware.usb.host and UsbService; else with neither,
# as a device without a USB host port. The portal lets a program of the host enumerate every device, a Flatpak those its
# manifest allows (--usb=all); each is opened only with the user's yes
: > $V/usb
env -u LD_PRELOAD -u LD_LIBRARY_PATH timeout 10 gdbus call --session --dest org.freedesktop.portal.Desktop --object-path /org/freedesktop/portal/desktop \
  --method org.freedesktop.portal.Usb.EnumerateDevices "@a{sv} {}" > $V/usb 2>> $V/usb.log || true
if grep -q '^(\[(' $V/usb; then mkdir -p $WP/product/etc/permissions
  printf '<permissions>\n    <feature name="android.hardware.usb.host" />\n</permissions>\n' > $WP/product/etc/permissions/android.hardware.usb.host.xml; fi
# Touch screen: with touch on the desktop's seat now (wl_seat, read by native/seat.c) the world starts with the hardware
# feature android.hardware.touchscreen; faketouch stays. No multitouch level: wl_touch does not say how many points the
# screen has. Mutter gives the seat touch only after the first touch of its session: before that a world starts without
# the feature, as with a touch screen that came later (the next start has it)
: > $V/seat
[ -x $N/bin/ahl_seat ] && env -u LD_PRELOAD -u LD_LIBRARY_PATH timeout 10 $N/bin/ahl_seat > $V/seat 2>> $V/seat.log || true
if grep -qx touch $V/seat; then mkdir -p $WP/product/etc/permissions
  printf '<permissions>\n    <feature name="android.hardware.touchscreen" />\n</permissions>\n' > $WP/product/etc/permissions/android.hardware.touchscreen.xml; fi
# The socket families of an app's sandbox (box.sh appzygote), natively: those the Flatpak's sandbox has (its seccomp
# filter: socket() of any family but AF_UNSPEC, AF_UNIX, AF_INET, AF_INET6 and AF_NETLINK fails with EAFNOSUPPORT). A device
# keeps other sockets from an app by SELinux, which the world has not; bwrap alone would leave an app every family of the
# kernel, AF_BLUETOOTH with the desktop's adapter among them. The filter as bwrap takes it (--seccomp: a classic BPF
# program, struct sock_filter each: code, jt, jf, k): x86_64 and aarch64 system calls only (no x32 calls, ENOSYS for
# another architecture, as the world has no 32-bit code).
if [ ! -f /.flatpak-info ]; then
  ins() { printf "$(printf '\\x%02x\\x%02x\\x%02x\\x%02x\\x%02x\\x%02x\\x%02x\\x%02x' $(($1 & 255)) $(($1 >> 8)) $2 $3 $(($4 & 255)) $(($4 >> 8 & 255)) $(($4 >> 16 & 255)) $(($4 >> 24 & 255)))"; }
  LD=0x20 JEQ=0x15 JGE=0x35 RET=0x06 ALLOW=0x7fff0000 ERRNO=0x00050000   # BPF_LD|BPF_W|BPF_ABS, BPF_JMP|BPF_JEQ|BPF_K, BPF_JMP|BPF_JGE|BPF_K, BPF_RET|BPF_K; SECCOMP_RET_*
  { ins $LD 0 0 4                       #  0 the architecture (seccomp_data.arch)
    ins $JEQ 1 0 0xc000003e             #  1 AUDIT_ARCH_X86_64: 3
    ins $JEQ 3 12 0xc00000b7            #  2 AUDIT_ARCH_AARCH64: 6; another: 15
    ins $LD 0 0 0                       #  3 x86_64: the call's number
    ins $JGE 10 0 0x40000000            #  4 an x32 call: 15
    ins $JEQ 2 10 41                    #  5 socket: 8; another call: 16
    ins $LD 0 0 0                       #  6 aarch64: the call's number
    ins $JEQ 0 8 198                    #  7 socket: 8; another call: 16
    ins $LD 0 0 16                      #  8 the family (args[0])
    ins $JEQ 6 0 0; ins $JEQ 5 0 1; ins $JEQ 4 0 2; ins $JEQ 3 0 10; ins $JEQ 2 0 16   # 9-13 AF_UNSPEC, AF_UNIX, AF_INET, AF_INET6, AF_NETLINK: 16
    ins $RET 0 0 $((ERRNO | 97))        # 14 EAFNOSUPPORT
    ins $RET 0 0 $((ERRNO | 38))        # 15 ENOSYS
    ins $RET 0 0 $ALLOW                 # 16
  } > $V/app-seccomp.bpf
fi
# init.rc's directories of /data the services expect (post-fs-data: updatable fonts, CompatConfig's overrides, the
# network watchlist's config, AdbService's keys) and the shell's /data/local/tmp, where a test's shell command writes a file
# for a service's shell command to read
ahl_shared
mkdir -p $AHL_REG $AHL_APPS $AHL_SYS/system $AHL_SYS/tombstones $AHL_SYS/dalvik-cache $AHL_SYS/fonts/files $AHL_SYS/fonts/config $AHL_SYS/misc/appcompat $AHL_SYS/misc/network_watchlist $AHL_SYS/misc/adb $AHL_STORE $AHL_LOG $AHL_RUN/sock $AHL_SHELL/local/tmp
[ -e $AHL_SYS/app ] || ln -s $AHL_REG $AHL_SYS/app
# /data/resource-cache (init.rc post-fs-data: mkdir 0771 system system): idmap2d's idmaps, which every app reads (box.sh appzygote)
mkdir -p $AHL_SYS/resource-cache
# /data/data holds the credential protected data of user 0 and /data/user/0 is a symbolic link to it, as vold makes them
# on a device: the system services find an app's data by both names. The link is relative, so that the world's /data
# resolves alike outside the world's sandbox. An older world kept that data in user/0: that directory becomes data
[ -d $AHL_SYS/user/0 ] && [ ! -L $AHL_SYS/user/0 ] && [ ! -e $AHL_SYS/data ] && mv -T $AHL_SYS/user/0 $AHL_SYS/data
mkdir -p $AHL_SYS/data $AHL_SYS/user; [ -L $AHL_SYS/user/0 ] || ln -s ../data $AHL_SYS/user/0
# the zygote's start (app_process maybeCreateDalvikCache): the global dalvik-cache of its ISA, where ART Service has artd
# write the code of the apps on read-only partitions; the broker is the system server started without a zygote
mkdir -p $AHL_SYS/dalvik-cache/x86_64; chmod 0711 $AHL_SYS/dalvik-cache/x86_64
# the APEXes' data directories, which apexd and vold make on a device for every active APEX: a module's service keeps its
# files there and makes no parent directory (WifiConfigStore.createFile, mkdir)
for a in $DV/apex/*/; do n=${a%/}; n=${n##*/}; [ "${n#*@}" = "$n" ] || continue
  mkdir -p $AHL_SYS/misc/apexdata/$n $AHL_SYS/misc_de/0/apexdata/$n $AHL_SYS/misc_ce/0/apexdata/$n; done
world_link $AHL_SYS /data
# The shared storage, vold's emulated volume of /data/media (StorageManagerService has it from the vold stand-in,
# StandIns.Vold): user N's at /data/media/N, the data directory's storage/N (layout.sh: AHL_STORE), seen as
# /storage/emulated/N, with a device's links /storage/self/primary and /sdcard. Storage that older worlds kept in storage/
# itself is moved into storage/0. The apps' views of it: box.sh appzygote
if [ ! -d $AHL_STORE/0 ]; then mkdir -p $AHL_STORE/.0
  for e in $AHL_STORE/* $AHL_STORE/.[!.]*; do [ -e "$e" ] && [ "$e" != $AHL_STORE/.0 ] && mv "$e" $AHL_STORE/.0/; done; mv $AHL_STORE/.0 $AHL_STORE/0; fi
[ -L $AHL_SYS/media ] || { rmdir $AHL_SYS/media/0 $AHL_SYS/media 2> /dev/null; [ ! -e $AHL_SYS/media ] && ln -s $AHL_STORE $AHL_SYS/media; } \
  || { log "$AHL_SYS/media is not empty: the shared storage is $AHL_STORE"; exit 2; }
mkdir -p /storage/self; world_link $AHL_STORE /storage/emulated; ln -s /storage/emulated/0 /storage/self/primary; ln -s /storage/self/primary /sdcard
# The desktop's folders Download, Documents, Pictures, Music and Videos (XDG user directories) are user 0's Download,
# Documents, Pictures, Music and Movies, each unless AHL Settings switched it off (app-config, a change counts from the
# next start). The folder there is then a symlink to the desktop's, a mount point to the broker and to the system's
# packages' sandboxes (AHL_PATHS; box.sh appzygote shows the desktop's folder to them alone: apps reach it through
# MediaProvider, DownloadProvider and ExternalStorageProvider, as a device's scoped storage). The world's own folder is
# kept aside in storage/.world/0 while the desktop's is shown, and is the folder again when the switch is off; nothing is
# copied. None where the desktop has no such folder (not set, the home itself, not reachable here): the world's own then.
# AHL_FOLDERS: the folders shown (ANDROID=DESKTOP:...), for box.sh and ahl.DesktopFolders (MediaProvider's scans);
# AHL_DESKTOP_DIRS: the desktop's folders there are, shown or not (NAME=DESKTOP:..., for AHL Settings)
xdg_dir() {   # KEY: the folder XDG_KEY_DIR of the environment, else of user-dirs.dirs, as xdg-user-dir names it
  local n=XDG_$1_DIR v; v=${!n}
  [ -n "$v" ] || v=$(sed -n "s/^$n=\"\(.*\)\"\$/\1/p" "${XDG_CONFIG_HOME:-$HOME/.config}/user-dirs.dirs" 2> /dev/null | tail -1)
  v=${v/#\$HOME/$HOME}; [ "${v#/}" != "$v" ] || return 0
  v=$(readlink -e -- "$v") && [ -d "$v" ] && [ "$v" != "$(readlink -f -- "$HOME")" ] && [ "$v" != / ] && [[ "$v" != *[:$'\n']* ]] && echo "$v"; return 0
}
AHL_FOLDERS=; AHL_DESKTOP_DIRS=; KW=$AHL_STORE/.world/0
for f in Download:DOWNLOAD:downloads Documents:DOCUMENTS:documents Pictures:PICTURES:pictures Music:MUSIC:music Movies:VIDEOS:videos; do n=${f%%:*} k=${f#*:} k=${k%:*} s=${f##*:} l=$AHL_STORE/0/${f%%:*}
  d=$(xdg_dir $k); [ -z "$d" ] || AHL_DESKTOP_DIRS+=${AHL_DESKTOP_DIRS:+:}$n=$d
  ! grep -qxF "io.github.jimbambuli.ahl.settings $s off" $AHL_SYS/system/app-config 2> /dev/null || d=
  if [ -n "$d" ] && [ ! -L $l ] && [ -e $l ] && [ -e $KW/$n ]; then log "folders: $n: $l and $KW/$n both there, the world's own"; d=; fi
  if [ -n "$d" ]; then
    [ -L $l ] || { [ ! -e $l ] || { mkdir -p $KW; mv -T $l $KW/$n; }; }
    ln -sfn -- "$d" $l; AHL_FOLDERS+=${AHL_FOLDERS:+:}/storage/emulated/0/$n=$d; log "folders: $n is the desktop's"
  elif [ -L $l ]; then unlink $l; if [ -d $KW/$n ]; then mv -T $KW/$n $l; else mkdir $l; fi
  fi
done
export AHL_FOLDERS AHL_DESKTOP_DIRS; [ -z "$AHL_FOLDERS" ] || PATHS+=:$AHL_FOLDERS
# the linker configuration of the world, plus the real paths of /data and of /data/app, the registry: where /data/app is a
# symlink (an app's portal sub-sandbox, box.sh appzygote) the linker checks an installed app's files by their real path
# (ART's dlopen of the app's oat/x86_64/base.odex). There the code directories are the sandbox's view of them, as the
# global dalvik-cache is a directory of it (layout.sh: AHL_SHARED): where all of /data is permitted, the data directory is
cp -r $DV/linkerconfig/. $WP/linkerconfig/; chmod -R u+w $WP/linkerconfig
for f in $WP/linkerconfig/ld.config.txt $WP/linkerconfig/*/ld.config.txt; do [ -f "$f" ] || continue
  sed -E -i 's#^(namespace\.[^ ]+\.permitted\.paths) *\+?= */data(/.*)?$#&\n\1 += '$(readlink -f /data)'\2#' $f
  sed -E -i -e 's#^(namespace\.[^ ]+\.permitted\.paths) *\+?= */data$#&\n\1 += '$(readlink -f $AHL_HOME)'#' -e 's#^(namespace\.[^ ]+\.permitted\.paths) *\+?= */data/app$#&\n\1 += '$(readlink -f $AHL_REG)'#' \
    -e 's#^(namespace\.[^ ]+\.permitted\.paths) *\+?= */data/app(/.*)$#&\n\1 += '$(readlink -f $AHL_REG)'\2#' $f; done
# An APEX's program finds its configuration (/linkerconfig/APEX/ld.config.txt) by its path under /apex, which the linker
# takes from /proc/self/exe: in a sandbox whose /apex is a symlink (a portal sub-sandbox) that is the world's real path, and
# the linker reads the general file. So that file has every APEX's section too, chosen by its dir. line
d=; c=; for f in $WP/linkerconfig/*/ld.config.txt; do [ -f "$f" ] || continue
  d+=$(grep '^dir\.' $f)$'\n'; c+=$(grep -v '^dir\.' $f)$'\n'; done
[ -n "$d" ] && { printf '%s' "$d"; cat $WP/linkerconfig/ld.config.txt; printf '%s' "$c"; } > $WP/linkerconfig/ld.config.all && mv $WP/linkerconfig/ld.config.all $WP/linkerconfig/ld.config.txt
# init's property loading (build.prop files in init's order: system, system_ext, vendor, product; later values win; AHL's own
# fixed values are the product's: aosp/vendor/ahl/product/ahl_x86_64.mk; ro.ahl.build.*: build's data/build.prop) and what
# init and servicemanager set at run time
{ cat $DV/system/build.prop $DV/system/system_ext/etc/build.prop $DV/vendor/build.prop $DV/system/product/etc/build.prop $T/data/build.prop 2>/dev/null || true
  printf '%s\n' ro.property_service.version=2 servicemanager.ready=true; } > $V/props0.txt
{ cat $V/props0.txt; for k in cpu.abilist cpu.abilist32 cpu.abilist64 brand device manufacturer model name; do
  for part in product odm vendor system_ext system; do v=$(sed -n "s/^ro.$part.product.$k=//p" $V/props0.txt | tail -1); [ -n "$v" ] && { echo "ro.product.$k=$v"; break; }; done; done; } > $V/props1.txt
# The world's build number, ro.build.version.incremental and every partition's (one for all, as an AOSP build's
# BUILD_NUMBER), from what the world is made of: the tree's content (ro.ahl.build.tree) and the starter app (its digest). A
# world of other content has other fingerprints, as a device after a system update; the same content the same ones. The
# PackageManager compares their digest with that of the last start and takes its upgrade path on a change (package cache,
# certificates, permissions, code caches). A tree without ro.ahl.build.tree: the device build's number.
# Then init's fingerprints (ro.build.fingerprint and ro.<partition>.build.fingerprint, where the build.prop has none), each
# with the world's build number in place of the build's (Build.isBuildConsistent compares the system's with the vendor's)
g() { sed -n "s/^$1=//p" $V/props1.txt | tail -1; }
inc=; [ -n "$(g ro.ahl.build.tree)" ] && inc=$(echo "$(g ro.ahl.build.tree) $SI" | sha256sum | cut -c1-16)
for part in "" system vendor product system_ext odm; do p=${part:+$part.}
  [ -z "$(g ro.${p}build.id)" ] && continue
  f=$(g ro.${p}build.fingerprint)
  if [ -z "$f" ]; then f="$(g ro.product.${p}brand)/$(g ro.product.${p}name)/$(g ro.product.${p}device):$(g ro.${p}build.version.release_or_codename)/$(g ro.${p}build.id)/$(g ro.${p}build.version.incremental):$(g ro.${p}build.type)/$(g ro.${p}build.tags)"
  elif [ -z "$inc" ]; then continue; fi
  [ -n "$inc" ] && { echo "ro.${p}build.version.incremental=$inc"; f=$(echo "$f" | awk -F/ -v OFS=/ -v i=$inc '{sub(/^[^:]*/, i, $5); print}'); }
  echo "ro.${p}build.fingerprint=$f"
done >> $V/props1.txt
# the system's language is the desktop's (AndroidRuntime's readLocale: persist.sys.locale, which init loads on a device):
# LANGUAGE's first entry where LC_ALL, LC_MESSAGES or LANG name a locale, else that locale; none for C/POSIX
posix_tag() { local v=${1%%[.@]*}; [ -n "$v" ] && [ "$v" != C ] && [ "$v" != POSIX ] && echo ${v//_/-}; }
loc=$(posix_tag "${LC_ALL:-${LC_MESSAGES:-$LANG}}") || loc=
if [ -n "$loc" ]; then for l in ${LANGUAGE//:/ }; do t=$(posix_tag $l) && { loc=$t; break; }; done; fi
# a world of an earlier run starts in its language of then (/data/system/ahl_locale), and the broker changes it to the
# desktop's as a device's user changes it (ahl.DesktopState)
w=$(cat $AHL_SYS/system/ahl_locale 2>/dev/null) && [ -n "$loc" ] && [ -n "$w" ] && loc=$w
[ -n "$loc" ] && echo persist.sys.locale=$loc >> $V/props1.txt
# the system's time zone is the desktop's (persist.sys.timezone, which init loads on a device): an Olson name in TZ, else
# the zone /etc/localtime links to; none: GMT
tz=${TZ#:}; [[ $tz = */* && $tz != /* ]] || { tz=$(readlink -f /etc/localtime 2>/dev/null) && tz=${tz#*/zoneinfo/}; } || tz=
[[ $tz = */* && $tz != /* ]] && echo persist.sys.timezone=$tz >> $V/props1.txt
# the patch levels the KeyMint HAL reports (on a device: the vendor build.prop and the bootloader's bootconfig): the system's
{ v=$(g ro.build.version.security_patch); [ -n "$(g ro.vendor.build.security_patch)" ] || echo "ro.vendor.build.security_patch=$v"
  [ -n "$(g ro.vendor.boot_security_patch)" ] || echo "ro.vendor.boot_security_patch=$v"; } >> $V/props1.txt
# init's ro.vendor.api_level, where the vendor build.prop has none: the lower of the board's (ro.board.api_level, if
# ro.board.first_api_level is set) and the product's first api level as a vendor api level (up to 34 the same, from 35 on
# 202404, 202504, ...); Codec2 reads it
[ -n "$(g ro.vendor.api_level)" ] || { f=$(g ro.product.first_api_level); f=${f:-$(g ro.build.version.sdk)}
  [ -n "$f" ] && [ "$f" -ge 35 ] && f=$(( 202404 + (f - 35) * 100 ))
  b=; [ -n "$(g ro.board.first_api_level)" ] && { b=$(g ro.board.api_level); b=${b:-$(g ro.board.first_api_level)}; }
  [ -n "$b" ] && { [ -z "$f" ] || [ "$b" -lt "$f" ]; } && f=$b
  [ -n "$f" ] && echo "ro.vendor.api_level=$f"; } >> $V/props1.txt
# adbd's state as init has it (init.svc.adbd): the world has no adbd, so stopped; in the sandbox of a debuggable app it is
# running (the broker serves its JDWP role there, ahl.Jdwp), where ART's adbconnection waits for it
echo init.svc.adbd=stopped >> $V/props1.txt
# the starter's «Verbose logs» (ahl.AppConfig: logs; AHL_LOGS=verbose, the tests', at the start whatever it is), for the
# property service until the broker sets ahl.logs
LOGS=normal; { [ "$AHL_LOGS" = verbose ] || grep -qxF 'io.github.jimbambuli.ahl.settings logs verbose' $AHL_SYS/system/app-config 2> /dev/null; } && LOGS=verbose
echo ahl.logs=$LOGS >> $V/props1.txt
awk -F= '/^[^#].*=/{k=$1; if(!(k in v)) o[++n]=k; v[k]=$0} END{for(i=1;i<=n;i++) print v[o[i]]}' $V/props1.txt > $V/props.txt
cd /
# The property area (the world's and the system's, V/props) and the views of it that an app's sandbox shows (V/propviews/
# DOMAIN, the domains seapp_contexts gives an app): what AOSP's policy lets the domain read (external-selinux-0001)
PD="untrusted_app priv_app platform_app"; for d in $PD; do mkdir -p ${AHL_VIEW}props-$d; ln -s ${AHL_VIEW}props-$d $V/propviews/$d; done   # (views, as V/props)
env -i PATH=/system/bin AHL_SELINUX_POLICY=/vendor/etc/selinux/precompiled_sepolicy AHL_SELINUX_CONTEXT=u:r:init:s0 AHL_LOGS=$LOGS \
  /system/bin/ahl_property_area serve $V/propviews $PD < $V/props.txt 2>> $AHL_LOG/device.log & PS=$!
# waits for a socket for at most $2 s (a loaded machine takes longer; the property service makes the views of every domain
# first) and no longer than its server $3 lives; logs the wait when it is long
await_socket() { local t0=$SECONDS; while [ ! -S $1 ] && [ $((SECONDS - t0)) -lt $2 ] && { [ -z "$3" ] || kill -0 $3 2> /dev/null; }; do sleep 0.1; done
  [ $((SECONDS - t0)) -lt 2 ] || log "$1 after $((SECONDS - t0)) s (load $(cut -d' ' -f1 /proc/loadavg))"; [ -S $1 ]; }
await_socket /dev/socket/property_service 60 $PS || { log "no property service ($(kill -0 $PS 2> /dev/null && echo "still starting after 60 s" || echo "ended"))"; exit 1; }
ln -s property_service /dev/socket/property_service_for_system
ENV=(); while read -r k n v; do [ "$k" = export ] && ENV+=("$n=$v"); done < $DV/init.environ.rc
E0=(env -i PATH=/system/bin HOME=$V/home "${ENV[@]}")
env -i PATH=/system/bin /system/bin/logd 2>> $AHL_LOG/device.log &
# its sockets before any other service logs (init makes them before logd starts): a line of an earlier writer was dropped
await_socket /dev/socket/logdw 60 || log "no logd socket"
"${E0[@]}" /apex/com.android.sdkext/bin/derive_classpath $WP/classpath.env 2>> $AHL_LOG/device.log
# aconfigd.rc: the flag storage the services read (/metadata/aconfig; platform-init for the system's flags, init for the
# mainline modules'); maps and boot in WP, links to them where aconfigd writes; its overrides, flags, stay its own
mkdir -p $V/metadata/aconfig/flags $WP/aconfig/maps $WP/aconfig/boot; ln -s $WP/aconfig/maps $WP/aconfig/boot $V/metadata/aconfig/
world_link $V/metadata /metadata
"${E0[@]}" /system/bin/aconfigd-system platform-init 2>> $AHL_LOG/device.log || log "aconfigd-system platform-init: rc $?"
"${E0[@]}" /apex/com.android.configinfrastructure/bin/aconfigd-mainline init 2>> $AHL_LOG/device.log || log "aconfigd-mainline init: rc $?"
CP=(); while read -r k n v; do [ "$k" = export ] && CP+=("$n=$v"); done < $WP/classpath.env
# init's environment, which its services inherit (box.sh hal)
printf '%s\n' "${ENV[@]}" "${CP[@]}" > $WP/environ
# The boot image: a device's zygote relocates it once per boot to a random address and every app shares those pages; here
# every app has a zygote of its own, which would relocate a copy of its own. So it is relocated once per start of the world,
# at a random address in ART's range (relocate_boot_image, ART APEX), into a view BI at the ART APEX data's place, where
# odrefresh writes a device's boot image; the broker and every zygote load it there without relocating it (-Xnorelocate)
# and share its pages. Without it (an error) each relocates its own
BI=${AHL_VIEW}boot; mkdir -p $BI; rm -rf $AHL_SYS/misc/apexdata/com.android.art/dalvik-cache; ln -s $BI $AHL_SYS/misc/apexdata/com.android.art/dalvik-cache
t=$(date +%s%N); unset AHL_BOOT_IMAGE; BO=()
if AHL_BOOT_IMAGE=$("${E0[@]}" "${CP[@]}" /apex/com.android.art/bin/relocate_boot_image /data/misc/apexdata/com.android.art/dalvik-cache 2>> $AHL_LOG/device.log) \
  && [ -n "$AHL_BOOT_IMAGE" ]; then export AHL_BOOT_IMAGE; BO=(-Ximage:$AHL_BOOT_IMAGE -Xnorelocate); log "boot image: relocated in $(( ($(date +%s%N) - t) / 1000000 )) ms"
  # what odsign sets on a device once odrefresh's boot image is checked: AndroidRuntime trusts the ART APEX's data then
  # (the zygotes', whose view lacks it: libahl_d_appzygote)
  "${E0[@]}" /system/bin/setprop odsign.verification.success 1 || log "boot image: setprop: rc $?"
else unset AHL_BOOT_IMAGE; log "boot image: not relocated, each process relocates its own"; fi
# every process finds its own service manager socket at the same path: fd 5; libbinder 0007 goes on without kernel binder
# where it exists. The broker is the service manager itself: its fd 5 only marks the path.
: > $V/marker; ln -s /proc/self/fd/5 /dev/socket/rpc_servicemanager
# the broker keeps the environment it was started with: the desktop session (WAYLAND_DISPLAY, XDG_RUNTIME_DIR, the session
# bus, the language) and AHL_*; on top the device's init environment; no glibc loader variables (the bionic linker reads
# LD_PRELOAD and LD_LIBRARY_PATH too). Preloaded for the broker alone (AHL_PRELOAD_ONCE): thread priorities without rights
# (libahl_d_prio), and the world's symlinks above with /data/app as the mount points they are on a device (AHL_PATHS,
# jni/ahlpath.c: realpath of a path in them stays under them; StorageManager.getUuidForPath, the PackageManager's APEX scan
# and ConnectivityService's resources app all compare canonical paths).
# SELinux decisions of its service manager role by AOSP's compiled policy, in system_server's domain (AHL_SELINUX_*,
# external-selinux-0001); the processes it starts do not inherit them (their environment is made anew).
# PATH: the broker starts glibc helpers (box.sh), which use the host's or runtime's /usr/bin.
# AHL_DESKTOP_HOME: the desktop user's home, where fontconfig finds the user's fonts and configuration (ahl.DesktopLook).
# the GPU of system_server's own windows (hwui's RenderThread): a render server of its own (render-server.sh), at
# /dev/socket/venus
. $B/render-server.sh; render_server $V/venus || exit 1; ln -s $V/venus/vtest /dev/socket/venus
# Vulkan: the hardware features android.hardware.vulkan.level, .version and .compute of what Vulkan in the world has
# (Mesa's Venus over this render server: the desktop's GPU), asked in the world before the PackageManager reads them
# (ahl_vulkan_features, as CTS's VulkanFeaturesTest derives them); none without a device or with CPU devices only
timeout 20 "${E0[@]}" /system/bin/ahl_vulkan_features > $V/vulkan 2>> $AHL_LOG/device.log || log "vulkan: not asked (rc $?)"
f=; for k in level version compute; do n=$(sed -n "s/^$k //p" $V/vulkan)
  [ -n "$n" ] && [ "$n" -ge 0 ] && f="$f    <feature name=\"android.hardware.vulkan.$k\" version=\"$n\" />\n"; done
[ -n "$f" ] && { mkdir -p $WP/product/etc/permissions; printf "<permissions>\n$f</permissions>\n" > $WP/product/etc/permissions/android.hardware.vulkan.xml; }
log "vulkan: $(tr '\n' ';' < $V/vulkan)"
# OpenGL ES: ro.opengles.version of what GLES in the world has (ANGLE on Venus over this render server), asked in the world
# before system_server reads it (ahl_gles_version, the highest context version as CTS's OpenGlEsVersionTest finds it), and
# the feature android.hardware.opengles.aep where GLES has the Android extension pack; neither where no context can be made
timeout 20 "${E0[@]}" /system/bin/ahl_gles_version > $V/gles 2>> $AHL_LOG/device.log || log "gles: not asked (rc $?)"
n=$(sed -n 's/^version \([0-9]*\)$/\1/p' $V/gles)
[ -z "$n" ] || "${E0[@]}" /system/bin/setprop ro.opengles.version $n || log "gles: setprop: rc $?"
grep -qx 'aep 1' $V/gles && { mkdir -p $WP/product/etc/permissions
  printf '<permissions>\n    <feature name="android.hardware.opengles.aep" />\n</permissions>\n' > $WP/product/etc/permissions/android.hardware.opengles.aep.xml; }
log "gles: $(tr '\n' ';' < $V/gles) ro.opengles.version $(env -i /system/bin/getprop ro.opengles.version)"
# the reader (box.sh reader): keeps a read-only descriptor the broker hands to an app of another uid group read only; the
# broker asks it (AHL_READER) and puts a copy too big for a memfd in AHL_READER_COPIES. It ends with this sandbox
mkdir -p ${AHL_VIEW}reader ${AHL_VIEW}copies; export AHL_READER=${AHL_VIEW}reader/sock AHL_READER_COPIES=${AHL_VIEW}copies
bash $B/box.sh reader $AHL_READER >> $AHL_LOG/reader.log 2>&1 < /dev/null &
# The broker's process alone holds the lock AHL_RUN/alive.lock (its fd 6; its children do not inherit it) while it lives:
# its sockets stay behind when it crashes, and this sandbox takes a while to end then. A command of that time sees that no
# broker serves, waits for the end and starts the next one (ahl start_broker).
( flock 6; exec env -u LD_LIBRARY_PATH LD_PRELOAD=/system/lib64/libahl_d_prio.so AHL_PRELOAD_ONCE=1 "AHL_PATHS=$PATHS:/data/app=$(readlink -f $AHL_REG)" AHL_DESKTOP_HOME=$HOME HOME=$V/home "${ENV[@]}" "${CP[@]}" \
  PATH=/usr/bin:/system/bin AHL_B=$B AHL_N=$(readlink -f $T/own) \
  AHL_SELINUX_POLICY=/vendor/etc/selinux/precompiled_sepolicy AHL_SELINUX_CONTEXT=u:r:system_server:s0 \
  /system/bin/app_process64 "${BO[@]}" -Djava.class.path=$B/broker.dex /system/bin ahl.D broker $AHL_RUN/sock 5< $V/marker ) 6> $AHL_RUN/alive.lock &
bp=$!; wait -n $bp $PS || true
# a reboot of the world (AHL Settings' «Restart»: IPowerManager.reboot, sys.powerctl "reboot,REASON"): ahl starts it anew
# after this one (AHL_RUN/restart: the reason)
case $("${E0[@]}" /system/bin/getprop sys.powerctl) in reboot,ahl-*) p=$("${E0[@]}" /system/bin/getprop sys.powerctl); echo "${p#reboot,ahl-}" > $AHL_RUN/restart; log "sys.powerctl: $p";; esac
# init's shutdown: the property service ends with sys.powerctl (ShutdownThread's last step, `ahl stop`); then the broker
# gets SIGTERM, as init sends its services, and 5 s
if kill -0 $bp 2> /dev/null; then log "sys.powerctl: the broker ends"; kill -TERM $bp; for i in $(seq 50); do kill -0 $bp 2> /dev/null || break; sleep 0.1; done; fi
log "the broker ended, ending the sandbox"
# A portal sub-sandbox with its pid namespace inside this one (an app's, box.sh appzygote) ends by itself now (its spawn is
# gone: fd 200), and its bwrap reports that to the bwrap outside that waits for it. Killed from here, its bwrap cannot: the
# one outside waited for ever, an orphan of the user's session. At most 5 s
ns=$(readlink /proc/self/ns/pid)
for i in $(seq 50); do o=; for p in /proc/[0-9]*/ns/pid; do q=$(readlink $p 2> /dev/null) && [ "$q" != "$ns" ] && o=1 && break; done; [ -z "$o" ] && break; sleep 0.1; done
kill -KILL -1 2> /dev/null || true   # every process of this sandbox's pid namespace, not this shell

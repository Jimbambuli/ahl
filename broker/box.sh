#!/bin/bash
# The sandboxes of the Android world's processes beside the broker, started by the broker (ahl.Hals, ahl.SystemZygote) and by the
# command line (ahl). Natively each is a bwrap sandbox with the device's layout; in a Flatpak a portal sub-sandbox, in which the
# same role runs again (ROLE-in) and makes the device's paths as symlinks in its own root; the tree is at /app/ahl there.
#   box.sh hal SOCK UID PROGRAM ARG...   a native process of the Android world (ahl.Hals), see below
#   box.sh appzygote PACKAGE UID SOCK    an app's sandbox with AOSP's zygote (ahl.SystemZygote), see below
#   box.sh am [cmd] COMMAND...           the shell client (ahl.Shell), uid 2000, only the shell's socket, see below
#   box.sh reader SOCK                   the reader (device-world.sh), read-only views of the storage and the apps' data, see below
# env: AHL_TREE (the tree, default: the directory above this script), AHL_B (broker component, default: this script's), AHL_N (native component: ahl_audio_pipewire, ahl_vaapi, ahl_camera, ahl_sensors, ahl_bluetooth, ahl_location, ahl_modem, ahl_fprint, ahl_nfc),
#   AHL_RUN or AHL_HOME (the data directory, layout.sh), AHL_PIPEWIRE (the desktop's PipeWire for the audio and the camera helper), AHL_PULSE (its PulseAudio, where that has the sound)
set -e; [ -n "$AHL_BOX_TRACE" ] && set -x   # AHL_BOX_TRACE=1: every role traced into its log (debugging)
role=$1; shift; IN= FP= ARGS=("$@")
if [ -f /.flatpak-info ]; then FP=1 W=/app/ahl
  export AHL_TREE=${AHL_TREE:-$W} AHL_B=${AHL_B:-$W/broker} AHL_N=${AHL_N:-$W/own}
  case $role in am-in|hal-in|appzygote-in|reader-in) role=${role%-in}; IN=1;; esac   # the same roles inside their sub-sandbox
fi
export AHL_B=${AHL_B:-$(cd "$(dirname "$0")" && pwd)}
. $AHL_B/layout.sh; [ -n "$AHL_RUN$AHL_HOME" ] || export AHL_HOME=$(ahl_home)
ahl_layout ${AHL_RUN:+${AHL_RUN%/*}} $AHL_RUN; [ -n "$AHL_RUN" ] || ahl_layout $AHL_HOME   # the data directory (layout.sh)
B=$AHL_B R=$AHL_RUN
# the real path of the data directory, as a sub-sandbox has it
[ -n "$IN" ] || { [ -n "$AHL_REAL" ] && [ "$AHL_REAL" -ef $AHL_HOME ]; } || export AHL_REAL=$(readlink -f $AHL_HOME)
# view DIR VIEW (in a Flatpak): DIR as a view of its own (layout.sh), so that a portal call costs no descriptor per path; DIR a link there
view() { [ -L $1 ] || { [ ! -e $2 ] || rm -rf $2; [ ! -d $1 ] || mv -T $1 $2; }; [ -d $2 ] || mkdir -p $2; [ $1 -ef $2 ] || ln -sfn $2 $1; }
# the variables a sub-sandbox gets: --env options into fs
envs() { local v; for v in $(compgen -e); do [[ $v != AHL_* ]] || fs+=("--env=$v=${!v}"); done; }
# init.rc's nofile limit, as device-world.sh (a portal sub-sandbox has the portal's, not the broker's)
nofile() { ulimit -Sn 32768 2> /dev/null || ulimit -Sn hard; }
DV=$(readlink -f ${AHL_TREE:-$(cd "$(dirname "$0")/.." && pwd)}/device) DW=$R/device
# aconfigd's flag storage, read only in every process as on a device, else an app reads no flag of the new storage
# WP: what every sandbox reads as one read-only view (device-world.sh), with the property area and the sockets as views (a portal call takes a descriptor per path)
WP=${AHL_VIEW}pub AC=${AHL_VIEW}pub/aconfig P=${AHL_VIEW}props LW=${AHL_VIEW}logdw PS=${AHL_VIEW}propsv
acb=(--ro-bind-try $AC/maps /metadata/aconfig/maps --ro-bind-try $AC/boot /metadata/aconfig/boot)   # natively (bwrap)
acl=($AC/maps /metadata/aconfig/maps $AC/boot /metadata/aconfig/boot)                              # in a portal sub-sandbox (links)
# init's PATH on a device; /bin links to /system/bin there, as bionic's popen and system run /bin/sh where it exists
DP=/product/bin:/apex/com.android.runtime/bin:/apex/com.android.art/bin:/apex/com.android.virt/bin:/system_ext/bin:/system/bin:/system/xbin:/odm/bin:/vendor/bin:/vendor/xbin
# box.sh hal SOCK UID PROGRAM ARG...: an unchanged program of the device build (bionic) as uid UID in a sandbox of its own with the
# device's layout, the broker's service manager socket SOCK at /dev/socket/rpc_servicemanager; no network, nothing of the user.
if [ "$role" = hal ]; then
  sock=$1 uid=$2; shift 2
  # a native service of init's group graphics gets a render server of its own instead of /dev/dri (natively it ends with this process)
  VS=; if [ -n "$AHL_HAL_GPU" ] && [ -z "$IN" ]; then
    . $B/render-server.sh; VS=${sock##*/} VS=${AHL_VIEW}venus-${VS%.sock}; render_server_start $VS; export AHL_VENUS_SOCK=$VS/vtest
  fi
  # a service's /data directory that init.rc or AHL_HAL_DATA names: its own, kept in the world's /data (/data/app: the registry, read only); hr: where it is
  hr() { local x; for x in $AHL_SHARED; do [ /data/$x = $1 ] && { echo $AHL_REAL/${x##*/}; return; }; done; echo $AHL_SYS${1#/data}; }
  hd=(); for a in "$@" $AHL_HAL_DATA; do [ "${a#/data/}" != "$a" ] && [ $a != /data/app ] && { [ -n "$IN" ] || mkdir -p $(hr $a); } && hd+=($a); done
  hc=; [ "${AHL_HAL_DATA/\/data\/app/}" != "$AHL_HAL_DATA" ] && hc=$(readlink -f $AHL_REG)
  # a service init lets reach all of /data (AHL_HAL_ALL_DATA: artd): the world's /data, the registry, the apps' data and the shared directories
  ad=(); [ -n "$AHL_HAL_ALL_DATA" ] && { ad=($(readlink -f $AHL_SYS) $(readlink -f $AHL_REG) $(readlink -f $AHL_APPS)); for a in $AHL_SHARED; do ad+=($AHL_REAL/${a##*/}); done; }
  # init's sockets of a service (AHL_HAL_SOCKETS): made in its sandbox at /dev/socket/NAME before its program runs (android_get_control_socket
  # compares that path), in a directory of the world's; a service of init's group inet (AHL_HAL_NET) has the network
  sd=; is=(); if [ -n "$AHL_HAL_SOCKETS" ]; then sv=${sock##*/} sv=${sv%.sock}; sd=${AHL_VIEW}init-${sv#hal-}; is=(/system/bin/ahl_init_sockets $AHL_HAL_SOCKETS --)
    [ -z "$IN" ] && { mkdir -p $sd; for n in $AHL_HAL_SOCKETS; do ln -sfn $sd/${n%%:*} $DW/socket/${n%%:*}; done; }; fi
  # a service that signals every uid's processes or tells them by their pid (AHL_HAL_PIDS: lmkd, tombstoned) is in the world's pid namespace with its /proc, every other in
  # one of its own; all have the property service's socket and set what AOSP's policy lets their domain set
  un=(--unshare-all --hostname localhost) pr=(--proc /proc) fp=--expose-pids
  [ -n "$AHL_HAL_PIDS" ] && un=(--unshare-ipc --unshare-uts --hostname localhost --unshare-net --unshare-cgroup-try) pr=(--bind /proc /proc) fp=--share-pids
  hn=(); [ -n "$AHL_HAL_NET" ] && hn=(--share-net)
  # the Codec2 HAL (AHL_HAL_VAAPI): its VA-API helper (glibc, outside the sandbox, with /dev/dri) starts it with the control socket at
  # fd 9 and ends with it; without the helper the HAL lists no decoders
  va=(); [ -n "$AHL_HAL_VAAPI" ] && [ -z "$IN" ] && [ -x $AHL_N/bin/ahl_vaapi ] && va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH $AHL_N/bin/ahl_vaapi 9)
  # the audio HAL (AHL_HAL_AUDIO): its audio helper (glibc, outside the sandbox: PipeWire, or PulseAudio where
  # that has the sound, only what the launcher names) starts it with its socket at fd 9; without the helper every stream plays to nothing
  [ -n "$AHL_HAL_AUDIO" ] && [ -z "$IN" ] && [ -x $AHL_N/bin/ahl_audio_pipewire ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH -u PIPEWIRE_REMOTE ${AHL_PIPEWIRE:+PIPEWIRE_REMOTE=$AHL_PIPEWIRE} $AHL_N/bin/ahl_audio_pipewire 9)
  [ -n "$AHL_HAL_AUDIO" ] && [ -z "$IN" ] && [ -n "$AHL_PULSE" ] && [ -x $AHL_N/bin/ahl_audio_pulse ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH PULSE_SERVER=unix:$AHL_PULSE $AHL_N/bin/ahl_audio_pulse 9)
  # the camera HAL (AHL_HAL_CAMERA): its camera helper (glibc, outside the sandbox: PipeWire, the camera portal) starts it with the socket
  # of its capture devices at fd 9; without the helper the HAL has no cameras
  [ -n "$AHL_HAL_CAMERA" ] && [ -z "$IN" ] && [ -x $AHL_N/bin/ahl_camera ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH -u PIPEWIRE_REMOTE ${AHL_PIPEWIRE:+PIPEWIRE_REMOTE=$AHL_PIPEWIRE} $AHL_N/bin/ahl_camera 9)
  # the sensors HAL (AHL_HAL_SENSORS): its sensors helper (glibc, outside: iio-sensor-proxy) starts it with the sensors' socket at fd 9; the
  # list is what the world started with (DW/sensors); without the helper the HAL has no sensors
  [ -n "$AHL_HAL_SENSORS" ] && [ -z "$IN" ] && [ -x $AHL_N/bin/ahl_sensors ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH $AHL_N/bin/ahl_sensors 9 "$(cat $DW/sensors 2> /dev/null)")
  # ahl.bluetooth (AHL_HAL_BLUETOOTH): its Bluetooth helper (glibc, outside: the desktop's BlueZ) starts it with its socket at fd 9; without
  # the helper the world has no Bluetooth. The pairings this world made (the only ones an app may remove) are kept in AHL_BLUETOOTH_BONDS
  [ -n "$AHL_HAL_BLUETOOTH" ] && [ -z "$IN" ] && [ -x $AHL_N/bin/ahl_bluetooth ] && mkdir -p $AHL_SYS/misc/ahl_bluetooth &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH AHL_BLUETOOTH_BONDS=$AHL_SYS/misc/ahl_bluetooth/bonds $AHL_N/bin/ahl_bluetooth 9)
  # the GNSS HAL (AHL_HAL_LOCATION): its location helper (glibc, outside: the place set by hand, the location portal) starts it with its
  # socket at fd 9; without the helper the HAL does not start and the GPS provider has no location
  [ -n "$AHL_HAL_LOCATION" ] && [ -z "$IN" ] && [ -x $AHL_N/bin/ahl_location ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH AHL_LOCATION_CONF=$AHL_SYS/system/ahl-location $AHL_N/bin/ahl_location 9)
  # the radio HAL (AHL_HAL_MODEM): its modem helper (glibc, outside: ModemManager) starts it with its socket at fd 9; without the helper the
  # world has no telephony
  [ -n "$AHL_HAL_MODEM" ] && [ -z "$IN" ] && [ -x $AHL_N/bin/ahl_modem ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH $AHL_N/bin/ahl_modem 9)
  # the fingerprint HAL (AHL_HAL_FPRINT): its fingerprint helper (glibc, outside: fprintd) starts it with its socket at fd 9; without the
  # helper the world has no reader and the HAL reports its sensor unavailable
  [ -n "$AHL_HAL_FPRINT" ] && [ -z "$IN" ] && [ -x $AHL_N/bin/ahl_fprint ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH $AHL_N/bin/ahl_fprint 9)
  # the NFC HAL (AHL_HAL_NFC): its NFC helper (glibc, outside: pcscd, the only process of the world that talks to it) starts it with its
  # socket at fd 9; without the helper no tag is ever there
  [ -n "$AHL_HAL_NFC" ] && [ -z "$IN" ] && [ -x $AHL_N/bin/ahl_nfc ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH $AHL_N/bin/ahl_nfc 9)
  # init's environment of its services: artd and the dex2oat it runs read BOOTCLASSPATH and DEX2OATBOOTCLASSPATH from it
  ie=(); mapfile -t ie < $WP/environ
  # its SELinux domain as init gives it (AHL_HAL_DOMAIN): its own checks (keystore2's) are AOSP's policy's decisions in it
  [ -n "$AHL_HAL_DOMAIN" ] && ie+=(AHL_SELINUX_POLICY=/vendor/etc/selinux/precompiled_sepolicy AHL_SELINUX_CONTEXT=$AHL_HAL_DOMAIN)
  # SurfaceFlinger draws the buffers of every app: minigbm asks its GPU driver before it takes one
  [ -z "$AHL_HAL_COMPOSES" ] || ie+=(MINIGBM_IMPORT_CHECKS_GPU=1)
  # thread priorities without rights as in the broker; with "capabilities CHOWN" also a change of owner the sandbox cannot represent; system programs only (a vendor namespace does not reach /system/lib64)
  # In a Flatpak also its uid (jni/ids_device.c), which the portal does not map
  pl=; if [ "${1#/vendor/}" = "$1" ]; then pl=${FP:+/system/lib64/libahl_d_ids.so:}/system/lib64/libahl_d_prio.so${AHL_HAL_CHOWN:+:/system/lib64/libahl_d_owner.so}
  else pl=${FP:+/vendor/lib64/libahl_d_ids.so}; [ -z "$AHL_HAL_CAMERA" ] || pl=${pl:+$pl:}/vendor/lib64/libahl_v4l2.so; fi   # (the camera HAL's capture devices, above)
  [ -z "$pl" ] || ie+=(LD_PRELOAD=$pl); [ -z "$FP" ] || ie+=(AHL_UID=$uid)
  # the composer (AHL_HAL_DISPLAY): its display is the desktop's Wayland socket (absent: no windows) and the broker's sockets for input and tasks
  wl=; if [ -n "$AHL_HAL_DISPLAY" ]; then
    wl=$WAYLAND_DISPLAY; [ -n "$wl" ] && [ "${wl#/}" = "$wl" ] && wl=$XDG_RUNTIME_DIR/$wl
    if [ -S "$wl" ]; then [ -z "$FP" ] && ie+=(WAYLAND_DISPLAY=/run/ahl/wayland) || ie+=(WAYLAND_DISPLAY=$wl); else wl=; fi
  fi
  [ -z "$VS" ] || [ -n "$FP" ] || render_server_ready $VS || exit 1   # (its socket is bound by its path; a sub-sandbox has its directory and waits itself, below)
  if [ -z "$FP" ]; then
    hb=(--ro-bind $DV/system /system --ro-bind $DV/vendor /vendor --ro-bind $WP/product /product --symlink system/system_ext /system_ext --symlink /system/bin /bin "${pr[@]}" --dev /dev)
    [ -n "$sd" ] && hb+=(--bind $sd /dev/socket)
    for a in "${hd[@]}"; do hb+=(--bind $(hr $a) $a); done; [ -n "$hc" ] && hb+=(--ro-bind $hc /data/app)
    [ -n "${ad[*]}" ] && { hb+=(--bind ${ad[0]} /data --dir /mnt/expand); for a in "${ad[@]:1}"; do hb+=(--bind $a $a); done; }   # /mnt/expand: init.rc's, empty (no adopted storage; artd's cleanup looks into it)
    # /dev/hwbinder as on a device without HIDL services: libhidl only checks it is there (keystore2 dereferences a null manager without it)
    hb+=(--ro-bind $DV/apex /apex --ro-bind $WP/linkerconfig /linkerconfig --bind-try $DW/socket/logdw /dev/socket/logdw --dev-bind /dev/null /dev/hwbinder)
    hb+=("${acb[@]}" --ro-bind $P /dev/__properties__ --bind $sock /dev/socket/rpc_servicemanager --unshare-user --disable-userns --uid $uid --gid $uid)
    [ -n "$AHL_HAL_PIDS" ] || hb+=(--dev-bind-try /dev/udmabuf /dev/udmabuf)   # (lmkd and tombstoned have no graphics buffers)
    [ -n "$VS" ] && hb+=(--bind $VS/vtest /dev/socket/venus)
    hb+=(--bind $DW/socket/property_service /dev/socket/property_service)
    [ -n "$AHL_HAL_PIDS" ] && [ -n "$AHL_TEST_MEMINFO" ] && hb+=(--ro-bind $AHL_TEST_MEMINFO /proc/meminfo)   # a test's meminfo for lmkd (tests/smoke/lmkdswap.sh), never set otherwise
    [ -n "$AHL_HAL_DISPLAY" ] && hb+=(--bind ${AHL_VIEW}desktop /dev/socket/desktop)
    [ -n "$wl" ] && hb+=(--bind $wl /run/ahl/wayland)
    he=(); for v in "${ie[@]}"; do he+=(--setenv "${v%%=*}" "${v#*=}"); done   # after --clearenv (bwrap applies them in order)
    exec "${va[@]}" bwrap --die-with-parent --new-session "${un[@]}" "${hn[@]}" --cap-drop ALL "${hb[@]}" --clearenv --setenv PATH $DP "${he[@]}" "${is[@]}" "$@"
  elif [ -z "$IN" ]; then   # a portal sub-sandbox, in which this role runs again
    # its pid namespace inside the broker's, as natively, so that the broker sees its processes (the socket's peer, Process.getUidForPid)
    fs=(--sandbox --watch-bus $fp --forward-fd=200 --forward-fd=5); [ -n "${hn[*]}" ] || fs+=(--no-network); [ -n "$sd" ] && ahl_expose $sd
    ahl_expose -ro $WP $P
    # /dev/udmabuf (natively bound in): a portal sub-sandbox has no device but /dev/dri's, so its descriptor is passed (minigbm's buffers)
    [ -z "$AHL_HAL_PIDS" ] && [ -c /dev/udmabuf ] && exec 7<>/dev/udmabuf && fs+=(--forward-fd=7)
    # logd's socket: a hard link in a view of its own (the world's /dev/socket has every service's init sockets)
    [ -S $DW/socket/logdw ] && { [ -S $LW/logdw ] || { mkdir -p $LW && ln -L $DW/socket/logdw $LW/logdw; } || [ -S $LW/logdw ]; } && ahl_expose $LW
    [ -n "$VS" ] && ahl_expose $VS
    # the property service's socket, as logd's
    { [ -S $PS/property_service ] || { mkdir -p $PS && ln -L $DW/socket/property_service $PS/property_service; } || [ -S $PS/property_service ]; } && ahl_expose $PS
    [ -n "$AHL_HAL_DISPLAY" ] && ahl_expose ${AHL_VIEW}desktop
    [ -n "$wl" ] && fs+=(--sandbox-flag=share-display "--env=WAYLAND_DISPLAY=$wl")
    for a in "${hd[@]}"; do ahl_expose $(hr $a); done; [ -n "$hc" ] && ahl_expose -ro $hc
    ahl_expose "${ad[@]}"
    envs
    [ -n "${va[*]}" ] && fs+=(--forward-fd=9)
    exec "${va[@]}" $B/spawn $sock - --retry flatpak-spawn "${fs[@]}" /bin/bash $B/box.sh $role-in "${ARGS[@]}"
  fi
  echo >&200   # it began (spawn --retry); the device's paths as symlinks in the sub-sandbox's own root and /dev
  nofile
  # its links, made at once below; those of /data with the mount points a device has (AHL_PATHS, jni/ahlpath.c: idmap2d writes only where the realpath is /data/resource-cache)
  L=($DV/system /system $DV/vendor /vendor $WP/product /product $DV/system/system_ext /system_ext $P /dev/__properties__ "${acl[@]}" $DV/apex /apex $WP/linkerconfig /linkerconfig)
  hp=; for a in "${hd[@]}"; do h=$(hr $a); L+=($h $a); hp+=:$a=$h; done
  [ -n "$hc" ] && L+=($hc /data/app) && hp+=:/data/app=$hc
  [ -n "$hp" ] && [ "${1#/vendor/}" = "$1" ] && ie+=(AHL_PATHS=${hp#:})
  [ -n "${ad[*]}" ] && L+=(${ad[0]} /data) && mkdir -p /mnt/expand   # (/mnt/expand: as above)
  # the HAL dies with the broker, as natively: fd 200 ends once the broker's spawn is gone and this shell then ends the HAL; the shell's end
  # alone does not (the sandbox's init stays), nor does the portal's --watch-bus (it misses a spawn whose bus ends first)
  [ -n "$sd" ] && L+=($sd /dev/socket)   # its sockets (above)
  L+=(/proc/self/fd/5 /dev/socket/rpc_servicemanager /dev/null /dev/hwbinder); [ -S $LW/logdw ] && L+=($LW/logdw /dev/socket/logdw)   # as above (no HIDL services); logd
  [ -e /proc/self/fd/7 ] && L+=(/proc/self/fd/7 /dev/udmabuf)   # its descriptor (above)
  [ -z "$AHL_VENUS_SOCK" ] || { . $B/render-server.sh; render_server_ready ${AHL_VENUS_SOCK%/vtest} || exit 1; L+=($AHL_VENUS_SOCK /dev/socket/venus); }   # its render server (above)
  L+=($PS/property_service /dev/socket/property_service)   # the property service (above)
  [ -n "$AHL_HAL_DISPLAY" ] && L+=(${AHL_VIEW}desktop /dev/socket/desktop)   # the composer's (above)
  # every process ends with this shell (also when --watch-bus signals it alone); in the world's pid namespace only its own children
  if [ -z "$AHL_HAL_PIDS" ]; then trap 'kill -KILL -1 2> /dev/null' EXIT INT TERM HUP
  else trap 'kill -KILL $(jobs -p) 2> /dev/null' EXIT INT TERM HUP; fi
  $B/links "${L[@]}" /system/bin /bin   # (DP above; box.sh itself runs by PATH, without /bin)
  $B/spawn - - env -i PATH=$DP "${ie[@]}" "${is[@]}" "$@" 200>&- &
  read -r -u 200 2> /dev/null &   # EOF or a reset: either is the broker's end (no message for it)
  wait -n; exit
fi
# box.sh appzygote PACKAGE UID SOCK (ahl.SystemZygote): the app's sandbox with AOSP's zygote in the device ART, unchanged; every process
# of the app is forked from it on ActivityManagerService's requests. The device's layout as for a native service, the app's broker socket
# SOCK as its service manager, its data at /data, every installed package's code read only at /data/app, its own render server, only
# its uid mapped, no capabilities; isolated processes' sockets at /dev/socket/isolated/UID. The packages of the system's partitions share
# one sandbox and zygote as on a device (AHL_APP_SHARED), and see the whole shared storage; any other app only its own Android/data,
# media and obb directories (MediaProvider decides the rest). The network only for an app of group inet (AHL_APP_NET). In a Flatpak the
# sandbox is a portal sub-sandbox (appzygote-in) with its /dev/socket as the directory SOCK.dev and the real paths of the app's code and
# data below /data's, as on a device (libnativeloader); the portal maps no uid, so libahl_d_appzygote reports the app's (AHL_UID, AHL_WORLD,
# AHL_DATA, AHL_CODE).
if [ "$role" = appzygote ]; then
  umask 077   # init's (init.cpp), which a device's zygote and every app process inherit: new files 0600, directories 0700
  pkg=$1 uid=$2 sock=$3; d=${AHL_APP_DIR:-$AHL_APPS/$pkg}; base=${sock%.sock}; muid=$uid; SH=(); PK=()
  if [ -n "$AHL_APP_SHARED" ]; then base=${sock%.uid}; muid=1000; SH=(AHL_UIDS=1); [ -n "$IN" ] || mapfile -t PK < "$AHL_APP_SHARED"; fi   # the list: outside (the sub-sandbox does not show it)
  # the other installed packages of the app's uid (a shared user id): their data beside the app's
  UP=(); for p in $AHL_APP_PACKAGES; do [ "$p" != "$pkg" ] && UP+=($p); done
  # an app of android.internal.PROPERTY_NO_APP_DATA_STORAGE (AHL_APP_NO_DATA) has no directories of its own, nor in the shared storage
  EP=$pkg; [ -z "$AHL_APP_NO_DATA" ] || EP=
  OWN="$EP ${UP[*]}"   # whose directories the app's processes make and remove entries in (jni/seal.h seal_sys_view)
  # their sandbox' directory is the uid's, no package's, so that one package's removal removes no other's data
  [ -n "$IN" ] || [ ${#UP[@]} = 0 ] || d=$AHL_APPS/uid-$uid
  # an app's directories of the shared storage, of all packages of its uid, live in one hidden directory SG (.nomedia) with Android/TYPE/PKG a
  # link there, so that a portal sub-sandbox shows them as one path; the broker sees them by the link's name, as the directory it is on a
  # device (jni/ahlpath.c: StorageManagerService.mkdirs uses the canonical path)
  SG=; [ -n "$AHL_APP_SHARED" ] || SG=$AHL_STORE/0/Android/.uid-$uid
  own() { if [ -n "$SG" ]; then echo $SG/$1/$2; else readlink -m $AHL_STORE/0/Android/$1/$2; fi; }   # (one that was a shared user id's)
  # the desktop's folders in the shared storage (AHL_FOLDERS), DF: their desktop paths, which the system's packages' sandbox shows
  folders() { local a x; DF=(); IFS=: read -r -a a <<< "$AHL_FOLDERS"; for x in "${a[@]}"; do DF+=("${x#*=}"); done; }
  # its /dev/socket in a portal sub-sandbox: a view (layout.sh), SOCK.dev a link to it
  S=${AHL_VIEW}dev-${base##*/}
  # the property area as the app's SELinux domain reads it on a device (device-world.sh views); the system's packages the whole area
  PV=$P; [ ${#SH[@]} = 0 ] && PV=${AHL_VIEW}props-${AHL_APP_DOMAIN:-untrusted_app}
  # the current profiles of each package (ART's ProfileSaver writes primary.prof there) as installd prepares them: AHL_APPS/PKG/prof, at
  # /data/misc/profiles/cur/0/PKG; its reference profile (artd's), read only, at /data/misc/profiles/ref/PKG; no other package's
  CP=misc/profiles/cur/0 RP=misc/profiles/ref
  # what an app passes through but neither lists nor changes (a device: root's 0751 tmpfs): natively 0111 mounts, in a portal sub-sandbox
  # directories the zygote makes 0111 (jni/appzygote_device.c) and which are their owner's again when the sandbox ends (ahl.HeldDir)
  PASS="data user_de/0 $CP $RP"
  ENV=(); while read -r k n v; do [ "$k" = export ] && ENV+=("$n=$v"); done < $DV/init.environ.rc; ENV+=(DOWNLOAD_CACHE=/data/cache)   # (as device-world.sh)
  while read -r k n v; do [ "$k" = export ] && ENV+=("$n=$v"); done < $WP/classpath.env
  # the partitions as mount points (AHL_PATHS, jni/ahlpath.c), so that a canonical path is below /product as on a device: MediaProvider hands out
  # the system's sounds only below /product/media. Natively all but the links within /system are mounts
  WL=/product=/system/product:/system_ext=/system/system_ext
  if [ -n "$IN" ]; then WL+=:/product=$(readlink -f $WP/product) r=$(readlink -f $DV)
    for e in system vendor apex odm oem; do WL+=:/$e=$r/$e; done
    WL+=:/product=$r/system/product:/system_ext=$r/system/system_ext:/linkerconfig=$(readlink -f $WP/linkerconfig); fi
  # AHL_ZYGOTE_PRELOAD=lazy: no preload of classes and resources, to measure what it costs and gives (tests/smoke/zygcost.sh), not a product setting
  LP=(); [ "$AHL_ZYGOTE_PRELOAD" = lazy ] && LP=(--enable-lazy-preload)
  # the boot image of this start, loaded where it is, not relocated, so that its clean pages are every zygote's; AHL_BOOT_IMAGE also tells libahl_d_appzygote odsign checked it
  BO=(); [ -z "$AHL_BOOT_IMAGE" ] || BO=(-Ximage:$AHL_BOOT_IMAGE -Xnorelocate)
  # /sys as an app domain reads it on a device: SY, the parts the kernel has, nothing else (no devices, interfaces, firmware tables). Natively a
  # read-only mount; a portal sub-sandbox has Flatpak's own /sys, which no mount may cover, so the zygote's Landlock layer (AHL_SYS) leaves only
  # those parts, natively too. For it the zygote gets a descriptor of the storage directory (AHL_STORE_FD), so that a file handed to an app opens
  # again by /proc/self/fd/N, as on a device, without a path to the storage
  SY=devices/system/cpu:kernel/mm/transparent_hugepage:devices/virtual/misc/hw_random:fs/fuse/features:fs/incremental-fs/features:kernel/mm/pgsize_migration
  if [ -n "$IN" ]; then   # the portal sub-sandbox (below): its paths, then the zygote as natively
    echo >&200   # it began (spawn --retry)
    nofile
    # /data (above): the data directory as the sub-sandbox has it, never the data directory itself (which has the file layout)
    [ ! -e $AHL_REAL/layout ] || { echo "box.sh: $AHL_REAL is the data directory itself" >&2; exit 1; }
    L=($DV/system /system $DV/vendor /vendor $WP/product /product $DV/apex /apex $DV/system/system_ext /system_ext $WP/linkerconfig /linkerconfig $PV /dev/__properties__
      /dev/null /dev/hwbinder "${acl[@]}" $DV/odm /odm $DV/oem /oem /system/bin /bin $S /dev/socket reg $AHL_REAL/app)
    for e in data user user_de misc system system_de cache; do [ ! -e $d/root/$e ] || L+=($d/root/$e $AHL_REAL/$e); done; L+=($AHL_REAL /data)
    # the shared storage: all of it for the system's packages (on a device their view is the volume's), else the app's own directories in an empty
    # skeleton. /storage/emulated is a symlink here, natively a mount point: AHL_PATHS (jni/ahlpath.c) makes it one (DownloadProvider rejects other paths)
    PL=/system/lib64/libahl_d_appzygote.so:/system/lib64/libahl_d_storage.so:/system/lib64/libahl_d_path.so AP=("AHL_PATHS=$WL") RO=(/storage/self /storage)
    if [ ${#SH[@]} -gt 0 ]; then L+=($AHL_STORE /storage/emulated $AHL_STORE $AHL_REAL/media)   # /data/media: below (natively)
      AP=(AHL_MNT_USER=1 "AHL_PATHS=$WL:/storage/emulated=$(readlink -f $AHL_STORE):/data/media=$(readlink -f $AHL_STORE)${AHL_FOLDERS:+:$AHL_FOLDERS}")
    else a=/storage/emulated/0/Android; mkdir -p /storage/self $a/{data,media,obb}; RO=($a/* $a ${a%/*} /storage/emulated "${RO[@]}")
      # (those links too are mount points for AHL_PATHS: natively they are)
      s=$(readlink -f $SG); for t in data media obb; do for p in $EP "${UP[@]}"; do L+=($SG/$t/$p $a/$t/$p); AP=("$AP:$a/$t/$p=$s/$t/$p"); done; done; fi
    $B/links "${L[@]}" /storage/emulated/0 /storage/self/primary /storage/self/primary /sdcard; chmod 0555 "${RO[@]}"; cd /
    [ ${#SH[@]} -gt 0 ] && exec {AHL_STORE_FD}< $AHL_STORE   # the system's packages have its path; an app's sandbox got the descriptor (below)
    for f in /proc/$$/fd/*; do n=${f##*/}; [ $n -gt 2 ] && [ $n != 200 ] && [ $n != 255 ] && [ $n != "$AHL_STORE_FD" ] && [ -e $f ] && exec {n}>&-; done   # nothing else inherited reaches the zygote
    CV=(AHL_DATA=$d/root AHL_CODE=$AHL_REAL/reg)   # libahl_d_appzygote's views of /data
    [ ${#SH[@]} -gt 0 ] || CV+=("AHL_OWN=$OWN")
    until [ -S $S/venus ]; do [ ! -e $S/venus.none ] || exit 1; sleep 0.01; done   # its render server, started beside this sandbox (below)
    $B/spawn - - env -i PATH=$DP "${ENV[@]}" "${SH[@]}" "${AP[@]}" "${CV[@]}" LD_PRELOAD=$PL AHL_ZYGOTE_SOCKETS=1 \
      AHL_UID=$muid AHL_WORLD=$DV AHL_SYS=$SY AHL_STORE_FD=$AHL_STORE_FD ${AHL_WEBVIEW_ADDRESS:+AHL_WEBVIEW_ADDRESS=$AHL_WEBVIEW_ADDRESS} ${AHL_BOOT_IMAGE:+AHL_BOOT_IMAGE=$AHL_BOOT_IMAGE} /system/bin/app_process64 -Xzygote "${BO[@]}" /system/bin --zygote --socket-name=zygote "${LP[@]}" < /dev/null > /dev/null 2>&1 200>&- &
    exec {AHL_STORE_FD}>&-   # the zygote's alone: this shell stays beside the app's processes
    read -r -u 200 2> /dev/null &   # it ends with the broker (box.sh hal); a reset is that end too, no message
    # then the app's processes as well: forked by the zygote, they would keep the sub-sandbox alive (also when --watch-bus signals this shell alone)
    trap 'cd /data; chmod 0700 $PASS 2> /dev/null; kill -KILL -1 2> /dev/null' EXIT INT TERM HUP
    wait -n; exit
  fi
  # natively: in a cgroup of its own (host.sh), and before the broker's processes the kernel's choice when memory ends, an app before the system's packages
  if [ -z "$FP" ]; then
    [ -z "$AHL_CGROUP" ] || { c=$AHL_CGROUP/app-$uid; mkdir -p $c && echo $AHL_APP_MEMORY > $c/memory.max; echo 0 > $c/cgroup.procs; } 2> /dev/null || true
    o=$(( $(< /proc/self/oom_score_adj) + ${AHL_APP_SHARED:+-100} + 200 )); echo $(( o > 1000 ? 1000 : o )) > /proc/self/oom_score_adj
  fi
  . $B/render-server.sh; render_server_start ${AHL_VIEW}venus-app-$uid   # ready below, when the sandbox takes its socket
  # /data/data holds user 0's credential protected data and /data/user/0 links to it, as in an app's mount namespace on a device (Zygote
  # isolateAppData), so that /data/data/PKG/... is the same file by either name; an older root's user/0 directory becomes data
  PD=$AHL_APPS/$pkg; mkdir -p $d $PD; d=$(readlink -f $d); export AHL_APP_DIR=$d   # the app's own directory (natively its data, in a Flatpak links to it)
  # no link of an app's own leads this start elsewhere (root/ is its /data: without Landlock's layer below AHL_OWN, and before it, its to change)
  for e in data user user_de user_de/0 misc misc/profiles misc/profiles/cur $CP $RP misc/apexdata misc/apexdata/com.android.art; do [ ! -L $d/root/$e ] || rm $d/root/$e; done
  X=(); for e in $PASS; do X+=($d/root/$e); done   # (data: below)
  mkdir -p $d/root/app $d/root/user $d/root/misc "${X[@]:1}"; [ -n "$FP$AHL_APP_NO_DATA" ] || mkdir -p $PD/ce $PD/de $PD/prof
  [ -d $d/root/user/0 ] && [ ! -L $d/root/user/0 ] && [ ! -e $d/root/data ] && mv -T $d/root/user/0 $d/root/data
  mkdir -p $d/root/data; for x in cache system_de; do [ -d $d/root/$x ] || mkdir -m 0555 $d/root/$x; done   # /data/cache and system_de are there, not for an app
  [ -L $d/root/user/0 ] || ln -s /data/data $d/root/user/0
  chmod 0700 "${X[@]}"
  # the world's global dalvik-cache (the code artd compiles for the apps on read-only partitions), read only at /data/dalvik-cache as on a device;
  # natively a mount point, in a portal sub-sandbox in /data's directory by its name (AHL_SHARED), older links and copies in the app's root go
  # (in the data directory by its name: AHL_SHARED)
  DC=$AHL_REAL/dalvik-cache
  if [ -n "$FP" ]; then [ ! -e $d/root/dalvik-cache ] && [ ! -L $d/root/dalvik-cache ] || rm -rf $d/root/dalvik-cache
  else [ -L $d/root/dalvik-cache ] && rm $d/root/dalvik-cache; mkdir -p $d/root/dalvik-cache; fi
  # the world's /data/misc/keychain, read only: the certificate blocklists and the user's CA certificates, which every app's Conscrypt reads
  KC=$AHL_REAL/keychain
  # the overlays' idmaps (/data/resource-cache), read only: ResourcesManager loads an enabled overlay by its idmap there; natively a mount point,
  # in a portal sub-sandbox in /data's directory by its name as dalvik-cache
  RC=$AHL_REAL/resource-cache
  # the WebView library's relro file, which the system's WebViewLoader writes and every app reads; natively a mount point, in a sub-sandbox a link
  SR=$AHL_REAL/shared_relro; SRO=-ro SRB=--ro-bind; [ -z "$AHL_APP_SHARED" ] || SRO= SRB=--bind
  # the boot image (above), read only where a device has the one odrefresh made; natively a mount point, in a sub-sandbox a link
  BD=; [ -z "$AHL_BOOT_IMAGE" ] || BD=$(readlink -f $AHL_SYS/misc/apexdata/com.android.art/dalvik-cache)
  L=(); for m in keychain:$KC shared_relro:$SR ${BD:+apexdata/com.android.art/dalvik-cache:$BD}; do l=$d/root/misc/${m%%:*}
    if [ -n "$FP" ]; then [ -L $l ] || [ ! -e $l ] || rm -rf $l; L+=(${m#*:} $l); else [ -L $l ] && rm $l; mkdir -p $l; fi; done
  [ ${#L[@]} = 0 ] || $B/links "${L[@]}"
  # the app's own directories of the shared storage, of each package of its uid, made before its sandbox shows them
  [ -z "$SG" ] || for t in data media obb; do [ ! -L $SG/$t ] || rm $SG/$t; done   # (as above)
  if [ ${#PK[@]} = 0 ]; then for t in data media obb; do for p in $EP "${UP[@]}"; do e=$AHL_STORE/0/Android/$t/$p
    if [ -n "$SG" ] && [ ! -L $e ]; then mkdir -p $e $SG/$t; mv -T $e $SG/$t/$p; ln -s ../.uid-$uid/$t/$p $e; fi
    e=$(own $t $p); [ ! -L $e ] || rm $e; mkdir -p $e; done; done; if [ -n "$SG" ]; then mkdir -p $SG; touch $SG/.nomedia
    find $SG -mindepth 2 \( -type l -o -type p -o -type s \) -delete; fi; fi   # what an app has made there before: as on a device none (jni/seal.h)
  if [ -n "$FP" ]; then
    # a portal call passes a descriptor per path and dbus-daemon takes 16 per message; a view of the data directory costs none, so the paths stay
    # few: every package's data is real directories in the root (place), the directories of several packages in one directory G
    # place DIR PKG: PKG's data as real directories in the root, so that their real paths are below /data's; DIR/ce, de and prof link there;
    # data elsewhere (an earlier layout) moves, none is overwritten; only from the package's own directory: what is in a root/ is an app's to
    # change, a link it puts in the place of its data must not name another app's
    # plain DIR: neither DIR nor a directory above it in the root is a link (without a process)
    plain() { local x=$d/root/$1; while [ "$x" != "$d/root" ]; do [ ! -L "$x" ] || return 1; x=${x%/*}; done; }
    place() { local k t s r o=
      for k in ce:data de:user_de/0 prof:$CP; do t=$d/root/${k#*:}/$2 s=$1/${k%%:*}; [ ! -L $t ] || rm $t
        [ -L $s ] && [ -d $t ] && plain ${k#*:} && [ $s -ef $t ] && continue   # there since an earlier start (told without a process: 60 packages at every start)
        [ -n "$o" ] || o=$(readlink -f $1)
        # a link that leads nowhere: its directory moved into G below, the data is in the root
        if [ -L $s ] && [ ! -e $s ]; then mkdir -p $t; ln -sfnT --relative $t $s; continue; fi
        # a start that ended between the move and the link below: the data is in the root; installd has made the directory anew since, which goes only when empty
        if [ -d $s ] && [ ! -L $s ]; then r=$o/${k%%:*}
          if [ -d $t ] && plain ${k#*:} && ! rmdir $t 2> /dev/null; then rmdir $s/cache $s/code_cache $s 2> /dev/null || true; [ -d $s ] || r=$t; fi
        elif [ ! -L $s ] && [ -d $t ] && plain ${k#*:}; then r=$t
        else r=$(readlink -f $s); fi   # (as above: a new world has 180 of them)
        case $r in $t|$o/${k%%:*}|$o/root/${k#*:}/$2) ;; *) echo "box.sh: $2: its data is not at $r" >&2; r=;; esac
        [ -L $s ] && [ "$r" = "$(readlink -f $t)" ] && [ ! -L $t ] && continue
        [ ! -d $t ] || [ "$r" = $t ] || rmdir $t 2> /dev/null || { echo "box.sh: $2: data at $t and $r" >&2; exit 1; }
        if [ -d "$r" ] && [ "$r" != $t ]; then { [ -w "${r%/*}" ] && [ -x "${r%/*}" ]; } || chmod u+wx "${r%/*}"; mv -T $r $t; else mkdir -p $t; fi
        ln -sfnT --relative $t $s; done; }
    group() { local p; mkdir -p $G; for p; do [ -L $AHL_APPS/$p ] || { [ -d $AHL_APPS/$p ] || [ -d $G/$p ] || mkdir -p $AHL_APPS/$p; [ ! -d $AHL_APPS/$p ] || mv -T $AHL_APPS/$p $G/$p; ln -s ${G#$AHL_APPS/}/$p $AHL_APPS/$p; }
      place $AHL_APPS/$p $p; done; }
    [ ${#PK[@]} = 0 ] && [ -n "$EP" ] && place $PD $pkg
    rm -rf $base.dev $S; mkdir $S; ln -s $S $base.dev
    # its socket is there when the sub-sandbox asks for it (appzygote-in); a process of the world's first, no child of this one, which becomes spawn
    ( ( render_server_ready ${AHL_VIEW}venus-app-$uid && ln ${AHL_VIEW}venus-app-$uid/vtest $S/venus || : > $S/venus.none ) & )
    fs=(--sandbox --watch-bus --expose-pids --forward-fd=200); ahl_expose $S $d/root; ahl_expose -ro $WP $PV $DC $KC $RC $BD; ahl_expose $SRO $SR
    SL=()   # the world's sockets it has
    # the broker sockets of the system's packages' uids: a view, SOCK a link to it
    if [ ${#PK[@]} = 0 ]; then ln $sock $S/rpc_servicemanager; else U=${AHL_VIEW}uid-${base##*/}; view $sock $U; ln -s $U $S/uid; mkdir $S/rpc_servicemanager; ahl_expose $U
      G=$d/pkg group "${PK[@]}"; ahl_expose $AHL_STORE; [ -S $DW/socket/property_service_apps ] && ln -L $DW/socket/property_service_apps $S/property_service
      folders; for f in "${DF[@]}"; do fs+=("--sandbox-expose-path=$f"); done; fi
    for n in logdw tombstoned_java_trace; do [ -S $DW/socket/$n ] && SL+=($DW/socket/$n); done
    if [ "$AHL_APP_NET" = 1 ]; then [ ! -S $DW/socket/fwmarkd ] || SL+=($DW/socket/fwmarkd); else fs+=(--no-network); fi
    [ ${#SL[@]} = 0 ] || ln -L -t $S "${SL[@]}"
    [ ! -S $DW/socket/tombstoned_crash_apps ] || ln -L $DW/socket/tombstoned_crash_apps $S/tombstoned_crash   # ahl.Crashes
    [ -S "$AHL_APP_SMAPS" ] && ln $AHL_APP_SMAPS $S/ahl_smaps
    [ -S "$AHL_APP_DNS" ] && ln $AHL_APP_DNS $S/dnsproxyd
    [ -S "$AHL_APP_LOGDR" ] && ln $AHL_APP_LOGDR $S/logdr
    [ -S "$AHL_APP_JDWP" ] && ln $AHL_APP_JDWP $S/jdwp-control
    ahl_expose -ro $AHL_REG
    [ -L $d/root/resource-cache ] || [ ! -d $d/root/resource-cache ] || { chmod u+w $d/root/resource-cache; rm -rf $d/root/resource-cache; }
    [ ! -L $d/root/resource-cache ] || rm $d/root/resource-cache
    if [ ${#UP[@]} -gt 0 ]; then G=$AHL_APPS/uid-$uid; group "${UP[@]}"; fi
    # their reference profiles: a view with links of the files, as artd left them (it replaces a file, never writes into one)
    V=${AHL_VIEW}ref-${base##*/}; [ ! -e $V ] || rm -rf $V; mkdir -p $V; ahl_expose -ro $V
    RL=(); RF=(); for p in $EP "${UP[@]}" "${PK[@]}"; do RL+=($V/$p); [ ! -d $AHL_SYS/$RP/$p ] || RF+=($AHL_SYS/$RP/$p); done   # one process for all of them
    if [ ${#RL[@]} -gt 0 ]; then mkdir "${RL[@]}"; [ ${#RF[@]} = 0 ] || cp -al -t $V "${RF[@]}" 2> /dev/null || true; ln -sfn -t $d/root/$RP "${RL[@]}"; fi
    [ -z "$SG" ] || ahl_expose $SG
    # the broker sockets of its isolated processes: a view, SOCK.iso a link to it
    if [ -d $base.iso ] || [ -L $base.iso ]; then I=${AHL_VIEW}iso-${base##*/}; view $base.iso $I; ln -s $I $S/isolated; ahl_expose $I; fi
    if [ ${#PK[@]} = 0 ]; then exec {AHL_STORE_FD}< $AHL_STORE; export AHL_STORE_FD; fs+=(--forward-fd=$AHL_STORE_FD); fi   # for the zygote's rule (above)
    envs
    exec $B/spawn - - --retry flatpak-spawn "${fs[@]}" /bin/bash $B/box.sh appzygote-in "${ARGS[@]}"
  fi
  data=(--bind $PD/ce /data/data/$pkg --bind $PD/de /data/user_de/0/$pkg --bind $PD/prof /data/$CP/$pkg) sm=(--bind $sock /dev/socket/rpc_servicemanager)
  if [ ${#PK[@]} = 0 ]; then [ -n "$EP" ] || data=()
  else data=() sm=(--bind $sock /dev/socket/uid --dir /dev/socket/rpc_servicemanager)   # the name libbinder looks for (ProcessState::init: is there a service manager socket); each process connects to its uid's (libahl_d_appzygote)
    sm+=(--bind-try $DW/socket/property_service_apps /dev/socket/property_service)   # (below)
    for p in "${PK[@]}"; do mkdir -p $AHL_APPS/$p/ce $AHL_APPS/$p/de $AHL_APPS/$p/prof
      data+=(--bind $AHL_APPS/$p/ce /data/data/$p --bind $AHL_APPS/$p/de /data/user_de/0/$p --bind $AHL_APPS/$p/prof /data/$CP/$p); done; fi
  net=() dns=(); [ "$AHL_APP_NET" = 1 ] && net=(--share-net) dns=(${AHL_APP_DNS:+--bind-try $AHL_APP_DNS /dev/socket/dnsproxyd} --bind-try $DW/socket/fwmarkd /dev/socket/fwmarkd)
  code=(--ro-bind $AHL_REG /data/app)
  [ ! -L $d/root/resource-cache ] || rm $d/root/resource-cache; [ ! -d $d/root/resource-cache ] || chmod u+w $d/root/resource-cache
  for p in "${UP[@]}"; do mkdir -p $AHL_APPS/$p/ce $AHL_APPS/$p/de $AHL_APPS/$p/prof
    data+=(--bind $AHL_APPS/$p/ce /data/data/$p --bind $AHL_APPS/$p/de /data/user_de/0/$p --bind $AHL_APPS/$p/prof /data/$CP/$p); done
  for p in $EP "${UP[@]}" "${PK[@]}"; do data+=(--ro-bind-try $AHL_SYS/$RP/$p /data/$RP/$p); done
  pass=() pm=(); for e in $PASS; do pass+=(--tmpfs /data/$e) pm+=(--chmod 0111 /data/$e); done
  iso=(); [ -d $base.iso ] && iso=(--bind $base.iso /dev/socket/isolated)
  st=(--dir /storage/self --symlink /storage/emulated/0 /storage/self/primary --symlink /storage/self/primary /sdcard)
  # the system's packages also the volume's lower file system at /data/media, where MediaProvider's FUSE daemon and its backup find it
  if [ ${#PK[@]} -gt 0 ]; then st+=(--bind $AHL_STORE /storage/emulated --bind $AHL_STORE /data/media); folders; for f in "${DF[@]}"; do st+=(--bind "$f" "$f"); done
  else for t in data media obb; do st+=(--dir /storage/emulated/0/Android/$t); for p in $EP "${UP[@]}"; do st+=(--bind $AHL_STORE/0/Android/$t/$p /storage/emulated/0/Android/$t/$p); done; done
    st+=(--chmod 0555 /storage/emulated/0/Android/data --chmod 0555 /storage/emulated/0/Android/media --chmod 0555 /storage/emulated/0/Android/obb)
    st+=(--chmod 0555 /storage/emulated/0/Android --chmod 0555 /storage/emulated/0 --chmod 0555 /storage/emulated); fi
  # the system's packages see a shared user id's directories in the storage as the links they are: libahl_d_path names what is in them by device paths
  pl=/system/lib64/libahl_d_appzygote.so:/system/lib64/libahl_d_storage.so:/system/lib64/libahl_d_path.so ap=(--setenv AHL_PATHS $WL)
  [ ${#PK[@]} -gt 0 ] && ap=(--setenv AHL_MNT_USER 1 --setenv AHL_PATHS "$WL:/storage/emulated=/storage/emulated${AHL_FOLDERS:+:$AHL_FOLDERS}")
  render_server_ready ${AHL_VIEW}venus-app-$uid || exit 1
  sys=(--tmpfs /sys); for p in ${SY//:/ }; do [ -e /sys/$p ] && sys+=(--ro-bind /sys/$p /sys/$p); done
  sys+=(--remount-ro /sys); exec {SF}< $AHL_STORE
  exec {SC}< $DW/app-seccomp.bpf   # the socket families of the product's sandbox (device-world.sh)
  # an app of a CTS test world: what adb's shell shares with it (run-as, /data/local/tmp) is the tree's test part, which the Flatpak does not have
  dbg=(); [ -z "$AHL_TEST_ADBD" ] || [ ! -f $DV/test/adbd/app.sh ] || . $DV/test/adbd/app.sh
  own=(); [ ${#PK[@]} -gt 0 ] || own=(--setenv AHL_OWN "$OWN")
  NE=(); for v in "${ENV[@]}"; do NE+=(--setenv "${v%%=*}" "${v#*=}"); done
  # no user namespaces below it, as Flatpak refuses them (the native services' and the reader's sandboxes too)
  exec bwrap --die-with-parent --new-session --unshare-all --hostname localhost --cap-drop ALL --unshare-user --disable-userns --uid $muid --gid $muid "${net[@]}" --seccomp $SC \
    --ro-bind $DV/system /system --ro-bind $DV/vendor /vendor --ro-bind $WP/product /product --ro-bind $DV/apex /apex --symlink system/system_ext /system_ext --symlink /system/bin /bin --ro-bind $WP/linkerconfig /linkerconfig \
    --ro-bind $DV/odm /odm --ro-bind $DV/oem /oem --proc /proc "${sys[@]}" --dev /dev --dev-bind /dev/null /dev/hwbinder --dev-bind-try /dev/udmabuf /dev/udmabuf --ro-bind $PV /dev/__properties__ "${acb[@]}" \
    --bind $d/root /data "${pass[@]}" --ro-bind-try $d/root/system /data/system --ro-bind $DC /data/dalvik-cache --ro-bind $KC /data/misc/keychain ${BD:+--ro-bind $BD /data/misc/apexdata/com.android.art/dalvik-cache} $SRB $SR /data/misc/shared_relro --ro-bind $RC /data/resource-cache "${code[@]}" "${data[@]}" "${pm[@]}" \
    "${sm[@]}" --bind-try $DW/socket/logdw /dev/socket/logdw --bind-try $DW/socket/tombstoned_java_trace /dev/socket/tombstoned_java_trace --bind-try $DW/socket/tombstoned_crash_apps /dev/socket/tombstoned_crash ${AHL_APP_SMAPS:+--bind-try $AHL_APP_SMAPS /dev/socket/ahl_smaps} ${AHL_APP_LOGDR:+--bind-try $AHL_APP_LOGDR /dev/socket/logdr} ${AHL_APP_JDWP:+--bind-try $AHL_APP_JDWP /dev/socket/jdwp-control} --bind ${AHL_VIEW}venus-app-$uid/vtest /dev/socket/venus "${dns[@]}" "${iso[@]}" "${st[@]}" "${dbg[@]}" \
    --chdir / --clearenv --setenv PATH $DP "${NE[@]}" --setenv LD_PRELOAD $pl "${ap[@]}" \
    --setenv AHL_ZYGOTE_SOCKETS 1 --setenv AHL_SYS $SY ${AHL_WEBVIEW_ADDRESS:+--setenv AHL_WEBVIEW_ADDRESS $AHL_WEBVIEW_ADDRESS} --setenv AHL_STORE_FD $SF "${own[@]}" ${AHL_APP_SHARED:+--setenv AHL_UIDS 1} ${AHL_BOOT_IMAGE:+--setenv AHL_BOOT_IMAGE $AHL_BOOT_IMAGE} /system/bin/app_process64 -Xzygote "${BO[@]}" /system/bin --zygote --socket-name=zygote "${LP[@]}" < /dev/null > /dev/null 2>&1
fi
# box.sh reader SOCK: the reader (jni/reader.c), one per world: a read-only descriptor the broker hands to an app of another uid group is the
# reader's descriptor of the same file, opened in its read-only view, so that no write, truncate, chmod or utimes through it works (EROFS). It
# serves the broker alone on SOCK and opens only below its roots, read only: the shared storage and its desktop folders, the apps' data, the
# registry, the device world and the copies' directory, not the world's /data (it has the keys). No network, no app code.
if [ "$role" = reader ]; then
  sock=$1; RO=($(readlink -f $AHL_STORE) $(readlink -f $AHL_APPS) $(readlink -f $AHL_REG) $(readlink -f $AHL_READER_COPIES)); FD=()
  IFS=: read -r -a fl <<< "$AHL_FOLDERS"; for f in "${fl[@]}"; do [ -d "${f#*=}" ] && FD+=("${f#*=}"); done
  AL=(/storage/emulated=${RO[0]} /data/data=${RO[1]}=ce /data/user_de/0=${RO[1]}=de)
  if [ -n "$IN" ]; then
    echo >&200   # it began (spawn --retry); it ends with the broker's world (box.sh hal)
    trap 'kill -KILL -1 2> /dev/null' EXIT INT TERM HUP
    $B/reader $sock "${RO[@]}" "${FD[@]}" $DV "${AL[@]}" 200>&- &
    read -r -u 200 2> /dev/null &
    wait -n; exit
  fi
  if [ -n "$FP" ]; then
    fs=(--sandbox --watch-bus --no-network --forward-fd=200); ahl_expose ${sock%/*}; ahl_expose -ro "${RO[@]}"
    for f in "${FD[@]}"; do fs+=("--sandbox-expose-path-ro=$f"); done
    envs
    exec $B/spawn - - --retry flatpak-spawn "${fs[@]}" /bin/bash $B/box.sh reader-in "${ARGS[@]}"
  fi
  rb=(); for d in "${RO[@]}" "${FD[@]}" $DV; do rb+=(--ro-bind "$d" "$d"); done
  exec bwrap --die-with-parent --new-session --unshare-all --unshare-user --disable-userns --cap-drop ALL --ro-bind /usr /usr --symlink usr/lib /lib \
    --symlink usr/lib64 /lib64 --symlink usr/bin /bin --proc /proc --dev /dev --ro-bind $B $B "${rb[@]}" --bind ${sock%/*} ${sock%/*} \
    $B/reader $sock "${RO[@]}" "${FD[@]}" $DV "${AL[@]}"
fi
# box.sh am [cmd] COMMAND...: the shell client (ahl.Shell): app_process64 with broker.dex in a sandbox of its own with a native service's
# layout, uid 2000 (in a Flatpak as libahl_d_appzygote reports it), no network, nothing of the user. Its /data is AHL_SHELL, where the broker
# puts the shell's socket; the shared storage as an app has it (MediaProvider decides for uid 2000), but the volume's Android/data and obb
# themselves, as vold binds them for a device's shell, and the installed APKs read only (/data/app). Standard input and output and the exit
# status are the command's; 68: there is no broker, nothing was done; 69: it ended meanwhile (ahl.D).
# box.sh adbd: AOSP's adbd in this very sandbox, only in a CTS test world: its program and what it has beyond the shell are the tree's test
# part (tests/cts/adbd, device/test/adbd), which the Flatpak does not have.
if [ "$role" = am ] || [ "$role" = adbd ]; then
  [ "$1" = cmd ] && shift
  SH=$AHL_SHELL; mapfile -t ie < <(cat $WP/environ 2> /dev/null)
  cl=(/system/bin/app_process64 -Djava.class.path=$B/broker.dex /system/bin ahl.D shell "$@")
  xb=() un=(--unshare-all --hostname localhost) pr=(--proc /proc); if [ "$role" = adbd ]; then [ -n "$AHL_TEST_ADBD" ] && [ -z "$FP" ] && [ -f $DV/test/adbd/box.sh ] || { echo "box.sh: no adbd here" >&2; exit 2; }
    . $DV/test/adbd/box.sh; fi
  se=(); for v in AHL_START_SIZE AHL_START_DEBUG AHL_START_ACTIVATION; do [ -n "${!v}" ] && se+=("$v=${!v}"); done   # of this start (ahl.Shell.launch)
  if [ -z "$IN" ]; then
    exec 9> $R/cmd.lock; flock -s 9   # the broker does not end meanwhile (ahl.DeviceLife)
    mkdir -p $SH
    # the command that started the broker (ahl: AHL_WAIT): until that one serves, or failed
    if [ -n "$AHL_WAIT" ]; then while [ $SECONDS -lt $AHL_WAIT ]; do [ -S $SH/broker.sock ] || [ -e "$AHL_FAILED" ] && break; sleep 0.05; done; fi
    [ -e "$AHL_FAILED" ] && exit 1
    [ -S $SH/broker.sock ] || { echo "box.sh: no broker ($SH/broker.sock)" >&2; exit 68; }
    mapfile -t ie < $WP/environ
    if [ -n "$FP" ]; then
      fs=(--sandbox --watch-bus --no-network --forward-fd=200); ahl_expose $SH $AHL_SYS/misc/profman; ahl_expose -ro $WP $P $AHL_REG   # the installed APKs and `pm snapshot-profile`'s files, a device's shell reads both
      [ -d $AHL_STORE/0/Android ] && ahl_expose $AHL_STORE/0/Android
      [ -S $LW/logdw ] && ahl_expose $LW   # logd's socket in a view of its own (role hal)
      [ -S $DW/socket/property_service_shell ] && { [ $SH/property_service -ef $DW/socket/property_service_shell ] || ln -fL $DW/socket/property_service_shell $SH/property_service; }
      envs
      exec $B/spawn - - --retry flatpak-spawn "${fs[@]}" /bin/bash $B/box.sh am-in "${ARGS[@]}"
    fi
    ne=(); for v in "${ie[@]}" "${se[@]}"; do ne+=(--setenv "${v%%=*}" "${v#*=}"); done
    exec bwrap --die-with-parent "${un[@]}" --cap-drop ALL --unshare-user --uid 2000 --gid 2000 \
      --ro-bind $DV/system /system --ro-bind $DV/vendor /vendor --ro-bind $DV/apex /apex --ro-bind $WP/linkerconfig /linkerconfig \
      "${pr[@]}" --dev /dev --dev-bind /dev/null /dev/hwbinder --ro-bind $P /dev/__properties__ "${acb[@]}" \
      --bind-try $DW/socket/logdw /dev/socket/logdw --bind-try $DW/socket/property_service_shell /dev/socket/property_service --ro-bind $B $B --bind $SH /data --bind $AHL_SYS/misc/profman /data/misc/profman --ro-bind $AHL_REG /data/app --bind $SH/broker.sock /dev/socket/rpc_servicemanager \
      --dir /storage/emulated/0 --bind-try $AHL_STORE/0/Android /storage/emulated/0/Android --dir /storage/self --symlink /storage/emulated/0 /storage/self/primary --symlink /storage/self/primary /sdcard \
      --chmod 0555 /storage/emulated/0 --chmod 0555 /storage/emulated --chmod 0555 /storage/self --chmod 0555 /storage \
      --symlink /system/bin /bin --chdir / --clearenv --setenv PATH $DP --setenv LD_PRELOAD /system/lib64/libahl_d_storage.so "${ne[@]}" "${xb[@]}" "${cl[@]}"
  fi
  echo >&200; exec 200>&-   # it began (spawn --retry)
  L=($DV/system /system $DV/vendor /vendor $DV/apex /apex $WP/linkerconfig /linkerconfig $P /dev/__properties__ /dev/null /dev/hwbinder $SH /data "${acl[@]}"
    /data/broker.sock /dev/socket/rpc_servicemanager /storage/emulated/0 /storage/self/primary /storage/self/primary /sdcard /system/bin /bin)
  [ -S $LW/logdw ] && L+=($LW/logdw /dev/socket/logdw)
  [ -S $SH/property_service ] && L+=(/data/property_service /dev/socket/property_service)
  [ -e $SH/app ] || L+=($(readlink -f $AHL_REG) $SH/app)
  [ -e $SH/misc/profman ] || L+=($(readlink -f $AHL_SYS/misc/profman) $SH/misc/profman)
  [ -d $AHL_STORE/0/Android ] && L+=($(readlink -f $AHL_STORE/0/Android) /storage/emulated/0/Android)
  mkdir -p /storage/emulated/0; $B/links "${L[@]}"
  chmod 0555 /storage/emulated/0 /storage/emulated /storage/self /storage
  cd /; exec env -i PATH=$DP "${ie[@]}" "${se[@]}" LD_PRELOAD=/system/lib64/libahl_d_appzygote.so:/system/lib64/libahl_d_storage.so AHL_UID=2000 "${cl[@]}"
fi
echo "box.sh: role?" >&2; exit 2

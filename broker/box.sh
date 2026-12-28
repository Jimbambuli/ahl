#!/bin/bash
# The sandboxes of the Android world's processes beside the broker, started by the broker (ahl.Hals, ahl.SystemZygote) and by the
# command line (ahl): each a bwrap sandbox with the device's layout.
#   box.sh hal SOCK UID PROGRAM ARG...   a native process of the Android world (ahl.Hals), see below
#   box.sh appzygote PACKAGE UID SOCK    an app's sandbox with AOSP's zygote (ahl.SystemZygote), see below
#   box.sh am [cmd] COMMAND...           the shell client (ahl.Shell), uid 2000, only the shell's socket, see below
#   box.sh reader SOCK                   the reader (device-world.sh), read-only views of the storage and the apps' data, see below
# env: AHL_TREE (the tree, default: the directory above this script), AHL_B (broker component, default: this script's), AHL_N (native component: ahl_audio_pipewire, ahl_vaapi, ahl_camera, ahl_sensors, ahl_bluetooth, ahl_location, ahl_modem, ahl_fprint, ahl_nfc),
#   AHL_RUN or AHL_HOME (the data directory, layout.sh), AHL_PIPEWIRE (the desktop's PipeWire for the audio and the camera helper), AHL_PULSE (its PulseAudio, where that has the sound)
set -e; [ -n "$AHL_BOX_TRACE" ] && set -x   # AHL_BOX_TRACE=1: every role traced into its log (debugging)
role=$1; shift
export AHL_B=${AHL_B:-$(cd "$(dirname "$0")" && pwd)}; export AHL_N=${AHL_N:-$(readlink -f "${AHL_TREE:-$(cd "$(dirname "$0")/.." && pwd)}/own")}
. $AHL_B/layout.sh; [ -n "$AHL_RUN$AHL_HOME" ] || export AHL_HOME=$(ahl_home)
ahl_layout ${AHL_RUN:+${AHL_RUN%/*}} $AHL_RUN; [ -n "$AHL_RUN" ] || ahl_layout $AHL_HOME   # the data directory (layout.sh)
B=$AHL_B R=$AHL_RUN
# the real path of the data directory
{ [ -n "$AHL_REAL" ] && [ "$AHL_REAL" -ef $AHL_HOME ]; } || export AHL_REAL=$(readlink -f $AHL_HOME)
DV=$(readlink -f ${AHL_TREE:-$(cd "$(dirname "$0")/.." && pwd)}/device) DW=$R/device
# the kernel's files of the machine's names, which SELinux closes to apps and the shell (proc_hostname): files nobody may read
names() { exec {H1}< /dev/null {H2}< /dev/null; hn=(--perms 0000 --ro-bind-data $H1 /proc/sys/kernel/hostname --perms 0000 --ro-bind-data $H2 /proc/sys/kernel/domainname); }
# aconfigd's flag storage, read only in every process as on a device, else an app reads no flag of the new storage
# WP: what every sandbox reads as one read-only view (device-world.sh), beside the property area P
WP=${AHL_VIEW}pub AC=${AHL_VIEW}pub/aconfig P=${AHL_VIEW}props
# no link leads a sandbox out of the data directory, whoever made it: inside BWRAP_ARGS... looks where each path below it that is mounted really is (or in the device tree: /product's)
stray() { echo "box.sh: $1 leads to ${2:-nowhere}: not started" >&2; exit 1; }
inside() {
  local a=() r i
  while [ $# -gt 2 ]; do case $1 in --bind|--ro-bind|--bind-try|--ro-bind-try) case $2 in $AHL_HOME/*|$AHL_REAL/*) [ ! -e "$2" ] || a+=("$2");; esac; shift 2;; esac; shift; done
  [ ${#a[@]} != 0 ] || return 0
  mapfile -d '' -t r < <(readlink -zf -- "${a[@]}")
  for i in "${!a[@]}"; do [[ ${r[i]} = $AHL_REAL/* || ${r[i]} = $DV/* ]] || stray "${a[i]}" "${r[i]}"; done
}
# own_dirs DIR NAME...: an app's DIR and what of it is mounted are directories, or links that stay in DIR
own_dirs() {
  local d=$1 n r; shift; [ ! -L $d ] || stray $d "$(readlink $d)"
  for n; do [ ! -L $d/$n ] || { r=$(readlink -f $d/$n); [[ $r = $AHL_REAL/apps/${d##*/}/* ]] || stray $d/$n "$r"; }; done
}
AHL_STORAGE=${AHL_VIEW}fuse/sock   # the shared storage's program (ahl.StorageProgram)
acb=(--ro-bind-try $AC/maps /metadata/aconfig/maps --ro-bind-try $AC/boot /metadata/aconfig/boot)
# init's PATH on a device; /bin links to /system/bin there, as bionic's popen and system run /bin/sh where it exists
DP=/product/bin:/apex/com.android.runtime/bin:/apex/com.android.art/bin:/apex/com.android.virt/bin:/system_ext/bin:/system/bin:/system/xbin:/odm/bin:/vendor/bin:/vendor/xbin
# box.sh hal SOCK UID PROGRAM ARG...: an unchanged program of the device build (bionic) as uid UID in a sandbox of its own with the
# device's layout, the broker's service manager socket SOCK at /dev/socket/rpc_servicemanager; no network, nothing of the user.
if [ "$role" = hal ]; then
  sock=$1 uid=$2; shift 2
  # a native service of init's group graphics gets a render server of its own instead of /dev/dri (it ends with this process)
  VS=; if [ -n "$AHL_HAL_GPU" ]; then
    . $B/render-server.sh; VS=${sock##*/} VS=${AHL_VIEW}venus-${VS%.sock}; render_server_start $VS
  fi
  # a service's /data directory that init.rc or AHL_HAL_DATA names: its own, kept in the world's /data (/data/app: the registry, read only); hr: where it is
  hr() { local x; for x in $AHL_SHARED; do [ /data/$x = $1 ] && { echo $AHL_REAL/${x##*/}; return; }; done; echo $AHL_SYS${1#/data}; }
  hd=(); for a in "$@" $AHL_HAL_DATA; do [ "${a#/data/}" != "$a" ] && [ $a != /data/app ] && mkdir -p $(hr $a) && hd+=($a); done
  hc=; [ "${AHL_HAL_DATA/\/data\/app/}" != "$AHL_HAL_DATA" ] && hc=$(readlink -f $AHL_REG)
  # a service init lets reach all of /data (AHL_HAL_ALL_DATA: artd): the world's /data, the registry, the apps' data and the shared directories
  ad=(); [ -n "$AHL_HAL_ALL_DATA" ] && { ad=($(readlink -f $AHL_SYS) $(readlink -f $AHL_REG) $(readlink -f $AHL_APPS)); for a in $AHL_SHARED; do ad+=($AHL_REAL/${a##*/}); done; }
  # init's sockets of a service (AHL_HAL_SOCKETS): made in its sandbox at /dev/socket/NAME before its program runs (android_get_control_socket
  # compares that path), in a directory of the world's; a service of init's group inet (AHL_HAL_NET) has the network
  sd=; is=(); if [ -n "$AHL_HAL_SOCKETS" ]; then sv=${sock##*/} sv=${sv%.sock}; sd=${AHL_VIEW}init-${sv#hal-}; is=(/system/bin/ahl_init_sockets $AHL_HAL_SOCKETS --)
    mkdir -p $sd; for n in $AHL_HAL_SOCKETS; do ln -sfn $sd/${n%%:*} $DW/socket/${n%%:*}; done; fi
  # a service that signals every uid's processes or tells them by their pid (AHL_HAL_PIDS: lmkd, tombstoned) is in the world's pid namespace with its /proc, every other in
  # one of its own; all have the property service's socket and set what AOSP's policy lets their domain set
  un=(--unshare-all --hostname localhost) pr=(--proc /proc)
  [ -n "$AHL_HAL_PIDS" ] && un=(--unshare-ipc --unshare-uts --hostname localhost --unshare-net --unshare-cgroup-try) pr=(--bind /proc /proc)
  hn=(); [ -n "$AHL_HAL_NET" ] && hn=(--share-net)
  # the Codec2 HAL (AHL_HAL_VAAPI): its VA-API helper (glibc, outside the sandbox) starts it with the control socket at
  # fd 9 and ends with it, and the codec process with the GPU in another sandbox (render-server.sh); without the helper the HAL lists no decoders
  va=(); [ -n "$AHL_HAL_VAAPI" ] && [ -x $AHL_N/bin/ahl_vaapi ] && { . $B/render-server.sh; codec_sandbox; va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH $AHL_N/bin/ahl_vaapi 9 "${CODEC_SANDBOX[@]}" 9 --); }
  # the audio HAL (AHL_HAL_AUDIO): its audio helper (glibc, outside the sandbox: PipeWire, or PulseAudio where
  # that has the sound, only what the launcher names) starts it with its socket at fd 9; without the helper every stream plays to nothing
  [ -n "$AHL_HAL_AUDIO" ] && [ -x $AHL_N/bin/ahl_audio_pipewire ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH -u PIPEWIRE_REMOTE ${AHL_PIPEWIRE:+PIPEWIRE_REMOTE=$AHL_PIPEWIRE} $AHL_N/bin/ahl_audio_pipewire 9)
  [ -n "$AHL_HAL_AUDIO" ] && [ -n "$AHL_PULSE" ] && [ -x $AHL_N/bin/ahl_audio_pulse ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH PULSE_SERVER=unix:$AHL_PULSE $AHL_N/bin/ahl_audio_pulse 9)
  # the camera HAL (AHL_HAL_CAMERA): its camera helper (glibc, outside the sandbox: PipeWire, the camera portal) starts it with the socket
  # of its capture devices at fd 9; without the helper the HAL has no cameras
  [ -n "$AHL_HAL_CAMERA" ] && [ -x $AHL_N/bin/ahl_camera ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH -u PIPEWIRE_REMOTE ${AHL_PIPEWIRE:+PIPEWIRE_REMOTE=$AHL_PIPEWIRE} $AHL_N/bin/ahl_camera 9)
  # the sensors HAL (AHL_HAL_SENSORS): its sensors helper (glibc, outside: iio-sensor-proxy) starts it with the sensors' socket at fd 9; the
  # list is what the world started with (DW/sensors); without the helper the HAL has no sensors
  [ -n "$AHL_HAL_SENSORS" ] && [ -x $AHL_N/bin/ahl_sensors ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH $AHL_N/bin/ahl_sensors 9 "$(cat $DW/sensors 2> /dev/null)")
  # ahl.bluetooth (AHL_HAL_BLUETOOTH): its Bluetooth helper (glibc, outside: the desktop's BlueZ) starts it with its socket at fd 9; without
  # the helper the world has no Bluetooth. The pairings this world made (the only ones an app may remove) are kept in AHL_BLUETOOTH_BONDS
  [ -n "$AHL_HAL_BLUETOOTH" ] && [ -x $AHL_N/bin/ahl_bluetooth ] && mkdir -p $AHL_SYS/misc/ahl_bluetooth &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH AHL_BLUETOOTH_BONDS=$AHL_SYS/misc/ahl_bluetooth/bonds $AHL_N/bin/ahl_bluetooth 9)
  # the GNSS HAL (AHL_HAL_LOCATION): its location helper (glibc, outside: the place set by hand, the location portal) starts it with its
  # socket at fd 9; without the helper the HAL does not start and the GPS provider has no location
  [ -n "$AHL_HAL_LOCATION" ] && [ -x $AHL_N/bin/ahl_location ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH AHL_LOCATION_CONF=$AHL_SYS/system/ahl-location $AHL_N/bin/ahl_location 9)
  # the radio HAL (AHL_HAL_MODEM): its modem helper (glibc, outside: ModemManager) starts it with its socket at fd 9; without the helper the
  # world has no telephony
  [ -n "$AHL_HAL_MODEM" ] && [ -x $AHL_N/bin/ahl_modem ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH $AHL_N/bin/ahl_modem 9)
  # the fingerprint HAL (AHL_HAL_FPRINT): its fingerprint helper (glibc, outside: fprintd) starts it with its socket at fd 9; without the
  # helper the world has no reader and the HAL reports its sensor unavailable
  [ -n "$AHL_HAL_FPRINT" ] && [ -x $AHL_N/bin/ahl_fprint ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH $AHL_N/bin/ahl_fprint 9)
  # the NFC HAL (AHL_HAL_NFC): its NFC helper (glibc, outside: pcscd, the only process of the world that talks to it) starts it with its
  # socket at fd 9; without the helper no tag is ever there
  [ -n "$AHL_HAL_NFC" ] && [ -x $AHL_N/bin/ahl_nfc ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH $AHL_N/bin/ahl_nfc 9)
  # init's environment of its services: artd and the dex2oat it runs read BOOTCLASSPATH and DEX2OATBOOTCLASSPATH from it
  ie=(); mapfile -t ie < $WP/environ
  # its SELinux domain as init gives it (AHL_HAL_DOMAIN): its own checks (keystore2's) are AOSP's policy's decisions in it
  [ -n "$AHL_HAL_DOMAIN" ] && ie+=(AHL_SELINUX_POLICY=/vendor/etc/selinux/precompiled_sepolicy AHL_SELINUX_CONTEXT=$AHL_HAL_DOMAIN)
  # SurfaceFlinger draws the buffers of every app: minigbm asks its GPU driver before it takes one
  [ -z "$AHL_HAL_COMPOSES" ] || ie+=(MINIGBM_IMPORT_CHECKS_GPU=1)
  # thread priorities without rights as in the broker; with "capabilities CHOWN" also a change of owner the sandbox cannot represent; system programs only (a vendor namespace does not reach /system/lib64)
  pl=; if [ "${1#/vendor/}" = "$1" ]; then pl=/system/lib64/libahl_d_prio.so${AHL_HAL_CHOWN:+:/system/lib64/libahl_d_owner.so}
  elif [ -n "$AHL_HAL_CAMERA" ]; then pl=/vendor/lib64/libahl_v4l2.so; fi   # (the camera HAL's capture devices, above)
  [ -z "$pl" ] || ie+=(LD_PRELOAD=$pl)
  # the composer (AHL_HAL_DISPLAY): its display is the desktop's Wayland socket (absent: no windows) and the broker's sockets for input and tasks
  wl=; if [ -n "$AHL_HAL_DISPLAY" ]; then
    wl=$WAYLAND_DISPLAY; [ -n "$wl" ] && [ "${wl#/}" = "$wl" ] && wl=$XDG_RUNTIME_DIR/$wl
    if [ -S "$wl" ]; then ie+=(WAYLAND_DISPLAY=/run/ahl/wayland); else wl=; fi
  fi
  [ -z "$VS" ] || render_server_ready $VS || exit 1   # (its socket is bound by its path)
  hb=(--ro-bind $DV/system /system --ro-bind $DV/vendor /vendor --ro-bind $WP/product /product --symlink system/system_ext /system_ext --symlink /system/bin /bin "${pr[@]}" --dev /dev)
  [ -n "$sd" ] && hb+=(--bind $sd /dev/socket)
  for a in "${hd[@]}"; do hb+=(--bind $(hr $a) $a); done; [ -n "$hc" ] && hb+=(--ro-bind $hc /data/app)
  [ -n "${ad[*]}" ] && { hb+=(--bind ${ad[0]} /data --dir /mnt/expand); for a in "${ad[@]:1}"; do hb+=(--bind $a $a); done; }   # /mnt/expand: init.rc's, empty (no adopted storage; artd's cleanup looks into it)
  [ -z "${ad[*]}" ] || hb+=(--ro-bind /sys/devices/system/cpu /sys/devices/system/cpu)   # dex2oat takes a thread per CPU it finds there, else one
  # /dev/hwbinder as on a device without HIDL services: libhidl only checks it is there (keystore2 dereferences a null manager without it)
  hb+=(--ro-bind $DV/apex /apex --ro-bind $WP/linkerconfig /linkerconfig --bind-try $DW/socket/logdw /dev/socket/logdw --bind-try $DW/socket/statsdw /dev/socket/statsdw --dev-bind /dev/null /dev/hwbinder)
  hb+=("${acb[@]}" --ro-bind $P /dev/__properties__ --bind $sock /dev/socket/rpc_servicemanager --unshare-user --disable-userns --uid $uid --gid $uid)
  [ -n "$VS" ] && hb+=(--bind $VS/vtest /dev/socket/venus)
  hb+=(--bind $DW/socket/property_service /dev/socket/property_service)
  [ -n "$AHL_HAL_PIDS" ] && [ -n "$AHL_TEST_MEMINFO" ] && hb+=(--ro-bind $AHL_TEST_MEMINFO /proc/meminfo)   # a test's meminfo for lmkd (tests/smoke/lmkdswap.sh), never set otherwise
  [ -n "$AHL_HAL_DISPLAY" ] && hb+=(--bind ${AHL_VIEW}desktop /dev/socket/desktop)
  [ -n "$wl" ] && hb+=(--bind $wl /run/ahl/wayland)
  he=(); for v in "${ie[@]}"; do he+=(--setenv "${v%%=*}" "${v#*=}"); done   # after --clearenv (bwrap applies them in order)
  [ ${#va[@]} = 0 ] || va=(setpriv --no-new-privs "${va[@]}")   # (bwrap itself sets it for the service)
  inside "${hb[@]}"
  exec "${va[@]}" bwrap --die-with-parent --new-session "${un[@]}" "${hn[@]}" --cap-drop ALL "${hb[@]}" --clearenv --setenv PATH $DP "${he[@]}" "${is[@]}" "$@"
fi
# box.sh appzygote PACKAGE UID SOCK (ahl.SystemZygote): the app's sandbox with AOSP's zygote in the device ART, unchanged; every process
# of the app is forked from it on ActivityManagerService's requests. The device's layout as for a native service, the app's broker socket
# SOCK as its service manager, its data at /data, every installed package's code read only at /data/app, its own render server, only
# its uid mapped, no capabilities; isolated processes' sockets at /dev/socket/isolated/UID. The packages of the system's partitions share
# one sandbox and zygote as on a device (AHL_APP_SHARED), and see the whole shared storage; any other app what MediaProvider
# lets it see, and its own Android/data and obb directories. The network only for an app of group inet (AHL_APP_NET).
if [ "$role" = appzygote ]; then
  umask 077   # init's (init.cpp), which a device's zygote and every app process inherit: new files 0600, directories 0700
  pkg=$1 uid=$2 sock=$3; d=${AHL_APP_DIR:-$AHL_APPS/$pkg}; base=${sock%.sock}; muid=$uid; PK=()
  if [ -n "$AHL_APP_SHARED" ]; then base=${sock%.uid}; muid=1000; mapfile -t PK < "$AHL_APP_SHARED"; fi
  # the other installed packages of the app's uid (a shared user id): their data beside the app's
  UP=(); for p in $AHL_APP_PACKAGES; do [ "$p" != "$pkg" ] && UP+=($p); done
  # an app of android.internal.PROPERTY_NO_APP_DATA_STORAGE (AHL_APP_NO_DATA) has no directories of its own, nor in the shared storage
  EP=$pkg; [ -z "$AHL_APP_NO_DATA" ] || EP=
  OWN="$EP ${UP[*]}"   # whose directories the app's processes make and remove entries in (jni/seal.h seal_sys_view)
  # their sandbox' directory is the uid's, no package's, so that one package's removal removes no other's data
  [ ${#UP[@]} = 0 ] || d=$AHL_APPS/uid-$uid
  # an app's directories of the shared storage, of all packages of its uid, live in one hidden directory SG (.nomedia) with Android/TYPE/PKG a
  # link there; the broker sees them by the link's name, as the directory it is on a
  # device (jni/ahlpath.c: StorageManagerService.mkdirs uses the canonical path)
  SG=; [ -n "$AHL_APP_SHARED" ] || SG=$AHL_STORE/0/Android/.uid-$uid
  own() { if [ -n "$SG" ]; then echo $SG/$1/$2; else readlink -m $AHL_STORE/0/Android/$1/$2; fi; }   # (one that was a shared user id's)
  # the desktop's folders in the shared storage (AHL_FOLDERS), DF: their desktop paths, which the system's packages' sandbox shows
  folders() { local a x; DF=(); IFS=: read -r -a a <<< "$AHL_FOLDERS"; for x in "${a[@]}"; do DF+=("${x#*=}"); done; }
  # the property area as the app's SELinux domain reads it on a device (device-world.sh views); the system's packages the whole area
  PV=$P; [ ${#PK[@]} = 0 ] && PV=${AHL_VIEW}props-${AHL_APP_DOMAIN:-untrusted_app}
  # the current profiles of each package (ART's ProfileSaver writes primary.prof there) as installd prepares them: AHL_APPS/PKG/prof, at
  # /data/misc/profiles/cur/0/PKG; its reference profile (artd's), read only, at /data/misc/profiles/ref/PKG; no other package's
  CP=misc/profiles/cur/0 RP=misc/profiles/ref
  # what an app passes through but neither lists nor changes (a device: root's 0751 tmpfs): 0111 mounts
  PASS="data user_de/0 $CP $RP"
  ENV=(); while read -r k n v; do [ "$k" = export ] && ENV+=("$n=$v"); done < $DV/init.environ.rc; ENV+=(DOWNLOAD_CACHE=/data/cache)   # (as device-world.sh)
  while read -r k n v; do [ "$k" = export ] && ENV+=("$n=$v"); done < $WP/classpath.env
  # AHL_ZYGOTE_PRELOAD=lazy: no preload of classes and resources, to measure what it costs and gives (tests/smoke/zygcost.sh), not a product setting
  LP=(); [ "$AHL_ZYGOTE_PRELOAD" = lazy ] && LP=(--enable-lazy-preload)
  # /sys as an app domain reads it on a device: SY, the parts the kernel has, nothing else (no devices, interfaces, firmware tables): a
  # read-only mount, and the zygote's Landlock layer (AHL_SYS) leaves only those parts. For it the zygote gets a descriptor of the storage directory (AHL_STORE_FD), so that a file handed to an app opens
  # again by /proc/self/fd/N, as on a device, without a path to the storage; and one of the system's packages' mount (AHL_HANDED_FD, storagemount)
  SY=devices/system/cpu:kernel/mm/transparent_hugepage:devices/virtual/misc/hw_random:fs/fuse/features:fs/incremental-fs/features:kernel/mm/pgsize_migration
  # in a cgroup of its own (host.sh), and before the broker's processes the kernel's choice when memory ends, an app before the system's packages
  [ -z "$AHL_CGROUP" ] || { c=$AHL_CGROUP/app-$uid; mkdir -p $c && echo $AHL_APP_MEMORY > $c/memory.max; echo 0 > $c/cgroup.procs; } 2> /dev/null || true
  o=$(( $(< /proc/self/oom_score_adj) + ${AHL_APP_SHARED:+-100} + 200 )); printf %s $(( o > 1000 ? 1000 : o )) > /proc/self/oom_score_adj   # (no line end: musl writes it as a second value)
  # /data/data holds user 0's credential protected data and /data/user/0 links to it, as in an app's mount namespace on a device (Zygote
  # isolateAppData), so that /data/data/PKG/... is the same file by either name; an older root's user/0 directory becomes data
  PD=$AHL_APPS/$pkg; for p in $pkg "${UP[@]}" "${PK[@]}"; do own_dirs $AHL_APPS/$p ce de prof; done; own_dirs $d root gpu
  mkdir -p $d $PD; d=$(readlink -f $d); export AHL_APP_DIR=$d   # the app's own directory
  . $B/render-server.sh; render_server_start ${AHL_VIEW}venus-app-$uid $d/gpu   # ready below, when the sandbox takes its socket; its cache goes with the app
  # no link of an app's own leads this start elsewhere (root/ is its /data: without Landlock's layer below AHL_OWN, and before it, its to change)
  for e in app cache system system_de data user user_de user_de/0 misc misc/profiles misc/profiles/cur $CP $RP misc/apexdata misc/apexdata/com.android.art; do [ ! -L $d/root/$e ] || rm $d/root/$e; done
  X=(); for e in $PASS; do X+=($d/root/$e); done   # (data: below)
  mkdir -p $d/root/app $d/root/user $d/root/misc "${X[@]:1}"; [ -n "$AHL_APP_NO_DATA" ] || mkdir -p $PD/ce $PD/de $PD/prof
  [ -d $d/root/user/0 ] && [ ! -L $d/root/user/0 ] && [ ! -e $d/root/data ] && mv -T $d/root/user/0 $d/root/data
  mkdir -p $d/root/data; for x in cache system_de; do [ -d $d/root/$x ] || mkdir -m 0555 $d/root/$x; done   # /data/cache and system_de are there, not for an app
  [ -L $d/root/user/0 ] || ln -s /data/data $d/root/user/0
  chmod 0700 "${X[@]}"
  # the world's global dalvik-cache (the code artd compiles for the apps on read-only partitions), read only at /data/dalvik-cache as on a device
  # (in the data directory by its name: AHL_SHARED)
  DC=$AHL_REAL/dalvik-cache
  [ ! -L $d/root/dalvik-cache ] || rm $d/root/dalvik-cache; mkdir -p $d/root/dalvik-cache
  # the world's /data/misc/keychain, read only: the certificate blocklists and the user's CA certificates, which every app's Conscrypt reads
  KC=$AHL_REAL/keychain
  # the overlays' idmaps (/data/resource-cache), read only: ResourcesManager loads an enabled overlay by its idmap there
  RC=$AHL_REAL/resource-cache
  # the WebView library's relro file, which the system's WebViewLoader writes and every app reads
  SR=$AHL_REAL/shared_relro; SRB=--ro-bind; [ -z "$AHL_APP_SHARED" ] || SRB=--bind
  # the boot image made for this machine (device-world.sh), read only; AHL_BOOT_IMAGE also tells libahl_d_appzygote that it is to be trusted, as odsign does
  BD=; [ -z "$AHL_BOOT_IMAGE" ] || BD=$(readlink -f $AHL_SYS/misc/apexdata/com.android.art/dalvik-cache)
  # the one relocated at this start: a path, loaded where it is, so that its clean pages are every zygote's
  BO=(); [[ $AHL_BOOT_IMAGE != /* ]] || BO=(-Ximage:$AHL_BOOT_IMAGE -Xnorelocate)
  for m in keychain shared_relro ${BD:+apexdata/com.android.art/dalvik-cache}; do l=$d/root/misc/$m; [ ! -L $l ] || rm $l; mkdir -p $l; done
  # the app's own directories of the shared storage, of each package of its uid, made before its sandbox shows them
  [ -z "$SG" ] || for t in data media obb; do [ ! -L $SG/$t ] || rm $SG/$t; done   # (as above)
  if [ ${#PK[@]} = 0 ]; then for t in data media obb; do for p in $EP "${UP[@]}"; do e=$AHL_STORE/0/Android/$t/$p
    if [ -n "$SG" ] && [ ! -L $e ]; then mkdir -p $e $SG/$t; mv -T $e $SG/$t/$p; ln -s ../.uid-$uid/$t/$p $e; fi
    e=$(own $t $p); [ ! -L $e ] || rm $e; mkdir -p $e; done; done; if [ -n "$SG" ]; then mkdir -p $SG; touch $SG/.nomedia
    find $SG -mindepth 2 \( -type l -o -type p -o -type s \) -delete; fi; fi   # what an app has made there before: as on a device none (jni/seal.h)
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
  # The shared storage as on a device. An app: the FUSE mount in front of MediaProvider, which knows it by the mount (storagemount, jni/storage.c), over it
  # its own data and obb directories (vold's BindMountStorageDirs). The system's packages, MediaProvider among them, have the volume's lower file system itself, also at
  # /data/media, and at /mnt/user/0/emulated the mount, where the program answers MediaProvider's process alone (its openWithFuse; ahl.SystemZygote names it)
  M=${AHL_VIEW}mnt-$uid; mkdir -p $M; mu=$uid
  if [ ${#PK[@]} -gt 0 ]; then mu=processes; st+=(--bind $AHL_STORE /storage/emulated --bind $AHL_STORE /data/media --bind $M /mnt/user/0/emulated); folders; for f in "${DF[@]}"; do st+=(--bind "$f" "$f"); done
  else st+=(--bind $M/0 /storage/emulated/0); for t in data obb; do for p in $EP "${UP[@]}"; do st+=(--bind $AHL_STORE/0/Android/$t/$p /storage/emulated/0/Android/$t/$p); done; done
    st+=(--chmod 0555 /storage/emulated); fi
  # The partitions as mounts, so that a canonical path is below /product as on a device, and of /proc beside the processes what AOSP's policy lets the app's
  # domain read (device-world.sh, ahl_proc_view). The system's packages see a shared user id's directories in the storage and the desktop's folders as the
  # links they are, /product too: libahl_d_path names what is in them by device paths (AHL_PATHS, jni/ahlpath.c). MediaProvider hands out the system's sounds only below /product/media
  pl=/system/lib64/libahl_d_appzygote.so ap=() pr=(--proc /proc)
  if [ ${#PK[@]} -gt 0 ]; then names; pr+=("${hn[@]}"); pl+=:/system/lib64/libahl_d_path.so
    pd=(--ro-bind $WP/product /product --symlink system/system_ext /system_ext)
    ap=(--setenv AHL_PATHS "/product=/system/product:/system_ext=/system/system_ext:/storage/emulated=/storage/emulated${AHL_FOLDERS:+:$AHL_FOLDERS}")
  else mapfile -t hn < /appviews/${AHL_APP_DOMAIN:-untrusted_app}/args; mapfile -t pd < /appviews/product; pr+=("${hn[@]}")
    pd=(--tmpfs /product "${pd[@]}" --remount-ro /product --ro-bind $DV/system/system_ext /system_ext); fi
  render_server_ready ${AHL_VIEW}venus-app-$uid || exit 1
  sys=(--tmpfs /sys); for p in ${SY//:/ }; do [ -e /sys/$p ] && sys+=(--ro-bind /sys/$p /sys/$p); done
  sys+=(--remount-ro /sys); exec {SF}< $AHL_STORE
  exec {SC}< $DW/app-seccomp.bpf   # the socket families of the product's sandbox (device-world.sh)
  # an app of a CTS test world: what adb's shell shares with it (run-as, /data/local/tmp) is the tree's test part, which the package does not have
  dbg=(); [ -z "$AHL_TEST_ADBD" ] || [ ! -f $DV/test/adbd/app.sh ] || . $DV/test/adbd/app.sh
  own=(); [ ${#PK[@]} -gt 0 ] || own=(--setenv AHL_OWN "$OWN")
  NE=(); for v in "${ENV[@]}"; do NE+=(--setenv "${v%%=*}" "${v#*=}"); done
  # no user namespaces below it (the native services' and the reader's sandboxes too)
  # As on a device its processes have no no_new_privs, by which apps tell an altered system: nosuid on every mount, no capability and an empty bounding set
  # keep an exec from gaining anything. The zygote alone has the two capabilities AOSP's needs for its seccomp filter and to empty the bounding set, valid in
  # the innermost user namespace, which owns no mount, network or pid namespace; $SC refuses it mounts and namespaces too
  sb=(--die-with-parent --new-session --unshare-all --hostname localhost --allow-new-privs --cap-drop ALL --cap-add CAP_SYS_ADMIN --cap-add CAP_SETPCAP
    --unshare-user --disable-userns --uid $muid --gid $muid "${net[@]}" --seccomp $SC
    --ro-bind $DV/system /system --ro-bind $DV/vendor /vendor "${pd[@]}" --ro-bind $DV/apex /apex --symlink /system/bin /bin --symlink /system/etc /etc --ro-bind $WP/linkerconfig /linkerconfig
    --ro-bind $DV/odm /odm --ro-bind $DV/oem /oem "${pr[@]}" "${sys[@]}" --dev /dev --dev-bind /dev/null /dev/hwbinder --ro-bind $PV /dev/__properties__ "${acb[@]}"
    --bind $d/root /data "${pass[@]}" --ro-bind-try $d/root/system /data/system --ro-bind $DC /data/dalvik-cache --ro-bind $KC /data/misc/keychain ${BD:+--ro-bind $BD /data/misc/apexdata/com.android.art/dalvik-cache} $SRB $SR /data/misc/shared_relro --ro-bind $RC /data/resource-cache "${code[@]}" "${data[@]}" "${pm[@]}"
    "${sm[@]}" --bind-try $DW/socket/logdw /dev/socket/logdw --bind-try $DW/socket/statsdw /dev/socket/statsdw --bind-try $DW/socket/tombstoned_java_trace /dev/socket/tombstoned_java_trace --bind-try $DW/socket/tombstoned_crash_apps /dev/socket/tombstoned_crash ${AHL_APP_SMAPS:+--bind-try $AHL_APP_SMAPS /dev/socket/ahl_smaps} ${AHL_APP_LOGDR:+--bind-try $AHL_APP_LOGDR /dev/socket/logdr} ${AHL_APP_JDWP:+--bind-try $AHL_APP_JDWP /dev/socket/jdwp-control} --bind ${AHL_VIEW}venus-app-$uid/vtest /dev/socket/venus "${dns[@]}" "${iso[@]}" "${st[@]}" "${dbg[@]}"
    --chdir / --clearenv --setenv PATH $DP "${NE[@]}" --setenv LD_PRELOAD $pl "${ap[@]}"
    --setenv AHL_ZYGOTE_SOCKETS 1 --setenv AHL_SYS $SY ${AHL_WEBVIEW_ADDRESS:+--setenv AHL_WEBVIEW_ADDRESS $AHL_WEBVIEW_ADDRESS} --setenv AHL_STORE_FD $SF ${AHL_STORAGE_SYSTEM:+--setenv AHL_HANDED_FD 99} "${own[@]}" ${AHL_APP_SHARED:+--setenv AHL_UIDS 1} ${AHL_BOOT_IMAGE:+--setenv AHL_BOOT_IMAGE $AHL_BOOT_IMAGE} /system/bin/app_process64 -Xzygote "${BO[@]}" /system/bin --zygote --socket-name=zygote "${LP[@]}")
  inside --bind $M /mnt "${sb[@]}"
  exec $AHL_N/bin/storagemount $AHL_STORAGE $mu $M $([ $mu = processes ] || echo $EP "${UP[@]}") -- bwrap "${sb[@]}" < /dev/null > /dev/null 2>&1
fi
# box.sh reader SOCK: the reader (jni/reader.c), one per world: a read-only descriptor the broker hands to an app of another uid group is the
# reader's descriptor of the same file, opened in its read-only view, so that no write, truncate, chmod or utimes through it works (EROFS). It
# serves the broker alone on SOCK and opens only below its roots, read only: the shared storage and its desktop folders, the apps' data, the
# registry, the device world and the copies' directory, not the world's /data (it has the keys). No network, no app code.
if [ "$role" = reader ]; then
  sock=$1; RO=($(readlink -f $AHL_STORE) $(readlink -f $AHL_APPS) $(readlink -f $AHL_REG) $(readlink -f $AHL_READER_COPIES)); FD=()
  IFS=: read -r -a fl <<< "$AHL_FOLDERS"; for f in "${fl[@]}"; do [ -d "${f#*=}" ] && FD+=("${f#*=}"); done
  AL=(/storage/emulated=${RO[0]} /data/data=${RO[1]}=ce /data/user_de/0=${RO[1]}=de)
  rb=(); for d in "${RO[@]}" "${FD[@]}" $DV; do rb+=(--ro-bind "$d" "$d"); done
  inside "${rb[@]}" --bind ${sock%/*} /
  exec bwrap --die-with-parent --new-session --unshare-all --unshare-user --disable-userns --cap-drop ALL --ro-bind /usr /usr \
    $(system_dirs lib lib64 bin) --proc /proc --dev /dev --ro-bind $AHL_N/bin/reader $AHL_N/bin/reader "${rb[@]}" --bind ${sock%/*} ${sock%/*} \
    $AHL_N/bin/reader $sock "${RO[@]}" "${FD[@]}" $DV "${AL[@]}"
fi
# box.sh am [cmd] COMMAND...: the shell client (ahl.Shell): app_process64 with broker.dex in a sandbox of its own with a native service's
# layout, uid 2000, no network, nothing of the user. Its /data is AHL_SHELL, where the broker
# puts the shell's socket; the shared storage as an app has it (MediaProvider decides for uid 2000), but the volume's Android
# itself, as vold binds them for a device's shell, and the installed APKs read only (/data/app). Standard input and output and the exit
# status are the command's; 68: there is no broker, nothing was done; 69: it ended meanwhile (ahl.D).
# box.sh adbd: AOSP's adbd in this very sandbox, only in a CTS test world: its program and what it has beyond the shell are the tree's test
# part (tests/cts/adbd, device/test/adbd), which the package does not have.
if [ "$role" = am ] || [ "$role" = adbd ]; then
  [ "$1" = cmd ] && shift
  SH=$AHL_SHELL
  cl=(/system/bin/app_process64 -Djava.class.path=$B/broker.dex /system/bin ahl.D shell "$@")
  xb=() un=(--unshare-all --hostname localhost) pr=(--proc /proc); if [ "$role" = adbd ]; then [ -n "$AHL_TEST_ADBD" ] && [ -f $DV/test/adbd/box.sh ] || { echo "box.sh: no adbd here" >&2; exit 2; }
    . $DV/test/adbd/box.sh; fi
  se=(); for v in AHL_START_SIZE AHL_START_DEBUG AHL_START_ACTIVATION; do [ -n "${!v}" ] && se+=("$v=${!v}"); done   # of this start (ahl.Shell.launch)
  exec 9> $R/cmd.lock; flock -s 9   # the broker does not end meanwhile (ahl.DeviceLife)
  mkdir -p $SH
  # the command that started the broker (ahl: AHL_WAIT): until that one serves, or failed
  if [ -n "$AHL_WAIT" ]; then while [ $SECONDS -lt $AHL_WAIT ]; do [ -S $SH/broker.sock ] || [ -e "$AHL_FAILED" ] && break; sleep 0.05; done; fi
  [ -e "$AHL_FAILED" ] && exit 1
  [ -S $SH/broker.sock ] || { echo "box.sh: no broker ($SH/broker.sock)" >&2; exit 68; }
  mapfile -t ie < $WP/environ
  ne=(); for v in "${ie[@]}" "${se[@]}"; do ne+=(--setenv "${v%%=*}" "${v#*=}"); done
  M=${AHL_VIEW}mnt-2000; mkdir -p $M
  names
  sb=(--die-with-parent "${un[@]}" --cap-drop ALL --unshare-user --uid 2000 --gid 2000
    --ro-bind $DV/system /system --ro-bind $DV/vendor /vendor --ro-bind $DV/apex /apex --ro-bind $WP/linkerconfig /linkerconfig
    "${pr[@]}" "${hn[@]}" --dev /dev --dev-bind /dev/null /dev/hwbinder --ro-bind $P /dev/__properties__ "${acb[@]}"
    --bind-try $DW/socket/logdw /dev/socket/logdw --bind-try $DW/socket/property_service_shell /dev/socket/property_service --ro-bind $B $B --bind $SH /data --bind $AHL_SYS/misc/profman /data/misc/profman --ro-bind $AHL_REG /data/app --bind $SH/broker.sock /dev/socket/rpc_servicemanager
    --bind $M/0 /storage/emulated/0 --bind-try $AHL_STORE/0/Android /storage/emulated/0/Android --dir /storage/self --symlink /storage/emulated/0 /storage/self/primary --symlink /storage/self/primary /sdcard
    --chmod 0555 /storage/emulated --chmod 0555 /storage/self --chmod 0555 /storage
    --symlink /system/bin /bin --symlink /system/etc /etc --chdir / --clearenv --setenv PATH $DP "${ne[@]}" "${xb[@]}" "${cl[@]}")
  inside --bind $M /mnt "${sb[@]}"
  exec $AHL_N/bin/storagemount $AHL_STORAGE 2000 $M -- bwrap "${sb[@]}"
fi
echo "box.sh: role?" >&2; exit 2

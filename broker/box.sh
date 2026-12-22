#!/bin/bash
# The sandboxes of the Android world's processes beside the broker (broker/device-world.sh), started by the broker
# (ahl.Hals, ahl.SystemZygote) and by the command line (ahl). Natively each is a bwrap sandbox with the device's
# layout; inside a Flatpak (/.flatpak-info) a portal sub-sandbox, in which the same role runs again (ROLE-in) and makes
# the device's paths as symlinks in its own root (a writable tmpfs); the tree is at /app/ahl there.
#   box.sh hal SOCK UID PROGRAM ARG...   a native process of the Android world (ahl.Hals), see below
#   box.sh appzygote PACKAGE UID SOCK    an app's sandbox with AOSP's zygote (ahl.SystemZygote), see below
#   box.sh am [cmd] COMMAND...           the shell client (ahl.Shell), uid 2000, only the shell's socket, see below
#   box.sh reader SOCK                   the reader (device-world.sh), read-only views of the storage and the apps' data, see below
# env: AHL_TREE (the tree, default: the directory above this script), AHL_B (broker component, default: this script's), AHL_N (native component: libahl_pipewire, ahl_vaapi, ahl_camera, ahl_sensors, ahl_bluetooth, ahl_location, ahl_modem, ahl_fprint),
#   AHL_RUN or AHL_HOME (the data directory, layout.sh), AHL_PIPEWIRE (the desktop's PipeWire for the audio HAL and the camera helper)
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
# the real path of the data directory (its views and directories as a sub-sandbox has them), once outside
[ -n "$IN" ] || export AHL_REAL=$(readlink -f $AHL_HOME)
# view DIR VIEW (in a Flatpak): the directory DIR of the broker (its socket directory) as the view VIEW (layout.sh: the
# sandbox is given it by its name), DIR a link there; what is in DIR moves along
view() { [ -L $1 ] || { rm -rf $2; [ ! -d $1 ] || mv -T $1 $2; }; mkdir -p $2; ln -sfn $2 $1; }
# the device world (components/device.sh) of the tree (AHL_TREE, else the directory above this script) and its run-time
# part (device-world.sh)
DV=$(readlink -f ${AHL_TREE:-$(cd "$(dirname "$0")/.." && pwd)}/device) DW=$R/device
# the flag storage aconfigd made for the world (device-world.sh), read only at /metadata/aconfig/maps and boot in every
# process, as on a device (all domains may map these files; aconfigd's own directory of overrides, flags, stays its): without
# it an app's process reads no flag of the new storage (AconfigPackage: "package ... cannot be found on the device")
# What of the world every sandbox reads, WP (device-world.sh): one view (layout.sh), read only, whatever is in it; the
# property area P, the views of it for an app's domain, logd's and the property service's sockets as views too. In a portal
# sub-sandbox a view costs the portal call no descriptor (layout.sh: ahl_expose; dbus-daemon's session bus takes 16 per message)
WP=${AHL_VIEW}pub AC=${AHL_VIEW}pub/aconfig P=${AHL_VIEW}props LW=${AHL_VIEW}logdw PS=${AHL_VIEW}propsv
acb=(--ro-bind-try $AC/maps /metadata/aconfig/maps --ro-bind-try $AC/boot /metadata/aconfig/boot)   # natively (bwrap)
[ -z "$FP" ] || [ -n "$IN" ] || wpf=($(ahl_expose -ro $WP))                                         # a portal sub-sandbox ...
acl() { mkdir -p /metadata/aconfig; ln -sfn $AC/maps /metadata/aconfig/maps; ln -sfn $AC/boot /metadata/aconfig/boot; }   # ... and its paths
# init's PATH for every process on a device (bionic's _PATH_DEFPATH); /bin is a link to /system/bin there (rootdir's
# create_root_structure.mk): bionic's popen and system run /bin/sh where it exists, else Flatpak's runtime gives them its bash
DP=/product/bin:/apex/com.android.runtime/bin:/apex/com.android.art/bin:/apex/com.android.virt/bin:/system_ext/bin:/system/bin:/system/xbin:/odm/bin:/vendor/bin:/vendor/xbin
# box.sh hal SOCK UID PROGRAM ARG...   a native process of the Android world (ahl.Hals): an unchanged program of the
# x86_64 device build (bionic) as uid UID (in a Flatpak: the user's), in a sandbox of its own with the device's layout:
# /system, /vendor, /product, /system_ext and /apex of the device world (artd's dexopt of their apps), its linker configuration, its property area read only at
# /dev/__properties__, its log daemon, the broker's service manager socket SOCK for the process at
# /dev/socket/rpc_servicemanager; no network, nothing of the user.
if [ "$role" = hal ]; then
  sock=$1 uid=$2; shift 2
  # A glibc program of the device world's host/ part (/host/...: the audio HAL on PipeWire, AHL draft 7.1 §7): a process of
  # the desktop's side as the bridges are, in this (the main) sandbox (§18), with the runtime's /usr and the world's host
  # libraries (its RUNPATH), AHL's own libraries for what it loads (libahl_pipewire), the desktop's PipeWire only where the
  # launcher names it (AHL_PIPEWIRE, never guessed), thread priorities through rtkit or the Realtime portal (libahlprio.so,
  # jni/prio.c); none of the device world's environment and no bionic preload. Its identity is the socket's (UID).
  if [ "${1#/host/}" != "$1" ]; then
    he=(PATH=/usr/bin LD_PRELOAD=$B/libahlprio.so LD_LIBRARY_PATH=$AHL_N/lib)
    [ -n "$AHL_PIPEWIRE" ] && he+=(PIPEWIRE_REMOTE=$AHL_PIPEWIRE)
    for v in DBUS_SYSTEM_BUS_ADDRESS DBUS_SESSION_BUS_ADDRESS; do [ -n "${!v}" ] && he+=("$v=${!v}"); done
    p=$DV$1; shift
    exec $B/spawn $sock - env -i "${he[@]}" $p "$@"
  fi
  # the GPU (render-server.sh): a native service of init's group graphics (AHL_HAL_GPU from ahl.Hals: SurfaceFlinger, the
  # composer, the allocator) gets a render server of its own instead of /dev/dri; natively it ends with this process, which
  # becomes the service's bwrap
  VS=; if [ -n "$AHL_HAL_GPU" ] && [ -z "$IN" ]; then
    . $B/render-server.sh; VS=${AHL_VIEW}venus-$(basename $sock .sock); render_server $VS || exit 1; export AHL_VENUS_SOCK=$VS/vtest
  fi
  # a native service's directory under /data that init.rc makes for it and that its command line names (keystore2's
  # /data/misc/keystore) or AHL_HAL_DATA from ahl.Hals (idmap2d's /data/resource-cache): its own, kept in the world's /data;
  # /data/app in AHL_HAL_DATA: the installed apps' code, read only (the registry). hr: where such a directory is (one of
  # layout.sh's AHL_SHARED directly in the data directory)
  hr() { local x; for x in $AHL_SHARED; do [ /data/$x = $1 ] && { echo $AHL_REAL/${x##*/}; return; }; done; echo $AHL_SYS${1#/data}; }
  hd=(); for a in "$@" $AHL_HAL_DATA; do [ "${a#/data/}" != "$a" ] && [ $a != /data/app ] && { [ -n "$IN" ] || mkdir -p $(hr $a); } && hd+=($a); done
  hc=; [ "${AHL_HAL_DATA/\/data\/app/}" != "$AHL_HAL_DATA" ] && hc=$(readlink -f $AHL_REG)
  # a service init lets reach all of /data (capabilities DAC_OVERRIDE: artd, AHL_HAL_ALL_DATA from ahl.Hals): the world's /data
  # and the registry its /data/app points to
  # and the apps' data it points to (the links of user 0's data and current profiles, ahl.StandIns.Installd), and the world's
  # directories of /data the sandboxes share (layout.sh: AHL_SHARED; /data/X links there)
  ad=(); [ -n "$AHL_HAL_ALL_DATA" ] && { ad=($(readlink -f $AHL_SYS) $(readlink -f $AHL_REG) $(readlink -f $AHL_APPS)); for a in $AHL_SHARED; do ad+=($AHL_REAL/${a##*/}); done; }
  # init's sockets of a service (rc "socket NAME TYPE PERM", AHL_HAL_SOCKETS from ahl.Hals as NAME:TYPE:PERM: netd.rc's
  # dnsproxyd for ahl_resolv, lmkd's): made in the service's sandbox at /dev/socket/NAME before its program runs
  # (ahl_init_sockets, jni/initsock_device.c; android_get_control_socket compares that path), so its /dev/socket is a
  # directory of the world's (DW/socket/init-SERVICE), and the world's /dev/socket/NAME points there; a service of init's
  # group inet (AHL_HAL_NET) has the network
  sd=; is=(); if [ -n "$AHL_HAL_SOCKETS" ]; then sv=$(basename $sock .sock); sd=${AHL_VIEW}init-${sv#hal-}; is=(/system/bin/ahl_init_sockets $AHL_HAL_SOCKETS --)
    [ -z "$IN" ] && { mkdir -p $sd; for n in $AHL_HAL_SOCKETS; do ln -sfn $sd/${n%%:*} $DW/socket/${n%%:*}; done; }; fi
  # a service init lets signal the processes of every uid (rc "capabilities KILL", AHL_HAL_PIDS from ahl.Hals: lmkd, which
  # ends apps) is in the world's pid namespace with the world's /proc, the broker's view of every process of the world;
  # every other service in one of its own. Every service has the property service's socket and sets what AOSP's policy
  # lets its domain set (aosp/vendor/ahl/hal/PropertyArea.cpp: the sender's domain from its environment, which it reads
  # in the service's namespaces too; lmkd: sys.lmk.*, keystore2: keystore.crash_count)
  un=(--unshare-all) pr=(--proc /proc) fp=--expose-pids
  [ -n "$AHL_HAL_PIDS" ] && un=(--unshare-ipc --unshare-uts --unshare-net --unshare-cgroup-try) pr=(--bind /proc /proc) fp=--share-pids
  hn=(); [ -n "$AHL_HAL_NET" ] && hn=(--share-net)
  # the Codec2 HAL (AHL_HAL_VAAPI from ahl.Hals): its VA-API helper (native/vaapi_helper.c and its codec process native/vaapi.c,
  # glibc, outside the HAL's sandbox with this one's /dev/dri) is the GPU's side; it starts the HAL with the control socket at
  # fd 9 (AHL_VAAPI_FD, aosp/vendor/ahl/hal/codec2/ahl_vaapi.h) and ends with it. Without the variables of the device world (a bionic preload in a glibc process);
  # without the helper (AHL built without FFmpeg or libva) the HAL lists no decoders.
  va=(); [ -n "$AHL_HAL_VAAPI" ] && [ -z "$IN" ] && [ -x $AHL_N/bin/ahl_vaapi ] && va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH $AHL_N/bin/ahl_vaapi 9)
  # the camera HAL (AHL_HAL_CAMERA from ahl.Hals: AOSP's external camera HAL): its camera helper (native/camera.c, glibc, outside
  # the HAL's sandbox: the desktop's PipeWire where the launcher names it, AHL_PIPEWIRE, never a guessed one, and the session
  # bus of the camera portal) is the cameras' side; it starts the HAL with the socket of its capture devices at fd 9
  # (AHL_CAMERA_FD, aosp/vendor/ahl/hal/camera/ahl_camera.h) and ends with it. libahl_v4l2 in the HAL's process makes the V4L2
  # devices the HAL reads from it (v4l2.c). Without the helper (AHL built without PipeWire, GIO or libjpeg) the HAL
  # has no cameras.
  [ -n "$AHL_HAL_CAMERA" ] && [ -z "$IN" ] && [ -x $AHL_N/bin/ahl_camera ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH -u PIPEWIRE_REMOTE ${AHL_PIPEWIRE:+PIPEWIRE_REMOTE=$AHL_PIPEWIRE} $AHL_N/bin/ahl_camera 9)
  # the sensors HAL (AHL_HAL_SENSORS from ahl.Hals: AOSP's sensors multi-HAL with AHL's sub-HAL, aosp/vendor/ahl/hal/sensors): its
  # sensors helper (native/sensors.c, glibc, outside the HAL's sandbox: the system bus of iio-sensor-proxy) is the sensors'
  # side; it starts the HAL with the socket of its sensors at fd 9 (AHL_SENSORS_FD, ahl_sensors.h) and ends with it. The
  # sensors of the HAL's list are those the world started with (device-world.sh: DW/sensors, as its hardware features).
  # Without the helper (AHL built without GIO) the HAL has no sensors.
  [ -n "$AHL_HAL_SENSORS" ] && [ -z "$IN" ] && [ -x $AHL_N/bin/ahl_sensors ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH $AHL_N/bin/ahl_sensors 9 "$(cat $DW/sensors 2> /dev/null)")
  # AHL's service ahl.bluetooth (AHL_HAL_BLUETOOTH from ahl.Hals: aosp/vendor/ahl/hal/bluetooth, which the Bluetooth stack app of
  # the world talks to): its Bluetooth helper (native/bluetooth.c, glibc, outside the service's sandbox: the system bus of
  # the desktop's BlueZ) is the adapter's side; it starts the service with its socket at fd 9 (AHL_BLUETOOTH_FD,
  # ahl_bluetooth.h) and ends with it. Without the helper (AHL built without GIO) the world has no Bluetooth
  # (device-world.sh: no feature), and nothing asks for the service. The helper keeps the pairings this world made (the only
  # ones an app may remove) in the world's data, AHL_BLUETOOTH_BONDS.
  [ -n "$AHL_HAL_BLUETOOTH" ] && [ -z "$IN" ] && [ -x $AHL_N/bin/ahl_bluetooth ] && mkdir -p $AHL_SYS/misc/ahl_bluetooth &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH AHL_BLUETOOTH_BONDS=$AHL_SYS/misc/ahl_bluetooth/bonds $AHL_N/bin/ahl_bluetooth 9)
  # AHL's GNSS HAL (AHL_HAL_LOCATION from ahl.Hals: aosp/vendor/ahl/hal/gnss, IGnss/default of LocationManagerService's GNSS
  # provider, the world's GPS where it has one): its location helper (native/location.c, glibc, outside the HAL's sandbox:
  # the broker's file of the place set by hand, AHL_LOCATION_CONF, and the session bus of the location portal, GeoClue's) is
  # the location's side; it starts the HAL with its socket at fd 9 (AHL_LOCATION_FD, ahl_location.h) and ends with it.
  # Without the helper (AHL built without GIO) the HAL does not start: the GPS provider has no location.
  [ -n "$AHL_HAL_LOCATION" ] && [ -z "$IN" ] && [ -x $AHL_N/bin/ahl_location ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH AHL_LOCATION_CONF=$AHL_SYS/system/ahl-location $AHL_N/bin/ahl_location 9)
  # AHL's radio HAL (AHL_HAL_MODEM from ahl.Hals: aosp/vendor/ahl/hal/radio, the radio HAL of the world's telephony): its modem
  # helper (native/modem.c, glibc, outside the HAL's sandbox: the system bus of the desktop's ModemManager) is the modem's
  # side; it starts the HAL with its socket at fd 9 (AHL_MODEM_FD, ahl_modem.h) and ends with it. Without the helper (AHL
  # built without GIO) the world has no telephony (device-world.sh: no feature), and nothing asks for the HAL.
  [ -n "$AHL_HAL_MODEM" ] && [ -z "$IN" ] && [ -x $AHL_N/bin/ahl_modem ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH $AHL_N/bin/ahl_modem 9)
  # AHL's fingerprint HAL (AHL_HAL_FPRINT from ahl.Hals: aosp/vendor/ahl/hal/fingerprint, IFingerprint/default of
  # FingerprintService): its fingerprint helper (native/fprint.c, glibc, outside the HAL's sandbox: the system bus of the
  # desktop's fprintd) is the reader's side; it starts the HAL with its socket at fd 9 (AHL_FPRINT_FD, ahl_fprint.h) and ends
  # with it. Without the helper (AHL built without GIO) the world has no reader (device-world.sh: no feature), and the HAL,
  # started with the others, reports its sensor unavailable.
  [ -n "$AHL_HAL_FPRINT" ] && [ -z "$IN" ] && [ -x $AHL_N/bin/ahl_fprint ] &&
    va=(env -u LD_PRELOAD -u LD_LIBRARY_PATH $AHL_N/bin/ahl_fprint 9)
  # init's environment of its services (device-world.sh: init.environ.rc's exports and derive_classpath's, init.rc load_exports):
  # artd and the dex2oat it runs read BOOTCLASSPATH and DEX2OATBOOTCLASSPATH from it
  ie=(); mapfile -t ie < $WP/environ
  # its SELinux domain as init gives it (AHL_HAL_DOMAIN from ahl.Hals): its own SELinux checks (keystore2's of its key
  # namespaces) are AOSP's compiled policy's decisions in that domain (external-selinux-0001)
  [ -n "$AHL_HAL_DOMAIN" ] && ie+=(AHL_SELINUX_POLICY=/vendor/etc/selinux/precompiled_sepolicy AHL_SELINUX_CONTEXT=$AHL_HAL_DOMAIN)
  # thread priorities without rights as in the broker (jni/prio_device.c, AHL draft 7.2 §5); with "capabilities CHOWN" (ahl.Hals)
  # also a change of owner the sandbox cannot represent succeeds without effect (jni/owner_device.c). System programs only: a
  # vendor process' linker namespace does not reach /system/lib64
  [ "${1#/vendor/}" = "$1" ] && ie+=(LD_PRELOAD=/system/lib64/libahl_d_prio.so${AHL_HAL_CHOWN:+:/system/lib64/libahl_d_owner.so})
  [ -n "$AHL_HAL_CAMERA" ] && ie+=(LD_PRELOAD=/vendor/lib64/libahl_v4l2.so)   # its capture devices (above)
  # the composer (AHL_HAL_DISPLAY from ahl.Hals): its display is the desktop (AHL draft 7.2 §8), the Wayland socket the broker
  # has (absent: no windows, as a display that is not connected), and the broker's sockets for the seat's input and the
  # desktop's actions on tasks (/dev/socket/desktop, device-world.sh)
  wl=; if [ -n "$AHL_HAL_DISPLAY" ]; then
    wl=$WAYLAND_DISPLAY; [ -n "$wl" ] && [ "${wl#/}" = "$wl" ] && wl=$XDG_RUNTIME_DIR/$wl
    if [ -S "$wl" ]; then [ -z "$FP" ] && ie+=(WAYLAND_DISPLAY=/run/ahl/wayland) || ie+=(WAYLAND_DISPLAY=$wl); else wl=; fi
  fi
  if [ -z "$FP" ]; then
    hb=(--ro-bind $DV/system /system --ro-bind $DV/vendor /vendor --ro-bind $WP/product /product --symlink system/system_ext /system_ext --symlink /system/bin /bin "${pr[@]}" --dev /dev)
    [ -n "$sd" ] && hb+=(--bind $sd /dev/socket)
    for a in "${hd[@]}"; do hb+=(--bind $(hr $a) $a); done; [ -n "$hc" ] && hb+=(--ro-bind $hc /data/app)
    [ -n "${ad[*]}" ] && { hb+=(--bind ${ad[0]} /data --dir /mnt/expand); for a in "${ad[@]:1}"; do hb+=(--bind $a $a); done; }   # /mnt/expand: init.rc's, empty (no adopted storage; artd's cleanup looks into it)
    # /dev/hwbinder as on a device without HIDL services (hwservicemanager.disabled): libhidl only checks it is there and
    # then answers with no HIDL instances (ServiceManagement.cpp defaultServiceManager1_2: without it a null manager,
    # keystore2's get_hidl_instances dereferences it); nothing opens it
    hb+=(--ro-bind $DV/apex /apex --ro-bind $WP/linkerconfig /linkerconfig --bind-try $DW/socket/logdw /dev/socket/logdw --dev-bind /dev/null /dev/hwbinder)
    hb+=("${acb[@]}" --ro-bind $P /dev/__properties__ --bind $sock /dev/socket/rpc_servicemanager --dev-bind-try /dev/udmabuf /dev/udmabuf --unshare-user --uid $uid --gid $uid)
    [ -n "$VS" ] && hb+=(--bind $VS/vtest /dev/socket/venus)
    hb+=(--bind $DW/socket/property_service /dev/socket/property_service)
    [ -n "$AHL_HAL_PIDS" ] && [ -n "$AHL_TEST_MEMINFO" ] && hb+=(--ro-bind $AHL_TEST_MEMINFO /proc/meminfo)   # a test's meminfo for lmkd (tests/smoke/lmkdswap.sh), never set otherwise
    [ -n "$AHL_HAL_DISPLAY" ] && hb+=(--bind ${AHL_VIEW}desktop /dev/socket/desktop)
    [ -n "$wl" ] && hb+=(--bind $wl /run/ahl/wayland)
    he=(); for v in "${ie[@]}"; do he+=(--setenv "${v%%=*}" "${v#*=}"); done   # after --clearenv (bwrap applies them in order)
    exec "${va[@]}" bwrap --die-with-parent --new-session "${un[@]}" "${hn[@]}" --cap-drop ALL "${hb[@]}" --clearenv --setenv PATH $DP "${he[@]}" "${is[@]}" "$@"
  elif [ -z "$IN" ]; then   # a portal sub-sandbox, in which this role runs again
    # its pid namespace inside the broker's (--expose-pids), as natively: the broker sees the service's processes and
    # threads (the peer of its socket, the start record for Process.getUidForPid, SchedulingPolicyService's tids); or the
    # broker's itself (--share-pids, above)
    fs=(--sandbox --watch-bus $fp --forward-fd=200); [ -n "${hn[*]}" ] || fs+=(--no-network); [ -n "$sd" ] && fs+=($(ahl_expose $sd))
    fs+=("${wpf[@]}" $(ahl_expose -ro $P) --forward-fd=5)
    # /dev/udmabuf (natively bound into each service): a portal sub-sandbox has no device but /dev/dri's with share-gpu, so
    # its descriptor, opened here (--device=dri gives the main sandbox the device), at /dev/udmabuf there (minigbm's buffers)
    [ -c /dev/udmabuf ] && exec 7<>/dev/udmabuf && fs+=(--forward-fd=7)
    # logd's socket: a hard link in a view of its own (the world's /dev/socket has the init sockets of every service)
    [ -S $DW/socket/logdw ] && mkdir -p $LW && { [ -S $LW/logdw ] || ln -L $DW/socket/logdw $LW/logdw; } && fs+=($(ahl_expose $LW))
    [ -n "$VS" ] && fs+=($(ahl_expose $VS))
    # the property service's socket (above), as logd's: a hard link in a view of its own
    mkdir -p $PS && { [ -S $PS/property_service ] || ln -L $DW/socket/property_service $PS/property_service; } && fs+=($(ahl_expose $PS))
    [ -n "$AHL_HAL_DISPLAY" ] && fs+=($(ahl_expose ${AHL_VIEW}desktop))
    [ -n "$wl" ] && fs+=(--sandbox-flag=share-display "--env=WAYLAND_DISPLAY=$wl")
    for a in "${hd[@]}"; do fs+=($(ahl_expose $(hr $a))); done; [ -n "$hc" ] && fs+=($(ahl_expose -ro $hc))
    for a in "${ad[@]}"; do fs+=($(ahl_expose $a)); done
    for v in $(compgen -e | grep '^AHL_'); do fs+=("--env=$v=${!v}"); done
    [ -n "${va[*]}" ] && fs+=(--forward-fd=9)
    exec "${va[@]}" $B/spawn $sock - --retry flatpak-spawn "${fs[@]}" /bin/bash $B/box.sh $role-in "${ARGS[@]}"
  fi
  echo >&200   # it began (spawn --retry); the device's paths as symlinks in the sub-sandbox's own root and /dev
  ulimit -Sn $(h=$(ulimit -Hn); [ "$h" = unlimited ] || [ $h -gt 32768 ] && echo 32768 || echo $h)   # init.rc's, as device-world.sh (the portal's limits, not the broker's)
  ln -sfn $DV/system /system; ln -sfn $DV/vendor /vendor; ln -sfn $WP/product /product; ln -sfn $DV/system/system_ext /system_ext
  ln -sfn $P /dev/__properties__; acl; ln -sfn $DV/apex /apex; ln -sfn $WP/linkerconfig /linkerconfig
  # those of /data as symlinks; to the service mount points, as they are on a device (AHL_PATHS, jni/ahlpath.c: idmap2d
  # writes only where the realpath is /data/resource-cache)
  hp=; for a in "${hd[@]}"; do mkdir -p ${a%/*} && ln -sfn $(hr $a) $a; hp+=:$a=$(hr $a); done
  [ -n "$hc" ] && mkdir -p /data && ln -sfn $hc /data/app && hp+=:/data/app=$hc
  [ -n "$hp" ] && [ "${1#/vendor/}" = "$1" ] && ie+=(AHL_PATHS=${hp#:})
  [ -n "${ad[*]}" ] && ln -sfn ${ad[0]} /data && mkdir -p /mnt/expand   # (/mnt/expand: as above)
  # the HAL dies with the broker, as natively (--die-with-parent): fd 200 ends once the broker's spawn is gone; this
  # shell then ends the HAL (and, if the HAL ended first, the read). The shell's end alone does not: the sandbox's init
  # (bwrap) stays while any process of it is left. The portal's --watch-bus does not do it either: it misses a spawn whose
  # bus ends first, a sub-sandbox outlives the portal, and where it acts it kills only this shell: spawn's parent-death
  # signal takes the HAL along then.
  [ -n "$sd" ] && ln -sfn $sd /dev/socket   # its sockets (above)
  mkdir -p /dev/socket && ln -sfn /proc/self/fd/5 /dev/socket/rpc_servicemanager
  ln -sfn /dev/null /dev/hwbinder; [ -S $LW/logdw ] && ln -sfn $LW/logdw /dev/socket/logdw   # as above (no HIDL services); logd
  [ -e /proc/self/fd/7 ] && ln -sfn /proc/self/fd/7 /dev/udmabuf   # its descriptor (above)
  [ -n "$AHL_VENUS_SOCK" ] && ln -sfn $AHL_VENUS_SOCK /dev/socket/venus   # its render server (above)
  ln -sfn $PS/property_service /dev/socket/property_service   # the property service (above)
  [ -n "$AHL_HAL_DISPLAY" ] && ln -sfn ${AHL_VIEW}desktop /dev/socket/desktop   # the composer's (above)
  # Every process of the sub-sandbox ends with this shell (kill -1 in its own pid namespace), also when the portal's
  # --watch-bus signals the shell alone (FLAT2); in the world's pid namespace (above) this shell's own children
  if [ -z "$AHL_HAL_PIDS" ]; then trap 'kill -KILL -1 2> /dev/null' EXIT INT TERM HUP
  else trap 'kill -KILL $(jobs -p) 2> /dev/null' EXIT INT TERM HUP; fi
  ln -sfn /system/bin /bin   # (DP above; box.sh itself runs by PATH, without /bin)
  $B/spawn - - env -i PATH=$DP "${ie[@]}" "${is[@]}" "$@" 200>&- &
  read -r -u 200 2> /dev/null &   # EOF or a reset: either is the broker's end (no message for it)
  wait -n; exit
fi
# box.sh appzygote PACKAGE UID SOCK   (ahl.SystemZygote) the app's sandbox with AOSP's zygote in
# the device ART (app_process64 -Xzygote, AHL draft 7.2 §3, §4), unchanged; every process of the app is forked from it on
# ActivityManagerService's requests, which ahl.SystemZygote hands on to /dev/socket/zygote of this sandbox. The device's
# layout as for a native service (/system, /vendor, /apex, the linker configuration, the property area read only, logd),
# the app's broker socket SOCK as its service manager, its data at /data (the world's global dalvik-cache in it read only; of a
# shared user id, every package's data: AHL_APP_PACKAGES), the code of every installed package read only at /data/app, as every
# app domain reads apk_data_file on a device (app.te; createPackageContext, a dynamite module's APK): /data/app and its ~~
# directories are not listed (a device's are 0771 system's; libahl_d_appzygote's Landlock layer, jni/seal.h seal_sys_view),
# so an app finds only the packages the PackageManager shows it (package visibility), the world's app partition /product (the WebView provider, the starter app: device-world.sh) and /system_ext as the
# link into /system it is in the world (the class loader of an app of the system's partitions asks for it), its own render server at /dev/socket/venus
# (graphics: Venus, §11), only the app's uid mapped, no capabilities. The broker sockets of the app's isolated processes,
# one per isolated uid, at /dev/socket/isolated/UID (ahl.SystemZygote: SOCK without .sock, .iso). libahl_d_appzygote: what
# the sandbox refuses of the zygote's specialization, init's sockets, and an isolated process' confinement.
# /dev/socket/ahl_smaps: the broker's datagram socket of this sandbox alone (AHL_APP_SMAPS from ahl.SystemZygote), where each
# process the zygote forks hands over a descriptor of its own /proc/self/smaps (ahl.ProcessMemory, libahl_d_appzygote).
# /dev/socket/logdr: the broker's logdr of this sandbox alone (AHL_APP_LOGDR from ahl.SystemZygote), where a process of the
# sandbox reads its own uid's log lines, as from logd on a device (ahl.LogReaders).
# /dev/socket/jdwp-control: only in the sandbox of an app with android:debuggable (AHL_APP_JDWP from ahl.SystemZygote), the
# world's JDWP transport (ahl.Jdwp: adbd's jdwp service; AHL 8.3 §6.3).
# /data/system holds the broker's socket unsolzygotesocket (ahl.SystemZygote reportExits: the zygote's reports of its
# children's ends), read only for the app natively.
# The sessions' staging directories are in /data/app as well: on a device SELinux gives them to priv_app and platform_app
# (AOSP's PackageInstaller reads a session's APK by its path), here any app reads a staged file whose random name it knows
# (NAMED DEVIATION).
# The packages of the system's partitions share one sandbox and one zygote, as on a device (AHL_APP_SHARED from
# ahl.SystemZygote: the file with their names; PACKAGE is the sandbox' name, UID its number, SOCK the directory of the broker
# sockets of its uids, one per uid, at /dev/socket/uid): the zygote under the system's uid, every listed package's data of
# user 0, the network and /data/app as above. libahl_d_appzygote (AHL_UIDS) gives each process the uid it was forked for and
# its socket. The packages in it are not kept apart from each other (NAMED DEVIATION, ahl.SystemZygote). Their
# /dev/socket/property_service is the property service's socket of the system's packages (ahl_property_area:
# property_service_apps), where only the processes of the uids radio (the phone process) and system (Settings) set properties
# (owner's decisions P1 of 18.12.2026 and 20.12.2026); other apps have none.
# The network only for an app of init's group inet (INTERNET, AHL_APP_NET=1 from ahl.SystemZygote), as on a device: the
# machine's network and the resolver of bionic's processes, DnsResolver's /dev/socket/dnsproxyd, and netd's fwmark server
# /dev/socket/fwmarkd (a socket bound to a network; both ahl_resolv's, netd.rc makes them for group inet only).
# Inside a Flatpak (AHL draft 7.2 §18) the sandbox is a portal sub-sandbox (flatpak-spawn --sandbox --expose-pids: its pid
# namespace inside the broker's), in which this role runs again (appzygote-in): the device's paths are symlinks in its own root
# and /dev. /data is the data directory as the sub-sandbox has it (only what it was given), the device's names in it links to the
# registry (app) and to the app's root directory (data, user, user_de, misc, system), where the data of each package of the sandbox
# is (real directories, AHL_APPS/PKG/ce, de and prof the broker's links there): the real paths of the app's code and data are
# below /data's, as on a device, where the linker permits a class loader's System.load by real paths (libnativeloader: /data).
# Its /dev/socket is the directory
# SOCK.dev (without .sock), exposed alone: hard links of the app's broker socket, logd's, its ahl_smaps, its logdr, its render server's and
# dnsproxyd and fwmarkd (group inet), the isolated processes' directory as a symlink; the zygote makes its sockets there, where the broker
# connects (ahl.SystemZygote). The portal maps no uid: libahl_d_appzygote reports the app's (AHL_UID), the device paths of
# descriptors in the world (AHL_WORLD) for the zygote's descriptor check and those of the root directory (AHL_DATA) and of the
# registry (AHL_CODE: /data/..., for realpath() and the native bridge's guest linker) and those of the links below (the app's
# directories of the shared storage: the library lists them itself, so that they resolve to /storage/emulated/0/Android/...,
# as natively, where they are mounts), to the app's processes and the programs they run.
# The shared storage (device-world.sh: the emulated volume, user 0's at AHL_STORE/0): the system's packages see all of it
# at /storage/emulated (MediaProvider, ExternalStorageProvider, DownloadProvider; a device gives them the volume itself),
# any other app its own Android/data, Android/media and Android/obb directories of user 0 (of each package of its uid) in
# an empty skeleton it cannot write to, none of another app's (AHL 8.3 §6.5); the shared folders through MediaProvider, the
# file picker and by path (libahl_d_storage, jni/storage_device.c: ahl.storage, MediaProvider decides). /storage/self/primary and /sdcard as on a device.
if [ "$role" = appzygote ]; then
  umask 077   # init's (init.cpp), which a device's zygote and every app process inherit: new files 0600, directories 0700
  pkg=$1 uid=$2 sock=$3; d=${AHL_APP_DIR:-$AHL_APPS/$pkg}; base=${sock%.sock}; muid=$uid; SH=(); PK=()
  if [ -n "$AHL_APP_SHARED" ]; then base=${sock%.uid}; muid=1000; SH=(AHL_UIDS=1); [ -n "$IN" ] || mapfile -t PK < "$AHL_APP_SHARED"; fi   # the list: outside (the sub-sandbox does not show it)
  # the other installed packages of the app's uid (a shared user id; AHL_APP_PACKAGES from ahl.SystemZygote): their data beside
  # the app's, as a device gives the uid all of them
  UP=(); for p in $AHL_APP_PACKAGES; do [ "$p" != "$pkg" ] && UP+=($p); done
  # their sandbox' directory (its root) is the uid's, no package's: one package's removal removes no other's data (in a Flatpak
  # in the root); ahl.SystemZygote reportExits has the same
  [ -n "$IN" ] || [ ${#UP[@]} = 0 ] || d=$AHL_APPS/uid-$uid
  # an app's own directories of the shared storage, Android/TYPE/PKG of user 0's, those of all packages of its uid: in one
  # hidden directory of it, SG (Android/.uid-UID/TYPE/PKG, no media scan of it: .nomedia), with Android/TYPE/PKG a link
  # there, so that a portal sub-sandbox shows them as one path (below; one that was a directory moves there). Who sees the
  # whole storage (the broker's system services, the system's packages) has the paths in them by the link's name, as the
  # directory it is on a device (jni/ahlpath.c: StorageManagerService.mkdirs makes an app's directory only by its canonical
  # path Android/TYPE/PKG; MediaProvider's scan goes into it as into a directory)
  SG=; [ -n "$AHL_APP_SHARED" ] || SG=$AHL_STORE/0/Android/.uid-$uid
  own() { if [ -n "$SG" ]; then echo $SG/$1/$2; else readlink -m $AHL_STORE/0/Android/$1/$2; fi; }   # (one that was a shared user id's)
  # the desktop's folders in the shared storage (device-world.sh: AHL_FOLDERS, ANDROID=DESKTOP), DF: their desktop paths, which
  # the system's packages' sandbox shows at those paths, where the storage's symlinks lead
  folders() { local a x; DF=(); IFS=: read -r -a a <<< "$AHL_FOLDERS"; for x in "${a[@]}"; do DF+=("${x#*=}"); done; }
  # its /dev/socket in a portal sub-sandbox (below): a view (layout.sh), SOCK.dev a link to it
  S=${AHL_VIEW}dev-${base##*/}
  # the property area as the app's SELinux domain reads it on a device (AHL_APP_DOMAIN from ahl.SystemZygote, device-world.sh:
  # the views); the system's packages the whole area
  PV=$P; [ ${#SH[@]} = 0 ] && PV=${AHL_VIEW}props-${AHL_APP_DOMAIN:-untrusted_app}
  # the current profiles of each package of the sandbox (ART's ProfileSaver in its processes writes primary.prof there), as
  # installd prepares them on a device: AHL_APPS/PKG/prof (ahl.StandIns.Installd, which links the world's
  # /data/misc/profiles/cur/0/PKG there for artd's merge before the background dexopt), at /data/misc/profiles/cur/0/PKG; no
  # other package's (on a device another app's are not readable). No reference profile: artd's alone
  CP=misc/profiles/cur/0
  ENV=(); while read -r k n v; do [ "$k" = export ] && ENV+=("$n=$v"); done < $DV/init.environ.rc
  while read -r k n v; do [ "$k" = export ] && ENV+=("$n=$v"); done < $WP/classpath.env
  # AHL_ZYGOTE_PRELOAD=lazy: the zygote without its preload of classes and resources (ZygoteInit --enable-lazy-preload, which no
  # one asks to preload later here): a variant for measuring what the preload costs and gives (tests/smoke/zygcost.sh, AHL 8.3
  # F2.2), not a product setting
  LP=(); [ "$AHL_ZYGOTE_PRELOAD" = lazy ] && LP=(--enable-lazy-preload)
  # the boot image of this start of the world (device-world.sh: AHL_BOOT_IMAGE), loaded where it is, not relocated: its clean
  # pages are those of every zygote; AHL_BOOT_IMAGE tells libahl_d_appzygote that odsign checked it (its odsign.verification.success)
  BO=(); [ -z "$AHL_BOOT_IMAGE" ] || BO=(-Ximage:$AHL_BOOT_IMAGE -Xnorelocate)
  # /sys as an app domain reads it on a device (system/sepolicy genfs_contexts and the rules of domain, appdomain,
  # untrusted_app_all: sysfs_devices_system_cpu, sysfs_transparent_hugepage, sysfs_hwrandom, sysfs_fs_fuse_features,
  # sysfs_fs_incfs_features, sysfs_pgsize_migration): SY, those parts where the kernel has them, and nothing else of it (no
  # devices, network interfaces, firmware tables); the rest of a device's /sys an app may only traverse, not list or read
  # (sysfs: dir search). Natively the sandbox' /sys is a mount of those parts, read only. A portal sub-sandbox has Flatpak's
  # own /sys (the machine's block, bus, class, dev, devices), which no mount in it may cover: there the zygote's Landlock
  # layer (libahl_d_appzygote AHL_SYS, jni/seal.h seal_sys_view) leaves only those parts to read; it is set natively as
  # well, one way for both. For that layer the zygote gets a descriptor of the shared storage's directory, AHL_STORE_FD
  # (closed by it before it forks): a file of the shared storage handed to the app as a descriptor opens again by
  # /proc/self/fd/N, as on a device, without a path to the storage in the sandbox
  SY=devices/system/cpu:kernel/mm/transparent_hugepage:devices/virtual/misc/hw_random:fs/fuse/features:fs/incremental-fs/features:kernel/mm/pgsize_migration
  if [ -n "$IN" ]; then   # the portal sub-sandbox (below): its paths, then the zygote as natively
    echo >&200   # it began (spawn --retry)
    ulimit -Sn $(h=$(ulimit -Hn); [ "$h" = unlimited ] || [ $h -gt 32768 ] && echo 32768 || echo $h)   # init.rc's, as device-world.sh (the portal's limits, not the broker's)
    ln -sfn $DV/system /system; ln -sfn $DV/vendor /vendor; ln -sfn $WP/product /product; ln -sfn $DV/apex /apex; ln -sfn $DV/system/system_ext /system_ext
    ln -sfn $WP/linkerconfig /linkerconfig; ln -sfn $PV /dev/__properties__; ln -sfn /dev/null /dev/hwbinder; acl
    ln -sfn $DV/odm /odm; ln -sfn $DV/oem /oem; ln -sfn /system/bin /bin
    ln -sfn $S /dev/socket
    # /data (above): the data directory as the sub-sandbox has it, never the data directory itself (which has the file layout)
    [ ! -e $AHL_REAL/layout ] || { echo "box.sh: $AHL_REAL is the data directory itself" >&2; exit 1; }
    ln -sfn reg $AHL_REAL/app; for e in data user user_de misc system; do [ ! -e $d/root/$e ] || ln -sfn $d/root/$e $AHL_REAL/$e; done
    ln -sfn $AHL_REAL /data
    # the shared storage: all of it for the system's packages (MediaProvider, ExternalStorageProvider, DownloadProvider: on a
    # device their view of it is the volume's), else the app's own directories of user 0's in an empty skeleton (below). For
    # the system's packages /storage/emulated is a symlink here, natively a mount point: AHL_PATHS (jni/ahlpath.c, its own
    # library libahl_d_path after libahl_d_appzygote) makes it one, as their code expects (DownloadProvider takes a download's
    # canonical path only under /storage/emulated/USER, "Unsupported path")
    mkdir -p /storage/self; PL=/system/lib64/libahl_d_appzygote.so:/system/lib64/libahl_d_storage.so AP=()
    if [ ${#SH[@]} -gt 0 ]; then ln -sfn $AHL_STORE /storage/emulated; ln -sfn $AHL_STORE $AHL_REAL/media   # /data/media: below (natively)
      PL+=:/system/lib64/libahl_d_path.so AP=(AHL_MNT_USER=1 "AHL_PATHS=/storage/emulated=$(readlink -f $AHL_STORE):/data/media=$(readlink -f $AHL_STORE)${AHL_FOLDERS:+:$AHL_FOLDERS}")
    else for t in data media obb; do mkdir -p /storage/emulated/0/Android/$t; for p in $pkg "${UP[@]}"; do ln -sfn $(own $t $p) /storage/emulated/0/Android/$t/$p; done; done
      chmod 0555 /storage/emulated/0/Android/* /storage/emulated/0/Android /storage/emulated/0 /storage/emulated; fi
    ln -sfn /storage/emulated/0 /storage/self/primary; ln -sfn /storage/self/primary /sdcard; chmod 0555 /storage/self /storage; cd /
    [ ${#SH[@]} -gt 0 ] && exec {AHL_STORE_FD}< $AHL_STORE   # the system's packages have its path; an app's sandbox got the descriptor (below)
    for f in /proc/$$/fd/*; do n=${f##*/}; [ $n -gt 2 ] && [ $n != 200 ] && [ $n != 255 ] && [ $n != "$AHL_STORE_FD" ] && [ -e $f ] && exec {n}>&-; done   # nothing else inherited reaches the zygote
    CV=(AHL_DATA=$d/root AHL_CODE=$AHL_REAL/reg)   # libahl_d_appzygote's views of /data
    $B/spawn - - env -i PATH=$DP "${ENV[@]}" "${SH[@]}" "${AP[@]}" "${CV[@]}" LD_PRELOAD=$PL AHL_ZYGOTE_SOCKETS=1 \
      AHL_UID=$muid AHL_WORLD=$DV AHL_SYS=$SY AHL_STORE_FD=$AHL_STORE_FD ${AHL_WEBVIEW_ADDRESS:+AHL_WEBVIEW_ADDRESS=$AHL_WEBVIEW_ADDRESS} ${AHL_BOOT_IMAGE:+AHL_BOOT_IMAGE=$AHL_BOOT_IMAGE} /system/bin/app_process64 -Xzygote "${BO[@]}" /system/bin --zygote --socket-name=zygote "${LP[@]}" < /dev/null > /dev/null 2>&1 200>&- &
    read -r -u 200 2> /dev/null &   # it ends with the broker (box.sh hal); a reset is that end too, no message
    # then the app's processes as well: forked by the zygote, they would keep the sub-sandbox (its bwrap) alive; this
    # sandbox's pid namespace is the app's alone. Also when the portal's --watch-bus signals this shell alone (FLAT2)
    trap 'chmod 0700 /data/data 2> /dev/null; kill -KILL -1 2> /dev/null' EXIT INT TERM HUP
    wait -n; exit
  fi
  # /data/data holds the credential protected data of user 0, and /data/user/0 is a symbolic link to it, as in an app's
  # mount namespace on a device (Zygote isolateAppData: the packages of the app's uid in /data/data, symlink("/data/data",
  # "/data/user/0")): an app's data resolves to /data/data/PKG, and a path an app or a library wrote down as
  # /data/data/PKG/... is the same file. A root directory of before that kept them in user/0: that directory becomes data
  # the sandbox' directory, by its real path (a package's may be a link to a group's, below)
  mkdir -p $d; d=$(readlink -f $d); export AHL_APP_DIR=$d
  PD=$AHL_APPS/$pkg; mkdir -p $PD   # the app's own directory (natively its data, in a Flatpak links to it)
  mkdir -p $d/root/app $d/root/user $d/root/user_de/0 $d/root/misc $d/root/$CP; [ -n "$FP" ] || mkdir -p $PD/ce $PD/de $PD/prof
  [ -d $d/root/user/0 ] && [ ! -L $d/root/user/0 ] && [ ! -e $d/root/data ] && mv -T $d/root/user/0 $d/root/data
  mkdir -p $d/root/data; [ -L $d/root/user/0 ] || ln -s /data/data $d/root/user/0
  # an app does not list /data/data (a device's is a tmpfs of mode 0751, root's): natively the sandbox mounts one of mode 0111
  # there (below); in a portal sub-sandbox it is this directory, which the zygote makes 0111 (libahl_d_appzygote) and which
  # is its owner's again when the sandbox ends (below), before the data is placed here and for removing it
  # (ahl.StandIns.deleteTree)
  chmod 0700 $d/root/data
  # the world's global dalvik-cache (device-world.sh: the code artd compiles at the boot dexopt for the apps on read-only
  # partitions, the APEXes' and /product's, the WebView provider's among them), read only at /data/dalvik-cache, as every
  # app domain reads and runs it on a device (app.te: dalvikcache_data_file); app_process' maybeCreateDalvikCache finds it
  # made (libahl_d_appzygote: its owner and mode kept). Natively a mount point; in a portal sub-sandbox it is in /data's
  # directory by its name (layout.sh: AHL_SHARED), the link of an earlier version in the app's root and an app's own
  # directory there of one before go (nothing ever wrote to it)
  DC=$(readlink -f $AHL_SYS/dalvik-cache)
  if [ -n "$FP" ]; then rm -rf $d/root/dalvik-cache
  else [ -L $d/root/dalvik-cache ] && rm $d/root/dalvik-cache; mkdir -p $d/root/dalvik-cache; fi
  # the world's /data/misc/keychain, read only: the certificate blocklists (CertBlocklister writes them from the settings)
  # and the user's CA certificates, which every app's Conscrypt reads by their path, as every app domain on a device
  # (app.te: keychain_data_file)
  KC=$(readlink -f $AHL_SYS/misc/keychain); mkdir -p $KC
  # the overlays' idmaps (/data/resource-cache, idmap2d's; init.rc makes it), read only, as every app domain reads them on a
  # device (app.te: resourcecache_data_file): ResourcesManager loads an enabled overlay of the app by its idmap there and the
  # overlay's APK by its path (/data/app or a partition). The directory, natively a mount point, in a portal sub-sandbox in
  # /data's directory by its name as dalvik-cache (the link and the copy of earlier versions in the app's root go)
  RC=$(readlink -f $AHL_SYS/resource-cache); mkdir -p $RC
  # the WebView library's relro file (/data/misc/shared_relro), which the system's WebViewLoader writes and every app reads,
  # as on a device (app.te: shared_relro_file); natively a mount point, in a portal sub-sandbox a link to it
  SR=$(readlink -f $AHL_SYS/misc/shared_relro); mkdir -p $SR; SRO=-ro SRB=--ro-bind; [ -z "$AHL_APP_SHARED" ] || SRO= SRB=--bind
  # the boot image (above), read only where a device has the one odrefresh made (the ART APEX's data); natively a mount
  # point, in a portal sub-sandbox a link to it
  BD=; [ -z "$AHL_BOOT_IMAGE" ] || BD=$(readlink -f $AHL_SYS/misc/apexdata/com.android.art/dalvik-cache)
  for m in keychain:$KC shared_relro:$SR ${BD:+apexdata/com.android.art/dalvik-cache:$BD}; do l=$d/root/misc/${m%%:*}
    if [ -n "$FP" ]; then [ -L $l ] || rm -rf $l; mkdir -p ${l%/*}; ln -sfn ${m#*:} $l; else [ -L $l ] && rm $l; mkdir -p $l; fi; done
  . $B/render-server.sh; render_server ${AHL_VIEW}venus-app-$uid || exit 1
  # the app's own directories of the shared storage, of each package of its uid (made before its sandbox shows them; the
  # system's packages see all of it, below)
  if [ ${#PK[@]} = 0 ]; then for t in data media obb; do for p in $pkg "${UP[@]}"; do e=$AHL_STORE/0/Android/$t/$p
    if [ -n "$SG" ] && [ ! -L $e ]; then mkdir -p $e $SG/$t; mv -T $e $SG/$t/$p; ln -s ../.uid-$uid/$t/$p $e; fi
    mkdir -p $(own $t $p); done; done; if [ -n "$SG" ]; then touch $SG/.nomedia; fi; fi
  if [ -n "$FP" ]; then
    # A portal call passes a descriptor per path (and per forwarded descriptor, and stdin, stdout and stderr), and dbus-daemon's
    # session bus takes 16 per message; a view of the data directory (layout.sh) costs none. The paths here are few, and their
    # number does not grow with the packages: the data of every package of the sandbox is in its root (place), the registry
    # one path. The directories of several packages (the system's, a shared user id's other ones) are in one directory, G
    # (AHL_APPS/PKG a link to it, the broker's way: StandIns.Installd)
    # place DIR PKG: PKG's data as real directories in the root (data/PKG, user_de/0/PKG, misc/profiles/cur/0/PKG), so that
    # their real paths are below /data's; DIR/ce, de and prof (the broker's, ahl.StandIns.Installd) links there. Data that is
    # elsewhere (an earlier layout, the root of the shared user id's package that started its sandbox before) moves; none is
    # overwritten
    place() { local k t s r
      for k in ce:data de:user_de/0 prof:$CP; do t=$d/root/${k#*:}/$2 s=$1/${k%%:*}; r=$(readlink -f $s)
        [ -L $s ] && [ "$r" = "$(readlink -f $t)" ] && [ ! -L $t ] && continue
        [ ! -L $t ] || rm $t; [ ! -d $t ] || [ "$r" = $t ] || rmdir $t 2> /dev/null || { echo "box.sh: $2: data at $t and $r" >&2; exit 1; }
        if [ -d "$r" ] && [ "$r" != $t ]; then chmod u+wx "${r%/*}"; mv -T $r $t; else mkdir -p $t; fi
        ln -sfn --relative $t $s; done; }
    group() { local p; mkdir -p $G; for p; do [ -L $AHL_APPS/$p ] || { mkdir -p $AHL_APPS/$p; mv -T $AHL_APPS/$p $G/$p; ln -s ${G#$AHL_APPS/}/$p $AHL_APPS/$p; }
      place $AHL_APPS/$p $p; done; }
    [ ${#PK[@]} = 0 ] && place $PD $pkg
    [ -L $base.dev ] || rm -rf $base.dev; rm -rf $S; view $base.dev $S; ln ${AHL_VIEW}venus-app-$uid/vtest $S/venus
    fs=(--sandbox --watch-bus --expose-pids --forward-fd=200 $(ahl_expose $S) $(ahl_expose $d)
        "${wpf[@]}" $(ahl_expose -ro $PV) $(ahl_expose -ro $DC) $(ahl_expose -ro $KC) $(ahl_expose -ro $RC) $(ahl_expose $SRO $SR))
    [ -z "$BD" ] || fs+=($(ahl_expose -ro $BD))
    # the broker sockets of the system's packages' uids: a view, SOCK a link to it
    if [ ${#PK[@]} = 0 ]; then ln $sock $S/rpc_servicemanager; else U=${AHL_VIEW}uid-${base##*/}; view $sock $U; ln -s $U $S/uid; mkdir $S/rpc_servicemanager; fs+=($(ahl_expose $U))
      G=$d/pkg group "${PK[@]}"; fs+=($(ahl_expose $AHL_STORE)); [ -S $DW/socket/property_service_apps ] && ln -L $DW/socket/property_service_apps $S/property_service
      folders; for f in "${DF[@]}"; do fs+=("--sandbox-expose-path=$f"); done; fi
    [ -S $DW/socket/logdw ] && ln -L $DW/socket/logdw $S/logdw
    [ -S "$AHL_APP_SMAPS" ] && ln $AHL_APP_SMAPS $S/ahl_smaps
    [ -S "$AHL_APP_LOGDR" ] && ln $AHL_APP_LOGDR $S/logdr
    [ -S "$AHL_APP_JDWP" ] && ln $AHL_APP_JDWP $S/jdwp-control
    # the code of every installed package: the registry, read only (/data/app, above)
    fs+=($(ahl_expose -ro $AHL_REG))
    [ -L $d/root/resource-cache ] || [ ! -d $d/root/resource-cache ] || chmod u+w $d/root/resource-cache; rm -rf $d/root/resource-cache
    if [ ${#UP[@]} -gt 0 ]; then G=$AHL_APPS/uid-$uid; group "${UP[@]}"; fi
    if [ -n "$SG" ]; then fs+=($(ahl_expose $SG))
    elif [ ${#PK[@]} = 0 ]; then for t in data media obb; do fs+=($(ahl_expose $(own $t $pkg))); done; fi
    # the broker sockets of its isolated processes: a view, SOCK.iso a link to it
    if [ -d $base.iso ] || [ -L $base.iso ]; then I=${AHL_VIEW}iso-${base##*/}; view $base.iso $I; ln -s $I $S/isolated; fs+=($(ahl_expose $I)); fi
    if [ "$AHL_APP_NET" = 1 ]; then for n in dnsproxyd fwmarkd; do [ -S $DW/socket/$n ] && ln -L $DW/socket/$n $S/$n; done; else fs+=(--no-network); fi
    if [ ${#PK[@]} = 0 ]; then exec {AHL_STORE_FD}< $AHL_STORE; export AHL_STORE_FD; fs+=(--forward-fd=$AHL_STORE_FD); fi   # for the zygote's rule (above)
    for v in $(compgen -e | grep '^AHL_'); do fs+=("--env=$v=${!v}"); done
    exec $B/spawn - - --retry flatpak-spawn "${fs[@]}" /bin/bash $B/box.sh appzygote-in "${ARGS[@]}"
  fi
  data=(--bind $PD/ce /data/data/$pkg --bind $PD/de /data/user_de/0/$pkg --bind $PD/prof /data/$CP/$pkg) sm=(--bind $sock /dev/socket/rpc_servicemanager)
  if [ ${#PK[@]} = 0 ]; then mkdir -p $d/root/data/$pkg $d/root/user_de/0/$pkg $d/root/$CP/$pkg
  else data=() sm=(--bind $sock /dev/socket/uid --dir /dev/socket/rpc_servicemanager)   # the name libbinder looks for (ProcessState::init: is there a service manager socket); each process connects to its uid's (libahl_d_appzygote)
    sm+=(--bind-try $DW/socket/property_service_apps /dev/socket/property_service)   # (below)
    for p in "${PK[@]}"; do mkdir -p $AHL_APPS/$p/ce $AHL_APPS/$p/de $AHL_APPS/$p/prof $d/root/data/$p $d/root/user_de/0/$p $d/root/$CP/$p
      data+=(--bind $AHL_APPS/$p/ce /data/data/$p --bind $AHL_APPS/$p/de /data/user_de/0/$p --bind $AHL_APPS/$p/prof /data/$CP/$p); done; fi
  net=() dns=(); [ "$AHL_APP_NET" = 1 ] && net=(--share-net) dns=(--bind-try $DW/socket/dnsproxyd /dev/socket/dnsproxyd --bind-try $DW/socket/fwmarkd /dev/socket/fwmarkd)
  code=(--ro-bind $AHL_REG /data/app)
  [ ! -L $d/root/resource-cache ] || rm $d/root/resource-cache; [ ! -d $d/root/resource-cache ] || chmod u+w $d/root/resource-cache
  for p in "${UP[@]}"; do mkdir -p $AHL_APPS/$p/ce $AHL_APPS/$p/de $AHL_APPS/$p/prof $d/root/data/$p $d/root/user_de/0/$p $d/root/$CP/$p
    data+=(--bind $AHL_APPS/$p/ce /data/data/$p --bind $AHL_APPS/$p/de /data/user_de/0/$p --bind $AHL_APPS/$p/prof /data/$CP/$p); done
  iso=(); [ -d $base.iso ] && iso=(--bind $base.iso /dev/socket/isolated)
  # the shared storage (above): the system's packages all of it, an app its own directories in an empty skeleton
  st=(--dir /storage/self --symlink /storage/emulated/0 /storage/self/primary --symlink /storage/self/primary /sdcard)
  # the system's packages also the volume's lower file system at /data/media, where MediaProvider's FUSE daemon and its database's
  # backup (xattrs of /data/media/USER, .transforms/recovery) find it on a device
  if [ ${#PK[@]} -gt 0 ]; then st+=(--bind $AHL_STORE /storage/emulated --bind $AHL_STORE /data/media); folders; for f in "${DF[@]}"; do st+=(--bind "$f" "$f"); done
  else for t in data media obb; do st+=(--dir /storage/emulated/0/Android/$t); for p in $pkg "${UP[@]}"; do st+=(--bind $AHL_STORE/0/Android/$t/$p /storage/emulated/0/Android/$t/$p); done; done
    st+=(--chmod 0555 /storage/emulated/0/Android/data --chmod 0555 /storage/emulated/0/Android/media --chmod 0555 /storage/emulated/0/Android/obb)
    st+=(--chmod 0555 /storage/emulated/0/Android --chmod 0555 /storage/emulated/0 --chmod 0555 /storage/emulated); fi
  # the system's packages see the directories of a shared user id's packages in the storage as the links they are there
  # (above): libahl_d_path names what is in them by the device's paths (jni/ahlpath.c; the mount point is one already)
  pl=/system/lib64/libahl_d_appzygote.so:/system/lib64/libahl_d_storage.so ap=()
  [ ${#PK[@]} -gt 0 ] && pl+=:/system/lib64/libahl_d_path.so ap=(--setenv AHL_MNT_USER 1 --setenv AHL_PATHS "/storage/emulated=/storage/emulated${AHL_FOLDERS:+:$AHL_FOLDERS}")
  # /sys (above): the parts an app reads, read only
  sys=(--tmpfs /sys); for p in ${SY//:/ }; do [ -e /sys/$p ] && sys+=(--ro-bind /sys/$p /sys/$p); done
  sys+=(--remount-ro /sys); exec {SF}< $AHL_STORE
  exec {SC}< $DW/app-seccomp.bpf   # the socket families of the product's sandbox (device-world.sh)
  NE=(); for v in "${ENV[@]}"; do NE+=(--setenv "${v%%=*}" "${v#*=}"); done
  exec bwrap --die-with-parent --new-session --unshare-all --cap-drop ALL --unshare-user --uid $muid --gid $muid "${net[@]}" --seccomp $SC \
    --ro-bind $DV/system /system --ro-bind $DV/vendor /vendor --ro-bind $WP/product /product --ro-bind $DV/apex /apex --symlink system/system_ext /system_ext --symlink /system/bin /bin --ro-bind $WP/linkerconfig /linkerconfig \
    --ro-bind $DV/odm /odm --ro-bind $DV/oem /oem --proc /proc "${sys[@]}" --dev /dev --dev-bind /dev/null /dev/hwbinder --dev-bind-try /dev/udmabuf /dev/udmabuf --ro-bind $PV /dev/__properties__ "${acb[@]}" \
    --bind $d/root /data --tmpfs /data/data --ro-bind-try $d/root/system /data/system --ro-bind $DC /data/dalvik-cache --ro-bind $KC /data/misc/keychain ${BD:+--ro-bind $BD /data/misc/apexdata/com.android.art/dalvik-cache} $SRB $SR /data/misc/shared_relro --ro-bind $RC /data/resource-cache "${code[@]}" "${data[@]}" --chmod 0111 /data/data \
    "${sm[@]}" --bind-try $DW/socket/logdw /dev/socket/logdw ${AHL_APP_SMAPS:+--bind-try $AHL_APP_SMAPS /dev/socket/ahl_smaps} ${AHL_APP_LOGDR:+--bind-try $AHL_APP_LOGDR /dev/socket/logdr} ${AHL_APP_JDWP:+--bind-try $AHL_APP_JDWP /dev/socket/jdwp-control} --bind ${AHL_VIEW}venus-app-$uid/vtest /dev/socket/venus "${dns[@]}" "${iso[@]}" "${st[@]}" \
    --chdir / --clearenv --setenv PATH $DP "${NE[@]}" --setenv LD_PRELOAD $pl "${ap[@]}" \
    --setenv AHL_ZYGOTE_SOCKETS 1 --setenv AHL_SYS $SY ${AHL_WEBVIEW_ADDRESS:+--setenv AHL_WEBVIEW_ADDRESS $AHL_WEBVIEW_ADDRESS} --setenv AHL_STORE_FD $SF ${AHL_APP_SHARED:+--setenv AHL_UIDS 1} ${AHL_BOOT_IMAGE:+--setenv AHL_BOOT_IMAGE $AHL_BOOT_IMAGE} /system/bin/app_process64 -Xzygote "${BO[@]}" /system/bin --zygote --socket-name=zygote "${LP[@]}" < /dev/null > /dev/null 2>&1
fi
# box.sh reader SOCK   the reader (AHL 8.3 §15, jni/reader.c), one per world, of the platform: a read-only descriptor of a
# regular file that the broker hands to an app of another uid group (MediaStore "r", a FileProvider, a file of the broker) is
# the reader's descriptor of the same file, opened in its view, which is read only: written, truncated, chmod, utimes or
# setxattr through it or a new open of /proc/self/fd/N, the kernel refuses (EROFS). It serves the broker alone (libahl_d_rt
# fdFilter) on SOCK, opens only below its roots and only the file of the descriptor that comes with a request. Its roots,
# read only: the shared storage, the desktop's folders shown in it (AHL_FOLDERS), the apps' data, the registry, the device
# world and the broker's directory of copies (AHL_READER_COPIES: a copy above the memfd limit); not the world's /data, which
# has the keys. Natively also by the paths an app's or the system's sandbox has (/storage/emulated, /data/data/PKG,
# /data/user_de/0/PKG). No network, nothing else of the user, no app code. A Flatpak's sub-sandbox runs this role again
# (reader-in).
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
    fs=(--sandbox --watch-bus --no-network --forward-fd=200 $(ahl_expose ${sock%/*}))
    for d in "${RO[@]}"; do fs+=($(ahl_expose -ro $d)); done
    for f in "${FD[@]}"; do fs+=("--sandbox-expose-path-ro=$f"); done
    for v in $(compgen -e | grep '^AHL_'); do fs+=("--env=$v=${!v}"); done
    exec $B/spawn - - --retry flatpak-spawn "${fs[@]}" /bin/bash $B/box.sh reader-in "${ARGS[@]}"
  fi
  rb=(); for d in "${RO[@]}" "${FD[@]}" $DV; do rb+=(--ro-bind "$d" "$d"); done
  exec bwrap --die-with-parent --new-session --unshare-all --cap-drop ALL --ro-bind /usr /usr --symlink usr/lib /lib \
    --symlink usr/lib64 /lib64 --symlink usr/bin /bin --proc /proc --dev /dev --ro-bind $B $B "${rb[@]}" --bind ${sock%/*} ${sock%/*} \
    $B/reader $sock "${RO[@]}" "${FD[@]}" $DV "${AL[@]}"
fi
# box.sh am [cmd] COMMAND...   the shell client (ahl.Shell, AHL draft 7.2 §4): app_process64 of the device world with
# broker.dex, in a sandbox of its own with the device's layout as a native service has it (/system, /vendor, /apex, the
# linker configuration, the property area read only, logd, the property service's socket of the shell: ahl_property_area
# checks what it sets by AOSP's policy for the domain shell, owner's decision of 21.12.2026), uid 2000 (in a Flatpak as libahl_d_appzygote reports it:
# the portal maps no uid), no network, nothing of the user. Its /data is the directory AHL_SHELL (layout.sh), where the broker puts the
# shell's socket (ahl.Broker: /data/broker.sock), the client's service manager at /dev/socket/rpc_servicemanager as for
# every process of the world (libbinder without kernel binder). The shared storage as an app has it, through libahl_d_storage
# (jni/storage_device.c) in an empty skeleton: MediaProvider decides for uid 2000, as for a device's shell. Standard input and output and the
# exit status are the command's; 68: there is no broker, nothing of the command was done; 69: it ended meanwhile (ahl.D).
if [ "$role" = am ]; then
  [ "$1" = cmd ] && shift
  SH=$AHL_SHELL; mapfile -t ie < <(cat $WP/environ 2> /dev/null)
  cl=(/system/bin/app_process64 -Djava.class.path=$B/broker.dex /system/bin ahl.D shell "$@")
  se=(); for v in AHL_START_SIZE AHL_START_DEBUG AHL_START_ACTIVATION; do [ -n "${!v}" ] && se+=("$v=${!v}"); done   # of this start (ahl.Shell.launch)
  if [ -z "$IN" ]; then
    exec 9> $R/cmd.lock; flock -s 9   # the broker does not end meanwhile (ahl.DeviceLife)
    mkdir -p $SH
    # the command that started the broker (ahl: AHL_WAIT): until that one serves, or failed
    if [ -n "$AHL_WAIT" ]; then for i in $(seq 600); do [ -S $SH/broker.sock ] || [ -e $SH/failed ] && break; sleep 0.05; done; fi
    [ -e $SH/failed ] && exit 1
    [ -S $SH/broker.sock ] || { echo "box.sh: no broker ($SH/broker.sock)" >&2; exit 68; }
    mapfile -t ie < $WP/environ
    if [ -n "$FP" ]; then
      fs=(--sandbox --watch-bus --no-network --forward-fd=200 $(ahl_expose $SH) "${wpf[@]}" $(ahl_expose -ro $P))
      [ -S $LW/logdw ] && fs+=($(ahl_expose $LW))   # logd's socket in a view of its own (role hal)
      [ -S $DW/socket/property_service_shell ] && { [ $SH/property_service -ef $DW/socket/property_service_shell ] || ln -fL $DW/socket/property_service_shell $SH/property_service; }
      for v in $(compgen -e | grep '^AHL_'); do fs+=("--env=$v=${!v}"); done
      exec $B/spawn - - --retry flatpak-spawn "${fs[@]}" /bin/bash $B/box.sh am-in "${ARGS[@]}"
    fi
    ne=(); for v in "${ie[@]}" "${se[@]}"; do ne+=(--setenv "${v%%=*}" "${v#*=}"); done
    exec bwrap --die-with-parent --unshare-all --cap-drop ALL --unshare-user --uid 2000 --gid 2000 \
      --ro-bind $DV/system /system --ro-bind $DV/vendor /vendor --ro-bind $DV/apex /apex --ro-bind $WP/linkerconfig /linkerconfig \
      --proc /proc --dev /dev --dev-bind /dev/null /dev/hwbinder --ro-bind $P /dev/__properties__ "${acb[@]}" \
      --bind-try $DW/socket/logdw /dev/socket/logdw --bind-try $DW/socket/property_service_shell /dev/socket/property_service --ro-bind $B $B --bind $SH /data --bind $SH/broker.sock /dev/socket/rpc_servicemanager \
      --dir /storage/emulated/0 --dir /storage/self --symlink /storage/emulated/0 /storage/self/primary --symlink /storage/self/primary /sdcard \
      --chmod 0555 /storage/emulated/0 --chmod 0555 /storage/emulated --chmod 0555 /storage/self --chmod 0555 /storage \
      --symlink /system/bin /bin --chdir / --clearenv --setenv PATH $DP --setenv LD_PRELOAD /system/lib64/libahl_d_storage.so "${ne[@]}" "${cl[@]}"
  fi
  echo >&200; exec 200>&-   # it began (spawn --retry)
  ln -sfn $DV/system /system; ln -sfn $DV/vendor /vendor; ln -sfn $DV/apex /apex; ln -sfn $WP/linkerconfig /linkerconfig
  ln -sfn $P /dev/__properties__; ln -sfn /dev/null /dev/hwbinder; ln -sfn $SH /data; acl
  mkdir -p /dev/socket; ln -sfn /data/broker.sock /dev/socket/rpc_servicemanager; [ -S $LW/logdw ] && ln -sfn $LW/logdw /dev/socket/logdw
  [ -S /data/property_service ] && ln -sfn /data/property_service /dev/socket/property_service
  mkdir -p /storage/emulated/0 /storage/self; ln -sfn /storage/emulated/0 /storage/self/primary; ln -sfn /storage/self/primary /sdcard
  chmod 0555 /storage/emulated/0 /storage/emulated /storage/self /storage
  ln -sfn /system/bin /bin; cd /; exec env -i PATH=$DP "${ie[@]}" "${se[@]}" LD_PRELOAD=/system/lib64/libahl_d_appzygote.so:/system/lib64/libahl_d_storage.so AHL_UID=2000 "${cl[@]}"
fi
echo "box.sh: role?" >&2; exit 2

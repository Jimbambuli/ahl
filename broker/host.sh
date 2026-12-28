# host.sh: the world's sandbox, as Flatpak makes one (sourced by ahl): a scope of its own, the desktop's buses through
# xdg-dbus-proxy with the names of data/dbus-names.txt, and of the user's files only AHL's own and the folders switched on in AHL Settings.
AHL_ID=io.github.Jimbambuli.AHL

# What the world cannot start without, one function each, asked by host_ready and by check.sh: HOST_MISSING says what is missing, HOST_NEED the same for a window (native/splash.c: need)
need_libc() {
  local v; v=$(getconf GNU_LIBC_VERSION 2> /dev/null); HOST_LIBC=${v#glibc }   # (musl's getconf has none)
  [ -z "$AHL_CLI" ] || [ "$(printf '%s\n' "${HOST_LIBC:-0}" $AHL_GLIBC | sort -V | head -1)" = $AHL_GLIBC ] || {
    HOST_NEED="glibc $AHL_GLIBC" HOST_MISSING="AHL needs glibc $AHL_GLIBC or newer, this system has ${HOST_LIBC:-another C library}"; return 1; }
}
need_programs() {
  local p m=
  for p in bwrap xdg-dbus-proxy unzip gdbus setpriv; do command -v $p > /dev/null || m="$m $p"; done
  env --default-signal=TERM true 2> /dev/null || m="$m coreutils"   # (BusyBox's have not the options these scripts use, rm's --one-file-system among them)
  [ -z "$m" ] || { HOST_NEED="programs$m" HOST_MISSING="programs of the desktop that AHL needs are not installed:$m"; return 1; }
  [[ $(bwrap --help 2>&1) = *--allow-new-privs* ]] || { HOST_NEED= HOST_MISSING="AHL needs its own bubblewrap, bin/bwrap beside broker/"; return 1; }   # (box.sh; our bwrap also has --disable-userns)
}
need_userns() {
  local p v
  for p in user.max_user_namespaces kernel.unprivileged_userns_clone; do   # (the second: Debian's and Arch's kernels)
    read -r v 2> /dev/null < /proc/sys/${p/.//} && [ "$v" = 0 ] || continue
    [ $p = kernel.unprivileged_userns_clone ] && v=1 || v=10000
    HOST_NEED="userns sudo sysctl -w $p=$v" HOST_MISSING="user namespaces are switched off, AHL needs them for its sandboxes: sudo sysctl -w $p=$v (for good: in a file in /etc/sysctl.d)"; return 1
  done
}
# Android's shared storage is a FUSE mount in each app's sandbox
need_fuse() { ! fuse_closed || { HOST_NEED="fuse sudo modprobe fuse" HOST_MISSING="AHL needs FUSE for the apps' shared storage, /dev/fuse is missing or closed to you: sudo modprobe fuse"; return 71; }; }
need_vulkan() { vulkan_driver || { HOST_NEED=vulkan HOST_MISSING="there is no Vulkan driver (Mesa's package: mesa-vulkan-drivers)"; return 1; }; }
# host_ready: can the world start here? Else the first thing that is missing
host_ready() {
  local need=
  running && return 0
  need_libc && need_programs && need_userns && need_fuse && need_vulkan || return
  # Two one-time setups that ask for the password together in the one window (setup_sandbox): an AppArmor profile, and a udev rule where /dev/udmabuf, which Android's
  # graphics buffers come from, is closed to the session. Each only where it is still needed; a window never shows otherwise.
  ! sandbox_closed || need="AppArmor keeps AHL from its sandboxes"
  ! udmabuf_closed || need="${need:+$need, and }/dev/udmabuf is closed to you"
  [ -z "$need" ] && return 0
  HOST_NEED=allow HOST_MISSING="AHL needs a one-time setup that asks for your password ($need). Press Allow in the window, or run in a terminal: $(printf %q "$CMD") --setup-sandbox"; return 1
}
# the system lets only programs it knows make user namespaces (a sandbox in a sandbox, as the world's), and not this bwrap
sandbox_closed() {
  local p
  [ "$(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2> /dev/null || echo 0)" != 0 ] || return 1
  p=$(command -v bwrap)
  ! "$p" --unshare-user --unshare-pid --ro-bind / / --proc /proc "$p" --unshare-user --unshare-pid --ro-bind / / true 2> /dev/null
}
# The graphics' buffers of Android come from /dev/udmabuf (minigbm): without it SurfaceFlinger ends again and again and no window ever shows
graphics_ready() {
  [ -e /dev/udmabuf ] || { GFX_MISSING="no window can show: /dev/udmabuf is missing (the kernel's udmabuf module: sudo modprobe udmabuf)"; return 1; }
  ! udmabuf_closed || { GFX_MISSING="no window can show: /dev/udmabuf is not open to you; log in at the screen (the session's user gets it), or add a udev rule: $UDEV_TEXT"; return 1; }
}
# the sound the world gets, as AHL_PIPEWIRE and AHL_PULSE (sockets), where the caller has not named it (AHL_PIPEWIRE; empty: none)
host_sound() {
  local v sound=
  # PulseAudio for the sound where there is no PipeWire, or beside one that has only the cameras and the screen: its server says who it is
  # (PipeWire's own says so; one that does not answer plays nothing)
  if [ -z "${AHL_PIPEWIRE+set}" ]; then
    v=${PULSE_SERVER:-unix:$XDG_RUNTIME_DIR/pulse/native}; v=${v#unix:}
    if [ ! -S "$v" ]; then :
    elif [ ! -S "$XDG_RUNTIME_DIR/pipewire-0" ]; then sound=$v
    else case $(PULSE_SERVER=unix:$v timeout 2 $AHL_N/bin/ahl_audio_pulse --server 2> /dev/null) in ""|*PipeWire*) ;; *) sound=$v;; esac; fi
  fi
  [ -S "$XDG_RUNTIME_DIR/pipewire-0" ] && export AHL_PIPEWIRE=${AHL_PIPEWIRE-$XDG_RUNTIME_DIR/pipewire-0}
  if [ -n "$sound" ]; then export AHL_PULSE=${AHL_PULSE-$sound}; fi
}
AHL_GLIBC=2.39   # the oldest the package runs with (appimage/build.sh)
# a Vulkan driver where the world sees it (/usr and /etc/vulkan): one the environment names, or in the loader's own directories
vulkan_driver() { [ -n "$(vulkan_named)" ] || compgen -G '/usr/share/vulkan/icd.d/*.json' > /dev/null || compgen -G '/usr/local/share/vulkan/icd.d/*.json' > /dev/null || compgen -G '/etc/vulkan/icd.d/*.json' > /dev/null; }
# vulkan_named: those of the drivers the environment names that the world sees, as VK_DRIVER_FILES has them (VK_ICD_FILENAMES: its older name)
vulkan_named() {
  local f l= IFS=:
  for f in ${VK_DRIVER_FILES:-$VK_ICD_FILENAMES}; do [[ $f = /usr/* || $f = /etc/vulkan/* ]] && [ -e "$f" ] && l=${l:+$l:}$f; done
  printf %s "$l"
}
# as_root CMD...: with sudo at a terminal, else with the desktop's password window
as_root() { if [ -t 0 ] && [ -t 2 ]; then sudo "$@"; else pkexec "$@"; fi; }
SANDBOX_PROFILE=/etc/apparmor.d/ahl
UDEV_RULE=/etc/udev/rules.d/70-ahl.rules UDEV_TEXT='KERNEL=="udmabuf", TAG+="uaccess"'
# apparmor_profile NAME PROGRAM: AppArmor's profile that lets PROGRAM make user namespaces (a package installs its own: make-ahl install); beside AHL's bwrap also storagemount,
# which a command of the shell starts first (box.sh)
apparmor_profile() { printf 'abi <abi/4.0>,\nprofile %s "%s" flags=(unconfined) {\n  userns,\n}\n' "$1" "${2/%\/bin\/bwrap//\{bin/bwrap,own/bin/storagemount\}}"; }
# /dev/udmabuf (Android's graphics buffers come from it) is there but closed to us: a udev rule (uaccess) would open it to the session at the screen
fuse_closed() { ! { : <> /dev/fuse; } 2> /dev/null; }
udmabuf_closed() { [ -e /dev/udmabuf ] && ! { [ -r /dev/udmabuf ] && [ -w /dev/udmabuf ]; }; }
# setup_sandbox: in one password prompt, what this system still needs so the sandboxes run and a window shows -- an AppArmor profile that lets
# the AppImage's file, or the bwrap of an AHL that is none, make user namespaces (and nothing to anyone else; what it starts keeps the profile), and a udev rule that
# opens /dev/udmabuf to the session. Each only where it is missing; both take effect at once, without a restart.
setup_sandbox() {
  local prof= t rule= f=${AHL_CLI:-$(readlink -f $T/bin/bwrap)}
  if sandbox_closed; then
    [[ $f != *[\"\\*?{}\[\]^@,]* ]] || failed 1 "$f: AppArmor reads characters of this path as a pattern, move or rename it"
    t=$(mktemp); apparmor_profile ahl "$f" > $t; prof=$t
  fi
  udmabuf_closed && rule=1
  [ -n "$prof$rule" ] || { echo "ahl: the sandbox setup is already in place"; return; }
  # one call, one password: a copy of the profile (root may not read the AppImage's own FUSE mount), the rule by its fixed text
  as_root sh -c '
    [ -z "$1" ] || { install -m 644 "$1" "$2" && apparmor_parser -r "$2"; } || exit 1
    [ -z "$3" ] || { printf "%s\n" "$4" > "$3" && chmod 644 "$3" && udevadm control --reload && udevadm trigger /dev/udmabuf; } || exit 1
  ' sh "$prof" "$SANDBOX_PROFILE" "${rule:+$UDEV_RULE}" "$UDEV_TEXT" || { [ -z "$prof" ] || rm -f "$prof"; failed 1 "the sandbox setup did not finish: ${HOST_MISSING:-no root rights}"; }
  [ -z "$prof" ] || rm -f "$prof"
  echo "ahl: the sandbox setup is done"
  [ -z "$prof" ] || echo "ahl: AppArmor's profile is at $SANDBOX_PROFILE for $f; run this again after moving the file"
  [ -z "$rule" ] || echo "ahl: a udev rule at $UDEV_RULE opens /dev/udmabuf to you"
}

# session_env NAME: does a variable of the desktop's session reach the world? What the session and graphics drivers need, nothing else (tokens, agents' sockets)
session_env() {
  case $1 in
    XDG_ACTIVATION_TOKEN) return 1;;   # the command's that started the world
    AHL_*|HOME|PATH|USER|LOGNAME|SHELL|LANG|LANGUAGE|LC_*|TZ|WAYLAND_DISPLAY|XDG_*|DBUS_*|PULSE_SERVER|LD_LIBRARY_PATH) ;;
    ALSA_*|GST_*|GI_*|PYTHONUSERBASE|MESA_*|LIBGL_*|GALLIUM_*|LIBVA_*|VK_*|DRI_PRIME|__EGL_*|__GL*|__NV*|__VK_*) ;;
    *) return 1;;
  esac
}

# app_memory CGROUP: the memory one app's cgroup gets at most (box.sh), in bytes: three quarters of the machine's, or of a smaller limit CGROUP is under. An app that
# leaks reaches it before the machine's memory ends, and the kernel then looks for its victim in this cgroup alone, not among the other apps
app_memory() {
  local g=$1 l m=$(( $(sed -n 's/^MemTotal: *\([0-9]*\) kB/\1/p' /proc/meminfo) * 1024 ))
  while [ "$g" != /sys/fs/cgroup ]; do l=$(cat $g/memory.max 2> /dev/null || echo max); [ "$l" = max ] || [ $l -ge $m ] || m=$l; g=${g%/*}; done
  echo $((m / 4 * 3))
}

# host_mount: the process that serves this AppImage's mount (its runtime, the file system in user space): it has the other end of a pipe this one inherited,
# and ends with the last that holds it. It has to be in the world's scope, else it ends with the unit of the app that was started first
host_mount() {
  local p f i; [ -n "$APPIMAGE" ] && [[ $T == /tmp/.mount_* ]] || return 0
  i=" $(find /proc/$$/fd -lname 'pipe:*' -printf '%l ' 2> /dev/null)"
  for p in $(find /proc -maxdepth 2 -path '/proc/[0-9]*/exe' -lname "$(readlink -f "$APPIMAGE" | sed 's/[][*?\\]/\\&/g')" -printf '%h\n' 2> /dev/null); do p=${p#/proc/}
    for f in $(find /proc/$p/fd -lname 'pipe:*' -printf '%l ' 2> /dev/null); do [[ $i != *" $f "* ]] || { echo $p; return 0; }; done
  done
}

# The world in a systemd scope of its own, not in the unit of the app that was started first: its end, or an app over the memory limit, does not
# end the world (OOMPolicy). Delegate: box.sh puts each app's sandbox in a cgroup of its own below it (AHL_CGROUP), which systemd-oomd then takes alone.
# Without systemd's user manager: as it was started.
host_scope() {
  local u=app-$AHL_ID-$$.scope o i g p; unset AHL_CGROUP
  local m=($(host_mount) $$)
  command -v busctl > /dev/null || return 0
  for o in "6 OOMPolicy s continue" 5; do   # (a scope has OOMPolicy since systemd 253)
    busctl --user --timeout=5 call org.freedesktop.systemd1 /org/freedesktop/systemd1 org.freedesktop.systemd1.Manager StartTransientUnit 'ssa(sv)a(sa(sv))' \
      $u fail $o PIDs au ${#m[@]} ${m[*]} Description s "AHL (Android)" Slice s app.slice CollectMode s inactive-or-failed Delegate b true 0 > /dev/null 2>&1 && break
    [ "$o" != 5 ] || return 0
  done
  for i in $(seq 100); do g=$(sed -n 's/^0:://p' /proc/self/cgroup); [ "${g##*/}" != $u ] || break; sleep 0.02; done
  [ "${g##*/}" = $u ] || return 0
  # no process beside a cgroup's children: these, and with them the world, in one of its own
  g=/sys/fs/cgroup$g
  { mkdir $g/world && for p in ${m[@]}; do echo $p > $g/world/cgroup.procs; done && echo +memory > $g/cgroup.subtree_control; } 2> /dev/null && export AHL_CGROUP=$g AHL_APP_MEMORY=$(app_memory $g) || true
}

# host_buses DIR: the session and the system bus at DIR/session and DIR/system, each through a filter with the rights of a Flatpak (its own names, the
# desktop's and the document portal) and the names of data/dbus-names.txt. The proxy's root has
# Flatpak's /.flatpak-info, by which the portals treat the world as a Flatpak: files the user picks come through the document portal, and
# thread numbers (Realtime: the audio helper's) are translated from the world's pid namespace, which bwrapinfo.json names (world_sandbox).
host_buses() {
  local d=$1 k n s a i up=() run=$XDG_RUNTIME_DIR
  s=${DBUS_SESSION_BUS_ADDRESS:-unix:path=$run/bus} a=${DBUS_SYSTEM_BUS_ADDRESS:-unix:path=/run/dbus/system_bus_socket}
  mkdir -p $d; rm -f $d/session $d/system
  local ses=(--filter --own=$AHL_ID --own="$AHL_ID.*" --own=org.mpris.MediaPlayer2.$AHL_ID --own="org.mpris.MediaPlayer2.$AHL_ID.*"
    "--call=org.freedesktop.portal.Desktop=*" "--call=org.freedesktop.portal.Documents=*" "--broadcast=org.freedesktop.portal.Desktop=@/org/freedesktop/portal/*") sys=(--filter)
  while read -r k n; do case $k in session) ses+=(--talk=$n);; system) sys+=(--talk=$n);; esac; done < $T/broker/dbus-names
  # what the proxy sees: the buses' sockets and DIR
  for i in "$s" "$a"; do [[ $i =~ path=([^,;]+) ]] && [ -S "${BASH_REMATCH[1]}" ] && up+=(--bind "$(readlink -f "${BASH_REMATCH[1]}")" "${BASH_REMATCH[1]}"); done
  # (it ignores SIGTERM as the world's bwrap: at the session's end the broker still writes)
  ( trap '' TERM; exec bwrap --die-with-parent --unshare-ipc --unshare-uts --cap-drop ALL --tmpfs / --dev /dev --proc /proc --ro-bind /usr /usr \
      $(system_dirs lib lib64 bin) --ro-bind-try /etc/ld.so.cache /etc/ld.so.cache "${up[@]}" --bind $d $d --ro-bind-data 6 /.flatpak-info --ro-bind "$(command -v xdg-dbus-proxy)" /proxy \
      ${LD_LIBRARY_PATH:+--setenv LD_LIBRARY_PATH "$LD_LIBRARY_PATH"} /proxy "$s" $d/session "${ses[@]}" "$a" $d/system "${sys[@]}" \
      6< <(printf '[Application]\nname=%s\nruntime=runtime/%s/%s/native\n\n[Instance]\ninstance-id=%s\n\n[Context]\nshared=network;\n' $AHL_ID $AHL_ID $(uname -m) $AHL_INSTANCE) ) 7>&- 2> $AHL_LOG/buses.log & BUSES=$!
  for i in $(seq 300); do [ -S $d/session ] && [ -S $d/system ] && return 0; kill -0 $BUSES 2> /dev/null || break; sleep 0.01; done
  echo "ahl: the D-Bus filter (xdg-dbus-proxy) did not start" >&2; return 1
}

# host_etc: bwrap's options in ETC for what the world has of /etc, as a Flatpak: of the machine its names, time and network, and the settings of the
# libraries of /usr; no accounts but the user's, no services' files. A link stays one (the time zone is /etc/localtime's target).
host_etc() {
  local f
  ETC=(--dir /etc)
  for f in machine-id hostname os-release localtime timezone locale.conf hosts host.conf gai.conf nsswitch.conf resolv.conf services protocols \
      ld.so.cache ld.so.conf ld.so.conf.d alternatives fonts ssl pki ca-certificates ca-certificates.conf crypto-policies gnutls pkcs11 mime.types xdg \
      vulkan glvnd egl OpenCL drirc nvidia libva.conf vdpau_wrapper.cfg pipewire alsa asound.conf dconf gtk-3.0 reader.conf.d; do
    if [ -L /etc/$f ]; then ETC+=(--symlink "$(readlink /etc/$f)" /etc/$f); else ETC+=(--ro-bind-try /etc/$f /etc/$f); fi
  done
}
# the lines of the user alone, as Flatpak's
host_user() { getent $1 $(id -$2); echo "${3}:x:65534:${4}"; }

# world_sandbox: the device world in a sandbox as Flatpak's: tmpfs root and /dev, host /usr and /etc read only, the tree at /app/ahl with real directories (the linker
# checks namespaces by realpath), a pid namespace of its own, ends with the broker. Of the desktop: AHL's data, its folders (XDG) switched on in AHL
# Settings, the directories of the menu entries and of the autostart, and the sockets of Wayland, PipeWire or PulseAudio, pcscd, sensord and the filtered buses.
world_sandbox() {
  local e r d v k n x on docfd off=() w=$(readlink -f $W) run=$XDG_RUNTIME_DIR doc ins
  export AHL_INSTANCE=ahl-$$
  # (asked beside the start, which waits 1 s at most for its answer: no files through the portal then, until the next start)
  exec {docfd}< <(timeout 1 gdbus call --session --dest org.freedesktop.portal.Documents --object-path /org/freedesktop/portal/documents --method org.freedesktop.portal.Documents.GetMountPoint 2> /dev/null)
  host_buses $AHL_RUN/bus || return 1
  host_etc
  # (--allow-new-privs: what bwrap marks here every app would inherit; box.sh's sandboxes but the apps' mark themselves)
  local sb=(bwrap --allow-new-privs --unshare-pid --unshare-ipc --unshare-uts --hostname localhost --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc
    --ro-bind /usr /usr $(system_dirs lib lib64 bin sbin)
    "${ETC[@]}" --ro-bind-data 11 /etc/passwd --ro-bind-data 12 /etc/group --dir /tmp --dir /var --symlink ../run /var/run)
  # /sys: the parts Flatpak shows, and those an app domain reads on a device (box.sh SY)
  for d in block bus class dev devices kernel/mm/transparent_hugepage kernel/mm/pgsize_migration fs/fuse/features fs/incremental-fs/features; do sb+=(--ro-bind-try /sys/$d /sys/$d); done
  # (/dev/fuse: box.sh's storagemount alone opens it; no sandbox of an app has it)
  for d in $(gpu_devices) /dev/input /dev/udmabuf /dev/fuse; do sb+=(--dev-bind-try $d $d); done
  # the resolver's file where /etc/resolv.conf links to it (its directory: the file is replaced)
  r=$(readlink -f /etc/resolv.conf); case $r in /run/systemd/resolve/*) sb+=(--ro-bind-try ${r%/*} ${r%/*});; /etc/*|"") ;; *) sb+=(--ro-bind-try "$r" "$r");; esac
  # the desktop's sockets
  sb+=(--perms 0700 --dir "$run"); v=$WAYLAND_DISPLAY; [ -z "$v" ] || [ "${v#/}" != "$v" ] || v=$run/$v
  for d in "$v" "$AHL_PIPEWIRE" "$AHL_PULSE" /run/pcscd/pcscd.comm /run/sensord.sock; do [ -S "$d" ] && sb+=(--bind "$d" "$d"); done
  # the document portal's files of AHL, at the host's path and at Flatpak's
  doc=$(sed -n "s/^(b\?'\(.*[^\\]\)\(\\\\x00\)\?',)$/\1/p" <&$docfd); exec {docfd}<&-
  if [ -n "$doc" ] && [ -d "$doc/by-app" ]; then d=$doc/by-app/$AHL_ID; sb+=(--bind-try "$d" "$run/doc" --bind-try "$d" /run/flatpak/doc); fi
  # AHL's data
  sb+=(--bind $w $w); [ $w = $W ] || sb+=(--bind $w $W)
  # the desktop's folders; one that is switched off is an empty directory by its name, so that AHL Settings still offers it
  for k in DOWNLOAD:downloads DOCUMENTS:documents PICTURES:pictures MUSIC:music VIDEOS:videos; do
    n=XDG_${k%:*}_DIR; d=$(xdg_dir ${k%:*}); unset $n; [ -n "$d" ] || continue; export $n="$d"
    if grep -qxF "$STARTER ${k#*:} off" $AHL_SYS/system/app-config 2> /dev/null; then off+=(--dir "$d"); else sb+=(--bind "$d" "$d"); fi
  done
  sb+=("${off[@]}")
  # the menu entries' and the autostart's own directories
  if [ "${AHL_DESKTOP_DATA#/}" != "$AHL_DESKTOP_DATA" ]; then for d in "$AHL_DESKTOP_DATA"/{applications,icons/hicolor}; do mkdir -p "$d" && sb+=(--bind "$d" "$d"); done; fi
  [ "${AHL_AUTOSTART#/}" = "$AHL_AUTOSTART" ] || { mkdir -p "$AHL_AUTOSTART" && sb+=(--bind "$AHL_AUTOSTART" "$AHL_AUTOSTART"); }
  [ -z "$AHL_CGROUP" ] || sb+=(--bind $AHL_CGROUP /run/ahl/cgroup --setenv AHL_CGROUP /run/ahl/cgroup)
  for e in $T/*; do r=$(readlink -f $e); sb+=(--ro-bind $r /app/ahl/${e##*/}); [ -L $e ] && sb+=(--ro-bind $r $r); done
  [ ! -d $T/bin ] || sb+=(--setenv PATH /app/ahl/bin:/usr/bin:/bin)   # the AppImage's own programs first
  [ ! -f "$AHL_STARTER_APK" ] || sb+=(--ro-bind "$AHL_STARTER_APK" "$AHL_STARTER_APK")   # (tests)
  for v in $(compgen -e); do session_env $v || [ $v = HOSTNAME ] || sb+=(--unsetenv $v); done
  v=$(vulkan_named); sb+=(--unsetenv VK_ICD_FILENAMES --unsetenv VK_DRIVER_FILES); [ -z "$v" ] || sb+=(--setenv VK_DRIVER_FILES "$v")   # (for render-server.sh)
  # the instance's directory, as Flatpak has it for its own: the portals read the world's pid namespace there; the lock keeps Flatpak from collecting it
  ins=$run/.flatpak/$AHL_INSTANCE; mkdir -p $ins; : > $ins/.ref
  sb+=(--ro-bind $ins/.ref /run/ahl/ref --lock-file /run/ahl/ref --info-fd 8)
  # its bwrap ignores SIGTERM, which would end the world with it at once; device-world.sh has the default again
  ( trap '' TERM; exec "${sb[@]}" --setenv DBUS_SESSION_BUS_ADDRESS unix:path=$AHL_RUN/bus/session --setenv DBUS_SYSTEM_BUS_ADDRESS unix:path=$AHL_RUN/bus/system \
      --setenv AHL_TREE /app/ahl --setenv AHL_B /app/ahl/broker --setenv AHL_N /app/ahl/own --setenv AHL_HOME $W env --default-signal=TERM bash /app/ahl/broker/device-world.sh 8> $ins/bwrapinfo.json \
      11< <(host_user passwd u nobody 65534:nobody:/:/usr/sbin/nologin) 12< <(host_user group g nobody) ) || true
  rm -f $ins/bwrapinfo.json $ins/.ref; rmdir $ins 2> /dev/null || true
  { kill -KILL $BUSES; wait $BUSES; } 2> /dev/null || true
}

# check.sh: does this computer suit AHL? (sourced by ahl.) `ahl check` prints it, AHL Settings shows it (checks_serve). What the world cannot start without
# is asked by the functions of the start itself (host.sh: need_*, sandbox_closed). No name of the user, the machine, a network or a file is in it.
#   checks: a line per point, tabs between: STATE (good|limited|missing) POINT CASE ARG SENTENCE. AHL Settings has the text of POINT and CASE in the user's language
#   (check_POINT, check_POINT_CASE with ARG), SENTENCE is the English one
CHECK_MEMORY_GB=4 CHECK_DISK_GB=5   # below: limited
CHECK_LANDLOCK=10   # the version with all that isolated processes are confined with (SEAL_LANDLOCK_FULL, broker/jni/seal.h)
CHECK_FIFO=$AHL_RUN/check.fifo
declare -gA CHECK_NAME=([libc]="C library" [programs]="Programs" [userns]="User namespaces" [sandbox]="Sandboxes" [fuse]="FUSE" [vulkan]="Graphics" [devices]="Graphics devices"
  [wayland]="Windows" [gc]="Memory management" [pressure]="Memory pressure" [landlock]="Landlock" [sound]="Sound" [portals]="Desktop portals" [memory]="Memory" [disk]="Free space")
CHECK_POINTS="libc programs userns sandbox fuse vulkan devices wayland gc pressure landlock sound portals memory disk"

says() { printf '%s\t%s\t%s\t%s\t%s\n' "$1" $POINT "$2" "$3" "$4"; }   # STATE CASE ARG SENTENCE
ask() { timeout 10 $AHL_N/bin/ahl_check $1 2> /dev/null; }
need() { "need_$1" || { says missing none "" "${HOST_MISSING^}."; return 1; }; }   # the start's own words

check_libc() { need libc && says good good "glibc $HOST_LIBC" "glibc $HOST_LIBC."; }
check_programs() { need programs || { NOBOX=1; return; }; says good good "" "All programs that AHL needs are installed."; }
check_userns() { need userns || { NOBOX=1; return; }; says good good "" "The kernel lets AHL make its sandboxes."; }
check_sandbox() {
  local lsm=
  [ ! -e /sys/fs/selinux/enforce ] || lsm=SELinux
  [ "$(cat /sys/module/apparmor/parameters/enabled 2> /dev/null)" != Y ] || lsm=AppArmor
  if ! command -v bwrap > /dev/null; then says missing none "" "bubblewrap is not installed."
  elif sandbox_closed; then NOBOX=1; says missing closed "" "AppArmor keeps AHL from its sandboxes. Run once: ahl --setup-sandbox (it asks for your password)."
  else says good good "${lsm:-–}" "The system's protection (${lsm:-neither AppArmor nor SELinux}) lets AHL work."; fi
}
check_fuse() { need fuse && says good good "" "The apps' shared storage works."; }
# gpu_ask vulkan|devices: ahl_check with the driver the render server would take
gpu_ask() { local v; v=$(vulkan_named); ( unset VK_ICD_FILENAMES VK_DRIVER_FILES; [ -z "$v" ] || export VK_DRIVER_FILES=$v; ask $1 ); }
# gpu_inside: ahl_check vulkan where the render server is: in its sandbox, in the world's
gpu_inside() (
  local v; v=$(vulkan_named); unset VK_ICD_FILENAMES VK_DRIVER_FILES; [ -z "$v" ] || export VK_DRIVER_FILES=$v
  world_view
  timeout 10 bwrap --allow-new-privs --unshare-pid --unshare-ipc --unshare-uts --die-with-parent --cap-drop ALL "${WORLD_VIEW[@]}" --setenv AHL_TREE /app/ahl --setenv AHL_HOME $W \
    bash -c '. /app/ahl/broker/layout.sh; . /app/ahl/broker/render-server.sh; render_sandbox; n=$(readlink -f /app/ahl/own); exec "${RENDER_SANDBOX[@]}" --ro-bind $n $n $n/bin/ahl_check vulkan' 2> /dev/null < /dev/null
)
# gpu_closed: the driver finds a graphics card, but (asked by the caller) not in the render server's sandbox: HOST_MISSING and HOST_NEED (host.sh) with the device files that
# it opens out here and AHL does not know, HOST_LACKS. 1: it finds none out here either
gpu_closed() {
  local d k known
  [[ $(gpu_ask vulkan) == *"gpu "* ]] || return 1
  HOST_LACKS= known="$(export AHL_GPU_DEVICES=$(gpu_named); gpu_devices)
    /dev/null /dev/zero /dev/full /dev/random /dev/urandom /dev/tty /dev/ptmx /dev/pts /dev/udmabuf"   # (the second line: every sandbox's, and one that Mesa's do without)
  while read -r _ d; do gpu_device "$d" || continue
    for k in $known; do [[ $d != $k && $d != $k/* ]] || continue 2; done
    HOST_LACKS+=", $d"
  done < <(gpu_ask devices | sort -u)
  HOST_LACKS=${HOST_LACKS#, }; HOST_LACKS=${HOST_LACKS:-/dev/…}
  HOST_NEED="closed $HOST_LACKS" HOST_MISSING="The driver finds your graphics card, but not in AHL's sandbox: it lacks a device file ($HOST_LACKS). Write it into ~/.config/ahl/gpu-devices, one a line, and start AHL again."
}
check_vulkan() {
  local l; need vulkan || return
  l=$(gpu_ask vulkan)
  # what counts is what the render server finds; not asked where no sandbox runs, which has a point of its own
  if [[ $l == *"gpu "* ]] && [ -z "$NOBOX" ]; then l=$(gpu_inside)
    [[ $l == *"gpu "* ]] || ! gpu_closed || { says missing closed "$HOST_LACKS" "$HOST_MISSING"; return; }; fi
  if [[ $l == *"gpu "* ]]; then l=$(sed -n 's/^gpu //p' <<< "$l" | paste -sd ';' | sed 's/;/; /g'); says good good "$l" "$l."
  elif [ -n "$l" ]; then CPU=1; says limited cpu "${l#cpu }" "Only the processor draws (${l#cpu }), games are slow. Install your graphics card's Vulkan driver."
  else says missing dead "" "A Vulkan driver is installed but finds no graphics card. Install the one for your graphics card."; fi
}
# (only where the user has written something that has no effect)
check_devices() {
  local l; l=$(gpu_file ignored); [ -z "$l" ] || says limited ignored "$l" "Lines of ~/.config/ahl/gpu-devices without effect: $l. Only character devices below /dev that exist, no input devices, cameras or sound cards."
}
# (what the composer HAL needs, and what a window lacks without the others: WaylandFrameComposer.cpp; a processor's buffers go by wl_shm)
check_wayland() {
  local g p no= less=
  g=$(ask wayland) || { says missing none "" "There is no Wayland session here. Log in to a Wayland session of your desktop; AHL has no windows under X11."; return; }
  for p in wl_compositor wl_subcompositor wl_shm xdg_wm_base wp_viewporter $([ -n "$CPU" ] || echo zwp_linux_dmabuf_v1); do grep -qx "global $p" <<< "$g" || no+=" $p"; done
  for p in xdg_activation_v1 zwp_text_input_manager_v3 zwp_pointer_constraints_v1 zwp_relative_pointer_manager_v1 wl_data_device_manager; do grep -qx "global $p" <<< "$g" || less+=" $p"; done
  p=${XDG_CURRENT_DESKTOP:-Wayland}; p=${p//:/, }
  if [ -n "$no" ]; then says missing lacks "${no# }" "The desktop's compositor is too old for AHL, it lacks${no}. Update the desktop."
  elif [ -n "$less" ]; then says limited less "${less# }" "Windows work, but the compositor lacks${less}: some of keyboard input methods, mouse capture, drag and drop or focus do not work. A newer desktop may help."
  else says good good "$p" "$p has everything AHL's windows use."; fi
}
# Android for x86-64 is compiled for ART's collector on userfaultfd (aosp/vendor/ahl/product/ahl_arm64.mk: arm64's is not)
check_gc() {
  if [ "$(uname -m)" = aarch64 ] || grep -qx "userfaultfd yes" <<< "$KERNEL"; then says good good "" "The kernel has what Android's memory management uses."
  else says limited none "" "The kernel does not offer userfaultfd: Android compiles its own code once at the first start, and its memory management is an older one. A kernel with CONFIG_USERFAULTFD has neither."; fi
}
# (as device-world.sh asks for lmkd)
check_pressure() {
  if { read -r _ < /proc/pressure/memory; } 2> /dev/null; then says good good "" "Android sees when the computer's memory gets short."
  else says limited none "" "The kernel does not tell when memory gets short: Android then does not end apps in the background early. Start the kernel with the parameter psi=1."; fi
}
check_landlock() {
  local n; n=$(sed -n 's/^landlock //p' <<< "$KERNEL")
  # (below 6 no app's process is kept from the abstract sockets of the network it shares: broker/jni/seal.h, seal_sys_view)
  if [ "${n:-0}" -lt 6 ]; then says limited open "${n:-0}" "Apps with internet access reach programs of the desktop that listen on abstract sockets, as some X servers do (Landlock version ${n:-0}, 6 is needed: Linux 6.12). Isolated processes, such as web pages, are protected less. All else works. A newer kernel closes this."
  elif [ "${n:-0}" -ge $CHECK_LANDLOCK ]; then says good good "" "The additional protection of isolated processes is complete (version $n)."
  else says limited less "${n:-0}" "The additional protection of isolated processes, such as web pages, is reduced (version ${n:-0} of $CHECK_LANDLOCK); all else works. A newer kernel brings it."; fi
}
check_sound() {
  local s; s=$(host_sound > /dev/null 2>&1; if [ -n "$AHL_PULSE" ]; then echo PulseAudio; elif [ -n "$AHL_PIPEWIRE" ]; then echo PipeWire; fi)
  if [ -n "$s" ]; then says good good "$s" "$s."; else says limited none "" "No PipeWire and no PulseAudio runs: apps are silent. Install and start PipeWire."; fi
}
check_portals() {
  local p no= n=0
  for p in FileChooser OpenURI ScreenCast Camera Location Print Settings Usb; do n=$((n + 1))
    timeout 5 gdbus call --session --timeout 4 --dest org.freedesktop.portal.Desktop --object-path /org/freedesktop/portal/desktop \
      --method org.freedesktop.DBus.Properties.Get org.freedesktop.portal.$p version > /dev/null 2>&1 || no+=" $p"
    [ $n != 2 ] || [ "$no" != " FileChooser OpenURI" ] || { says limited none "" "The desktop's portal does not answer: no file dialog, no links to the browser, no screen sharing. Install xdg-desktop-portal and the part for your desktop."; return; }
  done
  if [ -n "$no" ]; then no=${no# }; says limited less "${no// /, }" "The desktop's portal has no ${no// /, }: apps do without. The part of xdg-desktop-portal for your desktop may add it."
  else says good good "" "Files, links, screen sharing, camera, location and printing go through the desktop."; fi
}
check_memory() {   # (a machine of 4 GB shows a little less)
  local k; k=$(sed -n 's/^MemTotal: *\([0-9]*\) kB/\1/p' /proc/meminfo); k=$(((k + 524288) / 1048576))
  if [ $k -ge $CHECK_MEMORY_GB ]; then says good good "$k GB" "$k GB."; else says limited low "$k GB" "$k GB: enough for small apps, large ones may end. $CHECK_MEMORY_GB GB are better."; fi
}
check_disk() {
  local d=$W k; while [ ! -d "$d" ]; do d=${d%/*}; d=${d:-/}; done
  k=$(df -Pk "$d" | awk 'END {print int($4 / 1048576)}')
  if [ $k -ge $CHECK_DISK_GB ]; then says good good "$k GB" "$k GB where AHL keeps its data."; else says limited low "$k GB" "$k GB where AHL keeps its data: too little for large apps. Free some space."; fi
}
# (in a subshell: the caller's variables stay)
checks() (
  POINT= CPU= NOBOX= KERNEL=$(ask kernel)
  for POINT in $CHECK_POINTS; do check_$POINT; done
)
check_head() { echo "AHL $VERSION, Linux $(uname -r | sed 's/^\([0-9.]*\).*/\1/') $(uname -m), $(. /etc/os-release 2> /dev/null; echo "${PRETTY_NAME:-unknown system}")"; }
# for the terminal; 1: something is missing
check_print() {
  local s p c a t r=0
  check_head
  while IFS=$'\x1f' read -r s p c a t; do printf '%-8s %-18s %s\n' $s "${CHECK_NAME[$p]}" "$t"; [ $s != missing ] || r=1; done < <(checks | tr '\t' '\037')   # (read joins tabs)
  return $r
}
# beside the broker, whose sandbox does not see the machine: a request is a number N, the answer the file check.N (ahl.AppConfig)
checks_serve() {
  local n; set +e; rm -f $CHECK_FIFO $AHL_RUN/check.[0-9]*; mkfifo -m 600 $CHECK_FIFO && exec 3<> $CHECK_FIFO || return 0
  trap 'rm -f $CHECK_FIFO; exit 0' TERM
  # (ahl killed with SIGKILL sends no TERM, and the fifo has no end while this one holds it: a look at $$, ahl's own process)
  while kill -0 $$ 2> /dev/null; do read -r -t 60 n <&3 && [[ $n =~ ^[0-9]+$ ]] || continue
    { check_head; checks; } 3>&- > $AHL_RUN/check.new; mv -f $AHL_RUN/check.new $AHL_RUN/check.$n; done
  rm -f $CHECK_FIFO
}

# render-server.sh: sourced by device-world.sh (the broker) and box.sh (hal: native services of init's group graphics).
# The Android world's GPU: its processes have no /dev/dri; their Vulkan (Mesa's Venus, ro.hardware.vulkan=virtio) goes over vtest to a render server of their own (virglrenderer, components/venus.sh), a glibc process of the desktop's side and the only one with the GPU, at /dev/socket/venus (debug.mesa.vtest.socket.name). Each has a shader cache of its own: what one writes, no other reads.
# Venus only (--no-virgl): GLES is ANGLE on Vulkan, so virglrenderer's GL renderer (vrend: EGL and the desktop GL driver per client) is never needed.
# render_sandbox: RENDER_SANDBOX, bwrap with the arguments for what a render server sees and has as its environment (check.sh asks the driver in the same one)
render_sandbox() {
  local vn=$(readlink -f $AHL_TREE/venus) ve g vd=() gpu=()
  ve=(LD_LIBRARY_PATH=$vn/lib RENDER_SERVER_EXEC_PATH=$vn/libexec/virgl_render_server XDG_CACHE_HOME=$VENUS_CACHE
      vk_require_etc2=${vk_require_etc2:-true} vk_require_astc=${vk_require_astc:-true})
  [ -z "$VK_DRIVER_FILES" ] || vd=(--setenv VK_DRIVER_FILES "$VK_DRIVER_FILES")   # the driver the session names (host.sh)
  for g in $(gpu_devices); do gpu+=(--dev-bind-try $g $g); done
  RENDER_SANDBOX=(bwrap --die-with-parent --new-session --unshare-all --cap-drop ALL --ro-bind /usr /usr --ro-bind-try /etc /etc
    $(system_dirs lib lib64 bin) --proc /proc --dev /dev "${gpu[@]}"
    --ro-bind /sys /sys --ro-bind $vn $vn --clearenv $(printf -- '--setenv %s ' "${ve[@]/=/ }") "${vd[@]}")
}
# codec_sandbox: CODEC_SANDBOX, the command that starts the VA-API helper's codec process (native/vaapi.c), which reads the videos of apps and web pages: the GPU, the system's libraries
# and the socket it inherits, no file of the user's or the world's, no network, and of the system calls what an app has (device-world.sh). The filter is opened anew for each process
codec_sandbox() {
  local n=$(readlink -f $AHL_N) g v; CODEC_SANDBOX=(sh -c 'exec 8< "$0" && exec "$@"' $AHL_RUN/device/app-seccomp.bpf bwrap --die-with-parent --unshare-all --cap-drop ALL --seccomp 8
    --ro-bind /usr /usr --ro-bind-try /etc /etc $(system_dirs lib lib64 bin) --proc /proc --dev /dev)
  for g in $(gpu_devices); do CODEC_SANDBOX+=(--dev-bind-try $g $g); done
  CODEC_SANDBOX+=(--ro-bind /sys /sys --ro-bind $n $n --chdir / --clearenv)
  for v in $(compgen -e); do case $v in LIBVA_*|MESA_*|DRI_PRIME|__NV*|__GL*|NVD_*|LANG) CODEC_SANDBOX+=(--setenv $v "${!v}");; esac; done
  CODEC_SANDBOX+=($n/bin/ahl_vaapi_codec)
}
# render_server DIR [CACHE]: the server with socket DIR/vtest and log DIR/server.log in the background; ends with the calling process (bwrap's --die-with-parent). 1 if no socket.
# In two parts for a caller with other work meanwhile: render_server_start DIR [CACHE], render_server_ready DIR (waits for the socket while the server lives, 60 s at most)
render_server() { render_server_start "$@"; render_server_ready $1; }
render_server_start() {
  local d=$1 vc=${2:-$AHL_HOME/venus-cache/${1##*/}} VENUS_CACHE RENDER_SANDBOX; VENUS_CACHE=$vc
  rm -rf $d; mkdir -p $d $vc
  render_sandbox
  "${RENDER_SANDBOX[@]}" --bind $d $d --bind $vc $vc --chdir $d \
    $(readlink -f $AHL_TREE/venus)/bin/virgl_test_server --venus --no-virgl --socket-path=vtest > $d/server.log 2>&1 &
  RENDER_SERVER=$!
}
render_server_ready() {
  local d=$1 t=$((SECONDS + 60))
  while [ ! -S $d/vtest ]; do
    if [ $SECONDS -ge $t ] || { [ -n "$RENDER_SERVER" ] && ! kill -0 $RENDER_SERVER 2> /dev/null; }; then
      echo "render server $d: no socket: $(tail -3 $d/server.log)" >&2; return 1; fi
    sleep 0.01
  done
}

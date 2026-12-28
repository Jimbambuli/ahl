# render-server.sh: sourced by device-world.sh (the broker) and box.sh (hal: native services of init's group graphics).
# The Android world's GPU: its processes have no /dev/dri; their Vulkan (Mesa's Venus, ro.hardware.vulkan=virtio) goes over vtest to a render server of their own (virglrenderer, components/venus.sh), a glibc process of the desktop's side and the only one with the GPU, at /dev/socket/venus (debug.mesa.vtest.socket.name). The shader cache is in AHL_HOME/venus-cache.
# Venus only (--no-virgl): GLES is ANGLE on Vulkan, so virglrenderer's GL renderer (vrend: EGL and the desktop GL driver per client) is never needed.
# render_sandbox: RENDER_SANDBOX, bwrap with the arguments for what a render server sees and has as its environment (check.sh asks the driver in the same one)
render_sandbox() {
  local vn=$(readlink -f $AHL_TREE/venus) ve g vd=() gpu=()
  ve=(LD_LIBRARY_PATH=$vn/lib RENDER_SERVER_EXEC_PATH=$vn/libexec/virgl_render_server XDG_CACHE_HOME=$AHL_HOME/venus-cache
      vk_require_etc2=${vk_require_etc2:-true} vk_require_astc=${vk_require_astc:-true})
  [ -z "$VK_DRIVER_FILES" ] || vd=(--setenv VK_DRIVER_FILES "$VK_DRIVER_FILES")   # the driver the session names (host.sh)
  for g in $(gpu_devices); do gpu+=(--dev-bind-try $g $g); done
  RENDER_SANDBOX=(bwrap --die-with-parent --new-session --unshare-all --cap-drop ALL --ro-bind /usr /usr --ro-bind-try /etc /etc
    $(system_dirs lib lib64 bin) --proc /proc --dev /dev "${gpu[@]}"
    --ro-bind /sys /sys --ro-bind $vn $vn --clearenv $(printf -- '--setenv %s ' "${ve[@]/=/ }") "${vd[@]}")
}
# render_server DIR: the server with socket DIR/vtest and log DIR/server.log in the background; ends with the calling process (bwrap's --die-with-parent). 1 if no socket.
# In two parts for a caller with other work meanwhile: render_server_start DIR, render_server_ready DIR (waits for the socket while the server lives, 60 s at most)
render_server() { render_server_start $1; render_server_ready $1; }
render_server_start() {
  local d=$1 vc=$AHL_HOME/venus-cache RENDER_SANDBOX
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

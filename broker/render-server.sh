# render-server.sh: sourced by device-world.sh (the broker) and box.sh (hal: native services of init's group graphics).
# The Android world's GPU: its processes have no /dev/dri; their Vulkan (Mesa's Venus, ro.hardware.vulkan=virtio) goes over vtest to a render server of their own (virglrenderer, components/venus.sh), a glibc process of the desktop's side and the only one with the GPU, at /dev/socket/venus (debug.mesa.vtest.socket.name). The shader cache is in AHL_HOME/venus-cache.
# Venus only (--no-virgl): GLES is ANGLE on Vulkan, so virglrenderer's GL renderer (vrend: EGL and the desktop GL driver per client) is never needed.
# render_server DIR: the server with socket DIR/vtest and log DIR/server.log in the background; ends with the calling process (natively bwrap's --die-with-parent, in a Flatpak spawn's descriptor 200). 1 if no socket.
# In two parts for a caller with other work meanwhile: render_server_start DIR, render_server_ready DIR (waits for the socket while the server lives, 60 s at most)
render_server() { render_server_start $1; render_server_ready $1; }
render_server_start() {
  local d=$1 vn=$(readlink -f $AHL_TREE/venus) vc=$AHL_HOME/venus-cache ve fs=()
  rm -rf $d; mkdir -p $d $vc
  ve=(LD_LIBRARY_PATH=$vn/lib RENDER_SERVER_EXEC_PATH=$vn/libexec/virgl_render_server XDG_CACHE_HOME=$vc
      vk_require_etc2=${vk_require_etc2:-true} vk_require_astc=${vk_require_astc:-true})
  if [ ! -f /.flatpak-info ]; then
    bwrap --die-with-parent --new-session --unshare-all --cap-drop ALL --ro-bind /usr /usr --ro-bind-try /etc /etc \
      --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --proc /proc --dev /dev --dev-bind-try /dev/dri /dev/dri \
      --dev-bind-try /dev/udmabuf /dev/udmabuf \
      --ro-bind /sys /sys --ro-bind $vn $vn --bind $d $d --bind $vc $vc --chdir $d --clearenv $(printf -- '--setenv %s ' "${ve[@]/=/ }") \
      $vn/bin/virgl_test_server --venus --no-virgl --socket-path=vtest > $d/server.log 2>&1 &
  else
    # it ends with the process that started it: spawn holds fd 200's other end (jni/spawn.c --retry) and dies with its parent; the portal's --watch-bus alone misses a sandbox whose bus ends first, and signals only the shell, so every process of the sub-sandbox ends with its shell (kill -1 in its pid namespace)
    ahl_expose $d $vc
    $AHL_TREE/broker/spawn - - --retry flatpak-spawn --sandbox --watch-bus --no-network --sandbox-flag=share-gpu --forward-fd=200 \
      "${fs[@]}" $(printf -- '--env=%s ' "${ve[@]}") /bin/bash -c "echo >&200; cd $d
        trap 'kill -KILL -1' EXIT INT TERM HUP; $AHL_TREE/broker/spawn - - $vn/bin/virgl_test_server --venus --no-virgl --socket-path=vtest 200>&- &
        read -r -u 200 2> /dev/null & wait -n" > $d/server.log 2>&1 &
  fi
  RENDER_SERVER=$!
}
render_server_ready() {
  local d=$1 t=$((SECONDS + 60))   # (a sub-sandbox that waits for its server does not see the process: RENDER_SERVER is not set there)
  while [ ! -S $d/vtest ]; do
    if [ $SECONDS -ge $t ] || { [ -n "$RENDER_SERVER" ] && ! kill -0 $RENDER_SERVER 2> /dev/null; }; then
      echo "render server $d: no socket: $(tail -3 $d/server.log)" >&2; return 1; fi
    sleep 0.01
  done
}

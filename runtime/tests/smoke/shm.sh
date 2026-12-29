#!/bin/bash
# Smoke test "shm": the world without a GPU: a driver on the CPU (lavapipe) draws and the buffers are memfds, which the test desktop (KWin, or Mutter with AHL_TEST_COMPOSITOR) gets as
# wl_shm. The render server's import of a client's memfd (shmimport.py), handles an app makes up (ndktest's part buffers), and an app's window on the desktop in its colours.
# usage: shm.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.gesturetest N=io.github.jimbambuli.ahl.ndktest
NOGPU=(--tmpfs /dev/dri)
# the render server alone, without any device
VN=$(readlink -f $T/venus); rm -f $O/vtest
bwrap --die-with-parent --unshare-pid --dev-bind / / --dev /dev --proc /proc --chdir $O env LD_LIBRARY_PATH=$VN/lib RENDER_SERVER_EXEC_PATH=$VN/libexec/virgl_render_server XDG_CACHE_HOME=$O/home/.cache \
  $VN/bin/virgl_test_server --venus --no-virgl --socket-path=vtest > $O/server.txt 2>&1 & VS=$!
await 20 test -S $O/vtest
python3 -I $B/shmimport.py $O/vtest > $O/import.txt 2>&1; r=$?; kill $VS; wait $VS 2> /dev/null
chk "the render server takes a client's memfd only if it cannot be cut ($(grep -c refused $O/import.txt) refused, $(grep -c taken $O/import.txt) taken)" "[ $r = 0 ]"

world_start "${NOGPU[@]}"
install_apks $B/gesturetest.apk $B/ndktest.apk
sh activity start-activity -W -n $N/.Main --es url buffers > $O/start.txt 2>&1
waitfor 'NDKT works buffers: ' 90
R=$(grep -a 'NDKT works buffers: ' $L | tail -1 | sed 's/.*works buffers: //')
start window $P/.Main; await 60 grep -aq 'hwc3-wayland: buffer .* in shared memory' $L; sleep 3
screenshot $O/shot-window.png
python3 -I $B/windowshot.py $O/shot-window.png 3366cc > $O/areas.txt 2>&1
# what the world's processes have open: memfds of the allocator, no dma-buf
ps -eo pid=,ppid= | awk -v r=$BW '{up[$1] = $2} END {for (p in up) {q = p; while (q in up && q != r) q = up[q]; if (q == r) print p}}' |
  while read -r p; do ls -l /proc/$p/fd 2> /dev/null; done | grep -o '/dmabuf:[^ ]*\|/memfd:minigbm' | sort | uniq -c > $O/fds.txt
dumpsys SurfaceFlinger > $O/sf.txt 2>&1
world_stop
chk "a driver on the CPU draws" "grep -aiq 'llvmpipe\|lavapipe' $O/broker.log $O/sf.txt"
chk "the buffers are memfds, none is a dma-buf ($(tr -s ' \n' ' ' < $O/fds.txt))" "grep -q memfd:minigbm $O/fds.txt && ! grep -q dmabuf $O/fds.txt"
chk "a buffer goes to another process and back; no made-up handle is taken; none can be cut ($R)" "grep -q '^send 0 recv 0 same unchanged 1 taken: none cut 0' <<< '$R'"
if [ "$AHL_TEST_COMPOSITOR" = mutter ]; then chk "Mutter gets the buffers themselves" "grep -a 'hwc3-wayland: buffer .*AB24 in shared memory' $L | grep -qv exchanged"
else chk "KWin, which does not take RGBA, gets a copy" "grep -aq 'hwc3-wayland: buffer .*in shared memory, copied with red and blue exchanged' $L"; fi
chk "the app's window shows on the desktop in its colour ($(grep -m1 '^area ' $O/areas.txt))" "awk '\$1 == \"area\" && \$4 >= 300 && \$5 >= 300 {f = 1} END {exit !f}' $O/areas.txt"
chk "the desktop did not end the connection" "! grep -aq 'compositor.s connection broke' $L"
world_end

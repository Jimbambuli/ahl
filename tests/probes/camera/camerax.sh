#!/bin/bash
# Probe "CameraX": the CameraX test app (camerax/, a Gradle project: its libraries are no part of bau's build) with a test
# camera in the device world, by hand. As the smoke part camera (tests/smoke/cam.sh: driver world.sh in a desktop session of
# the test's own, a private PipeWire with a GStreamer test camera, SMPTE bars 640x480 at 30 frames per second).
#  - CameraX finds a back and a front camera (the desktop's one camera, ids 0 and 1);
#  - it binds the back camera, the front camera and the back camera again: preview on the screen, analysis frames with the
#    test picture, a still capture each.
# usage: camerax.sh TREE OUTDIR APK    (APK: camerax/app/build/outputs/apk/debug/app-debug.apk); OUTDIR/summary.txt, shot-*.png
. $(readlink -f $1)/broker/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.camxtest; APK=$3
world_pipewire
gst-launch-1.0 -q videotestsrc is-live=true pattern=smpte ! video/x-raw,format=YUY2,width=640,height=480,framerate=30/1 ! pipewiresink mode=provide max-lateness=100000000 \
  stream-properties=props,media.class=Video/Source,media.role=Camera,node.name=ahl-raw,node.description=AHL-raw client-name=ahl-raw > $O/gst.log 2>&1 & GP=$!
for i in $(seq 100); do pw-cli ls Node 2>/dev/null | grep -q ahl-raw && break; sleep 0.1; done
WORLD_MAX_S=300 world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0
install_apks $APK
sh package grant $P android.permission.CAMERA > $O/grant.txt 2>&1
( for n in back front back-again; do
    for i in $(seq 600); do applog $P | grep -q "CAMX $n bound" && break; sleep 0.1; done; sleep 2
    spectacle -b -n -f -o $O/shot-$n.png > /dev/null 2>&1
  done ) & SP=$!
start app $P/.Main
for i in $(seq 900); do applog $P | grep -q 'CAMX done' && break; sleep 0.1; done
wait $SP
dumpsys media.camera > $O/dumpsys-camera.txt 2>&1
applog $P | grep -a 'CAMX ' > $O/app.log   # the first start's lines
# the camera goes after the world's start (its features stay as the world started), the app starts anew without it; the
# camera comes back, the app starts anew again (K3)
gst() { gst-launch-1.0 -q videotestsrc is-live=true pattern=smpte ! video/x-raw,format=YUY2,width=640,height=480,framerate=30/1 ! pipewiresink mode=provide max-lateness=100000000 \
  stream-properties=props,media.class=Video/Source,media.role=Camera,node.name=ahl-raw,node.description=AHL-raw client-name=ahl-raw >> $O/gst.log 2>&1 & GP=$!; }
ncams() { dumpsys media.camera 2>/dev/null | sed -n 's/^Number of camera devices: //p' | head -1; }
again() {   # NAME: the app started anew, its lines of this start in OUTDIR/app-NAME.log
  local before=$(applog $P | wc -l)
  sh activity force-stop $P >> $O/drive.txt 2>&1; start $1 $P/.Main
  for i in $(seq 600); do applog $P | tail -n +$((before + 1)) | grep -q 'CAMX done' && break; sleep 0.1; done
  applog $P | tail -n +$((before + 1)) | grep -a 'CAMX ' > $O/app-$1.log
}
sh activity force-stop $P >> $O/drive.txt 2>&1; kill $GP 2>/dev/null; wait $GP 2>/dev/null
for i in $(seq 100); do [ "$(ncams)" = 0 ] && break; sleep 0.1; done; echo "cameras after it went: $(ncams)" > $O/k3.txt
sh package list features 2>/dev/null | grep -E 'feature:android.hardware.camera' >> $O/k3.txt
again gone
gst; for i in $(seq 100); do [ "$(ncams)" = 2 ] && break; sleep 0.1; done; echo "cameras after it came: $(ncams)" >> $O/k3.txt
again back
world_stop
kill $GP 2>/dev/null
cp $WL/vendor.camera.provider-ext.log $O/hal.log 2>/dev/null
chk "CameraX finds the camera as a back camera (id 0) and a front camera (id 1)" "grep -q 'CAMX cameras 0:1 1:0 has back true front true' $O/app.log"
for n in back front back-again; do
  case $n in front) id=1 f=0;; *) id=0 f=1;; esac
  chk "$n: bound to camera $id; analysis frames at the camera's rate with the test picture; a JPEG capture" "grep -q 'CAMX $n bound camera $id facing $f' $O/app.log && grep -qE 'CAMX $n analysis frames ([89][0-9]|1[0-3][0-9]) image 640x480 .* pattern ok' $O/app.log && grep -qE 'CAMX $n capture format 256 [0-9]+x[0-9]+ bytes [1-9][0-9]{3}' $O/app.log"
done
chk "K3: the camera back after it went: CameraX finds it again, back and front, and binds it" "grep -q 'CAMX cameras 0:1 1:0 has back true front true' $O/app-back.log && grep -q 'CAMX back bound camera 0' $O/app-back.log"
sed 's/^/info   K3 /' $O/k3.txt >> $O/summary.txt; sed 's/.*CAMX /info   K3 gone: /' $O/app-gone.log | cut -c1-200 >> $O/summary.txt
chk "no step failed, no fatal exception" "grep -q 'CAMX done' $O/app.log && ! grep -q 'CAMX FAIL' $O/app.log && ! grep -aq 'FATAL EXCEPTION' $L"
sed 's/.*CAMX /info   /' $O/app.log | cut -c1-200 >> $O/summary.txt
grep -a 'streams ' $O/hal.log | sort | uniq -c | sed 's/^/info  /' >> $O/summary.txt
world_end

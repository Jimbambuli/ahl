#!/bin/bash
# Probe "webcam": the machine's own camera in the device world, by hand (no part of build: it needs a camera and switches it on
# for some seconds). As the smoke part camera (tests/smoke/cam.sh, driver world.sh in a desktop session of the test's own), but
# the private PipeWire's WirePlumber keeps its V4L2 monitor: the cameras are the machine's /dev/video* as the desktop's
# PipeWire would list them. Never the user's PipeWire or session.
#  - camtest's run: the camera's characteristics, a preview (SurfaceView and YUV_420_888), a JPEG still, a recorder's clip;
#  - its mode sizes: up to five of the camera's sizes as a YUV stream and a JPEG.
# usage: webcam.sh TREE OUTDIR    (TREE: an assembled tree of build); OUTDIR/summary.txt, still.jpg, clip.mp4, shot-preview.png
. $(readlink -f $1)/broker/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.camtest
mkdir -p $XDG_RUNTIME_DIR/pw/wireplumber/wireplumber.conf.d
echo 'wireplumber.profiles = { main = { monitor.alsa = disabled, monitor.alsa-midi = disabled, monitor.bluez = disabled,
  monitor.bluez-midi = disabled, monitor.libcamera = disabled } }' > $XDG_RUNTIME_DIR/pw/wireplumber/wireplumber.conf.d/90-ahl.conf
export PIPEWIRE_RUNTIME_DIR=$XDG_RUNTIME_DIR; unset PIPEWIRE_REMOTE
pipewire > $O/pipewire.log 2>&1 & PWS=$!
for i in $(seq 100); do [ -S $XDG_RUNTIME_DIR/pipewire-0 ] && break; sleep 0.1; done
XDG_CONFIG_HOME=$XDG_RUNTIME_DIR/pw wireplumber > $O/wireplumber.log 2>&1 & PWS="$PWS $!"
for i in $(seq 100); do pw-cli ls Node 2>/dev/null | grep -q 'media.class = "Video/Source"' && break; sleep 0.1; done
pw-cli ls Node > $O/nodes.txt 2>&1
world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0
install_apks $B/camtest.apk
sh package grant $P android.permission.CAMERA > $O/grant.txt 2>&1
run() {   # run NAME [MODE-WORDS]: the app started anew; its lines of this run in OUTDIR/NAME.log when it is done (90 s)
  local n=$1 before=$(applog $P | wc -l); shift
  sh activity force-stop $P >> $O/drive.txt 2>&1
  if [ -n "$1" ]; then start $n $P/.Main --es mode "$*"; else start $n $P/.Main; fi
  for i in $(seq 900); do applog $P | tail -n +$((before + 1)) | grep -q 'CAM done' && break; sleep 0.1; done
  applog $P | tail -n +$((before + 1)) | grep -a 'CAM ' > $O/$n.log
}
( for i in $(seq 300); do applog $P | grep -q 'CAM session configured 3 outputs' && break; sleep 0.1; done; sleep 1.5; spectacle -b -n -f -o $O/shot-preview.png > /dev/null 2>&1 ) & SP=$!
run granted
wait $SP
run sizes sizes
find $H -path "*$P/files/*" \( -name still.jpg -o -name clip.mp4 \) -exec cp {} $O/ \; 2>/dev/null
world_stop
cp $WL/vendor.camera.provider-ext.log $O/hal.log 2>/dev/null
G=$O/granted.log
chk "the machine's camera is a camera of the world (the HAL's log names it)" "grep -aqE 'ahl_camera: camera 0: .*, [1-9][0-9]* modes' $O/hal.log && grep -qE 'CAM feature camera.any true ids \[0, 1' $G"
chk "its preview arrives (YUV_420_888, 640x480, at least 10 frames per second)" "grep -qE 'CAM preview results [0-9]+ \(([1-9][0-9])\.[0-9] fps\) image 640x480 ' $G"
chk "a JPEG still (640x480, decoded)" "grep -qE 'CAM jpeg [0-9]+ bytes image 640x480 .* decoded 640x480 ' $G"
chk "a recorder's clip" "grep -qE 'CAM recorded [0-9]+ ms frames [1-9][0-9]* .* bytes [1-9][0-9]*' $G"
chk "the camera's sizes as YUV streams and JPEGs, no failure" "grep -qE 'CAM yuv [0-9]+x[0-9]+ frames [1-9]' $O/sizes.log && ! grep -q 'CAM FAIL' $O/sizes.log $G"
grep -ah 'CAM characteristics\|CAM preview\|CAM jpeg\|CAM recorded\|CAM sizes\|CAM yuv' $G $O/sizes.log | sed 's/.*CAM /info   /' | cut -c1-300 >> $O/summary.txt
grep -a 'streams ' $O/hal.log | sort | uniq -c | sed 's/^/info  /' >> $O/summary.txt
world_end

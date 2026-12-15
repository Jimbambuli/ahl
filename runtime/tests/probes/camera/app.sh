#!/bin/bash
# Probe "camera app": an app of the user's with a test camera in the device world, by hand (the APKs are no part of the
# tree). As the smoke part camera (tests/smoke/cam.sh: driver world.sh in a desktop session of the test's own, a private
# PipeWire with a GStreamer test camera, 640x480 at 30 frames per second), the app installed and started as a user does, its
# permissions granted; after SECONDS (default 15) the screen, the windows' views, the camera service's state.
# usage: app.sh TREE OUTDIR PACKAGE APK...     env PICTURE: a PNG file as the camera's picture (else SMPTE bars), SECONDS,
#   TAPS: "T ..." taps, one every 3 s after the start: X,Y (display px), a view (world.sh tap: id/NAME, Button#1), w (none)
#   OUTDIR/summary.txt, shot.png, views.txt, dumpsys-camera.txt, hal.log, app.log
. $(readlink -f $1)/broker/world.sh; world_init "$1" "$2" desktop -- "$@"
P=$3; shift 3
world_pipewire
pactl load-module module-null-sink media.class=Audio/Source/Virtual sink_name=mic channel_map=mono > /dev/null; pactl set-default-source mic
if [ -n "$PICTURE" ]; then SRC="filesrc location=$PICTURE ! pngdec ! imagefreeze ! videoconvert ! videoscale"; else SRC="videotestsrc is-live=true pattern=smpte"; fi
gst-launch-1.0 -q $SRC ! video/x-raw,format=YUY2,width=640,height=480,framerate=30/1 ! pipewiresink mode=provide max-lateness=100000000 \
  stream-properties=props,media.class=Video/Source,media.role=Camera,node.name=ahl-raw,node.description=AHL-raw client-name=ahl-raw > $O/gst.log 2>&1 & GP=$!
for i in $(seq 100); do pw-cli ls Node 2>/dev/null | grep -q ahl-raw && break; sleep 0.1; done
WORLD_MAX_S=300 world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0
if [ $# -gt 1 ]; then   # split APKs: one session
  S=$(sh package install-create | sed -n 's/.*\[\([0-9]*\)\].*/\1/p'); n=0
  for a; do sh package install-write -S $(stat -c %s $a) $S s$((n++)).apk - < $a >> $O/install.txt 2>&1; done; sh package install-commit $S >> $O/install.txt 2>&1
else install_apks "$1"; fi
for p in CAMERA RECORD_AUDIO ACCESS_FINE_LOCATION ACCESS_COARSE_LOCATION READ_MEDIA_IMAGES READ_MEDIA_VIDEO POST_NOTIFICATIONS; do sh package grant $P android.permission.$p >> $O/grant.txt 2>&1; done
A=$(sh package resolve-activity --brief -c android.intent.category.LAUNCHER $P | tail -1)
start app "$A"
for t in $TAPS; do sleep 3; case $t in w) ;; [0-9]*,[0-9]*) sh input tap ${t%,*} ${t#*,} >> $O/drive.txt 2>&1;; *) tap $t;; esac; done
sleep ${SECONDS_SHOWN:-15}
spectacle -b -n -f -o $O/shot.png > /dev/null 2>&1
views > $O/views.txt 2>&1
dumpsys media.camera > $O/dumpsys-camera.txt 2>&1
dumpsys activity activities | grep -E 'ResumedActivity|topResumedActivity' > $O/resumed.txt 2>&1
find $H -path "*/DCIM/*" -type f 2>/dev/null | head > $O/dcim.txt; mkdir -p $O/dcim; find $H -path "*/DCIM/*" -type f -exec cp {} $O/dcim/ \; 2>/dev/null
world_stop
kill $GP 2>/dev/null
cp $WL/vendor.camera.provider-ext.log $O/hal.log 2>/dev/null; applog $P > $O/app.log
chk "the app is installed and started ($A)" "grep -q '^Success' $O/install.txt && grep -q '^Status: ok' $O/start-app.txt"
chk "the app holds a camera of the camera service while it is shown" "grep -qE 'Client package: $P|Client priority' $O/dumpsys-camera.txt"
chk "the camera streamed for it" "grep -aq 'ahl_camera: AHL-raw: streams ' $O/hal.log"
chk "no fatal exception of the app" "! grep -aq 'FATAL EXCEPTION' $O/app.log $L"
grep -a 'streams ' $O/hal.log | sort | uniq -c | sed 's/^/info  /' >> $O/summary.txt
grep -aE 'Camera ID:|Client package|Device [0-9]+ is|Camera API|facing' $O/dumpsys-camera.txt | head -12 | sed 's/^/info  /' >> $O/summary.txt
sed 's/^/info  /' $O/resumed.txt $O/dcim.txt >> $O/summary.txt
world_end

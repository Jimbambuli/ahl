#!/bin/bash
# Smoke test "camera": the desktop's cameras in the device world (AHL 8.3 §8), on the driver world.sh in a desktop session of
# the test's own. The cameras are test cameras on a private PipeWire (pipewire and wireplumber without device monitors: never
# /dev/video*, never the user's PipeWire): GStreamer's videotestsrc (SMPTE bars, 640x480 at 30 frames per second) as a node
# with media.class Video/Source and media.role Camera, one with raw frames (YUY2), one with Motion-JPEG as USB cameras give.
#  - cameraserver (unchanged) has the cameras of AOSP's external camera HAL (unchanged), which reads them as V4L2 devices
#    from libahl_v4l2 and the camera helper (aosp/vendor/ahl/hal/camera, native/camera.c);
#  - the app camtest (public SDK): the camera's id and characteristics, a preview into a SurfaceView (the compositor's
#    screenshot shows the bars) and a YUV_420_888 ImageReader, a JPEG still, a MediaRecorder clip;
#  - without the permission CAMERA the app opens no camera (SecurityException);
#  - a camera that goes while it is used ends the app's device (onDisconnected or onError) and leaves the list, one that
#    comes is listed; with two cameras the app lists both; a second process that opens a camera in use takes it (AOSP's
#    rule for clients of one uid), the first is disconnected; with no camera the list is empty.
# usage: cam.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.camtest
world_pipewire
pactl load-module module-null-sink media.class=Audio/Source/Virtual sink_name=mic channel_map=mono > /dev/null; pactl set-default-source mic   # a microphone (silence)
# A test camera drops frames it could not send in time, as a camera does (max-lateness): without, a sink that was held up
# sends its backlog at once and stops for good when its pool runs empty.
SINK='pipewiresink mode=provide max-lateness=100000000 stream-properties=props,media.class=Video/Source,media.role=Camera'
cam() {   # cam NAME PATTERN CAPS...: a test camera; its pid in CAM_NAME
  local n=$1 p=$2; shift 2
  gst-launch-1.0 -q videotestsrc is-live=true pattern=$p ! "$@" ! $SINK,node.name=ahl-$n,node.description=AHL-$n client-name=ahl-$n >> $O/gst-$n.log 2>&1 &
  eval "CAM_$n=$!"
  for i in $(seq 100); do pw-cli ls Node 2>/dev/null | grep -q "ahl-$n" && break; sleep 0.1; done
}
RAW="video/x-raw,format=YUY2,width=640,height=480,framerate=30/1"
MJPG="video/x-raw,width=640,height=480,framerate=30/1 ! jpegenc ! image/jpeg"
cam raw smpte $RAW
world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0
install_apks $B/camtest.apk
run() {   # run NAME [MODE-WORDS]: the app started anew; its lines of this run in OUTDIR/NAME.log when it is done (60 s)
  local n=$1 before=$(applog $P | wc -l); shift
  sh activity force-stop $P >> $O/drive.txt 2>&1
  if [ -n "$1" ]; then start $n $P/.Main --es mode "$*"; else start $n $P/.Main; fi
  for i in $(seq 600); do applog $P | tail -n +$((before + 1)) | grep -q 'CAM done' && break; sleep 0.1; done
  applog $P | tail -n +$((before + 1)) > $O/$n.log
}
shot() { spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; }
# without the permission
run denied ask0
sh package grant $P android.permission.CAMERA > $O/grant.txt 2>&1; sh package grant $P android.permission.RECORD_AUDIO >> $O/grant.txt 2>&1   # the user's decisions
# preview, still, clip; the screen while the preview runs
( for i in $(seq 300); do applog $P | grep -q 'CAM session configured 3 outputs' && break; sleep 0.1; done; sleep 1.5; shot preview ) & SP=$!
run granted
wait $SP
run list list
run sizes sizes
run av av
run cam1 cam1
# the camera goes while it is used, and one comes: the Motion-JPEG camera
( for i in $(seq 300); do applog $P | grep -q 'CAM holding' && break; sleep 0.1; done; sleep 0.3; kill $CAM_raw
  for i in $(seq 300); do applog $P | grep -q 'CAM held' && break; sleep 0.1; done; cam mjpg smpte $MJPG ) & GP=$!
run gone gone
wait $GP
CAM_mjpg=$(pgrep -f 'node.name=ahl-mjpg' | head -1)
run mjpg
# a second process of the app opens the camera in use
run evict evict
# two cameras
cam two ball video/x-raw,format=YUY2,width=320,height=240,framerate=30/1
for i in $(seq 100); do [ $(grep -ac 'ahl_camera: camera [0-9]*: AHL-' $WL/vendor.camera.provider-ext.log 2>/dev/null) -ge 3 ] && break; sleep 0.1; done; sleep 1
run two list
# no camera
kill $CAM_mjpg $CAM_two 2>/dev/null; pkill -f 'node.name=ahl-(mjpg|two)' 2>/dev/null
for i in $(seq 100); do pw-cli ls Node 2>/dev/null | grep -q 'ahl-mjpg\|ahl-two' || break; sleep 0.1; done; sleep 1
run none list
dumpsys media.camera > $O/dumpsys-camera.txt 2>&1
find $H -path "*$P/files/*" \( -name still.jpg -o -name 'clip*.mp4' \) -exec cp {} $O/ \; 2>/dev/null
world_stop
kill $CAM_raw $CAM_mjpg $CAM_two 2>/dev/null; pkill -f "client-name=ahl-(raw|mjpg|two)" 2>/dev/null
cp $WL/vendor.camera.provider-ext.log $O/hal.log 2>/dev/null
G=$O/granted.log
chk "cameraserver's cameras are those of AOSP's external camera HAL, started through the camera helper" "grep -q 'hals: started vendor.camera.provider-ext ' $O/broker.log && grep -aq 'ahl_camera: camera 0: AHL-raw' $O/hal.log"
chk "the app lists the camera (id 100, the features camera.any and camera.external)" "grep -q 'CAM feature camera.any true ids \[100\]' $G && grep -q 'CAM feature camera.external true' $O/list.log"
chk "its characteristics: an external camera with the test camera's size as JPEG and YUV_420_888" "grep -qE 'CAM characteristics level 4 facing 2 jpeg \[640x480.* yuv \[640x480' $G"
chk "without the permission CAMERA the app opens no camera (CameraService's SecurityException)" "grep -qE 'CAM open without permission: SecurityException: .*cannot open camera \"100\" without camera permission' $O/denied.log && ! grep -q 'CAM FAIL' $O/denied.log"
chk "the camera opens, a session with three outputs is configured" "grep -q 'CAM opened 100' $G && grep -q 'CAM session configured 3 outputs' $G"
chk "the preview's frames arrive at the camera's rate with the test picture (YUV_420_888)" "grep -qE 'CAM preview results [0-9]+ \((2[0-9]|3[0-2])\.[0-9] fps\) image 640x480 .* pattern ok' $G"
chk "a JPEG still with the test picture" "grep -qE 'CAM jpeg [0-9]+ bytes image 640x480 .* decoded 640x480 bars 111 110 011 010 101 100 001 pattern ok' $G"
ffprobe -v error -show_entries stream=codec_name,width,height -of csv=p=0 $O/still.jpg > $O/still.probe 2>&1
chk "... a JPEG file (ffprobe)" "grep -q 'mjpeg,640,480' $O/still.probe"
# the preview on the screen: the SMPTE bars white to red in order, each at least 20 px wide, on a row of the compositor's screenshot
ffmpeg -v error -y -i $O/shot-preview.png -f rawvideo -pix_fmt rgb24 $O/shot.rgb 2> /dev/null
python3 -I -c "
import sys
d = open(sys.argv[1], 'rb').read(); w = int(sys.argv[2]); h = len(d) // (3 * w); want = '111 110 011 010 101 100'.split()
for y in range(0, h, 4):
    runs = []
    for x in range(w):
        o = (y * w + x) * 3; c = ''.join('1' if v > 128 else '0' for v in d[o:o + 3])
        if runs and runs[-1][0] == c: runs[-1][1] += 1
        else: runs.append([c, 1])
    seq = [c for c, n in runs if n >= 20]
    for i in range(len(seq) - 5):
        if seq[i:i + 6] == want: print('screen bars at row %d of %dx%d' % (y, w, h)); sys.exit(0)
print('screen bars not found')" $O/shot.rgb "$(ffprobe -v error -show_entries stream=width -of csv=p=0 $O/shot-preview.png 2>/dev/null)" > $O/shot.txt 2>&1
chk "the preview in the SurfaceView is on the screen (the compositor's screenshot has the bars)" "grep -q 'CAM surfaceview ready' $G && grep -q 'screen bars at row' $O/shot.txt"
ffprobe -v error -count_frames -select_streams v:0 -show_entries stream=codec_name,width,height,nb_read_frames:format=duration -of default=nw=1 $O/clip.mp4 2>&1 | tr '\n' ' ' > $O/clip.probe
chk "a MediaRecorder clip of the camera's record stream (H.264, 640x480, about 3 s)" "grep -qE 'CAM recorded [0-9]+ ms frames [0-9]+ .* bytes [1-9][0-9]*' $G && grep -qE 'codec_name=h264 width=640 height=480 nb_read_frames=[0-9]+ duration=(2\.[5-9]|3\.[0-4])' $O/clip.probe"
ffmpeg -v error -y -ss 1.5 -i $O/clip.mp4 -frames:v 1 -f rawvideo -pix_fmt rgb24 $O/frame.rgb 2> $O/frame.err
python3 -I -c "
import sys
d = open(sys.argv[1], 'rb').read(); w, h = 640, 480
print('clip frame bars ' + ' '.join(''.join('1' if v > 128 else '0' for v in d[(h // 4 * w + w * (2 * i + 1) // 14) * 3:][:3]) for i in range(7)))" $O/frame.rgb > $O/frame.txt 2>&1
chk "... a frame of the clip has the test picture" "grep -q 'clip frame bars 111 110 011 010 101 100 001' $O/frame.txt"
chk "every size of the camera as a YUV_420_888 stream at its rate and as a JPEG with its Exif data (orientation, size, date)" "grep -qE 'CAM yuv 640x480 frames [0-9]+ fps (2[0-9]|3[01])\.[0-9] .* pattern ok' $O/sizes.log && grep -qE 'CAM jpeg 640x480 bytes [0-9]+ decoded 640x480 .* exif orientation 6 size 640x480 date true pattern ok' $O/sizes.log"
chk "the recorder's clip with sound from the desktop's microphone (H.264 and AAC)" "grep -qE 'CAM recorded clip-av.mp4 640x480 in [0-9]+ ms bytes [1-9][0-9]+' $O/av.log && ffprobe -v error -show_entries stream=codec_name -of csv=p=0 $O/clip-av.mp4 2>&1 | tr '\\n' ' ' | grep -q 'h264 aac'"
chk "the old camera API (android.hardware.Camera) on the camera: preview frames with the test picture, a picture, a clip" "grep -qE 'CAM cam1 preview frames [3-9][0-9] pattern ok' $O/cam1.log && grep -qE 'CAM cam1 picture shutter 1 bytes [0-9]+ decoded 640x480 .* pattern ok' $O/cam1.log && grep -qE 'CAM cam1 recorded bytes [1-9][0-9]{4}' $O/cam1.log && ! grep -q 'CAM FAIL' $O/cam1.log"
chk "no camera extensions (none of a vendor)" "grep -q 'CAM extensions \[\]' $G"
chk "no step of the run failed" "! grep -q 'CAM FAIL' $G"
chk "a camera that goes while it is used: the app's device ends, the list is empty" "grep -qE 'CAM held (disconnected|error 4) frames after 0 ids \[\]' $O/gone.log && grep -qE 'CAM device (CameraAccessException|IllegalStateException)' $O/gone.log"
chk "... and the camera that comes is listed" "grep -qE 'CAM ids later \[10[0-9]\]' $O/gone.log"
chk "a camera with Motion-JPEG frames (as USB cameras): preview and still with the test picture" "grep -qE 'CAM preview results [0-9]+ .* pattern ok' $O/mjpg.log && grep -qE 'CAM jpeg [0-9]+ bytes image 640x480 .* pattern ok' $O/mjpg.log && grep -aq 'streams 640x480 at 30/1 as Motion-JPEG' $O/hal.log"
chk "a second process that opens the camera in use gets it, the first is disconnected" "grep -qE 'CAM other opened 10[0-9]' $O/evict.log && grep -q 'CAM held disconnected frames after 0' $O/evict.log"
chk "two cameras: the app lists both with their sizes" "[ \$(grep -cE 'CAM id 10[0-9] facing 2 sizes ' $O/two.log) = 2 ] && grep -q 'sizes \[320x240\]' $O/two.log && grep -q 'sizes \[640x480\]' $O/two.log"
chk "no camera: the list is empty, the features stay (a device that takes external cameras)" "! grep -q 'CAM id ' $O/none.log && grep -q 'CAM feature camera.external true' $O/none.log && grep -q 'CAM done' $O/none.log"
world_end

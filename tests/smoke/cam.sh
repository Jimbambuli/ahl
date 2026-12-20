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
#  - the camera is the device's camera on the back (id 0) and on the front (id 1), for camera2 and the old camera API; the
#    front camera's preview is mirrored on the screen as AOSP mirrors it, its frames are not; one of the two is open at a time;
#  - a camera that goes while it is used ends the app's device (onDisconnected or onError) and leaves the list, one that
#    comes is listed; a second camera is an external one, which takes the first one's place when that goes; a second
#    process of the app behind its activity (a service) is refused the camera the activity holds, another app in front
#    (camtest2, the same code as another package) that opens the camera in use takes it, the holder is disconnected
#    (AOSP's rule by the priorities of the clients' processes); with no camera the list is empty;
#  - cameraserver has its clients by the pids the system has for their processes: between two apps on the camera's two
#    sides the one in front wins, an app that names another's pid is the process it is (campid.sh);
#  - a world without a camera has the helper's placeholder (round R33), a camera that comes takes its place; the helper
#    alone (camhelper.py): its rate and its text's language;
#  - another app (another uid) in front that opens the external camera while the app streams camera 0 gets it, the app is
#    disconnected: AOSP's rule with the resource cost of its external camera HAL (each camera 100 of 100: one at a time);
#  - the first camera is the desktop's default camera (PipeWire's metadata "default", default.video.source): the user names
#    another camera (wpctl set-default), it becomes cameras 0 and 1, the one before an external camera, and back;
#  - the desktop's PipeWire restarts: the helper connects anew, and a camera that comes then streams;
#  - a camera of libcamera (PipeWire's libcamera node, as WirePlumber makes it of a camera libcamera has: here libcamera's
#    virtual pipeline handler, a camera of 1920x1080 and less whose frames are a picture of the bars): its sizes up to 2
#    megapixels, raw NV12 frames; preview, JPEG and each size's YUV stream and JPEG with the picture.
#  - the HAL's buffer request thread (device/test/bin/ahl_camerabuf): a request for buffers that cameraservice answers late or
#    not at all holds up neither the next request nor the session's close for longer than the HAL's 132 ms; a late buffer
#    goes back once.
# usage: cam.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.camtest; P2=${P}2; rm -f $O/cam-*.pid
world_pipewire
# A test camera drops frames it could not send in time, as a camera does (max-lateness): without, a sink that was held up
# sends its backlog at once and stops for good when its pool runs empty.
SINK='pipewiresink mode=provide max-lateness=100000000 stream-properties=props,media.class=Video/Source,media.role=Camera'
cam() {   # cam NAME PATTERN CAPS...: a test camera (world_prio); its pid in OUTDIR/cam-NAME.pid
  local n=$1 p=$2; shift 2; world_prio
  "${WP[@]}" gst-launch-1.0 -q videotestsrc is-live=true pattern=$p ! "$@" ! $SINK,node.name=ahl-$n,node.description=AHL-$n client-name=ahl-$n >> $O/gst-$n.log 2>&1 &
  echo $! > $O/cam-$n.pid
  for i in $(seq 100); do pw-cli ls Node 2>/dev/null | grep -q "ahl-$n" && break; sleep 0.1; done
}
RAW="video/x-raw,format=YUY2,width=640,height=480,framerate=30/1"
MJPG="video/x-raw,width=640,height=480,framerate=30/1 ! jpegenc ! image/jpeg"
nodeid() { pw-dump 2>/dev/null | python3 -I -c "import json, sys; print(next(o['id'] for o in json.load(sys.stdin) if o.get('info', {}).get('props', {}).get('node.name') == sys.argv[1]))" $1; }
# a world that starts without a camera of the desktop: the placeholder
world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0
install_apks $B/camtest.apk $B/camtest2.apk
run() {   # [CAM=ID] [APP=PACKAGE] run NAME [MODE-WORDS]: the app (default camtest) started anew (on the camera ID); its lines of this run in OUTDIR/NAME.log when it is done (60 s)
  local a=${APP:-$P} n=$1 before=$(applog ${APP:-$P} | wc -l); shift
  sh activity force-stop $a >> $O/drive.txt 2>&1
  start $n $a/$P.Main ${1:+--es mode "$*"} ${CAM:+--es camera $CAM}
  for i in $(seq 600); do applog $a | tail -n +$((before + 1)) | grep -q 'CAM done' && break; sleep 0.1; done
  applog $a | tail -n +$((before + 1)) > $O/$n.log
}
appfile() { find $H -path "*$P2/files/$1" -exec cp {} $O/$2 \; 2>/dev/null; }   # NAME COPY: a file of camtest2's (getExternalFilesDir)
run nocam list
# camtest2: camtest's permission must stay ungranted for the next world
export APP=$P2
sh package grant $P2 android.permission.CAMERA > $O/grant-ph.txt 2>&1
run ph
appfile still.jpg ph-still.jpg; appfile clip.mp4 ph-clip.mp4
CAM=1 run ph-front
run ph-sizes sizes
run ph-both both
run ph-cam1 cam1
# a camera comes while the app holds the placeholder: it takes its place; it goes, the placeholder comes back
N0=$(applog $P2 | wc -l)
( for i in $(seq 300); do applog $P2 | tail -n +$((N0 + 1)) | grep -q 'CAM holding' && break; sleep 0.1; done; sleep 0.3; cam raw smpte $RAW ) & GP=$!
run ph-gone gone
wait $GP
run ph-real list
kill $(cat $O/cam-raw.pid)
for i in $(seq 100); do [ $(grep -ac 'ahl_camera: camera 0: AHL: no camera' $WL/vendor.camera.provider-ext.log 2>/dev/null) -ge 2 ] && break; sleep 0.1; done; sleep 1
run ph-back list
unset APP
cp $WL/vendor.camera.provider-ext.log $O/hal-ph.log 2>/dev/null
WKEEP=1 world_stop
# the world of the test: it starts with a camera
world_pipewire
pactl load-module module-null-sink media.class=Audio/Source/Virtual sink_name=mic channel_map=mono > /dev/null; pactl set-default-source mic   # a microphone (silence)
cam raw smpte $RAW
WH=$H world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0
sh package grant $P2 android.permission.CAMERA > $O/grant2.txt 2>&1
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
# a slow consumer: cameraservice answers the HAL's requests for buffers late (each image held 600 ms)
run slow slow
# the front camera: camera2 and the old API, the screen while their previews run
shot_at() { ( for i in $(seq 300); do applog $P | tail -n +$(($2 + 1)) | grep -q "$3" && break; sleep 0.1; done; sleep 1.5; shot $1 ) & SP=$!; }
shot_at front $(applog $P | wc -l) 'CAM session configured 3 outputs'
CAM=1 run front
wait $SP
shot_at cam1-front $(applog $P | wc -l) 'CAM cam1 preview started'
CAM=1 run cam1-front cam1
wait $SP
run both both
# the camera goes while it is used, and one comes: the Motion-JPEG camera
N0=$(applog $P | wc -l)
( for i in $(seq 300); do applog $P | tail -n +$((N0 + 1)) | grep -q 'CAM holding' && break; sleep 0.1; done; sleep 0.3; kill $(cat $O/cam-raw.pid)
  for i in $(seq 300); do applog $P | tail -n +$((N0 + 1)) | grep -q 'CAM held' && break; sleep 0.1; done; cam mjpg smpte $MJPG ) & GP=$!
run gone gone
wait $GP
run mjpg
# a second process of the app opens the camera in use
run evict evict
# another app opens the camera this one holds
N0=$(applog $P | wc -l); N2=$(applog $P2 | wc -l)   # camtest2's lines of this run (it ran in the world before)
( for i in $(seq 300); do applog $P | tail -n +$((N0 + 1)) | grep -q 'CAM holding' && break; sleep 0.1; done; sleep 0.3
  start uid-other $P2/$P.Main --es mode stay ) & GP=$!
run uid gone
wait $GP
for i in $(seq 150); do applog $P2 | tail -n +$((N2 + 1)) | grep -q 'CAM done' && break; sleep 0.1; done
applog $P2 | tail -n +$((N2 + 1)) > $O/uid-other.log; echo "$(uidof $P) $(uidof $P2)" > $O/uids.txt
# the pids of cameraserver's clients: two apps on the camera's two sides, an app under another's pid (campid.sh)
sh activity force-stop $P2 >> $O/drive.txt 2>&1
N0=$(applog $P | wc -l); N2=$(applog $P2 | wc -l)
. $B/campid.sh; campid_steps $O; { applog $P | tail -n +$((N0 + 1)); applog $P2 | tail -n +$((N2 + 1)); } > $O/campid-app.txt
# two cameras
cam two ball video/x-raw,format=YUY2,width=320,height=240,framerate=30/1
for i in $(seq 100); do grep -aq 'ahl_camera: camera 3: AHL-two' $WL/vendor.camera.provider-ext.log 2>/dev/null && break; sleep 0.1; done; sleep 1
run two list
pw-metadata -n default 0 default.video.source > $O/default-two.txt 2>&1
# another app (another uid) opens the external camera while the app streams camera 0
N0=$(applog $P | wc -l); N2=$(applog $P2 | wc -l)
( for i in $(seq 300); do applog $P | tail -n +$((N0 + 1)) | grep -q 'CAM holding' && break; sleep 0.1; done
  start share-other $P2/$P.Main --es mode share --es camera 3 ) & GP=$!
CAM=0 run share share
wait $GP
for i in $(seq 150); do applog $P2 | tail -n +$((N2 + 1)) | grep -q 'CAM done' && break; sleep 0.1; done
applog $P2 | tail -n +$((N2 + 1)) > $O/share-other.log
sh activity force-stop $P2 >> $O/drive.txt 2>&1
# the desktop's default camera: the user names the second, it is cameras 0 and 1; then the first again
wpctl set-default $(nodeid ahl-two) >> $O/drive.txt 2>&1
for i in $(seq 100); do grep -aq "the desktop's default camera AHL-two is the first" $WL/vendor.camera.provider-ext.log 2>/dev/null && break; sleep 0.1; done; sleep 1
# pw-metadata may end before WirePlumber's properties arrive: read until the value is there
for i in $(seq 50); do pw-metadata -n default 0 default.video.source > $O/default-set.txt 2>&1; grep -q 'ahl-two' $O/default-set.txt && break; sleep 0.2; done
run default list
wpctl set-default $(nodeid ahl-mjpg) >> $O/drive.txt 2>&1
for i in $(seq 100); do grep -aq "the desktop's default camera AHL-mjpg is the first" $WL/vendor.camera.provider-ext.log 2>/dev/null && break; sleep 0.1; done; sleep 1
run default-back list
# the first camera goes: the second takes its place
kill $(cat $O/cam-mjpg.pid) 2>/dev/null
for i in $(seq 100); do grep -aq 'ahl_camera: camera 1: AHL-two' $WL/vendor.camera.provider-ext.log 2>/dev/null && break; sleep 0.1; done; sleep 1
run moved list
# no camera
kill $(cat $O/cam-two.pid) 2>/dev/null
for i in $(seq 100); do pw-cli ls Node 2>/dev/null | grep -q 'ahl-two' || break; sleep 0.1; done; sleep 1
run none list
# the desktop's PipeWire restarts: the helper connects anew, a camera that comes then streams
kill $PWS 2>/dev/null; wait $PWS 2>/dev/null
for i in $(seq 100); do grep -aq 'PipeWire ended: connecting anew' $WL/vendor.camera.provider-ext.log 2>/dev/null && break; sleep 0.1; done
world_pipewire
cam back smpte $RAW
for i in $(seq 100); do grep -aq 'ahl_camera: camera 0: AHL-back' $WL/vendor.camera.provider-ext.log 2>/dev/null && break; sleep 0.1; done; sleep 1
run restarted
# a camera of libcamera: the desktop's PipeWire anew, with WirePlumber's libcamera monitor and libcamera's virtual camera
kill $(cat $O/cam-back.pid) 2>/dev/null; kill $PWS 2>/dev/null; wait $PWS 2>/dev/null
for i in $(seq 100); do [ $(grep -ac 'PipeWire ended: connecting anew' $WL/vendor.camera.provider-ext.log 2>/dev/null) -ge 2 ] && break; sleep 0.1; done
mkdir -p $O/lcvirt; ffmpeg -v error -y -f lavfi -i smptebars=size=1920x1080 -frames:v 1 $O/lcvirt/bars.jpg
printf '%%YAML 1.1\n---\n"AHLVirtual0":\n  supported_formats:\n  - width: 1920\n    height: 1080\n    frame_rates:\n    - 30\n  - width: 640\n    height: 480\n    frame_rates:\n    - 30\n  frames:\n    path: "%s"\n  location: "CameraLocationFront"\n  model: "AHL test camera"\n' $O/lcvirt/bars.jpg > $O/lcvirt/virtual.yaml
world_pipewire libcamera $O/lcvirt
for i in $(seq 150); do [ $(grep -ac 'PipeWire connected anew' $WL/vendor.camera.provider-ext.log 2>/dev/null) -ge 2 ] && grep -aA9 'PipeWire connected anew' $WL/vendor.camera.provider-ext.log | grep -aq 'camera 0: ' && break; sleep 0.1; done; sleep 1
pw-dump > $O/lc-pwdump.json 2>&1
run lc-list list
run lc
run lc-sizes sizes
dumpsys media.camera > $O/dumpsys-camera.txt 2>&1
find $H -path "*$P/files/*" \( -name still.jpg -o -name 'clip*.mp4' \) -exec cp {} $O/ \; 2>/dev/null
# the HAL's buffer request thread itself against a cameraservice that answers late (600 ms) or not at all
# (device/test/bin/ahl_camerabuf, a vendor test: the linker's vendor section by its path), while the world runs (its
# linker configuration and properties)
DV=$(readlink -f $T/device)
timeout 60 bwrap --unshare-all --die-with-parent --cap-drop ALL --ro-bind $DV/system /system --ro-bind $DV/vendor /vendor --ro-bind $DV/apex /apex \
  --ro-bind $AHL_RUN/device/pub/linkerconfig /linkerconfig --proc /proc --dev /dev --ro-bind $AHL_RUN/device/props /dev/__properties__ \
  --tmpfs /data --ro-bind $DV/test/bin /data/nativetest64/vendor --clearenv /data/nativetest64/vendor/ahl_camerabuf > $O/camerabuf.txt 2>&1
echo "rc $?" >> $O/camerabuf.txt
world_stop
kill $(cat $O/cam-*.pid) 2>/dev/null
cp $WL/vendor.camera.provider-ext.log $O/hal.log 2>/dev/null
# the camera helper alone, without PipeWire: English (C), Japanese, and English again with a Latin font only
helper() {   # NAME SIZE ENV...: OUTDIR/helper-NAME.txt and .jpg
  env -u PIPEWIRE_REMOTE "${@:3}" timeout 30 $T/own/bin/ahl_camera 9 python3 -I $B/camhelper.py $O/helper-$1.jpg ${2%x*} ${2#*x} > $O/helper-$1.txt 2>&1
  echo "rc $?" >> $O/helper-$1.txt
}
helper en 640x480 LANG=C.UTF-8
helper ja 1280x720 LANG=ja_JP.UTF-8
JA=en; [ -n "$(fc-list :lang=ja family 2>/dev/null)" ] && JA=ja   # the machine's fonts: Japanese, else the placeholder falls back
mkdir -p $O/fc; printf '<?xml version="1.0"?>\n<!DOCTYPE fontconfig SYSTEM "fonts.dtd">\n<fontconfig><dir>%s</dir><cachedir>%s</cachedir></fontconfig>\n' \
  "$(dirname "$(fc-match -f '%{file}' 'DejaVu Sans')")" $O/fc > $O/fc/fonts.conf
helper latin 640x480 LANG=ja_JP.UTF-8 FONTCONFIG_FILE=$O/fc/fonts.conf
G=$O/granted.log
# held FILE ENDS IDS: the device ended (ERE ENDS), at most the pipeline depth of frames after it (in flight), ids then (ERE IDS)
held() { grep -E "CAM held ($2) frames after [0-9]+ in flight at most [0-9]+ ids $3\$" $1 | sed -E 's/.* frames after ([0-9]+) in flight at most ([0-9]+) .*/\1 \2/' | awk '$1 <= $2 {f = 1} END {exit !f}'; }
chk "cameraserver's cameras are those of AOSP's external camera HAL, started through the camera helper" "grep -q 'hals: started vendor.camera.provider-ext ' $O/broker.log && grep -aq 'ahl_camera: camera 0: AHL-raw' $O/hal.log && grep -aq 'ahl_camera: camera 1: AHL-raw' $O/hal.log"
# a world without a camera: the placeholder (round R33)
PS='\[640x480, 1280x720, 1920x1080\]'   # its sizes as the HAL names them
# rate FILE RE LOW HIGH: a line of FILE matches RE (Python's; @ is its rate) with that rate in LOW/F .. HIGH; F the machine's load
# per CPU (1 .. 3, as the parts' bounds): a frame comes when the world had the CPU for it, the camera's period is the upper bound
rate() { python3 -I -c 'import os, re, sys
f, p, lo, hi = sys.argv[1], sys.argv[2], float(sys.argv[3]), float(sys.argv[4])
k = min(max(os.getloadavg()[0] / os.cpu_count(), 1), 3); r = re.compile(p.replace("@", r"(?P<r>[0-9]+\.[0-9])"))
sys.exit(0 if any(m and lo / k <= float(m.group("r")) <= hi for m in map(r.search, open(f, errors="replace"))) else 1)' "$@"; }
PH='luma (3[0-9]|4[0-9]) dev ([5-9]|[1-5][0-9]) bars 000 000 000 000 000 000 000 other'   # a YUV frame of its picture: dark grey, light lines (Modes.yuv)
chk "a world that starts without a camera: the features camera, camera.front, camera.any and camera.external, not camera.autofocus (the product's, a named deviation)" "grep -q 'CAM feature camera true' $O/nocam.log && grep -q 'CAM feature camera.front true' $O/nocam.log && grep -q 'CAM feature camera.any true' $O/nocam.log && grep -q 'CAM feature camera.external true' $O/nocam.log && grep -q 'CAM feature camera.autofocus false' $O/nocam.log"
chk "... the camera helper's placeholder is cameras 0 (back) and 1 (front) with its sizes, for camera2 and the old API" "grep -aq 'ahl_camera: camera 0: AHL: no camera (the placeholder), 3 modes, back' $O/hal-ph.log && grep -qE 'CAM id 0 facing 1 sizes $PS' $O/nocam.log && grep -qE 'CAM id 1 facing 0 sizes $PS' $O/nocam.log && [ \$(grep -c 'CAM id ' $O/nocam.log) = 2 ] && grep -q 'CAM index 0 facing 0 ' $O/nocam.log && grep -q 'CAM index 1 facing 1 ' $O/nocam.log"
chk "... its preview at 30 frames per second with its picture (YUV_420_888), the level of AOSP's external camera HAL" "rate $O/ph.log 'CAM preview results [0-9]+ \(@ fps\) image 640x480 .* $PH' 20 32.9 && grep -qE 'CAM characteristics level 4 facing 1 ' $O/ph.log"
chk "... a JPEG still and a clip of it (H.264), without a step that failed, its text in English (the test's C locale)" "grep -qE 'CAM jpeg [0-9]+ bytes image 640x480 .* decoded 640x480 bars 000 000 000 000 000 000 000 pattern WRONG' $O/ph.log && grep -qE 'CAM recorded [0-9]+ ms frames [1-9][0-9]+ .* bytes [1-9][0-9]*' $O/ph.log && ! grep -q 'CAM FAIL' $O/ph.log && grep -aq \"the placeholder's text in en\" $O/hal-ph.log"
# the app's still and clip against the helper's own picture
ffmpeg -v error -y -i $O/helper-en.jpg -f rawvideo -pix_fmt rgb24 $O/helper-en.rgb 2> /dev/null
ffmpeg -v error -y -i $O/ph-still.jpg -f rawvideo -pix_fmt rgb24 $O/ph-still.rgb 2> /dev/null
ffmpeg -v error -y -ss 1.5 -i $O/ph-clip.mp4 -frames:v 1 -f rawvideo -pix_fmt rgb24 $O/ph-clip.rgb 2> /dev/null
python3 -I -c "
import sys
r = open(sys.argv[1], 'rb').read()
for f in sys.argv[2:]:
    d = open(f, 'rb').read()
    if len(d) != len(r): print(f.split('/')[-1], 'other size'); continue
    print(f.split('/')[-1], 'difference %.2f' % (sum(abs(a - b) for a, b in zip(d, r)) / len(r)), 'light/dark differs %.2f %%' % (100 * sum((a > 100) != (b > 100) for a, b in zip(d, r)) / len(r)))" \
  $O/helper-en.rgb $O/ph-still.rgb $O/ph-clip.rgb > $O/ph-compare.txt 2>&1
chk "... the still and a frame of the clip are the helper's picture (still: mean difference below 4 per channel; clip, darker by the video's colour range: light and dark as in the picture at 99.5 % of its values): $(tr '\n' ' ' < $O/ph-compare.txt)" "awk '/^ph-still/ && \$3 < 4 {s=1} /^ph-clip/ && \$6 < 0.5 {c=1} END {exit !(s && c)}' $O/ph-compare.txt"
chk "... its front camera (id 1): opens, its frames and JPEG are the picture as it is" "grep -q 'CAM opened 1' $O/ph-front.log && grep -qE 'CAM characteristics level 4 facing 0 ' $O/ph-front.log && grep -qE 'CAM preview results [0-9]+ .* $PH' $O/ph-front.log && ! grep -q 'CAM FAIL' $O/ph-front.log"
chk "... each size a YUV_420_888 stream at 30 frames per second (its frames' times) and a JPEG with its Exif data" "( for z in 640x480 1280x720 1920x1080; do rate $O/ph-sizes.log \"CAM yuv \$z frames [0-9]+ fps @ .* $PH\" 29.5 30.4 && grep -qE \"CAM jpeg \$z bytes [0-9]+ decoded \$z .* exif orientation 6 size \$z date true\" $O/ph-sizes.log || exit 1; done )"
chk "... back and front are one camera: an app that holds one is refused the other, the one it holds streams on" "grep -q 'CAM front error 2' $O/ph-both.log && grep -qE 'CAM back still open frames after [1-9][0-9]' $O/ph-both.log"
chk "... the old camera API on it: preview frames, a picture, a clip" "grep -qE 'CAM cam1 preview frames [3-9][0-9] other autofocus' $O/ph-cam1.log && grep -qE 'CAM cam1 picture shutter 1 bytes [0-9]+ decoded [0-9]+x[0-9]+ ' $O/ph-cam1.log && grep -qE 'CAM cam1 recorded bytes [1-9][0-9]{4}' $O/ph-cam1.log && ! grep -q 'CAM FAIL' $O/ph-cam1.log"
chk "a camera that comes while an app holds the placeholder takes its place: the app's device ends, the camera is cameras 0 and 1 (its size)" "held $O/ph-gone.log 'disconnected|error 4' '.*' && grep -q 'CAM ids later \[0, 1\]' $O/ph-gone.log && grep -q 'CAM id 0 facing 1 sizes \[640x480\]' $O/ph-real.log && grep -q 'CAM id 1 facing 0 sizes \[640x480\]' $O/ph-real.log && [ \$(grep -c 'CAM id ' $O/ph-real.log) = 2 ] && grep -aq 'ahl_camera: camera 0: AHL-raw' $O/hal-ph.log"
chk "... it goes: the placeholder is cameras 0 and 1 again, the helper did not end" "grep -qE 'CAM id 0 facing 1 sizes $PS' $O/ph-back.log && grep -qE 'CAM id 1 facing 0 sizes $PS' $O/ph-back.log && [ \$(grep -c 'CAM id ' $O/ph-back.log) = 2 ] && ! grep -aqE 'Fatal signal|tombstone' $O/hal-ph.log"
chk "the helper alone, without PipeWire: the placeholder at once as devices 0 (back) and 1 (front), 1920x1080, 1280x720 and 640x480 at 30/1" "grep -qx 'added 0 location 1 name AHL: no camera' $O/helper-en.txt && grep -qx 'ready 0 modes 1920x1080@30/1 1280x720@30/1 640x480@30/1' $O/helper-en.txt && grep -qx 'added 1 location 2 name AHL: no camera' $O/helper-en.txt && grep -qx 'rc 0' $O/helper-en.txt"
chk "... its stream: 30 frames per second by their times, JPEG frames of the size" "grep -qE '^frames (5[89]|6[0-2]) fps (29\.[5-9]|30\.[0-4]) bytes [1-9]' $O/helper-en.txt && ffprobe -v error -show_entries stream=codec_name,width,height -of csv=p=0 $O/helper-en.jpg 2>&1 | grep -qx 'mjpeg,640,480'"
chk "... its text in the desktop's language where a font of the machine has its letters (Japanese: $JA)" "grep -q \"the placeholder's text in $JA\" $O/helper-ja.txt && grep -qx 'rc 0' $O/helper-ja.txt"
chk "... else in English (fontconfig with DejaVu Sans alone)" "grep -q \"the placeholder's text in English: no font of the desktop has the letters of ja\" $O/helper-latin.txt && grep -qE '^frames [1-9]' $O/helper-latin.txt"
chk "the app lists the camera as two, ids 0 and 1 (the world started with it: the features camera, camera.front, camera.any and camera.external)" "grep -q 'CAM feature camera.any true ids \[0, 1\]' $G && grep -q 'CAM feature camera.external true' $O/list.log && grep -q 'CAM feature camera true' $O/list.log && grep -q 'CAM feature camera.front true' $O/list.log"
chk "camera 0 faces back, camera 1 front, both with the test camera's size" "grep -q 'CAM id 0 facing 1 sizes \[640x480\]' $O/list.log && grep -q 'CAM id 1 facing 0 sizes \[640x480\]' $O/list.log"
chk "... and so for the old camera API: index 0 back, index 1 front, each with recording profiles" "grep -q 'CAM index 0 facing 0 orientation 0 profile 480p true' $O/list.log && grep -q 'CAM index 1 facing 1 orientation 0 profile 480p true' $O/list.log"
chk "its characteristics: the level of AOSP's external camera HAL, facing back, the test camera's size as JPEG and YUV_420_888" "grep -qE 'CAM characteristics level 4 facing 1 jpeg \[640x480.* yuv \[640x480' $G"
chk "without the permission CAMERA the app opens no camera (CameraService's SecurityException)" "grep -qE 'CAM open without permission: SecurityException: .*cannot open camera \"0\" without camera permission' $O/denied.log && ! grep -q 'CAM FAIL' $O/denied.log"
chk "the camera opens, a session with three outputs is configured" "grep -q 'CAM opened 0' $G && grep -q 'CAM session configured 3 outputs' $G"
chk "the preview's frames arrive at the camera's rate with the test picture (YUV_420_888)" "rate $G 'CAM preview results [0-9]+ \(@ fps\) image 640x480 .* pattern ok' 20 32.9"
chk "a JPEG still with the test picture" "grep -qE 'CAM jpeg [0-9]+ bytes image 640x480 .* decoded 640x480 bars 111 110 011 010 101 100 001 pattern ok' $G"
ffprobe -v error -show_entries stream=codec_name,width,height -of csv=p=0 $O/still.jpg > $O/still.probe 2>&1
chk "... a JPEG file (ffprobe)" "grep -q 'mjpeg,640,480' $O/still.probe"
# the preview on the screen: the SMPTE bars white to red in order (mirrored: red to white), each at least 20 px wide, on a row of the compositor's screenshot
bars() {   # bars NAME: OUTDIR/shot-NAME.txt says "screen bars at row ..." or "screen bars mirrored at row ..."
  ffmpeg -v error -y -i $O/shot-$1.png -f rawvideo -pix_fmt rgb24 $O/shot.rgb 2> /dev/null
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
        if seq[i:i + 6] == want[::-1]: print('screen bars mirrored at row %d of %dx%d' % (y, w, h)); sys.exit(0)
print('screen bars not found')" $O/shot.rgb "$(ffprobe -v error -show_entries stream=width -of csv=p=0 $O/shot-$1.png 2>/dev/null)" > $O/shot-$1.txt 2>&1
}
bars preview; bars front; bars cam1-front
chk "the preview in the SurfaceView is on the screen (the compositor's screenshot has the bars)" "grep -q 'CAM surfaceview ready' $G && grep -q 'screen bars at row' $O/shot-preview.txt"
ffprobe -v error -count_frames -select_streams v:0 -show_entries stream=codec_name,width,height,nb_read_frames:format=duration -of default=nw=1 $O/clip.mp4 2>&1 | tr '\n' ' ' > $O/clip.probe
chk "a MediaRecorder clip of the camera's record stream (H.264, 640x480, about 3 s)" "grep -qE 'CAM recorded [0-9]+ ms frames [0-9]+ .* bytes [1-9][0-9]*' $G && grep -qE 'codec_name=h264 width=640 height=480 nb_read_frames=[0-9]+ duration=(2\.[5-9]|3\.[0-4])' $O/clip.probe"
ffmpeg -v error -y -ss 1.5 -i $O/clip.mp4 -frames:v 1 -f rawvideo -pix_fmt rgb24 $O/frame.rgb 2> $O/frame.err
python3 -I -c "
import sys
d = open(sys.argv[1], 'rb').read(); w, h = 640, 480
print('clip frame bars ' + ' '.join(''.join('1' if v > 128 else '0' for v in d[(h // 4 * w + w * (2 * i + 1) // 14) * 3:][:3]) for i in range(7)))" $O/frame.rgb > $O/frame.txt 2>&1
chk "... a frame of the clip has the test picture" "grep -q 'clip frame bars 111 110 011 010 101 100 001' $O/frame.txt"
chk "every size of the camera as a YUV_420_888 stream at its rate and as a JPEG with its Exif data (orientation, size, date)" "rate $O/sizes.log 'CAM yuv 640x480 frames [0-9]+ fps @ .* pattern ok' 20 31.9 && grep -qE 'CAM jpeg 640x480 bytes [0-9]+ decoded 640x480 .* exif orientation 6 size 640x480 date true pattern ok' $O/sizes.log"
chk "the recorder's clip with sound from the desktop's microphone (H.264 and AAC)" "grep -qE 'CAM recorded clip-av.mp4 640x480 in [0-9]+ ms bytes [1-9][0-9]+' $O/av.log && ffprobe -v error -show_entries stream=codec_name -of csv=p=0 $O/clip-av.mp4 2>&1 | tr '\\n' ' ' | grep -q 'h264 aac'"
chk "the old camera API (android.hardware.Camera) on the camera: preview frames with the test picture, a picture, a clip" "grep -qE 'CAM cam1 preview frames [3-9][0-9] pattern ok' $O/cam1.log && grep -qE 'CAM cam1 picture shutter 1 bytes [0-9]+ decoded 640x480 .* pattern ok' $O/cam1.log && grep -qE 'CAM cam1 recorded bytes [1-9][0-9]{4}' $O/cam1.log && ! grep -q 'CAM FAIL' $O/cam1.log"
F=$O/front.log
chk "the front camera (id 1): opens, its frames and its JPEG have the test picture as it is" "grep -q 'CAM opened 1' \$F && grep -qE 'CAM characteristics level 4 facing 0 ' \$F && grep -qE 'CAM preview results [0-9]+ .* pattern ok' \$F && grep -qE 'CAM jpeg [0-9]+ bytes image 640x480 .* pattern ok' \$F && ! grep -q 'CAM FAIL' \$F"
chk "... its preview in the SurfaceView is mirrored on the screen (AOSP's mirror mode of a front camera's output)" "grep -q 'screen bars mirrored at row' $O/shot-front.txt"
chk "the old camera API on the front camera (index 1): preview frames with the test picture, mirrored on the screen, a picture, a clip" "grep -q 'CAM cam1 cameras 2 index 1 facing 1' $O/cam1-front.log && grep -qE 'CAM cam1 preview frames [3-9][0-9] pattern ok' $O/cam1-front.log && grep -q 'screen bars mirrored at row' $O/shot-cam1-front.txt && grep -qE 'CAM cam1 picture shutter 1 bytes [0-9]+ decoded 640x480 .* pattern ok' $O/cam1-front.log && grep -qE 'CAM cam1 recorded bytes [1-9][0-9]{4}' $O/cam1-front.log && ! grep -q 'CAM FAIL' $O/cam1-front.log"
chk "back and front are one camera, conflicting devices: an app that holds one is refused the other (onError ERROR_MAX_CAMERAS_IN_USE), the one it holds streams on" "grep -q 'CAM front error 2' $O/both.log && grep -qE 'CAM back still open frames after [1-9][0-9]' $O/both.log"
chk "no camera extensions (none of a vendor)" "grep -q 'CAM extensions \[\]' $G"
chk "no step of the run failed" "! grep -q 'CAM FAIL' $G"
chk "a camera that goes while it is used: the app's device ends (no frame after but those in flight), the placeholder takes its place" "held $O/gone.log 'disconnected|error 4' '\\[(0, 1)?\\]' && grep -qE 'CAM device (CameraAccessException|IllegalStateException)' $O/gone.log"
chk "... and the camera that comes is listed" "grep -q 'CAM ids later \[0, 1\]' $O/gone.log"
chk "a camera with Motion-JPEG frames (as USB cameras): preview and still with the test picture" "grep -qE 'CAM preview results [0-9]+ .* pattern ok' $O/mjpg.log && grep -qE 'CAM jpeg [0-9]+ bytes image 640x480 .* pattern ok' $O/mjpg.log && grep -aq 'streams 640x480 at 30/1 as Motion-JPEG' $O/hal.log"
chk "a second process of the app, a service behind its activity, is refused the camera the activity's process holds (AOSP's rule by the clients' processes: CAMERA_IN_USE), the holder streams on" "grep -q 'CAM other .*CameraAccessException: CAMERA_IN_USE' $O/evict.log && grep -qE 'CAM held until the end frames after [1-9]' $O/evict.log"
chk "another app (another uid) that opens the camera in use gets it, the holder is disconnected (no frame after but those in flight)" "grep -qE '^([0-9]+) [0-9]+\$' $O/uids.txt && ! grep -qE '^([0-9]+) \1\$' $O/uids.txt && grep -qE 'CAM holding 0 frames [1-9]' $O/uid-other.log && grep -q 'CAM closed, still running' $O/uid-other.log && held $O/uid.log disconnected '.*'"
campid_checks $O
chk "two cameras: the first stays cameras 0 and 1, the second is an external camera with its sizes" "grep -q 'CAM id 0 facing 1 sizes \[640x480\]' $O/two.log && grep -q 'CAM id 1 facing 0 sizes \[640x480\]' $O/two.log && grep -q 'CAM id 3 facing 2 sizes \[320x240\]' $O/two.log && [ \$(grep -c 'CAM id ' $O/two.log) = 3 ]"
chk "another app (another uid) in front opens the external camera (3) while the app streams camera 0: it gets it, the app is disconnected (AOSP's rule: each external camera costs 100 of 100)" "grep -qE 'CAM holding 3 frames [1-9]' $O/share-other.log && grep -q 'CAM shared still open frames after [1-9]' $O/share-other.log && grep -q 'CAM shared disconnected' $O/share.log"
chk "the desktop's default camera is the first: the user names the second, it is cameras 0 and 1, the one before the external camera 2" "grep -q 'ahl-two' $O/default-set.txt && grep -q 'CAM id 0 facing 1 sizes \[320x240\]' $O/default.log && grep -q 'CAM id 1 facing 0 sizes \[320x240\]' $O/default.log && grep -q 'CAM id 2 facing 2 sizes \[640x480\]' $O/default.log && [ \$(grep -c 'CAM id ' $O/default.log) = 3 ]"
chk "... and the first again when the user names it" "grep -q 'CAM id 0 facing 1 sizes \[640x480\]' $O/default-back.log && grep -q 'CAM id 3 facing 2 sizes \[320x240\]' $O/default-back.log && [ \$(grep -c 'CAM id ' $O/default-back.log) = 3 ]"
chk "the first camera goes: the second is cameras 0 and 1 now, back and front" "grep -q 'CAM id 0 facing 1 sizes \[320x240\]' $O/moved.log && grep -q 'CAM id 1 facing 0 sizes \[320x240\]' $O/moved.log && [ \$(grep -c 'CAM id ' $O/moved.log) = 2 ]"
chk "no camera: the placeholder is cameras 0 and 1, the features stay" "grep -qE 'CAM id 0 facing 1 sizes $PS' $O/none.log && grep -qE 'CAM id 1 facing 0 sizes $PS' $O/none.log && [ \$(grep -c 'CAM id ' $O/none.log) = 2 ] && grep -q 'CAM feature camera true' $O/none.log && grep -q 'CAM done' $O/none.log"
chk "the desktop's PipeWire restarts: the helper connects anew, the camera that comes then streams (preview and JPEG with the test picture)" "grep -aq 'PipeWire connected anew' $O/hal.log && grep -qE 'CAM preview results [0-9]+ .* pattern ok' $O/restarted.log && grep -qE 'CAM jpeg [0-9]+ bytes image 640x480 .* pattern ok' $O/restarted.log"
python3 -I -c "
import json, sys
for o in json.load(open(sys.argv[1])):
    p = o.get('info', {}).get('props', {}) if o.get('type', '').endswith('Node') else {}
    if p.get('device.api') == 'libcamera': print('libcamera node', p.get('media.class'), p.get('media.role'), p.get('node.description'),
        'formats', ' '.join(sorted({str(e.get('format')) for e in o['info'].get('params', {}).get('EnumFormat', [])})))" $O/lc-pwdump.json > $O/lc-node.txt 2>&1
chk "a camera of libcamera (WirePlumber's libcamera node, libcamera's virtual camera): the helper has it as cameras 0 and 1, with sizes up to 1920x1080 (2 megapixels)" "grep -q 'libcamera node Video/Source Camera' $O/lc-node.txt && grep -qE 'CAM id 0 facing 1 sizes \\[.*1920x1080' $O/lc-list.log && grep -qE 'CAM id 1 facing 0 sizes \\[.*1920x1080' $O/lc-list.log"
chk "... its raw frames (NV12) as the helper's Motion-JPEG: preview and JPEG with the picture" "grep -q 'formats NV12\$' $O/lc-node.txt && awk '/PipeWire connected anew/ {n++} n >= 2' $O/hal.log | grep -aq 'streams [0-9]*x[0-9]* at .* as raw frames, encoded here' && grep -qE 'CAM preview results [0-9]+ .* pattern ok' $O/lc.log && grep -qE 'CAM jpeg [0-9]+ bytes image [0-9]+x[0-9]+ .* pattern ok' $O/lc.log"
chk "... at 1920x1080: YUV_420_888 frames and a JPEG with the picture" "grep -qE 'CAM yuv 1920x1080 frames [1-9][0-9]* fps .* pattern ok' $O/lc-sizes.log && grep -qE 'CAM jpeg 1920x1080 bytes [0-9]+ decoded 1920x1080 .* pattern ok' $O/lc-sizes.log"
# a request of the HAL for buffers that cameraservice answers after the HAL's 132 ms (under load): the buffers go back to
# cameraservice (hardware-interfaces-0005), else they stay the HAL's and every drain of the stream (another configuration,
# the device closed when another app takes the camera) times out: "error 4" instead of "disconnected"
chk "a slow consumer (each image held 600 ms): the device closes without an error" "grep -qE 'CAM slow frames [1-9][0-9]* closed true end null' $O/slow.log"
chk "cameraservice never waits in vain for the camera HAL to give back a stream's buffers (no drain timed out)" "! grep -q 'waitUntilDrainedLocked: Error waiting for HAL to drain' $O/logcat.txt"
chk "the HAL's request for buffers answered late or not at all: the request after it ends within 132 ms as one whose buffers did not come, the late buffer goes back to cameraservice exactly once and never to a later request, the session's close ends once cameraservice answers" \
  "[ \$(grep -c '^ok ' $O/camerabuf.txt) = 9 ] && grep -qx 'camerabuf: 0 failed' $O/camerabuf.txt && grep -qx 'rc 0' $O/camerabuf.txt"
world_end

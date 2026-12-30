#!/bin/bash
# Smoke test "texture": TextureView and SurfaceTexture on the device world, via world.sh in a test KWin session with a private PipeWire; app textest lists checks ("TEX ok|FAIL NAME") for every producer but the camera (Canvas, GL, MSAA, MediaPlayer, MediaCodec, own GL consumer, ImageReader, encoder surface), size changes, release, leaks; host ffmpeg media (four quadrants) in the app's storage.
# Also checked: pattern in the session screenshot, and the clip GL drew into the encoder (ffprobe). Camera producers use a test camera (SMPTE bars).
# usage: texture.sh TREE OUTDIR; TEX_PERF=1: instead 1080p60 H.264 on SurfaceView and TextureView ("TEX perf" in app.log);
#   TEX_ENCODER=N: instead the encoder's check alone, N times in one process; TEX_FILES=DIR: instead MediaPlayer plays each video in DIR
#   to its end on a SurfaceView and a TextureView, its last picture (pixels of the view's buffer) against ffmpeg's
. $(dirname $0)/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.textest
world_pipewire
gst-launch-1.0 -q videotestsrc is-live=true pattern=smpte ! video/x-raw,format=YUY2,width=640,height=480,framerate=30/1 ! pipewiresink mode=provide \
  max-lateness=100000000 stream-properties=props,media.class=Video/Source,media.role=Camera,node.name=ahl-tex,node.description=AHL-tex client-name=ahl-tex > $O/gst.log 2>&1 & GP=$!
for i in $(seq 100); do pw-cli ls Node 2>/dev/null | grep -q ahl-tex && break; sleep 0.1; done
world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0
install_apks $B/textest.apk
sh package grant $P android.permission.CAMERA >> $O/install.txt 2>&1   # the user's decision
M=$H/apps/$P/ce/files; mkdir -p $M   # the app's getFilesDir
F="ffmpeg -hide_banner -loglevel error -y"
Q="color=black:s=640x480:r=30:d=3,drawbox=x=0:y=0:w=320:h=240:color=red:t=fill,drawbox=x=320:y=0:w=320:h=240:color=lime:t=fill"
Q="$Q,drawbox=x=0:y=240:w=320:h=240:color=blue:t=fill,drawbox=x=320:y=240:w=320:h=240:color=white:t=fill"
$F -f lavfi -i "$Q" -f lavfi -i "sine=f=520:r=48000:d=3" -c:v libx264 -bf 0 -pix_fmt yuv420p -c:a aac -ac 1 -shortest $M/quad.mp4
if [ -n "$TEX_PERF" ]; then
  echo perf > $M/mode
  $F -f lavfi -i "testsrc2=s=1920x1080:r=60:d=10" -c:v libx264 -preset veryfast -profile:v high -pix_fmt yuv420p $M/perf-avc.mp4
fi
[ -z "$TEX_ENCODER" ] || echo "encoder $TEX_ENCODER" > $M/mode
[ -z "$TEX_FILES" ] || { echo files > $M/mode; mkdir -p $M/files; cp $TEX_FILES/* $M/files/; }
start main $P/.Main
[ -n "$TEX_ENCODER$TEX_FILES" ] || { waitfor 'TEX shot|TEX FAIL canvas|TEX done' 90; spectacle -b -n -f -o $O/shot.png > /dev/null 2>&1; }
waitfor 'TEX done' $([ -n "$TEX_FILES" ] && echo 900 || echo 240)
A=$O/app.log; applog $P > $A; cp $M/gl.mp4 $M/*.png $O/ 2>/dev/null
world_stop
kill $GP 2>/dev/null
grep -a 'TEX ' $A >> $O/summary.txt
chk "the app's checks end (TEX done)" "grep -q 'TEX done' $A"
[ -z "$TEX_ENCODER" ] || chk "the encoder, $TEX_ENCODER times" "[ \$(grep -c 'TEX ok encoder ' $A) = $TEX_ENCODER ]"
for f in ${TEX_FILES:+$TEX_FILES/*}; do for k in surfaceview textureview; do
  ffmpeg -v error -sseof -0.5 -i $f -update 1 -y $O/ref.png 2> /dev/null
  D=$(python3 -I -c "
import sys, numpy as np; from PIL import Image
a, b = (np.asarray(Image.open(f).convert('RGB')) / 255 for f in sys.argv[1:])
if a.shape != b.shape: sys.exit(print('size'))
l = np.where(a < .081, a / 4.5, ((a + .099) / 1.099) ** (1 / .45))   # PixelCopy gives a SurfaceView's picture with sRGB's transfer curve for BT.709's
c = np.where(l < .0031308, l * 12.92, 1.055 * l ** (1 / 2.4) - .055)
print('%.2f' % (255 * min(abs(a - b).mean(), abs(c - b).mean())))" $O/ref.png $O/${f##*/}.$k.png 2> /dev/null)
  chk "${f##*/} on a $k: to its end, the last picture as ffmpeg has it (mean difference ${D:-?} of 255)" "grep -qF 'TEX ok file ${f##*/} $k ' $A && awk 'BEGIN { exit !(\"${D:-size}\" != \"size\" && ${D/size/255}+0 < 4) }'"
done; done
if [ -z "$TEX_PERF$TEX_ENCODER$TEX_FILES" ]; then
  for c in canvas hwcanvas gl msaa resize player codec oes drop single reader encoder camera2 camera1 leak viewleak; do chk "TEX $c" "grep -q 'TEX ok $c ' $A"; done
  ffmpeg -v error -i $O/shot.png -f rawvideo -pix_fmt rgb24 $O/shot.rgb 2> /dev/null
  python3 -I -c "
import sys
d = open(sys.argv[1], 'rb').read(); n = {}
for i in range(0, len(d), 3): k = d[i:i + 3]; n[k] = n.get(k, 0) + 1
w = [n.get(bytes.fromhex(c), 0) for c in ('ff0000', '00ff00', '0000ff')]
m = n.get(bytes.fromhex('ff00ff'), 0)
print('screen', w, 'window', m, 'ok' if min(w) > 20000 and max(w) < 40000 and 35000 < m < 45000 else 'wrong')" $O/shot.rgb > $O/shot.txt
  chk "the screenshot: the TextureView's quadrants and the SurfaceView's window ($(cat $O/shot.txt))" "grep -q ' ok$' $O/shot.txt"
  ffprobe -v error -count_frames -select_streams v:0 -show_entries stream=codec_name,width,height,nb_read_frames:format=duration -of csv=p=0 $O/gl.mp4 2>&1 | tr '\n' ' ' > $O/gl.probe
  ffmpeg -v error -ss 1 -i $O/gl.mp4 -frames:v 1 -f rawvideo -pix_fmt rgb24 $O/gl.rgb 2>> $O/gl.probe
  python3 -I -c "
import sys
d = open(sys.argv[1], 'rb').read(); s = ''
for i in range(4):
    o = (480 * (1 if i < 2 else 3) // 4 * 640 + 640 * (1 + i % 2 * 2) // 4) * 3
    s += ''.join('1' if v > 127 else '0' for v in d[o:o + 3]) + ' '
print(s)" $O/gl.rgb >> $O/gl.probe 2>&1
  chk "the clip GL drew into the encoder's input surface: H.264 640x480, 60 frames in 2 s, the four colours ($(cat $O/gl.probe))" "grep -qE '^h264,640,480,60 (1\.9|2\.0)[0-9]* 100 010 001 111' $O/gl.probe"
fi
world_end

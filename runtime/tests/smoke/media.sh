#!/bin/bash
# Smoke test "media": what a video app does with AOSP's media stack on the device world, via world.sh in a kwin_wayland --virtual session with a private PipeWire.
# The mediatest app works on test media from the host's ffmpeg in its own storage: extractor, decoders by type and by name (bit-exact against ffmpeg), muxer, encoders, SurfaceView output, MediaPlayer, recorder.
. $(dirname $0)/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.mediatest
world_pipewire
world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0
install_apks $B/mediatest.apk; added $P; computer $P > $O/computer.txt 2>&1   # (its server is one of this computer's own)
M=$H/apps/$P/ce/files; mkdir -p $M   # the app's getFilesDir
F="ffmpeg -hide_banner -loglevel error -y"
Q="color=black:s=640x480:r=30:d=3,drawbox=x=0:y=0:w=320:h=240:color=red:t=fill,drawbox=x=320:y=0:w=320:h=240:color=lime:t=fill"
Q="$Q,drawbox=x=0:y=240:w=320:h=240:color=blue:t=fill,drawbox=x=320:y=240:w=320:h=240:color=white:t=fill[bg];testsrc=s=160x120:r=30:d=3[t];[bg][t]overlay=240:180"
$F -f lavfi -i "$Q" -f lavfi -i "sine=f=520:r=48000:d=3" -c:v libx264 -profile:v high -bf 2 -pix_fmt yuv420p -c:a aac -ac 1 -shortest $M/quad.mp4
$F -f lavfi -i "$Q" -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 1M -pix_fmt yuv420p $M/quad.webm
$F -f lavfi -i "$Q" -f lavfi -i "sine=f=780:r=48000:d=3" -c:v libx264 -bf 0 -pix_fmt yuv420p -c:a aac -ac 2 -shortest $M/tone2.mp4
$F -f lavfi -i "testsrc2=s=1920x1080:r=60:d=5" -c:v libx264 -preset veryfast -profile:v high -pix_fmt yuv420p $M/perf-avc.mp4
$F -f lavfi -i "testsrc2=s=1920x1080:r=60:d=5" -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -row-mt 1 -b:v 6M -pix_fmt yuv420p $M/perf-vp9.webm
$F -f lavfi -i "sine=f=440:r=44100:d=2" -c:a libvorbis $O/a.ogg; $F -f lavfi -i "sine=f=440:r=44100:d=2" -c:a aac $O/a.aac
for x in mp3 flac wav; do $F -f lavfi -i "sine=f=440:r=44100:d=2" $O/a.$x; done
$F -i $M/quad.mp4 -c:v copy -c:a copy -f mpegts $O/a.ts
mkdir -p $M/broken; python3 -I $B/mediabroken.py $M/broken $M/quad.mp4 $M/quad.webm $O/a.ogg $O/a.mp3 $O/a.flac $O/a.wav $O/a.aac $O/a.ts
ref() { ffmpeg -hide_banner -loglevel error -noautorotate -i $1 -map 0:v:0 -fps_mode passthrough -f rawvideo -pix_fmt yuv420p - | sha256sum | cut -c1-64; }
REF_AVC=$(ref $M/quad.mp4) REF_VP9=$(ref $M/quad.webm)
G="color=0x101010:s=640x480:r=30:d=1"; x=80; for c in 202020 404040 606060 808080 c0c0c0 ff0000 0000ff; do G="$G,drawbox=x=$x:y=0:w=80:h=480:color=0x$c:t=fill"; x=$((x + 80)); done
$F -f lavfi -i "$G" -vf format=yuv420p -c:v libx264 -bf 0 -color_primaries smpte170m -color_trc smpte170m -colorspace smpte170m -color_range tv $M/bars.mp4
$F -f lavfi -i "$G" -vf format=yuv420p10le -c:v libvpx-vp9 -profile:v 2 -deadline realtime -cpu-used 8 -b:v 2M -color_primaries smpte170m -color_trc smpte170m -colorspace smpte170m -color_range tv $M/bars10.webm
HP=$(python3 -I -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])'); echo $HP > $M/http-port
python3 -I -m http.server --bind 127.0.0.1 --directory $M $HP > $O/http.log 2>&1 & HS=$!
parec -d out.monitor --format=s16le --rate=48000 --channels=1 --raw > $O/out.raw & REC=$!
# the sound server's quantum per node, all the time: the player with MediaCodec and AudioTrack plays for 3 s, which a look after its line misses on a busy machine
stdbuf -oL pw-top -b > $O/pw-top.txt 2>&1 & TOP=$!
start main $P/.Main
AL=$WL/$P.log
waitfor 'MEDIA surface c2[^ ]* holding the last frame' 240 && sleep 0.5
spectacle -b -n -f -o $O/shot.png > /dev/null 2>&1; touch $M/shot-done
for k in type sw type10 sw10; do waitfor "MEDIA surface c2[^ ]* holding the last frame for bars-$k" 120 && sleep 0.5
  spectacle -b -n -f -o $O/bars-$k.png > /dev/null 2>&1; touch $M/bars-$k-done; done
# clocks of the machine and every process in a time namespace other than the machine's (none; the app writes its own)
{ echo "host $(python3 -I -c 'import time; print("wall", time.time_ns() // 1000000, "ms monotonic", time.monotonic_ns(), "ns boottime", time.clock_gettime_ns(time.CLOCK_BOOTTIME), "ns")') zone $(readlink /etc/localtime | sed "s,.*zoneinfo/,,") TZ=${TZ:-}"
  for p in /proc/[0-9]*; do [ "$(readlink $p/ns/time 2>/dev/null)" = "$(readlink /proc/self/ns/time)" ] || [ ! -r $p/ns/time ] || echo "$(cat $p/comm) $(tr '\n' ' ' < $p/timens_offsets)"; done; } > $O/clocks.txt 2>&1
# AudioFlinger's threads after the MediaCodec + AudioTrack player
waitfor 'MEDIA avplayer c2' 300; waitfor 'MEDIA avplayer shown' 60; kill $TOP; wait $TOP 2> /dev/null; dumpsys media.audio_flinger > $O/audioflinger.txt 2>&1
waitfor 'MEDIA done' 300
kill $REC $HS; wait $REC $HS 2>/dev/null
cp $AL $O/app.log; mkdir -p $O/files; cp $M/*.mp4 $M/*.bin $O/files/ 2>/dev/null; rm -f $O/files/perf-*
world_stop
M=$O/files; AL=$O/app.log
probe() { ffprobe -v error -count_frames -show_entries stream=codec_name,nb_read_frames -of csv=p=0 $1 2>&1 | tr '\n' ' '; }
{ echo "REF avc $REF_AVC vp9 $REF_VP9"
  echo "REMUX $(probe $M/remux.mp4) sha $(ref $M/remux.mp4)"
  echo "ROT $(ffprobe -v error -show_entries stream_side_data=rotation -of csv=p=0 $M/remux.mp4 2>&1)"
  echo "ENC $(probe $M/enc.mp4)"
  # picture 20 of the moving gradient (luma (x + 4 * 20) & 255): its row 120, at most 10 off
  [ -f $M/enc-hw.mp4 ] && echo "ENCHW $(probe $M/enc-hw.mp4) luma $(ffmpeg -v error -i $M/enc-hw.mp4 -vf "select=eq(n\,20)" -frames:v 1 -f rawvideo -pix_fmt yuv420p - | python3 -I -c "
import sys; d = sys.stdin.buffer.read(); print('as written' if all(abs(d[120 * 320 + x] - ((x + 80) & 255)) <= 10 for x in (0, 50, 100, 150, 200, 250, 300)) else 'off')")"
  echo "REC $(probe $M/rec.mp4)"
  for k in sw hevc-sw hw hevc-hw; do [ -f $M/in-$k.mp4 ] && echo "IN $k $(probe $M/in-$k.mp4) colors $(for t in 4 14 24; do ffmpeg -v error -i $M/in-$k.mp4 -vf "select=eq(n\,$t)" -frames:v 1 -f rawvideo -pix_fmt rgb24 - | python3 -I -c "
import sys; d = sys.stdin.buffer.read(); o = (120 * 320 + 160) * 3; print(''.join('1' if v > 128 else '0' for v in d[o:o + 3]), end=' ')"; done)"; done
  for k in $M/noeos-*.bin; do [ -f $k ] && echo "NOEOS $(basename $k .bin) $(ffmpeg -v error -f $([[ $k = *hevc* ]] && echo hevc || echo h264) -i $k -f rawvideo -pix_fmt gray - 2>&1 | python3 -I -c "
import sys, numpy as np; d = np.frombuffer(sys.stdin.buffer.read(), np.uint8); n = len(d) // 76800
print(n, max([int(abs(d[i * 76800:(i + 1) * 76800].astype(int) - np.tile(16 + (np.arange(320) + i * 8) % 220, 240)).mean()) for i in range(n)] or [255]))")"; done; true; } > $O/files.txt
python3 -I - $O > $O/check.txt 2>&1 <<'PY'
import sys, numpy as np
from PIL import Image
O = sys.argv[1]
a = np.fromfile(O + '/out.raw', dtype='<i2').astype(float)
r = 48000; seg = []
for i in range(0, len(a) - r // 10, r // 10):        # 100 ms blocks: dominant frequency of those above silence
    b = a[i:i + r // 10]                              # (ffmpeg's sine is 1/8 of full scale, an RMS near 2900, unchanged at the
    if np.sqrt((b * b).mean()) < 20: continue         # product's default media index 15 of 15, as in part devaudio)
    f = int(round(np.argmax(np.abs(np.fft.rfft(b))) * 10))
    if not seg or seg[-1][0] != f: seg.append([f, 1])
    else: seg[-1][1] += 1
print('OUT ' + ' '.join('%dHz*%d' % (f, n) for f, n in seg if n >= 3))
# the screenshot: where the pattern's colours are (within 40 per channel), each as pixel count and middle
try:
    px = np.asarray(Image.open(O + '/shot.png').convert('RGB')).astype(int); m = {}
    for n, c in (('red', (255, 0, 0)), ('green', (0, 255, 0)), ('blue', (0, 0, 255))):
        y, x = np.nonzero(np.abs(px - c).max(axis=2) < 40); m[n] = (len(x), x.mean() if len(x) else 0, y.mean() if len(y) else 0)
    places = m['red'][1] < m['green'][1] and abs(m['red'][2] - m['green'][2]) < 20 and m['red'][2] < m['blue'][2] and abs(m['red'][1] - m['blue'][1]) < 20
    print('SHOT ' + ' '.join('%s=%d@%d,%d' % (k, v[0], v[1], v[2]) for k, v in m.items()) + ' places ' + ('ok' if places else 'wrong'))
except Exception as e:
    print('SHOT failed %s' % e)
# the bars' pixels: the middle of each bar (median of 9x9), found from the red and the blue bar
for k in ('type', 'sw', 'type10', 'sw10'):
    try:
        px = np.asarray(Image.open(O + '/bars-%s.png' % k).convert('RGB')).astype(int)
        y, x = np.nonzero(np.abs(px - (255, 0, 0)).max(axis=2) < 40); xr, yr = x.mean(), y.mean()
        y, x = np.nonzero(np.abs(px - (0, 0, 255)).max(axis=2) < 40); w = x.mean() - xr
        v = [np.median(px[int(yr) - 4:int(yr) + 5, int(xr + (i - 6) * w) - 4:int(xr + (i - 6) * w) + 5].reshape(-1, 3), axis=0).astype(int) for i in range(6)]
        ok = all(abs(c - g).max() <= 8 for g, c in zip((16, 32, 64, 96, 128, 192), v))   # (the stream's values, its matrix only)
        print('BARS %s %s %s' % (k, ' '.join('%d:%d,%d,%d' % ((g,) + tuple(c)) for g, c in zip((16, 32, 64, 96, 128, 192), v)), 'as encoded' if ok else 'off'))
    except Exception as e:
        print('BARS %s failed %s' % (k, e))
PY
grep -E 'MEDIA (bytes|async|audio|surface|perf|player|avplayer|avsync|encode|rates|toomany|broken|list|createDecoder)' $AL | cut -c1-240 > $O/media.txt
grep -E 'ahl-c2-decoder.*output pool' $L | cut -c1-200 >> $O/media.txt
AVC=$(sed -n 's/.*MEDIA createDecoderByType video\/avc -> \([^ ]*\) .*/\1/p' $AL)
VP9=$(grep -oE 'MEDIA bytes c2[^ ]*vp9.decoder' $AL | head -1 | cut -d' ' -f3)
chk "mediatest is installed and started through PMS and AMS" "grep -q '^Success' $O/install.txt && grep -q '^Status: ok' $O/start-main.txt"
chk "the app's steps end (MEDIA done), no step failed" "grep -q 'MEDIA done' $AL && ! grep -q 'MEDIA [a-z]* FAILED' $AL"
chk "MediaCodec chooses ${AVC:-?} for H.264 by type; it and c2.android.avc.decoder decode 90 frames bit-exact into ByteBuffers" "[ -n '$AVC' ] && grep -q 'MEDIA bytes $AVC frames 90 ordered true sha256 $REF_AVC' $AL && grep -q 'MEDIA bytes c2.android.avc.decoder frames 90 ordered true sha256 $REF_AVC' $AL"
chk "VP9 by type (${VP9:-?}) and c2.android.vp9.decoder: 90 frames bit-exact" "[ -n '$VP9' ] && grep -q 'MEDIA bytes $VP9 frames 90 ordered true sha256 $REF_VP9' $AL && grep -q 'MEDIA bytes c2.android.vp9.decoder frames 90 ordered true sha256 $REF_VP9' $AL"
chk "callback mode: $AVC decodes 90 frames bit-exact" "grep -q 'MEDIA async $AVC frames 90 eos true sha256 $REF_AVC' $AL"
chk "AOSP's AAC decoder decodes the 520 Hz track" "grep -q 'MEDIA audio c2.android.aac.decoder rate 48000 channels 1 samples 1[45][0-9][0-9][0-9][0-9] zero-crossings/s 10[0-9][0-9]' $AL"
chk "MediaMuxer remuxes the file (frames bit-exact, AAC, rotation -90)" "grep -q 'REMUX h264,90,* aac,[0-9]*,* *sha $REF_AVC' $O/files.txt && grep -q '^ROT -90' $O/files.txt"
chk "AOSP's software encoders and MediaMuxer: H.264 (30 frames) and AAC from buffers" "grep -q 'MEDIA encode with c2.android.avc.encoder and c2.android.aac.encoder' $AL && grep -q 'ENC .*h264,30' $O/files.txt && grep -q 'ENC .*aac,[0-9]' $O/files.txt"
chk "... H.264 and HEVC from an input surface, the colours of the pictures" "grep -q 'IN sw h264,\(29\|30\),* *colors 100 010 001' $O/files.txt && grep -q 'IN hevc-sw hevc,\(29\|30\),* *colors 100 010 001' $O/files.txt"
ENCHW=$(sed -n 's/.*MEDIA encode with \(c2\.ahl\.[^ ]*\) and .*/\1/p' $AL)
if [ -n "$ENCHW" ]; then   # the machine encodes H.264 on the GPU (VA-API): AHL's encoders, by type before AOSP's
  chk "$ENCHW (by type) and MediaMuxer: H.264 (30 frames) from buffers, the moving gradient's luma" "grep -qE 'ENCHW .*h264,30,* .*luma as written' $O/files.txt"
  # (the driver's VBR is far over the rate for noise at first, with ffmpeg alone too: only the changes' direction)
  chk "... the bit rate follows changes while encoding (400, 1600, 400 kbit/s: CBR within 30 %; VBR up, and at least 1.5 times down: its start is higher, by the quality AOSP holds a handheld to, MediaCodec::shapeMediaFormat); the only later sync frame is the one asked for" "awk '/MEDIA rates/ { n++; for (i = 1; i <= NF; i++) if (\$i == \"kbit/s\") { a = \$(i + 1); b = \$(i + 2); c = \$(i + 3) } if (b <= a || b < 1.5 * c || (/ cbr / && (a < 280 || a > 520 || b < 1120 || b > 2080 || c < 280 || c > 520)) || !/pictures 270 .* sync 0 135 asked 135/) bad = 1 } END { exit bad || n < 2 }' $AL"
  chk "... a ninth encoder is refused with ERROR_INSUFFICIENT_RESOURCE; released ones are free at once" "grep -q 'MEDIA toomany c2.ahl.avc.encoder first 8 again 8 error insufficient' $AL"
  chk "... c2.ahl.avc.encoder and c2.ahl.hevc.encoder from an input surface, the colours of the pictures" "grep -q 'IN hw h264,\(29\|30\),* *colors 100 010 001' $O/files.txt && grep -q 'IN hevc-hw hevc,\(29\|30\),* *colors 100 010 001' $O/files.txt"
fi
chk "... without an end-of-stream flag every picture comes out" "grep -q '^NOEOS' $O/files.txt && ! grep '^NOEOS' $O/files.txt | grep -qvE ' 5 [0-9]$' && ! grep -E 'MEDIA noeos' $AL | grep -qvE 'packets 5'"
chk "48 damaged files: opened or refused, no crash" "grep -q 'MEDIA broken files 48 opened' $AL"
chk "on the SurfaceView: $AVC, c2.android.avc.decoder and the VP9 decoders render all 90 frames into its Surface" "grep -q 'MEDIA surface created' $AL && grep -q 'MEDIA surface $AVC frames 90 rendered [6-9][0-9]' $AL && grep -q 'MEDIA surface c2.android.avc.decoder frames 90 rendered [6-9][0-9]' $AL && grep -q 'MEDIA surface c2.android.vp9.decoder frames 90 rendered [6-9][0-9]' $AL && grep -q 'MEDIA surface $VP9 frames 90 rendered [6-9][0-9]' $AL"
[[ $AVC = c2.ahl.* ]] && chk "... the hardware decoder's output pool is the Surface's (no CPU copy: the helper writes into the consumer's buffer)" "grep -qE 'ahl-c2-decoder.*output pool [0-9]+: allocator [0-9]+ \((bufferqueue|igba)\)' $L"
chk "the screenshot shows the quadrants red, green, blue in their places" "grep -qE 'SHOT red=[0-9]{4,}@.* green=[0-9]{4,}@.* blue=[0-9]{4,}@.* places ok' $O/check.txt"
chk "BT.601 video's greys on the screen as encoded (within 8), composed by the desktop ($AVC) and by SurfaceFlinger (c2.android.avc.decoder, YV12): SMPTE 170M as sRGB (debug.sf.treat_170m_as_sRGB)" "grep -q '^BARS type .* as encoded' $O/check.txt && grep -q '^BARS sw .* as encoded' $O/check.txt"
chk "... of 10-bit video (VP9 profile 2, P010) too, from both decoders; SurfaceFlinger goes on" "grep -q '^BARS type10 .* as encoded' $O/check.txt && grep -q '^BARS sw10 .* as encoded' $O/check.txt && ! grep -aq 'Failed to create a valid texture' $L"
chk "MediaPlayer plays the file on the SurfaceView to its end" "grep -q 'MEDIA player completed true' $AL"
chk "MediaPlayer plays an http source to its end: mediaserver reads through the app's IMediaHTTPService and IMediaHTTPConnection over the RPC binder (frameworks/native rpc-hooks)" "grep -q 'MEDIA http prepared duration 3[0-9][0-9][0-9] video 640x480' $AL && grep -q 'MEDIA http completed true' $AL && grep -q 'GET /quad.mp4' $O/http.log"
chk "MediaRecorder records the app's Surface (H.264 in MP4); its maximal duration comes back to the app (IMediaRecorderClient over the RPC binder, frameworks/native rpc-hooks)" "grep -q 'MEDIA recorder max duration reached true' $AL && grep -qE 'REC h264,[1-9][0-9]' $O/files.txt"
chk "the MediaCodec + AudioTrack player shows the video by the audio clock" "grep -q 'MEDIA avplayer shown [5-9][0-9] ' $AL"
# AudioFlinger runs at the sound server's rate (no resampling), so an app's audio clock moves by whole mixer cycles: a blocked write returns after two cycles, as on a device
GRATE=$(awk '$NF == "out" && $1 == "R" { print $(NF - 1) }' $O/pw-top.txt | tail -1)
ARATE=$(awk '$NF ~ /^android\.app\./ && $1 == "R" { print $(NF - 2) }' $O/pw-top.txt | tail -1)
ORATE=$(sed -n 's/.*MEDIA avsync track buffer .* output [0-9]* frames per buffer at \([0-9]*\) Hz.*/\1/p' $AL | head -1)
chk "AudioFlinger's output runs at the sound server's rate (output ${ORATE:-?} Hz, the app's node ${ARATE:-?} Hz, the graph ${GRATE:-?} Hz)" "[ -n '$GRATE' ] && [ '$ORATE' = '$GRATE' ] && [ '$ARATE' = '$GRATE' ]"
STEP=$(grep -o 'MEDIA avsync clock steps (ms/frames).*' $AL | head -1 | cut -d')' -f2 | tr ' ' '\n' | sed -n 's,^[0-9]*/,,p' | sort | uniq -c | sort -rn | awk 'NR == 1 { print $2 }')
CYCLE=$(sed -n 's/.*MEDIA avsync track buffer .* output \([0-9]*\) frames per buffer at .*/\1/p' $AL | head -1)
TRATE=$(sed -n 's/.*MEDIA avplayer .* -> AudioTrack \([0-9]*\) Hz.*/\1/p' $AL | head -1)
chk "... an app's audio clock at that rate moves by whole mixer cycles (${STEP:-?} frames, cycle ${CYCLE:-?} frames)" "[ '$TRATE' = '$ORATE' ] && [ -n '$STEP' ] && [ -n '$CYCLE' ] && [ \$(( $STEP % $CYCLE )) = 0 ]"
Z=$(sed -n 's/.* zone \([^ ]*\) TZ=.*/\1/p' $O/clocks.txt)
chk "the system's time zone is the desktop's (${Z:-?}), the world's clocks are the machine's (no time namespace)" "[ -n '$Z' ] && grep -q 'MEDIA avsync clocks .* zone $Z ' $AL && [ \$(wc -l < $O/clocks.txt) = 1 ]"
chk "both are heard in the private PipeWire's sink: 520 Hz, then 780 Hz" "grep -q 'OUT .*520Hz.*780Hz' $O/check.txt"
grep -oE 'MEDIA perf c2.*' $AL | awk '{ for (i = 1; i <= NF; i++) if ($i == "frames") f = $(i + 1); else if ($i == "wall") w = $(i + 1)
  printf "time   1080p60 %s on the Surface at full speed: %.2f ms per frame (%s)\n", $3, w / (f ? f : 1), $0 }' >> $O/times.txt
cat $O/media.txt $O/files.txt $O/check.txt >> $O/summary.txt
world_end

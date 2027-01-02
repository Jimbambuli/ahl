#!/bin/bash
# Smoke test "media2": media on the device-ART path with AOSP's media stack unchanged, started as devaudio does, on a private PipeWire (null sink "out").
# apprun plays a small H.264/AAC file through the NDK media API: frames bit-exact against ffmpeg, hardware decoders (c2.ahl.TYPE.decoder on VA-API) where the driver has them, AAC PCM against ffmpeg, replay after a world restart.
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); ok=0; : > $O/summary.txt; B=$T/broker
PKG=io.github.jimbambuli.ahl.apprun
rm -f $O/done
H=$(mktemp -d /tmp/ahl-media2.XXXXXX); mkdir -p $H.outside/log; : >> $H.outside/cmd.lock   # short: its sockets' paths have at most 108 bytes
mkdir -p $O/xdg $O/home $O/cfg/wireplumber/wireplumber.conf.d; chmod 700 $O/xdg
export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg XDG_CONFIG_HOME=$O/cfg PIPEWIRE_RUNTIME_DIR=$O/xdg PULSE_RUNTIME_PATH=$O/xdg/pulse
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/session_bus
unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN PIPEWIRE_REMOTE
. $B/pwprivate.sh; pw_private $O pulse; PW1=$PW_D PW2=$PW_W PW3=$PW_U
pw_null_sink out rate=48000 channels=2
F="ffmpeg -hide_banner -loglevel error -y"
$F -f lavfi -i "testsrc=s=320x240:r=30:d=3" -f lavfi -i "sine=f=440:r=44100:d=3" -c:v libx264 -profile:v high -bf 2 -pix_fmt yuv420p \
  -c:a aac -ac 2 -b:a 128k -shortest $O/a.mp4
REF=$(ffmpeg -hide_banner -loglevel error -i $O/a.mp4 -map 0:v:0 -fps_mode passthrough -f rawvideo -pix_fmt yuv420p - | sha256sum | cut -c1-64)
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind /dev/fuse /dev/fuse --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --bind $H.outside $H.outside --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H
  --setenv AHL_PIPEWIRE $O/xdg/pipewire-0 --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk)   # as part sysserv, with the PipeWire
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
world() {   # world N: the world on the data of $H (N: its logs' suffix, "" the first), returns when the broker serves
  setsid nice -n 19 "${SB[@]}" bash -c '/app/ahl/own/bin/ahl world & w=$!
    for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
    env -i /system/bin/logcat -b all > '$O'/logcat'$1'.txt 2>&1 &
    for i in $(seq '$(( ${AHL_PART_LIMIT:-180} * 10 ))'); do [ -e '$O'/done ] && break; kill -0 $w || break; sleep 0.1; done
    kill $w; wait $w' > $O/broker$1.log 2>&1 & BW=$!
  . $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker$1.log $BW
}
world_end() {   # the world ends (as ahl's): up to 10 s, under load a killed process takes a while to end (A1-1)
  touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
  kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done; rm -f $O/done
}
world
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
sh() { timeout 120 $T/own/bin/ahl sandbox am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS (Shell: cmd)
sh package install -S $(stat -c %s $B/apprun.apk) < $B/apprun.apk > $O/install.txt 2>&1
sh activity start-activity -W -n $PKG/.Run > $O/start.txt 2>&1
U=$(sed -n "s/.*system zygote: $PKG uid \([0-9]*\) seq .*/\1/p" $O/broker.log | head -1)
for i in $(seq 300); do grep -q "app audio: uid $U on bus" $O/broker.log && break; sleep 0.1; done
AF=$AHL_APPS/$PKG/ce/files; mkdir -p $AF   # the app's files directory (its /data/user/0/PKG/files)
parecord -d out.monitor --file-format=wav $O/out.wav & REC=$!
( for i in $(seq 300); do pw-cli ls Node > $O/nodes.txt 2>&1; ! grep -q "android.app.$U" $O/nodes.txt || break; sleep 0.1; done; pw-link -l > $O/links.txt 2>&1 ) & DUMP=$!
apprun() {   # apprun NAME BOUND PROG ARGS...: the test program libPROG.so as a process of the app (tests/apps/apprun: a child of
  # runs in a child of the app's main process, as an app runs a shipped executable; output and "rc N" in $O/NAME.txt (rc 124: not done in BOUND s)
  local n=$1 b=$2 p=$3 i; shift 3; rm -f $AF/$n.rc
  sh activity start-activity -W --activity-single-top -n $PKG/.Run --es prog $p --es name $n --esa args "$(IFS=,; echo "$*")" >> $O/run.txt 2>&1
  for i in $(seq $((b * 10))); do [ -e $AF/$n.rc ] && break; sleep 0.1; done
  { cat $AF/$n.txt 2>/dev/null; cat $AF/$n.rc 2>/dev/null || echo "rc 124"; } > $O/$n.txt
}
play() {   # play FILE NAME [VIDEO_CODEC|- [p010]]: libahl_mediaplay.so in a process of the app, its files to $O/NAME, its output to $O/NAME.txt
  mkdir -p $AF/$2; cp $1 $AF/$2.mp4
  apprun $2 90 ahl_mediaplay $2.mp4 $2 $3 $4
  rm -rf $O/$2; mv $AF/$2 $O/$2; rm -f $AF/$2.mp4
}
play $O/a.mp4 play; cp $O/play.txt $O/mediaplay.txt
play $O/a.mp4 again   # a second time in the same world
# 12 extractors at once: mediaextractor's session adds connections whose threads must end joined (a detached end is not in its seccomp policy for x86_64)
cp $O/a.mp4 $AF/load.mp4; apprun extractload 60 ahl_extractload load.mp4 12; rm -f $AF/load.mp4; sleep 2
grep -a 'hals: mediaextractor exited' $O/broker.log > $O/extractor-exits.txt
for t in /proc/[0-9]*/task/*/comm; do [ "$(cat $t 2>/dev/null)" = RpcReaper ] && tr '\0' ' ' < ${t%/task/*}/cmdline 2>/dev/null && echo; done | grep '^media.extractor' > $O/extractor-reaper.txt   # evidence: an RPC thread of it ended, joined
wait $DUMP; sleep 1; kill $REC; wait $REC 2>/dev/null
# hardware decoders (AHL's Codec2 HAL on VA-API): per type the driver decodes, a 1080p stream by c2.ahl.TYPE.decoder and by AOSP's software decoder, both bit-exact against ffmpeg
VA=$(sed -n 's/.*VA-API helper: mask 0x\([0-9a-f]*\).*/\1/p' $O/logcat.txt | tail -1)
HW=0; [ -n "$VA" ] && [ $(( 0x$VA & 1 )) = 1 ] && HW=1
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
hwtype() {   # hwtype BIT TYPE MIME FILE SOFTWARE_DECODER FFMPEG_ENCODER_ARGS...
  local bit=$1 t=$2 mime=$3 f=$O/$4 sw=$5; shift 5
  if [ -z "$VA" ] || [ $(( 0x$VA >> bit & 1 )) = 0 ]; then echo "1080p $t: not decoded by the machine's VA-API driver" >> $O/hwtypes.txt; return; fi
  $F -f lavfi -i "testsrc2=s=1920x1080:r=30:d=2" "$@" -pix_fmt yuv420p $f
  local ref=$(ffmpeg -hide_banner -loglevel error -i $f -map 0:v:0 -fps_mode passthrough -f rawvideo -pix_fmt yuv420p - | sha256sum | cut -c1-64)
  play $f hw-$t; play $f sw-$t $sw
  local ghw=$(sha256sum < $O/hw-$t/video.i420 2>/dev/null | cut -c1-64) gsw=$(sha256sum < $O/sw-$t/video.i420 2>/dev/null | cut -c1-64)
  rm -f $O/hw-$t/video.i420 $O/sw-$t/video.i420   # 187 MB each
  chk "1080p $t: MediaCodec chooses c2.ahl.$t.decoder (VA-API) by type, all 60 frames bit-exact against ffmpeg" "grep -q 'mediaplay: c2.ahl.$t.decoder $mime: 60 frames in' $O/hw-$t.txt && [ -n '$ref' ] && [ '$ghw' = '$ref' ]"
  chk "1080p $t: $sw (software) decodes all 60 frames, bit-exact against ffmpeg" "grep -q 'mediaplay: $sw $mime: 60 frames in' $O/sw-$t.txt && [ '$gsw' = '$ref' ]"
  for c in hw-$t sw-$t; do sed -n 's/.*mediaplay: \(c2[^ ]*\) video\/[^:]*: \([0-9]*\) frames in \([0-9]*\) ms.*/1080p \1: \2 frames in \3 ms/p' $O/$c.txt \
    | awk '{ printf "%s, %.2f ms per frame\n", $0, $6 / ($3 ? $3 : 1) }' >> $O/hwtypes.txt; done
}
hwtype 0 avc video/avc b-avc.mp4 c2.android.avc.decoder -c:v libx264 -profile:v high -bf 3
hwtype 1 hevc video/hevc b-hevc.mp4 c2.android.hevc.decoder -c:v libx265 -preset ultrafast -x265-params bframes=3:log-level=error -tag:v hvc1
hwtype 2 vp9 video/x-vnd.on2.vp9 b-vp9.webm c2.android.vp9.decoder -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 4M
hwtype 3 av1 video/av01 b-av1.mp4 c2.android.av1.decoder -c:v libsvtav1 -preset 10
# a stream that reorders 15 pictures: the framework gives a decoder only as many inputs without a picture as the output delay it says, and 4
hwreorder() {   # hwreorder BIT TYPE MIME FFMPEG_ENCODER_ARGS...
  local t=$2 mime=$3 f=$O/reorder; [ -n "$VA" ] && [ $(( 0x$VA >> $1 & 1 )) = 1 ] || return; shift 3
  $F -f lavfi -i "testsrc2=s=640x360:r=30:d=2" "$@" -pix_fmt yuv420p $f-2.$t && python3 -I $B/reorder.py $f-2.$t $f-15.$t 15 &&
    $F -r 30 -i $f-15.$t -c copy -bsf:v "setts=ts=N/30/TB" $f-$t.mp4
  local ref=$(ffmpeg -hide_banner -loglevel error -i $f-$t.mp4 -map 0:v:0 -fps_mode passthrough -f rawvideo -pix_fmt yuv420p - | sha256sum | cut -c1-64)
  play $f-$t.mp4 reorder-$t
  chk "$t with 15 pictures reordered ($(ffprobe -v error -show_entries stream=has_b_frames -of csv=p=0 $f-$t.mp4)): the hardware decoder gives all 60 frames, bit-exact against ffmpeg" \
    "grep -q 'mediaplay: c2.ahl.${t/h264/avc}.decoder $mime: 60 frames in' $O/reorder-$t.txt && [ '$(sha256sum < $O/reorder-$t/video.i420 2>/dev/null | cut -c1-64)' = '$ref' ]"
  rm -f $O/reorder-$t/video.i420
}
hwreorder 0 h264 video/avc -c:v libx264
hwreorder 1 hevc video/hevc -c:v libx265 -preset ultrafast -x265-params bframes=3:b-adapt=0:log-level=error
# 10 bit (Main10, VP9 profile 2, AV1): P010 is bit-exact against ffmpeg; YUV420Flexible gives 8 bit rounded by the video processor (at most 1 off)
hwtype10() {   # hwtype10 BIT TYPE MIME FILE SOFTWARE_DECODER|- FFMPEG_ENCODER_ARGS...
  local bit=$(( $1 + 4 )) t=$2 mime=$3 f=$O/$4 sw=$5; shift 5
  if [ -z "$VA" ] || [ $(( 0x$VA >> bit & 1 )) = 0 ]; then echo "1080p $t: not decoded by the machine's VA-API driver" >> $O/hwtypes.txt; return; fi
  $F -f lavfi -i "testsrc2=s=1920x1080:r=30:d=2" "$@" -pix_fmt yuv420p10le $f
  local ref=$(ffmpeg -hide_banner -loglevel error -i $f -map 0:v:0 -fps_mode passthrough -f rawvideo -pix_fmt yuv420p10le - | sha256sum | cut -c1-64)
  play $f hw-$t - p010; play $f hw8-$t
  local ghw=$(sha256sum < $O/hw-$t/video.i420 2>/dev/null | cut -c1-64) gsw=
  if [ $sw != - ]; then play $f sw-$t $sw p010; gsw=$(sha256sum < $O/sw-$t/video.i420 2>/dev/null | cut -c1-64); fi
  rm -f $O/hw-$t/video.i420 $O/hw8-$t/video.i420 $O/sw-$t/video.i420
  chk "1080p $t: c2.ahl.${t%10}.decoder (VA-API) by type gives all 60 frames as P010, bit-exact against ffmpeg" "grep -q 'mediaplay: c2.ahl.${t%10}.decoder $mime: 60 frames in' $O/hw-$t.txt && grep -q 'color-format: int32(54)' $O/hw-$t.txt && [ -n '$ref' ] && [ '$ghw' = '$ref' ]"
  chk "1080p $t: c2.ahl.${t%10}.decoder without a color format gives all 60 frames with 8 bit" "grep -q 'mediaplay: c2.ahl.${t%10}.decoder $mime: 60 frames in' $O/hw8-$t.txt"
  [ $sw != - ] && chk "1080p $t: $sw (software) gives all 60 frames as P010, bit-exact against ffmpeg" "grep -q 'mediaplay: $sw $mime: 60 frames in' $O/sw-$t.txt && [ '$gsw' = '$ref' ]"
  for c in hw-$t sw-$t; do [ -f $O/$c.txt ] && sed -n 's/.*mediaplay: \(c2[^ ]*\) video\/[^:]*: \([0-9]*\) frames in \([0-9]*\) ms.*/1080p 10 bit \1: \2 frames in \3 ms/p' $O/$c.txt \
    | awk '{ printf "%s, %.2f ms per frame\n", $0, $8 / ($5 ? $5 : 1) }' >> $O/hwtypes.txt; done
}
hwtype10 1 hevc10 video/hevc b-hevc10.mp4 - -c:v libx265 -preset ultrafast -x265-params bframes=3:log-level=error -tag:v hvc1
hwtype10 2 vp910 video/x-vnd.on2.vp9 b-vp910.webm c2.android.vp9.decoder -c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 4M
hwtype10 3 av110 video/av01 b-av110.mp4 c2.android.av1.decoder -c:v libsvtav1 -preset 10
python3 -I - $O/out.wav > $O/freq.txt <<'PY'
import sys, wave, struct, math, cmath
w = wave.open(sys.argv[1]); r = w.getframerate(); ch = w.getnchannels(); d = w.readframes(w.getnframes())
s = struct.unpack('<%dh' % (len(d) // 2), d)[0::ch]
sec = [s[i:i + r] for i in range(0, len(s) - r + 1, r)]
print('wav', r, 'Hz', ch, 'ch', len(s), 'frames')
for k, c in enumerate(sec):   # RMS and the strongest of 200..2000 Hz (DFT in 20 Hz steps over the second)
    rms = math.sqrt(sum(x * x for x in c) / len(c))
    best = max(range(200, 2001, 20), key=lambda f: abs(sum(c[j] * cmath.exp(-2j * math.pi * f * j / r) for j in range(0, r, 8))))
    print('second', k, 'rms', int(rms), 'peak frequency', best if rms > 20 else '-')
PY
# PCM against ffmpeg's with the same library (libfdk_aac): compared up to the last AAC frame, whose end each decoder makes its own way
ffmpeg -hide_banner -loglevel error -c:a libfdk_aac -i $O/a.mp4 -map 0:a:0 -f s16le $O/ref.s16
python3 -I - $O/play/audio.s16 $O/ref.s16 > $O/pcm.txt <<'PY'
import sys, hashlib
try:
    got = open(sys.argv[1], 'rb').read()
except OSError:
    print('pcm none'); sys.exit()
ref = open(sys.argv[2], 'rb').read(); n = max(len(ref) - 1024 * 4, 0)   # 2 channels of 16 bit
same = next((i for i in range(0, n, 4) if got[i:i + 4] != ref[i:i + 4]), n) // 4
h = lambda b: hashlib.sha256(b).hexdigest()[:16]
print('pcm %s: the first %d of %d frames equal (SHA-256 %s / %s); decoder %d frames, ffmpeg %d'
      % ('same' if same == n // 4 and n > 0 else 'differs', same, n // 4, h(got[:n]), h(ref[:n]), len(got) // 4, len(ref) // 4))
PY
sed -n 's/.*system services: step \([a-z_]*\) \(ok\|FAILED\) \([0-9]*\) ms.*/\1 \2 \3/p' $O/broker.log > $O/steps.txt
GOT=$(sha256sum < $O/play/video.i420 2>/dev/null | cut -c1-64)
chk "mediaextractor, mediaserver and media.swcodec start as native services of the list" "grep -q 'hals: started mediaextractor (/system/bin/mediaextractor) as uid 1040' $O/broker.log && grep -q 'hals: started media (/system/bin/mediaserver) as uid 1013' $O/broker.log && grep -q 'hals: started media.swcodec (/apex/com.android.media.swcodec/bin/mediaswcodec) as uid 1046' $O/broker.log"
chk "media.swcodec registers AOSP's software codecs as the AIDL Codec2 store" "grep -q 'Software Codec2 service created and registered' $O/logcat.txt"
chk "no step failed" "[ -s $O/steps.txt ] && ! grep -q ' FAILED ' $O/steps.txt"
chk "SchedulingPolicyService (scheduling_policy) is there for mediaserver's ResourceManagerService (requestCpusetBoost)" "grep -qx 'schedulingpolicy ok [0-9]*' $O/steps.txt && ! grep -q 'broker: no service scheduling_policy' $O/broker.log"
chk "the app is installed and started through PMS and AMS" "grep -q '^Success' $O/install.txt && grep -q 'system zygote: $PKG uid $U seq [0-9]* forked' $O/broker.log"
chk "mediaextractor serves 12 extractors at once that read all samples, and lives on (no SIGSYS of its seccomp policy when an RPC thread ends)" \
  "grep -q 'extractload: 12 of 12 extractors read samples' $O/extractload.txt && [ ! -s $O/extractor-exits.txt ] && ! grep -a -q -e 'Fatal signal 31' -e 'blocked syscall' $O/logcat.txt"
chk "the app's MediaExtractor finds both tracks (in mediaextractor)" "grep -q 'track 0 .*video/avc' $O/mediaplay.txt && grep -q 'track 1 .*audio/mp4a-latm' $O/mediaplay.txt"
chk "... in their domains: media.swcodec in mediaswcodec (the label its APEX's image gives it), AHL's Codec2 HAL in mediacodec (vendor_file_contexts)" "grep -q 'hals: started media.swcodec .* in u:r:mediaswcodec:s0' $O/broker.log && { [ -z '$VA' ] || grep -q 'hals: started vendor.media.c2-ahl .* in u:r:mediacodec:s0' $O/broker.log; }"
chk "the Codec2 HAL of AHL is started through its VA-API helper and reports what it decodes" "[ -n '$VA' ] && grep -q 'hals: started vendor.media.c2-ahl (/vendor/bin/hw/ahl_codec2_hal)' $O/broker.log"
DEC=c2.android.avc.decoder; [ $HW = 1 ] && DEC=c2.ahl.avc.decoder
chk "MediaCodec chooses $DEC for H.264 by type and decodes all 90 frames in the app's process" "grep -q 'mediaplay: $DEC video/avc: 90 frames in' $O/mediaplay.txt"
chk "the frames are bit-exact (SHA-256 of the I420 frames as ffmpeg decodes them)" "[ -n '$REF' ] && [ '$GOT' = '$REF' ]"
cat $O/hwtypes.txt >> $O/summary.txt 2>/dev/null
chk "AOSP's software AAC decoder decodes the whole track in the app's process" "grep -q 'mediaplay: c2.android.aac.decoder audio/mp4a-latm: [0-9]* audio frames in [0-9]* ms (first after [0-9]* ms)$' $O/mediaplay.txt"
chk "the PCM is the same as ffmpeg's with libfdk_aac (up to the last AAC frame)" "grep -q '^pcm same' $O/pcm.txt"
chk "the app plays it through AAudio without underruns" "grep -q 'mediaplay: [0-9]* frames played, 0 underruns' $O/mediaplay.txt"
chk "the app's stream is on its own PipeWire node" "grep -q 'android.app.$U' $O/nodes.txt"
chk "the sink's recording has 440 Hz above silence in at least two seconds" "[ \$(grep -c 'peak frequency 440$' $O/freq.txt) -ge 2 ]"
cat $O/pcm.txt >> $O/summary.txt; grep -h 'frames played' $O/mediaplay.txt >> $O/summary.txt; grep '^second' $O/freq.txt >> $O/summary.txt
echo "reference $REF decoded ${GOT:-none}" >> $O/summary.txt
grep 'mediaplay: c2' $O/mediaplay.txt >> $O/summary.txt
world_end
chk "every process ended with the broker" "! pgrep -s $BW > /dev/null"
world 2
sh activity start-activity -W -n $PKG/.Run > $O/start2.txt 2>&1
for i in $(seq 300); do [ -S $H/run/sock/$U.sock ] && grep -q "app audio: uid $U on bus" $O/broker2.log && break; sleep 0.1; done
codecs() { pgrep -s $BW -x ahl_vaapi_codec | wc -l; }
for i in $(seq 300); do grep -q 'VA-API helper: mask' $O/logcat2.txt && break; sleep 0.1; done
for i in $(seq 300); do [ $(codecs) = 0 ] && break; sleep 0.1; done
VC="idle $(codecs) helper $(pgrep -s $BW -x ahl_vaapi | wc -l)"
play $O/a.mp4 restart
VC="$VC played $(codecs)"
VK=none
if [ $HW = 1 ]; then   # a crash of the codec process, then of the helper
  pkill -KILL -s $BW -x ahl_vaapi_codec; sleep 1; play $O/a.mp4 killed; VK="codec $(grep -c 'hals: vendor.media.c2-ahl exited' $O/broker2.log)"
  cp $O/broker2.log $O/broker2-played.log
  play $O/a.mp4 mid & MP=$!; for i in $(seq 200); do [ $(codecs) != 0 ] && break; sleep 0.05; done; pkill -KILL -s $BW -x ahl_vaapi; wait $MP
  for i in $(seq 200); do [ $(grep -c 'hals: started vendor.media.c2-ahl ' $O/broker2.log) -ge 2 ] && break; sleep 0.1; done; sleep 2; play $O/a.mp4 helperend
fi
echo "VA-API helper's codec processes: $VC" >> $O/summary.txt
world_end
sha() { sha256sum < $O/$1/video.i420 2>/dev/null | cut -c1-64; }
chk "a second play in the same world: $DEC again, all 90 frames bit-exact" "grep -q 'mediaplay: $DEC video/avc: 90 frames in' $O/again.txt && [ \"\$(sha again)\" = '$REF' ]"
chk "after a restart of the world on its data: $DEC again, all 90 frames bit-exact, the Codec2 HAL up" \
  "grep -q 'mediaplay: $DEC video/avc: 90 frames in' $O/restart.txt && [ \"\$(sha restart)\" = '$REF' ] && { [ $HW = 0 ] || ! grep -q 'hals: vendor.media.c2-ahl exited' $O/broker2-played.log; }"
chk "the VA-API helper's codec process has ended when no codec is in use, the helper stays; the next hardware decoder starts one" \
  "[ -z '$VA' ] || [ '$VC' = 'idle 0 helper 1 played $HW' ]"
[ $HW = 0 ] || chk "the codec process killed: the next play has $DEC again, bit-exact, by the same HAL ($VK)" \
  "grep -q 'mediaplay: $DEC video/avc: 90 frames in' $O/killed.txt && [ \"\$(sha killed)\" = '$REF' ] && [ '$VK' = 'codec 0' ]"
[ $HW = 0 ] || chk "the VA-API helper killed: the HAL ends with it, both start again, the next play has $DEC, bit-exact" \
  "grep -q 'hals: vendor.media.c2-ahl exited' $O/broker2.log && grep -q 'mediaplay: $DEC video/avc: 90 frames in' $O/helperend.txt && [ \"\$(sha helperend)\" = '$REF' ]"
grep -h 'mediaplay: c2' $O/again.txt $O/restart.txt | sed 's/^/again or after the restart: /' >> $O/summary.txt
kill $PW3 $PW2 $PW1 2>/dev/null; wait $PW3 $PW2 $PW1 2>/dev/null
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H $H.outside
cat $O/summary.txt $O/mediaplay.txt $O/freq.txt; exit $ok

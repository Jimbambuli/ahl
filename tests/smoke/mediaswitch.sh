#!/bin/bash
# Smoke test "mediaswitch": the hardware decoders (c2.ahl.*) while their stream changes: picture size (up to the largest of the codec
# list), colour description, bit depth and HDR10 metadata, without and with a flush, into buffers and on a Surface. Every picture's
# samples are those of ffmpeg's software decoders. A world of its own as part media; the mediatest app's step "switch" (Switch.java).
. $(dirname $0)/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.mediatest
C=$O/clips; rm -rf $C; mkdir -p $C
F="ffmpeg -nostdin -hide_banner -loglevel error -y"
MD265="G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,50)"
MDAV1="G(0.265,0.69)B(0.15,0.06)R(0.68,0.32)WP(0.3127,0.329)L(1000,0.005)"
# enc OUT CODEC BITS GRAPH [CLL,FALL]: a clip of the lavfi graph in the colours M (matrix) PR TR R; CLL,FALL: with HDR10 metadata
enc() {
  local out=$1 codec=$2 bits=$3 src=$4 hdr=$5 pix=yuv420p r=${R:-tv} a v
  [ $bits = 10 ] && pix=yuv420p10le
  case $codec in
    avc) a=(-c:v libx264 -preset veryfast -bf 2);;
    hevc) a=(-c:v libx265 -preset superfast -tag:v hvc1 -x265-params "log-level=error:bframes=2:ctu=32${hdr:+:hdr10=1:max-cll=$hdr:master-display=$MD265}");;
    vp9) a=(-c:v libvpx-vp9 -deadline realtime -cpu-used 8 -b:v 2M);;
    av1) a=(-c:v libsvtav1 -preset 12 -svtav1-params "lp=2${hdr:+:content-light=$hdr:mastering-display=$MDAV1}");;
  esac
  v="scale=out_color_matrix=${M:-bt709}:out_range=$r,format=$pix"
  v="$v,setparams=range=$r:color_primaries=${PR:-bt709}:color_trc=${TR:-bt709}:colorspace=${MX:-${M:-bt709}}"
  SVT_LOG=1 $F -f lavfi -i "$src" -vf "$v" "${a[@]}" $C/$out
}
# bars W:H: greys, red and blue, 12 pictures
bars() {
  local g="color=0x101010:s=640x480:r=30:d=0.4" x=80 c
  for c in 202020 404040 606060 808080 c0c0c0 ff0000 0000ff; do g="$g,drawbox=x=$x:y=0:w=80:h=480:color=0x$c:t=fill"; x=$((x + 80)); done
  echo "$g,scale=$1:flags=neighbor"
}
for c in avc hevc vp9 av1; do
  case $c in avc) t=video/avc;; hevc) t=video/hevc;; vp9) t=video/x-vnd.on2.vp9;; av1) t=video/av01;; esac
  e=mp4; [ $c = vp9 ] && e=webm; S=
  l=4096x4096; [ $c = avc ] && l=4096x2304   # the largest: H.264's by its level, 5.2
  for s in 640x360 1280x720 322x182 360x640 64x64 1920x1080 4096x2160 $l; do
    d=0.4; [ ${s%x*} = 4096 ] && d=0.1
    enc $c-$s.$e $c 8 "testsrc2=s=$s:r=30:d=$d"; S="$S $c-$s.$e"
  done
  S="$S $c-640x360.$e"
  M=smpte170m PR=smpte170m TR=smpte170m enc $c-525.$e $c 8 "$(bars 640:480)"
  M=bt470bg PR=bt470bg TR=smpte170m R=pc enc $c-625.$e $c 8 "$(bars 640:480)"
  enc $c-709.$e $c 8 "$(bars 1280:960)"
  K="$c-525.$e $c-709.$e $c-625.$e $c-525.$e"; X=
  if [ $c != avc ]; then
    M=bt2020 MX=bt2020nc PR=bt2020 TR=smpte2084 enc $c-pq.$e $c 10 "$(bars 1280:960)" 1000,400
    M=bt2020 MX=bt2020nc PR=bt2020 TR=smpte2084 enc $c-pq2.$e $c 10 "$(bars 640:480)" 600,200
    M=bt2020 MX=bt2020nc PR=bt2020 TR=arib-std-b67 enc $c-hlg.$e $c 10 "$(bars 640:480)"
    X="$c-pq.$e $c-hlg.$e $c-pq2.$e"
  fi
  { echo "$c-size $t buffers csd $S"; echo "$c-size-flush $t buffers flush $S"; echo "$c-size-eos $t buffers eos $S"
    echo "$c-size-surface $t reader csd $S"; echo "$c-size-surface-flush $t reader flush $S"; echo "$c-size-surface-late $t reader late $S"
    how=csd; [ $c != avc -a $c != hevc ] || { how=inband; echo "$c-size-inband $t reader inband $S"; }
    echo "$c-stop $t buffers stop $c-640x360.$e $c-322x182.$e $c-525.$e"
    echo "$c-colour $t buffers csd $K"; echo "$c-colour-surface $t reader $how $K"
    if [ -n "$X" ]; then
      echo "$c-ten $t p010 csd $X"; echo "$c-ten-surface $t reader10 flush $X"
      echo "$c-mixed $t buffers csd $c-525.$e $X $c-709.$e"; echo "$c-mixed-surface $t opaque csd $c-525.$e $X $c-709.$e"
      echo "$c-mixed-flush $t opaque flush $c-709.$e $X $c-525.$e"
    fi
    # sizes that change without a key frame, predicted from pictures of another size (our own pattern, by libvpx and libaom)
    [ ! -f $B/mediasizes-$c.webm ] || { cp $B/mediasizes-$c.webm $C/; echo "$c-scaled $t buffers csd mediasizes-$c.webm mediasizes-$c.webm"
      echo "$c-scaled-surface $t reader csd mediasizes-$c.webm mediasizes-$c.webm"; }
    # each with another matrix than the one before: KWin 6.8 misses a change of the range alone (surface.cpp, yuvCoefficientsChanged)
    echo "$c-view $t view csd $c-525.$e $c-709.$e $c-625.$e $c-709.$e"
  } >> $C/runs
done
[ -z "$ONLY" ] || { grep -E "$ONLY" $C/runs > $C/only; mv $C/only $C/runs; }
python3 -I $B/mediaswitch.py expect $C > $O/expect.txt 2>&1
world_start
install_apks $B/mediatest.apk
M=$H/apps/$P/ce/files; mkdir -p $M; cp -r $C $M/switch
start main $P/.Main --es steps switch
# each second: descriptors and memory of the HAL and of the helper's codec process
usage() {
  local n p
  for n in ahl_codec2_hal ahl_vaapi_codec; do for p in $(pgrep -f $n); do
    grep -qF $H /proc/$p/environ 2>/dev/null || continue
    echo "$SECONDS $n $p fds $(ls /proc/$p/fd 2>/dev/null | wc -l) rss $(awk '/VmRSS/ {print $2}' /proc/$p/status 2>/dev/null)" \
      "vram $(cat /proc/$p/fdinfo/* 2>/dev/null | awk '/drm-client-id/ {id = $2} /drm-total-vram/ && !s[id]++ {t += $2} END {print t + 0}')"
  done; done
}
while :; do usage; sleep 1; done > $O/procs.txt 2>/dev/null & SP=$!
for c in avc hevc vp9 av1; do
  grep -q "^$c-view " $C/runs || continue
  for k in 0 1 2 3; do
    waitfor "MEDIA switch (holding $c-view-$k|$c-view .* in [0-9]+ ms)" 240 && sleep 0.5
    spectacle -b -n -f -o $O/$c-view-$k.png > /dev/null 2>&1; touch $M/switch/done-$c-view-$k
  done
done
waitfor 'MEDIA done' 300
kill $SP; wait $SP 2>/dev/null
cp $M/switch/out-* $C/ 2>/dev/null; cp $WL/$P.log $O/app.log
world_stop
python3 -I $B/mediaswitch.py check $C $O > $O/checks.txt 2>&1
N=$(wc -l < $C/runs)
chk "the app's $N runs end on the hardware decoders, none with an error" "grep -q 'MEDIA done' $O/app.log && [ \$(grep -c 'MEDIA switch [^ ]* c2.ahl[^ ]* ok pictures' $O/app.log) = $N ]"
grep -E '^(ok  |FAIL) ' $O/checks.txt >> $O/summary.txt; ! grep -q '^FAIL ' $O/checks.txt || ok=1
chk "every run was compared" "[ \$(grep -cE '^(ok  |FAIL) run ' $O/checks.txt) = $N ]"
rm -f $C/*.mp4
world_end

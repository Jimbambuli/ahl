#!/bin/bash
# Smoke test "audiotrack": sound output of an app's native code as x86_64 and as arm64 code (the arm64 one through the native
# bridge: Berberis with Digitalis' arm64 guest), in a desktop session of the test's own with a private PipeWire (world_pipewire).
# io.github.jimbambuli.ahl.audtest (tests/apps/audtest), installed with --abi x86_64 and with --abi arm64-v8a, plays a sine of
# 440 Hz through each way an app has, each for AUD_SECONDS (default 3) s: AAudio with a data callback (as Unity's engine),
# AAudio with blocking writes, OpenSL ES with a buffer queue, android.media.AudioTrack in streaming mode; each without load,
# with a busy thread per processor, and with the stop-the-world signals of a garbage collector (Boehm's, as IL2CPP and Mono
# have it on Android: SIGPWR to the thread that moves the sound, its handler waits for SIGXCPU) every 2 ms. Per case:
#  - the frames went out in time (at least 90 %, no pause of 500 ms), no call failed, the stream had no error;
#  - the tone is in the null sink's recording while the case plays;
#  - AudioTrack's client never fails to obtain a buffer ("obtainBuffer unexpected error": the error of Angry Birds 2, an
#    arm64 Unity game, on 19.12.2026; Berberis' host signal handler did not keep errno, frameworks-libs-binary_translation-0004).
# The system's sounds as AOSP's product has them (frameworks/base/data/sounds/AllAudio.mk through aosp_product.mk, in
# /product/media/audio): AudioService loads every sound effect, and the key click the app plays (AudioManager.playSoundEffect)
# is in the null sink; the default ringtone and notification sound the product's properties name are there.
# usage: audiotrack.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.audtest; SEC=${AUD_SECONDS:-3}
CASES=
for w in callback write opensl track; do for l in none cpu gc; do CASES=$CASES${CASES:+,}$w:$l; done; done
world_pipewire
world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0
parec -d out.monitor --format=s16le --rate=48000 --channels=1 --raw > $O/out.raw & REC=$!; date +%s%3N > $O/rec-start.txt
for abi in x86_64:x86_64 arm64-v8a:arm64; do a=${abi#*:} abi=${abi%:*}
  sh package install --abi $abi -S $(stat -c %s $B/audtest.apk) < $B/audtest.apk > $O/install-$abi.txt 2>&1
  start aud-$abi $P/.Main --es cases $CASES$([ $a = x86_64 ] && echo ,effect:none) --ei seconds $SEC
  waitfor "AUD (case track gc $a |FAILED)" $((12 * (SEC + 2) + 60)); [ $a = x86_64 ] && waitfor "AUD case effect " $((SEC + 30))
  sh activity force-stop $P >> $O/drive.txt 2>&1; sh package uninstall $P >> $O/drive.txt 2>&1
done
sleep 0.5; kill $REC; wait $REC 2>/dev/null
world_stop
applog $P | grep -a 'AUD ' | sed 's/.*AUD //' > $O/app.log
applog $P | grep -a -E 'AudioTrackShared|AudioTrack *:.*(obtain|giving up)' > $O/audiotrack-errors.txt
# the recording's RMS (of full scale) in the middle half of each case's time
python3 -I -c 'import sys, struct, math
d = open(sys.argv[1], "rb").read(); t0 = int(open(sys.argv[2]).read())
for l in open(sys.argv[3]):
    f = l.split()
    if f[0] != "case": continue
    s, e = int(f[4]), int(f[5]); a, b = s + (e - s) // 4, e - (e - s) // 4
    i, j = max(0, (a - t0) * 48), max(0, (b - t0) * 48)
    c = struct.unpack("<%dh" % max(0, min(j, len(d) // 2) - i), d[2 * i:2 * min(j, len(d) // 2)])
    print(f[1], f[2], f[3], "%.4f" % (math.sqrt(sum(x * x for x in c) / len(c)) / 32768 if c else 0))' $O/out.raw $O/rec-start.txt $O/app.log > $O/rms.txt
for abi in x86_64:x86_64 arm64-v8a:arm64; do a=${abi#*:}
  chk "audtest installed and started as $a code" "grep -q '^Success' $O/install-${abi%:*}.txt && grep -q '^Status: ok' $O/start-aud-${abi%:*}.txt && grep -q '^abi $a\$' $O/app.log"
  for c in ${CASES//,/ }; do w=${c%:*} l=${c#*:}
    r=$(grep "^case $w $l $a " $O/app.log | cut -d' ' -f7- | head -1); q=$(awk -v w=$w -v l=$l -v a=$a '$1 == w && $2 == l && $3 == a {print $4}' $O/rms.txt)
    chk "$a, $w, load $l: the frames went out in time, no error (${r:-no line})" "[ '${r%% *}' = ok ]"
    chk "$a, $w, load $l: the tone is in the null sink (RMS ${q:-none}, a sine at 0.2: 0.14)" "awk -v q='${q:-0}' 'BEGIN {exit !(q > 0.1)}'"
  done
done
r=$(grep '^case effect none x86_64 ' $O/app.log | cut -d' ' -f7-); q=$(awk '$1 == "effect" {print $4}' $O/rms.txt)
chk "AudioService loaded every sound effect from /product/media/audio/ui ($(grep -ac 'SoundPool could not load file' $L) not loaded)" \
  "! grep -aq 'SoundPool could not load file' $L"
chk "the system's key click (AudioManager.playSoundEffect) is in the null sink (${r:-no line}, RMS ${q:-none}; silence: 0)" "[ '${r%% *}' = ok ] && awk -v q='${q:-0}' 'BEGIN {exit !(q > 0.0005)}'"
DV=$(readlink -f $T/device)   # the sounds the product's properties name (ro.config.ringtone, .notification_sound, .alarm_alert)
named=$(sed -n 's/^ro\.config\.\(ringtone\|notification_sound\|alarm_alert\)=/\1 /p' $DV/system/product/etc/build.prop)
missing=$(echo "$named" | while read -r k f; do d=ringtones; [ $k = notification_sound ] && d=notifications; [ $k = alarm_alert ] && d=alarms
  [ -f $DV/system/product/media/audio/$d/$f ] || echo "$k=$f"; done)
chk "the product's default sounds are in /product/media/audio ($(echo $named)${missing:+; missing: $(echo $missing)})" "[ -n '$named' ] && [ -z '$missing' ]"
chk "AudioTrack's client obtained every buffer (no 'obtainBuffer unexpected error')" "! grep -aq 'obtainBuffer unexpected error\|obtaining an audio buffer, giving up' $O/audiotrack-errors.txt"
world_end

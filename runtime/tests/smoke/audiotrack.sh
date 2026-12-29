#!/bin/bash
# Smoke test "audiotrack": sound output of an app's native code as x86_64 and as arm64 code (through the native bridge), in a desktop session with a private PipeWire (world_pipewire; AHL_TEST_SOUND=pulse: a PulseAudio).
# audtest plays 440 Hz for AUD_SECONDS (default 3) through AAudio (callback and blocking), OpenSL ES and AudioTrack, each idle, with a busy thread per CPU, and with a GC's stop-the-world signals (Boehm's SIGPWR/SIGXCPU) every 2 ms.
# Per case: at least 90 % of frames in time with no 500 ms pause, no failed call, the tone in the null sink, and no "obtainBuffer unexpected error" (Angry Birds 2 on arm64: the host signal handler lost errno, frameworks/libs/binary_translation guest-os-primitives-keep-errno-in-the-host-signal).
# The product's system sounds (/product/media/audio) are loaded by AudioService, the key click and the default alarm sound reach the null sink, the default ringtone and notification sound exist.
# usage: audiotrack.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.audtest; SEC=${AUD_SECONDS:-3}
CASES=
for w in callback write opensl track; do for l in none cpu gc; do CASES=$CASES${CASES:+,}$w:$l; done; done
world_pipewire
world_start "${SOUND_ENV[@]}"
parec -d out.monitor --format=s16le --rate=48000 --channels=1 --raw > $O/out.raw & REC=$!; date +%s%3N > $O/rec-start.txt
for abi in x86_64:x86_64 arm64-v8a:arm64; do a=${abi#*:} abi=${abi%:*}
  sh package install --abi $abi -S $(stat -c %s $B/audtest.apk) < $B/audtest.apk > $O/install-$abi.txt 2>&1; added $P
  start aud-$abi $P/.Main --es cases $CASES$([ $a = x86_64 ] && echo ,effect:none,alarm:none) --ei seconds $SEC
  waitfor "AUD (case track gc $a |FAILED)" $((12 * (SEC + 2) + 60)); [ $a = x86_64 ] && waitfor "AUD case alarm " $((2 * SEC + 40))
  sh activity force-stop $P >> $O/drive.txt 2>&1; sh package uninstall $P >> $O/drive.txt 2>&1
done
sleep 0.5; kill $REC; wait $REC 2>/dev/null
world_stop
applog $P | grep -a 'AUD ' | sed 's/.*AUD //' > $O/app.log
applog $P | grep -a -E 'AudioTrackShared|AudioTrack *:.*(obtain|giving up)' > $O/audiotrack-errors.txt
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
ar=$(grep '^case alarm none x86_64 ' $O/app.log | cut -d' ' -f7-); aq=$(awk '$1 == "alarm" {print $4}' $O/rms.txt)
chk "an alarm rings: the default alarm sound is in the null sink (${ar:-no line}, RMS ${aq:-none}; silence: 0)" "[ '${ar%% *}' = ok ] && awk -v q='${aq:-0}' 'BEGIN {exit !(q > 0.0005)}'"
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

#!/bin/bash
# Smoke test "musicfx": AOSP's MusicFX for a music app (ACTION_DISPLAY_AUDIO_EFFECT_CONTROL_PANEL with its audio session), on world.sh with a
# desktop session and a private PipeWire, whose null sink is recorded: the page opens over the app, its switch and sliders change the sound, a new
# session of the app has the same setting; light and dark (OUTDIR/shot-*.png). Never the machine's sound server.
# usage: musicfx.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.music; X=com.android.musicfx
rm -f $O/*.png $O/*.raw $O/levels.txt $O/views-*.txt
music() { applog $P | grep -a 'MUSIC ' | sed 's/.*\(MUSIC .*\)/\1/'; }
do_() { local n=$(music | grep -cF "MUSIC done $1"); sh activity start-activity -W -n $P/.Main --es do "$1" > /dev/null 2>&1; for i in $(seq 200); do [ $(music | grep -cF "MUSIC done $1") -gt $n ] && return 0; sleep 0.1; done; return 1; }   # COMMANDS
shot() { views $X > $O/views-$1.txt; spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; }
place() { awk -v c="$1" '$2 ~ c || $3 ~ c {print $4, $5, $6, $7}' $O/views-$2.txt | tail -1; }   # CLASS|ID SHOT: X Y W H
levels() {   # NAME: 2 s of the sink: the levels of 60 Hz, 1 kHz and 10 kHz in dB
  timeout 4 parec -d out.monitor --format=s16le --rate=48000 --channels=1 --raw > $O/$1.raw
  python3 -I - $1 $O/$1.raw >> $O/levels.txt <<'PY'
import sys, numpy as np
a = np.fromfile(sys.argv[2], dtype='<i2').astype(float)[-96000:]
s = np.abs(np.fft.rfft(a * np.hanning(len(a)))) if len(a) == 96000 else None
print(sys.argv[1], *(['%.1f' % (20 * np.log10(max(s[f * 2 - 4:f * 2 + 5].max(), 1))) for f in (60, 1000, 10000)] if s is not None else ['none'] * 3))
PY
}
lvl() { awk -v n=$1 -v c=$2 '$1 == n {print $c}' $O/levels.txt; }
diff_() { awk -v a=$(lvl $1 $3) -v b=$(lvl $2 $3) 'BEGIN {printf "%.1f", b - a}'; }   # FROM TO COLUMN: dB louder

world_pipewire
world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0
install_apks $B/musictest.apk; added $P
sleep 2; PG0=$(pgrep -s $BW -f "^$X" | wc -l)
sh uimode night no > /dev/null 2>&1
do_ tone; sleep 2; levels before
do_ panel; await 20 eval 'views $X | grep -q eqSpinner'; sleep 2; shot off
tap Switch $X; sleep 1.5; shot on
levels flat
read x y w h < <(awk '$2 ~ /SeekBarRotator/ {print $4, $5, $6, $7; exit}' $O/views-on.txt)   # the slider of 60 Hz, turned upright
sh input tap $((${x:-0} + ${w:-0} / 2)) $((${y:-0} + 14)) >> $O/drive.txt 2>&1; sleep 1.5; levels eq; shot eq
sh uimode night yes > /dev/null 2>&1; sleep 3; shot dark; sh uimode night no > /dev/null 2>&1; sleep 2
# a headset comes (as WirePlumber has a USB one): bass boost and surround are for one; the app plays on at the default sink
pactl load-module module-null-sink sink_name=plug rate=48000 channels=2 sink_properties="device.bus=usb device.form_factor=headset alsa.card=3 alsa.device=0 device.description=Plug" > /dev/null
pactl set-default-sink out; sleep 3; dumpsys audio > $O/audio.txt; levels headset; shot headset
slide() { read x y w h < <(place $1 headset); sh input tap $((${x:-0} + ${w:-0} - 24)) $((${y:-0} + ${h:-0} / 2)) >> $O/drive.txt 2>&1; sleep 1.5; }   # ID: to its right end
slide bBStrengthSeekBar; levels bass; slide vIStrengthSeekBar; levels surround; shot surround
key 4; sleep 1; do_ 'stop;sleep,500;tone;session,open'; sleep 2; levels again
do_ 'session,close;sleep,1000'; levels closed
music > $O/m-app.txt
sh package query-activities --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER $X > $O/launcher.txt 2>&1
world_stop
cat $O/levels.txt

over() { awk -v n=$1 -v c=$2 '$1 == n {printf "%.1f", $c - $3}' $O/levels.txt; }   # NAME COLUMN: dB above 1 kHz
loud() { awk -v d=$(diff_ $1 $2 $3) -v l=$4 -v h=$5 'BEGIN {exit !(d >= l && d <= h)}'; }   # FROM TO COLUMN LOW HIGH: dB louder within
chk "no process of the page before it is asked for ($PG0), no icon in the menu" "[ $PG0 = 0 ] && ! grep -q '$X/' $O/launcher.txt"
chk "a music app finds the page and it opens: equalizer, bass boost and surround" "grep -q 'MUSIC panel ComponentInfo{$X/' $O/m-app.txt && [ -n '$(place eqSpinner on)' ] && [ -n '$(place bBStrengthSeekBar on)' ] && [ -n '$(place vIStrengthSeekBar on)' ]"
chk "switched on, every band at 0 dB: as before ($(diff_ before flat 2), $(diff_ before flat 3), $(diff_ before flat 4) dB)" "loud before flat 2 -1 1 && loud before flat 3 -1 1 && loud before flat 4 -1 1"
chk "the slider of 60 Hz up: 60 Hz $(over eq 2) dB above 1 kHz at the sound server, 10 kHz $(over eq 4), the whole lower by the headroom (1 kHz $(diff_ flat eq 3) dB)" "awk -v a=$(over eq 2) -v b=$(over eq 4) 'BEGIN {exit !(a >= 7 && a <= 12 && b ^ 2 < 2.25)}' && loud flat eq 3 -8 -5"
chk "a USB headset is there: bass boost to its end: 60 Hz $(diff_ headset bass 2) dB louder than 1 kHz's $(diff_ headset bass 3) dB" "awk -v a=$(diff_ headset bass 2) -v b=$(diff_ headset bass 3) 'BEGIN {exit !(a - b >= 2)}'"
chk "... surround to its end: the sound changes (1 kHz $(diff_ bass surround 3), 10 kHz $(diff_ bass surround 4) dB)" "! loud bass surround 3 -0.5 0.5 || ! loud bass surround 4 -0.5 0.5"
chk "the app's next session, told as music apps do: the same sound (60 Hz $(over surround 2) and $(over again 2) dB above 1 kHz, 10 kHz $(over surround 4) and $(over again 4))" "awk -v a=$(over surround 2) -v b=$(over again 2) -v c=$(over surround 4) -v d=$(over again 4) 'BEGIN {exit !((a - b) ^ 2 < 1 && (c - d) ^ 2 < 1)}'"
chk "... and as loud (1 kHz $(diff_ surround again 3) dB)" "loud surround again 3 -1 1"
chk "the session closed: the sound of the start, with the headset connected as loud (60 Hz $(diff_ before closed 2) dB: no safe volume)" "loud before closed 2 -1 1 && loud before closed 3 -1 1"
chk "no command failed, no crash" "! grep -q 'MUSIC FAILED' $O/m-app.txt && ! grep -aqE 'FATAL EXCEPTION|Fatal signal' $L"
world_end

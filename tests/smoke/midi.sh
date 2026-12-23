#!/bin/bash
# Smoke test "midi": the desktop's MIDI devices as an app has them (ahl.DesktopMidi, native/midi.c), on world.sh with a private PipeWire and no
# desktop session. The device is a test program (native/testmidi.c) with the ports WirePlumber's Midi-Bridge makes of a USB keyboard; never the machine's.
# usage: midi.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2"
P=io.github.jimbambuli.ahl.music; TM=$(readlink -f $T/own)/bin/testmidi
rm -f $O/keys*.txt $O/k1 $O/k2 $O/m-*.txt
keys() { mkfifo $O/k$1; PIPEWIRE_REMOTE=$XDG_RUNTIME_DIR/pipewire-0 $TM "${@:2}" < $O/k$1 > $O/keys$1.txt 2>&1 & eval K$1=$!; }   # N NAME INPUTS OUTPUTS CLIENT: a device
music() { applog $P | grep -a 'MUSIC ' | sed 's/.*\(MUSIC .*\)/\1/'; }
do_() { sh activity start-activity -W -n $P/.Main --es do "$1" > /dev/null 2>&1; for i in $(seq $((${2:-20} * 10))); do music | grep -qF "MUSIC done $1" && return 0; sleep 0.1; done; return 1; }   # COMMANDS [S]
helpers() { pgrep -s $BW -x ahl_midi | wc -l; }
got() { for i in $(seq ${2:-50}); do music | grep -qE "$1" && return 0; sleep 0.1; done; return 1; }   # REGEX [TENTHS]

world_pipewire
keys 1 "Test Keys" 1 2 24; exec 5> $O/k1
world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0
install_apks $B/musictest.apk
sleep 3; H0=$(helpers)
do_ list; H1=$(helpers)
do_ 'open,Test Keys;sleep,300;send,0,903c40;sleep,300'
HP=$(pgrep -s $BW -x ahl_midi); { ps -Lo pid,cls,rtprio,ni,comm -p $HP; grep -h '^Pss:' /proc/$HP/smaps_rollup; } > $O/helper.txt 2>&1
echo '1 91 30 7f' >&5; got 'got 1 91 30 7f'
do_ 'echo,200;exclusive,700;exclusive,3000' 60
do_ 'later,0,b00740,600;sleep,900;send,0,9040404540;sleep,300;close;sleep,300'
NODES=$(pw-dump | grep -c '"android.midi"')
do_ 'native,Test Keys'
keys 2 "Second" 0 1 25; exec 6> $O/k2; got 'added "Second" type 1 in 0 out 1' && A=yes
kill $K2; exec 6>&-; got 'removed "Second"' && R=yes
do_ 'open,Test Keys'; kill $K1; exec 5>&-; got 'removed "Test Keys"' && G=yes
kill -9 $(pgrep -s $BW -x ahl_midi); rm $O/k1; keys 1 "Again" 1 1 26; exec 5> $O/k1; got 'added "Again"' 80 && X=yes
sh activity force-stop $P; for i in $(seq 50); do [ $(helpers) = 0 ] && break; sleep 0.1; done; H2=$(helpers)
kill $K1; exec 5>&-; world_stop; music > $O/m-app.txt; M=$O/m-app.txt

chk "no helper process before an app asks for MIDI ($H0), one from then on ($H1)" "[ $H0 = 0 ] && [ $H1 = 1 ]"
chk "the feature, and the device is there at the app's first question ($(grep -o 'devices . in .*' $M | head -1)): USB, its ports with their names" "grep -q 'feature true devices 1 ' $M && grep -qF 'device \"Test Keys\" type 1 in 1 out 2 ports in:Test Keys MIDI 1 out:Test Keys MIDI 1 out:Test Keys MIDI 2' $M"
chk "a note of the app at the device, and its answer in the app" "grep -q 'got 0 90 3d 40' $M"
chk "a note of the device's second output" "grep -q 'got 1 91 30 7f' $M"
chk "... with the time it was played: not in the future, at most 100 ms ago ($(grep 'got 1 91' $M | grep -o 'age_us [-0-9]*'))" "awk '/got 1 91 30/ {for (i = 1; i < NF; i++) if (\$i == \"age_us\") {a = \$(i + 1); n++}} END {exit !(n && a >= 0 && a < 100000)}' $M"
chk "200 notes there and back: $(grep -o 'echo 200.*' $M)" "grep -qE 'echo 200 lost [0-4] ' $M"
chk "system exclusive messages of 700 and 3000 bytes there and back (the longer one in three pieces, F7 before the later ones)" "grep -q 'exclusive 700 back 700 same true' $M && grep -q 'exclusive 3000 back 3002 ' $M"
chk "a message for 600 ms later is not sent before ($(awk '/send 0 b0 07 40/ {s = $8} /got 0 b0 07 40/ {for (i = 1; i < NF; i++) if ($i == "at") print int(($(i + 1) - s) / 1000000) " ms"}' $M))" "awk '/send 0 b0 07 40/ {s = \$8} /got 0 b0 07 40/ {for (i = 1; i < NF; i++) if (\$i == \"at\") d = (\$(i + 1) - s) / 1e6} END {exit !(d >= 600 && d < 900)}' $M"
chk "two notes in one buffer, the second with running status: two messages" "grep -q 'got 0 90 41 40' $M && grep -q 'got 0 90 46 40' $M"
chk "closed: nothing of the world is left at the sound server ($NODES)" "[ $NODES = 0 ]"
chk "the NDK: $(grep -o 'native .*' $M | head -1)" "grep -qE 'native type 1 in 1 out 2 got 91 41 50 ' $M"
chk "a device that comes and goes while the app runs; one that goes while it is open" "[ '$A$R$G' = yesyesyes ]"
chk "the helper ends unexpectedly: another one, the devices are back" "[ '$X' = yes ]"
chk "the app ends, and the helper with it ($H2)" "[ $H2 = 0 ]"
chk "no command failed" "! grep -q 'MUSIC FAILED' $M"
world_end

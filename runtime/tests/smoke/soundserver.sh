# Smoke test "soundserver" (sourced by pkg.sh): which sound server AHL takes, and ahl_audio_pulse at its edges. A desktop with PulseAudio and a PipeWire that has only
# cameras and the screen: PulseAudio's socket is asked who it is, the sound is its. The helper with soundhelper.py in the HAL's place: streams closed
# at once, HDMI sinks with long names, a capture stream without a source when the server ends. Private servers (pwprivate.sh), PulseAudio's in AHL_PULSEAUDIO.
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
unset AHL_PIPEWIRE AHL_PULSE PULSE_SERVER; X=$XDG_RUNTIME_DIR; N=$(readlink -f $T/own)/bin; . $T/broker/pwprivate.sh
who() { local t=$(date +%s%N); PULSE_SERVER=unix:$1 timeout 5 $N/ahl_audio_pulse --server > $2 2>&1; echo "rc $? $(( ($(date +%s%N) - t) / 1000000 )) ms" >> $2; }
for k in pipewire none; do   # PipeWire's own PulseAudio socket; a socket nobody answers at
  export XDG_RUNTIME_DIR=$X/$k; mkdir -p $XDG_RUNTIME_DIR/pulse
  if [ $k = pipewire ]; then pw_private $O pulse
  else python3 -I -c 'import socket, sys, time; s = socket.socket(socket.AF_UNIX); s.bind(sys.argv[1]); s.listen(); time.sleep(60)' $XDG_RUNTIME_DIR/pulse/native & PW_PIDS=$!
    for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/pulse/native ] && break; sleep 0.1; done; fi
  who $XDG_RUNTIME_DIR/pulse/native $O/who-$k.txt; kill $PW_PIDS
done
chk "PipeWire's PulseAudio socket says it is PipeWire ($(tr '\n' ' ' < $O/who-pipewire.txt))" "grep -q PipeWire $O/who-pipewire.txt && grep -q '^rc 0' $O/who-pipewire.txt"
chk "one that does not answer is not waited for ($(tr '\n' ' ' < $O/who-none.txt))" "awk '/^rc/ {exit !(\$2 == 1 && \$3 < 2000)}' $O/who-none.txt"
export XDG_RUNTIME_DIR=$X/helper; mkdir -p $XDG_RUNTIME_DIR; pa_private $O; pw_null_sink out rate=48000 channels=2
timeout 90 python3 -I $T/broker/soundhelper.py $XDG_RUNTIME_DIR/pulse/native $PW_D $N/ahl_audio_pulse > $O/helper.txt 2>&1
kill $PW_PIDS 2> /dev/null
chk "streams closed as soon as they are open: none is left at the server ($(grep '^left' $O/helper.txt))" "grep -qx 'left 0 0' $O/helper.txt"
chk "HDMI sinks whose names differ only at their end: addresses of their own, for AudioPolicy (31 characters), each stream on its sink ($(grep '^hdmi' $O/helper.txt | tr '\n' ' '))" \
  "[ \$(grep '^hdmi 3' $O/helper.txt | cut -d' ' -f4 | sort -u | wc -l) = 2 ] && awk '/^hdmi/ {if (length(\$4) > 31 || \$3 != \$5 || NF != 5) exit 1}' $O/helper.txt"
chk "a capture stream without a source is silent, and broken once the server ended ($(grep '^no' $O/helper.txt | tr '\n' ' '))" "grep -qx 'no source 1' $O/helper.txt && grep -qx 'no server 2' $O/helper.txt"
chk "the helper ends with the HAL ($(grep '^helper' $O/helper.txt))" "grep -qx 'helper 0' $O/helper.txt"
# the command line, beside a PipeWire without sound
export XDG_RUNTIME_DIR=$X; pw_private $O nosession; P0=$PW_PIDS; pa_private $O; pw_null_sink out rate=48000 channels=2
who $X/pulse/native $O/who-pulse.txt
chk "PulseAudio says who it is ($(tr '\n' ' ' < $O/who-pulse.txt))" "grep -qx pulseaudio $O/who-pulse.txt"
$CLI boot > $O/boot.txt 2>&1
helpers() { for i in $(pgrep -f '/bin/ahl_audio_[a-z]* serve'); do tr '\0' '\n' < /proc/$i/environ 2> /dev/null | grep -qF "$O/" && tr '\0' ' ' < /proc/$i/cmdline | grep -oE 'ahl_audio_[a-z]*' | head -1; done | sort -u; }
for i in $(seq 300); do helpers > $O/helpers.txt; [ -s $O/helpers.txt ] && break; sleep 0.1; done
chk "ahl beside a PipeWire without sound: the helper is PulseAudio's ($(tr '\n' ' ' < $O/helpers.txt))" "[ \"\$(cat $O/helpers.txt)\" = ahl_audio_pulse ]"
pw_pactl load-module module-null-sink norewinds=1 sink_name=alsa_output.pci-0000_03_00.1.hdmi-stereo-extra1 > /dev/null
for i in $(seq 100); do timeout 20 $CLI shell dumpsys media.audio_policy > $O/policy.txt 2>&1; grep -q 'hdmi=' $O/policy.txt && break; sleep 0.2; done
chk "an HDMI sink that comes is a device of AudioPolicy's ($(grep -m1 -o 'hdmi=[0-9a-f]*' $O/policy.txt))" "grep -q 'AUDIO_DEVICE_OUT_HDMI' $O/policy.txt && grep -qE 'hdmi=[0-9a-f]{8}' $O/policy.txt"
$CLI stop > /dev/null 2>&1; kill $P0 $PW_PIDS
cat $O/summary.txt; [ $ok = 0 ]

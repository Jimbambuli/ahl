#!/bin/bash
# Smoke test "btaudio": a Bluetooth headset of the desktop as Android sees it (audio stays with the desktop's PipeWire), on world.sh without a desktop session.
# Fake BlueZ (btfake.py) and a private PipeWire; "headset connected" = BlueZ device with an A2DP transport plus a default null sink "headset". Never the machine's bus, adapter or sound server.
# World a: the device appears, tones arrive at its sink, phone-style switching changes nothing at the desktop, headset loss mid-tone; world b: no BlueZ, USB/HDMI sinks.
# AHL_TEST_SOUND=pulse: a private PulseAudio in PipeWire's place (it names a headset by device.bus and device.string).
# usage: btaudio.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
export WORLD_MAX_S=400
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2"
P=io.github.jimbambuli.ahl.bt
HCI=/org/bluez/hci0; CL=$HCI/dev_00_00_00_00_00_02; TR=$CL/sep1/fd0; MT=org.bluez.MediaTransport1
rm -rf $O/steps.txt $O/fake*.log $O/[ab]-*.txt $O/[ab]-log $O/*.raw
fake() {   # LOG: the fake BlueZ on the bus OUTDIR/sysbus; its commands through c
  rm -f $O/ctl $O/sysbus; mkfifo $O/ctl; FL=$O/$1
  python3 -I $B/btfake.py $O/sysbus < $O/ctl > $FL 2>&1 & FP=$!
  exec 7> $O/ctl
  await 30 grep -q '^bus ' $FL
}
c() { echo "$*" >&7; sleep 0.3; }   # a command of the fake
fake_end() { kill $FP 2>/dev/null; exec 7>&-; wait $FP 2>/dev/null; }
bt() { applog $1 | grep -a 'BT ' | sed 's/.*\(BT .*\)/\1/'; }   # PACKAGE: its lines
mark() { MP=$1; N0=$(bt $1 | wc -l); }                          # PACKAGE: from here
since() { bt $MP | tail -n +$((N0 + 1)); }
step() {   # NAME REGEX [S]: a line of the marked app since the mark comes within S seconds (default 10); the result in OUTDIR/steps.txt
  for i in $(seq $(( ${3:-10} * 10 ))); do since | grep -qE "$2" && { echo "$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done
  echo "$1 missing" >> $O/steps.txt; return 1
}
stepped() { grep -qx "$1 ok" $O/steps.txt; }
run() {   # NAME PACKAGE COMMANDS [S]: the app runs the commands (a new activity of it); until the last one is done
  mark $2; start $1 $2/$P.Main --es url "$3"; step $1 "BT done ${3##*,}\$" ${4:-20}
}
# the desktop's side of a headset: a sink (as PipeWire makes it for A2DP) made default and recorded (RAW), and BlueZ's device with its transport; and their going
BTP="device.api=bluez5 api.bluez5.address=00:00:00:00:00:02 api.bluez5.profile=a2dp-sink"
[ "${AHL_TEST_SOUND:-}" = pulse ] && BTP="device.bus=bluetooth device.string=00:00:00:00:00:02"
sink_on() {
  HS=$(pactl load-module module-null-sink $PW_NULL sink_name=headset rate=48000 channels=2 sink_properties="'device.description=Kopfhörer $BTP'")
  pactl set-default-sink headset
  parec -d headset.monitor --format=s16le --rate=48000 --channels=1 --raw > $O/$1 & HR=$!
}
sink_off() { pactl unload-module $HS; kill $HR 2> /dev/null; wait $HR 2> /dev/null; }
rec() { parec -d $2.monitor --format=s16le --rate=48000 --channels=1 --raw > $O/$1 & REC=$!; }   # RAW SINK: what the sink plays, from now
rec_end() { kill $REC 2> /dev/null; wait $REC 2> /dev/null; }
recs() { local n=$1 k; shift; RECS=; for k; do parec -d $k.monitor --format=s16le --rate=48000 --channels=1 --raw > $O/$n-$k.raw & RECS="$RECS $!"; done; }   # NAME SINK...: NAME-SINK.raw each
recs_end() { kill $RECS 2> /dev/null; wait $RECS 2> /dev/null; }
levels() {   # RAW: the level (dB, RMS) of the tone's blocks of 100 ms in a row: 'loud' (the first blocks), the lowest run of
  python3 -I -c "
import sys, numpy as np
a = np.fromfile(sys.argv[1], dtype='<i2').astype(float); r = 48000
v = [20 * np.log10(max(np.sqrt((a[i:i + r // 10] ** 2).mean()), 1)) for i in range(0, len(a) - r // 10, r // 10)]
t = [x for x in v if x >= 20]
if len(t) < 20: print('levels too few blocks %d' % len(t)); sys.exit()
loud = np.median(t[2:7]); low = min(max(t[i:i + 5]) for i in range(5, len(t) - 5)); end = np.median(t[-7:-2])
print('levels loud %.1f low %.1f end %.1f dB' % (loud, low, end))
" "$1"
}
tones() {   # RAW...: per recording the seconds of the app's tone in it: its 100 ms blocks that are loud, their strongest
  python3 -I -c "
import sys, numpy as np
for name in sys.argv[1:]:
    a = np.fromfile(name, dtype='<i2').astype(float); r = 48000; n = 0
    for i in range(0, len(a) - r // 10, r // 10):
        b = a[i:i + r // 10]
        if np.sqrt((b * b).mean()) >= 50 and 420 <= np.argmax(np.abs(np.fft.rfft(b))) * 10 <= 460: n += 1
    print('%s tone %.1f s' % (name.rsplit('/', 1)[-1], n / 10))
" "$@"
}
gap() {   # RAW: the longest silence (blocks of 10 ms below RMS 50) between the first and the last sound in the recording, in s
  python3 -I -c "
import sys, numpy as np
a = np.fromfile(sys.argv[1], dtype='<i2').astype(float); r = 480
on = [np.sqrt((a[i:i + r] ** 2).mean()) >= 50 for i in range(0, len(a) - r, r)]
i = [k for k, x in enumerate(on) if x]; g = n = 0
for x in on[i[0]:i[-1] + 1] if i else []: n = 0 if x else n + 1; g = max(g, n)
print('gap %.2f s' % (g / 100))
" "$1"
}
played() { step $1-played 'BT tone done frames' 15; quiet; }   # NAME: the marked app's tone is done, no sink plays any more
quiet() { for i in $(seq 150); do pactl list short sinks | grep -q RUNNING || return 0; sleep 0.1; done; return 1; }   # no sink plays any more (15 s at most)
desktop() { echo "default $(pactl get-default-sink) sinks $(pactl list short sinks | cut -f2 | sort | tr '\n' ' ')"; }   # what the sound server has
calls() { grep -cE '^[0-9]+ ' $FL; }   # the calls of BlueZ's clients so far

fake fake-a.log
world_pipewire
world_start --setenv DBUS_SYSTEM_BUS_ADDRESS unix:path=$O/sysbus "${SOUND_ENV[@]}"
INSTALL_ARGS=-g install_apks $B/bt.apk
run a-before $P audiowatch,audio 40; since > $O/a-before.txt
mark $P; sink_on a-headset.raw; c link $CL true
step a2dp-connected 'audio recv CONNECTION_STATE_CHANGED a2dp 00:00:00:00:00:02 0 2'
step headset-connected 'audio recv CONNECTION_STATE_CHANGED headset 00:00:00:00:00:02 0 2'
step a2dp-active 'audio recv ACTIVE_DEVICE_CHANGED a2dp 00:00:00:00:00:02'
step a2dp-playing 'audio recv PLAYING_STATE_CHANGED a2dp 00:00:00:00:00:02 11 10'
step device-added "devcb added .*\[8 sink 'Kopfhörer' addr '..:..:..:..:00:02'\]" 15
mark $P; c set $TR $MT State "'idle'"; step a2dp-idle 'audio recv PLAYING_STATE_CHANGED a2dp 00:00:00:00:00:02 10 11'
run a-state $P audio 30; since > $O/a-state.txt
k0=$(calls); desktop > $O/a-desktop-before.txt; rec a-ask-out.raw out
run a-ask $P tone,1000,ask,2000 40; since > $O/a-ask.txt
quiet; rec_end; k1=$(calls); desktop > $O/a-desktop-after.txt
pactl set-default-sink out; recs a-pref headset out; run a-pref $P tone3000at8 30; played a-pref; since > $O/a-pref.txt; recs_end
recs a-plain headset out; run a-plain $P tone3000 30; played a-plain; since > $O/a-plain.txt; recs_end; pactl set-default-sink headset
rec a-long-out.raw out; mark $P; start a-long $P/$P.Main --es url tone8000; step long-started 'tone routed' 10; sleep 1.5
sink_off; c link $CL false
step noisy 'audio recv AUDIO_BECOMING_NOISY' 10; step device-removed "devcb removed .*\[8 sink" 10
step a2dp-disconnected 'audio recv CONNECTION_STATE_CHANGED a2dp 00:00:00:00:00:02 2 0'; step headset-disconnected 'audio recv CONNECTION_STATE_CHANGED headset 00:00:00:00:00:02 2 0'
step long-done 'tone done frames 384000 .* error 0$' 20; since > $O/a-gone.txt; quiet; rec_end
rec a-after-out.raw out; run a-after $P tone,3500,audio 30; since > $O/a-after.txt; quiet; rec_end
mark $P; sink_on a-headset2.raw; c link $CL true; step device-again "devcb added .*\[8 sink" 15
mark $P; sh bluetooth_manager disable > $O/a-disable.txt 2>&1; step off-removed "devcb removed .*\[8 sink" 20
mark $P; sh bluetooth_manager enable > $O/a-enable.txt 2>&1; step on-added "devcb added .*\[8 sink" 40
sink_off; c link $CL false; sleep 1
world_stop
cp $O/logcat.txt $O/a-logcat.txt; cp $O/broker.log $O/a-broker.log; mv $O/log $O/a-log
fake_end
tones $O/a-headset.raw $O/a-ask-out.raw $O/a-long-out.raw $O/a-after-out.raw $O/a-pref-*.raw $O/a-plain-*.raw > $O/a-tones.txt 2>&1

world_pipewire; sink_on b-headset.raw; rec b-out.raw out
world_start "${SOUND_ENV[@]}"
INSTALL_ARGS=-g install_apks $B/bt.apk
run b-state $P audio,tone,3500 50; since > $O/b-state.txt; quiet
grep -ac 'AudioTrack: restoreTrack_l' $O/logcat.txt > $O/b-first-restores.txt   # the world's first track: how often it was set up again
sink_off; rec_end
run b-watch $P audiowatch 20; mark $P
UM=$(pactl load-module module-null-sink $PW_NULL sink_name=plug rate=48000 channels=2 sink_properties="'device.bus=usb device.form_factor=headset alsa.card=3 alsa.device=0 device.description=Plug'")
HM=$(pactl load-module module-null-sink $PW_NULL sink_name=hdmi-out rate=48000 channels=2 sink_properties="device.description=Monitor")
step usb-added "devcb added .*\[22 sink 'Plug' addr 'card=3;device=0'\]" 15; step hdmi-added "devcb added .*\[9 sink 'Monitor' addr 'hdmi=[0-9a-f]*'\]" 15
recs b-usb plug hdmi-out out; run b-usb $P tone3000at22 30; played b-usb; since > $O/b-usb.txt; recs_end
recs b-hdmi plug hdmi-out out; run b-hdmi $P tone3000at9 30; played b-hdmi; since > $O/b-hdmi.txt; recs_end
pactl unload-module $UM; pactl unload-module $HM
recs b-vol out; run b-vol $P tone6000,1500,vol5,2000,vol15 30; played b-vol; since > $O/b-vol.txt; recs_end
world_stop
cp $O/broker.log $O/b-broker.log; mv $O/log $O/b-log
tones $O/b-headset.raw $O/b-out.raw $O/b-usb-*.raw $O/b-hdmi-*.raw > $O/b-tones.txt 2>&1; gap $O/b-headset.raw > $O/b-gap.txt 2>&1; levels $O/b-vol-out.raw > $O/b-levels.txt 2>&1

A=$O/a-state.txt
chk "without a headset: no Bluetooth audio device, nobody in the profiles A2DP and Headset" "grep -q 'BT audio outputs ' $O/a-before.txt && ! grep -qE 'BT audio (outputs|inputs) .*\[(7|8|26|27) ' $O/a-before.txt && grep -q 'BT audio a2dp connected \[\] state 0' $O/a-before.txt && grep -q 'BT audio headset connected \[\] state 0' $O/a-before.txt"
chk "the desktop connects a headset: the profiles' broadcasts (A2DP connected, active, playing as BlueZ's transport is; Headset connected)" "stepped a2dp-connected && stepped a2dp-active && stepped a2dp-playing && stepped a2dp-idle && stepped headset-connected"
chk "... the profiles' proxies have it: connected, its state, not playing, its name; no SCO audio" "grep -q 'BT audio a2dp connected \[00:00:00:00:00:02\] state 2 device 2 playing false name Kopfhörer matching \[00:00:00:00:00:02\]' $A && grep -q 'BT audio headset connected \[00:00:00:00:00:02\] state 2 audio false' $A"
chk "... AudioService has it as an output device (TYPE_BLUETOOTH_A2DP, its name; the app's AudioDeviceCallback and getDevices), A2DP is on; no SCO device" "stepped device-added && grep -qE \"BT audio outputs .*\[8 sink 'Kopfhörer'\" $A && grep -q 'BT audio a2dpOn true scoOn false' $A && ! grep -qE 'BT audio (outputs|inputs) .*\[7 ' $A"
chk "... Android's media volume is its full one there too" "grep -q 'BT audio a2dpOn .* music 15/15' $A"
chk "an app's tone of 3 s plays at the headset's sink (the desktop's default) and not at the other sink ($(tr '\n' ' ' < $O/a-tones.txt))" "grep -q 'BT tone done frames 144000 .* error 0' $O/a-ask.txt && awk '\$1 == \"a-headset.raw\" { exit !(\$3 >= 2) }' $O/a-tones.txt && grep -qx 'a-ask-out.raw tone 0.0 s' $O/a-tones.txt"
chk "what an app asks for changes nothing at the desktop's choice: the A2DP device preferred for its track (Android routes the track to it, from the app's own output), the communication device, SCO (not on), the profiles' connect, disconnect, setActiveDevice (false)" "grep -q 'BT ask preferred true' $O/a-ask.txt && grep -qE \"BT tone routed \[21 sink\" $O/a-ask.txt && grep -qE \"BT ask routed \[8 sink\" $O/a-ask.txt && grep -q 'BT ask sco on false' $O/a-ask.txt && [ \$(grep -cE 'BT try a2dp (connect|disconnect|setActiveDevice) = false' $O/a-ask.txt) = 3 ] && grep -q 'BT try headset startVoiceRecognition = false' $O/a-ask.txt"
chk "... no call reached BlueZ, the sound server's sinks and its default sink are as before" "[ $k1 = $k0 ] && grep -q '^default headset sinks headset out $' $O/a-desktop-before.txt && cmp -s $O/a-desktop-before.txt $O/a-desktop-after.txt && ! grep -qE '^Set ' $O/fake-a.log"
T=$O/a-tones.txt
chk "the desktop's default sink another one: a track with the headset preferred (A2DP) plays at the headset's sink, not at the default one ($(grep -E '^a-(pref|plain)' $T | tr '\n' ' '))" "grep -qE \"BT tone preferred \[8 sink 'Kopfhörer' addr '00:00:00:00:00:02'\] true\" $O/a-pref.txt && grep -q 'BT tone done frames 144000 .* error 0' $O/a-pref.txt && awk '\$1 == \"a-pref-headset.raw\" { exit !(\$3 >= 2) }' $T && grep -qx 'a-pref-out.raw tone 0.0 s' $T"
chk "... a track without one at the desktop's default sink, not at the headset's" "grep -q 'BT tone done frames 144000 .* error 0' $O/a-plain.txt && awk '\$1 == \"a-plain-out.raw\" { exit !(\$3 >= 2) }' $T && grep -qx 'a-plain-headset.raw tone 0.0 s' $T"
chk "the headset goes in the middle of a tone: AUDIO_BECOMING_NOISY, the device removed, the profiles disconnected" "stepped long-started && stepped noisy && stepped device-removed && stepped a2dp-disconnected && stepped headset-disconnected"
chk "... the interrupted track plays on at the sink the desktop has now, not silent after the mute (at least 4 of its last 6.5 s)" "awk '\$1 == \"a-long-out.raw\" { exit !(\$3 >= 4) }' $O/a-tones.txt"
chk "... the track is written to its end without an error, a new tone of 3 s plays at the sink the desktop has now; audioserver did not hang or restart" "stepped long-done && grep -q 'BT tone done frames 144000 .* error 0' $O/a-after.txt && ! grep -qE 'BT audio outputs .*\[8 ' $O/a-after.txt && awk '\$1 == \"a-after-out.raw\" { exit !(\$3 >= 2) }' $O/a-tones.txt && ! grep -aqE 'TimeCheck timeout|audioserver.*(died|restart)|AudioFlinger.*died' $O/a-logcat.txt"
chk "Android's own Bluetooth off: no Bluetooth audio device; on again with the headset still connected: there again" "stepped device-again && stepped off-removed && stepped on-added"
chk "no Bluetooth in the world (no BlueZ: off, no profile's proxy connects), the same sink at the sound server: no Bluetooth audio device; the tone plays at it ($(tr '\n' ' ' < $O/b-tones.txt))" "grep -q 'BT audio a2dp no proxy' $O/b-state.txt && grep -q 'BT audio headset no proxy' $O/b-state.txt && grep -q 'BT audio outputs ' $O/b-state.txt && ! grep -qE 'BT audio (outputs|inputs) .*\[(7|8|26|27) ' $O/b-state.txt && awk '\$1 == \"b-headset.raw\" { exit !(\$3 >= 2) }' $O/b-tones.txt && grep -qx 'b-out.raw tone 0.0 s' $O/b-tones.txt"
chk "... the world's first track, while the apps of the world start (their app buses' rules come and go), is not set up again and plays whole: its 3 s at the sink, no gap in it ($(cat $O/b-gap.txt), set up again $(cat $O/b-first-restores.txt) times)" "[ \"\$(cat $O/b-first-restores.txt)\" = 0 ] && awk '\$1 == \"b-headset.raw\" { exit !(\$3 >= 2.9) }' $O/b-tones.txt && awk '\$1 == \"gap\" { exit !(\$2 < 0.05) }' $O/b-gap.txt"
T=$O/b-tones.txt
chk "a USB headset and an HDMI sink come: a track with the USB headset preferred plays at its sink only ($(grep -E '^b-(usb|hdmi)' $T | tr '\n' ' '))" "stepped usb-added && stepped hdmi-added && grep -q 'BT tone preferred \[22 sink' $O/b-usb.txt && awk '\$1 == \"b-usb-plug.raw\" { exit !(\$3 >= 2) }' $T && grep -qx 'b-usb-hdmi-out.raw tone 0.0 s' $T && grep -qx 'b-usb-out.raw tone 0.0 s' $T"
chk "the media volume of a track on its app bus: down to 5 of 15 while it plays, at least 15 dB lower at the sink; up to 15 again, as loud as before ($(cat $O/b-levels.txt))" "grep -q 'BT vol now 5/15' $O/b-vol.txt && grep -q 'BT vol now 15/15' $O/b-vol.txt && awk '\$1 == \"levels\" { exit !(\$3 - \$5 >= 15 && \$3 - \$7 < 3) }' $O/b-levels.txt"
chk "... one with the HDMI sink preferred at that sink only" "grep -q 'BT tone preferred \[9 sink' $O/b-hdmi.txt && awk '\$1 == \"b-hdmi-hdmi-out.raw\" { exit !(\$3 >= 2) }' $T && grep -qx 'b-hdmi-plug.raw tone 0.0 s' $T && grep -qx 'b-hdmi-out.raw tone 0.0 s' $T"
world_end

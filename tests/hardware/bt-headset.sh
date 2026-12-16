#!/bin/bash
# Bluetooth headset test, to be run by the machine's owner at the machine, in the owner's desktop session: the device world
# on the machine's own BlueZ and on the session's own sound server (PipeWire), with Bluetooth headphones the owner connects
# at the desktop (AHL 8.3 §8: Bluetooth audio stays with the desktop's PipeWire). Android only sees the headphones; the test
# connects, pairs, switches and removes nothing, and the world plays two tones of a few seconds through the desktop's
# sound server (they are heard where the desktop plays its sound: the headphones, if they are its output).
#   1. I_AM_AT_THE_MACHINE=1 bash bt-headset.sh TREE OUTDIR
#   2. when it says so: connect the headphones at the desktop (its Bluetooth settings; headphones that are connected
#      already are taken as they are) and make them the desktop's sound output
#   3. a tone of 3 s plays: it should be heard in the headphones; the script asks whether it was
#   4. a tone of up to a minute plays; when it says so: switch the headphones off, or disconnect them at the desktop
# The world runs in a desktop session of the test's own (world.sh), as the smoke tests; of the owner's session it uses the
# system bus and the sound server's socket alone. The desktop's Bluetooth devices and its default sink are only read.
# usage: bt-headset.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
# env HW_SYSTEM_BUS, HW_PIPEWIRE: another bus than the machine's system bus and another sound server's socket than the
#     session's (a test of this script against tests/smoke/btfake.py and a private PipeWire); HW_HEARD: the answer to 3.
[ "$I_AM_AT_THE_MACHINE" = 1 ] || { echo "This test plays sound through this machine's sound server and asks for Bluetooth headphones to be connected and disconnected: run it at the machine, with I_AM_AT_THE_MACHINE=1."; exit 3; }
[ $# = 2 ] || { sed -n '2,14p' "$0"; exit 2; }
SB=${HW_SYSTEM_BUS:-/run/dbus/system_bus_socket}
[ -n "$AHL_WORLD_SESSION" ] || export HW_PIPEWIRE=${HW_PIPEWIRE:-$XDG_RUNTIME_DIR/pipewire-0} HW_PULSE=${HW_PULSE:-$XDG_RUNTIME_DIR/pulse/native}   # the owner's, before world_init's session
export WORLD_MAX_S=900
. "$(readlink -f "$1")"/broker/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.bt
rm -rf $O/steps.txt $O/hw-*.txt
[ -S "$HW_PIPEWIRE" ] || { echo "no sound server socket $HW_PIPEWIRE: nothing done" | tee $O/summary.txt; exit 3; }
bz() { busctl --address=unix:path=$SB "$@"; }   # BlueZ, read only
devices() {   # the desktop's devices: path, paired, connected; with "audio": those with an A2DP transport of the desktop's sound server
  bz call org.bluez / org.freedesktop.DBus.ObjectManager GetManagedObjects --json=short 2> /dev/null | python3 -I -c '
import json, sys
o = json.load(sys.stdin)["data"][0]
audio = {d["org.bluez.MediaTransport1"]["Device"]["data"] for d in o.values() if "org.bluez.MediaTransport1" in d and d["org.bluez.MediaTransport1"]["UUID"]["data"].lower().startswith("0000110a")}
for p, d in sorted(o.items()):
    x = d.get("org.bluez.Device1")
    if not x: continue
    if sys.argv[1] == "audio":
        if p in audio: print(x["Address"]["data"])
    elif (x["Paired"]["data"] or x["Connected"]["data"]) and p not in audio and p not in sys.argv[2:]: print(p, x["Paired"]["data"], x["Connected"]["data"])' "$@"
}
sink() { PULSE_SERVER=unix:$HW_PULSE timeout 5 pactl get-default-sink 2> /dev/null; }   # the desktop's default sink, read
bt() { applog $1 | grep -a 'BT ' | sed 's/.*\(BT .*\)/\1/'; }
mark() { MP=$1; N0=$(bt $1 | wc -l); }
since() { bt $MP | tail -n +$((N0 + 1)); }
step() { for i in $(seq $(( ${3:-10} * 10 ))); do since | grep -qE "$2" && { echo "$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done; echo "$1 missing" >> $O/steps.txt; return 1; }
stepped() { grep -qx "$1 ok" $O/steps.txt; }
run() { mark $2; start $1 $2/$P.Main --es url "$3"; step $1 "BT done ${3##*,}\$" ${4:-20}; }

env DBUS_SYSTEM_BUS_ADDRESS=unix:path=$SB $T/own/bin/ahl_bluetooth > $O/hw-adapter.txt 2>&1
grep -qx powered $O/hw-adapter.txt || { echo "no Bluetooth adapter that is on: nothing done" | tee $O/summary.txt; exit 3; }
bz get-property org.bluez /org/bluez/hci0 org.bluez.Adapter1 Powered > $O/hw-powered-before.txt 2>&1

world_start --ro-bind $SB $SB --setenv DBUS_SYSTEM_BUS_ADDRESS unix:path=$SB --ro-bind $HW_PIPEWIRE $HW_PIPEWIRE --setenv AHL_PIPEWIRE $HW_PIPEWIRE
INSTALL_ARGS=-g install_apks $B/bt.apk
run hw-watch $P audiowatch,audio 40; since > $O/hw-before.txt
# the headphones: connected already, or the owner connects them now
mark $P
if [ -z "$(devices audio)" ]; then
  echo; echo ">>> Connect your Bluetooth headphones at the desktop now and make them its sound output (2 minutes)."; echo
  step hw-device "devcb added .*\[8 sink" 120; step hw-a2dp 'audio recv CONNECTION_STATE_CHANGED a2dp ..:..:..:..:..:.. 0 2' 5
else
  grep -qE 'BT audio outputs .*\[8 sink' $O/hw-before.txt && echo "hw-device ok" >> $O/steps.txt
  grep -qE 'BT audio a2dp connected \[..:' $O/hw-before.txt && echo "hw-a2dp ok" >> $O/steps.txt
fi
HP=$(devices audio | head -1); echo "$HP" > $O/hw-headphones.txt
HD=/org/bluez/hci0/dev_${HP//:/_}; devices others $HD > $O/hw-others-before.txt
sleep 2; run hw-state $P audio 40; since > $O/hw-state.txt
# a tone, and while it plays what an app may ask for; nothing of it may change the desktop
sink > $O/hw-sink-before.txt
echo; echo ">>> A tone of 3 seconds plays now."; echo
run hw-ask $P tone,1000,ask,2500 40; since > $O/hw-ask.txt
sink > $O/hw-sink-after.txt; devices audio > $O/hw-audio-after-ask.txt
if [ -n "$HW_HEARD" ]; then heard=$HW_HEARD; else read -r -p ">>> Did you hear the tone in the headphones? [y/n] " heard < /dev/tty; fi
echo "$heard" > $O/hw-heard.txt
# the headphones go in the middle of a tone
mark $P; start hw-long $P/$P.Main --es url tone60000; step hw-long-started 'tone routed' 10
echo; echo ">>> A long tone plays. Switch the headphones off now, or disconnect them at the desktop (1 minute)."; echo
step hw-noisy 'audio recv AUDIO_BECOMING_NOISY' 70; step hw-removed "devcb removed .*\[8 sink" 10
step hw-disconnected 'audio recv CONNECTION_STATE_CHANGED a2dp ..:..:..:..:..:.. 2 0' 10; since > $O/hw-gone.txt
run hw-after $P audio 40; since > $O/hw-after.txt
world_stop
devices others $HD > $O/hw-others-after.txt
bz get-property org.bluez /org/bluez/hci0 org.bluez.Adapter1 Powered > $O/hw-powered-after.txt 2>&1

S=$O/hw-state.txt
chk "the headphones connected at the desktop are an output device of Android (TYPE_BLUETOOTH_A2DP, their name) and connected in the profile A2DP" "stepped hw-device && stepped hw-a2dp && grep -qE 'BT audio outputs .*\[8 sink' $S && grep -q \"BT audio a2dp connected \[$HP\] state 2\" $S"
chk "... no SCO audio and no SCO device of Android's; Android's media volume is its full one" "grep -q 'BT audio a2dpOn true scoOn false' $S && ! grep -qE 'BT audio (outputs|inputs) .*\[7 ' $S && grep -q 'music 15/15' $S"
chk "a tone plays to its end; preferred by the app for its track, the A2DP device is what Android routes the track to" "grep -q 'BT tone done frames 144000 .* error 0' $O/hw-ask.txt && grep -q 'BT ask preferred true' $O/hw-ask.txt && grep -qE 'BT ask routed \[8 sink' $O/hw-ask.txt"
chk "... and the owner heard it in the headphones" "grep -qix 'y\(es\)\?' $O/hw-heard.txt"
chk "what an app asks for changes nothing at the desktop: its default sink and the headphones' A2DP stream are as before, SCO is not on" "[ -s $O/hw-sink-before.txt ] && cmp -s $O/hw-sink-before.txt $O/hw-sink-after.txt && grep -qx \"$HP\" $O/hw-audio-after-ask.txt && grep -q 'BT ask sco on false' $O/hw-ask.txt && [ \$(grep -cE 'BT try a2dp (connect|disconnect|setActiveDevice) = false' $O/hw-ask.txt) = 3 ]"
chk "the headphones go in the middle of a tone: AUDIO_BECOMING_NOISY, the device is removed, the profile disconnected" "stepped hw-long-started && stepped hw-noisy && stepped hw-removed && stepped hw-disconnected && ! grep -qE 'BT audio outputs .*\[8 ' $O/hw-after.txt"
chk "... audioserver did not hang or restart" "! grep -aqE 'TimeCheck|audioserver.*(died|restart)|AudioFlinger.*died' $L"
chk "the desktop's other devices are as before (paired, connected); the adapter is on as before" "cmp -s $O/hw-others-before.txt $O/hw-others-after.txt && grep -q 'b true' $O/hw-powered-before.txt && grep -q 'b true' $O/hw-powered-after.txt"
world_end

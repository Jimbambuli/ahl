#!/bin/bash
# Smoke test "soundstart": the desktop has USB sound devices before the world starts, as with a webcam's microphone or a headset that stays plugged in:
# the world starts, and AudioService has them. On world.sh with a private PipeWire; its USB devices are null devices with their properties.
# usage: soundstart.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2"
world_pipewire
pactl load-module module-null-sink sink_name=webcam media.class=Audio/Source rate=48000 channels=2 sink_properties="device.bus=usb device.form_factor=webcam alsa.card=2 alsa.device=0 device.description=Webcam" > $O/modules.txt
pactl load-module module-null-sink sink_name=plug rate=48000 channels=2 sink_properties="device.bus=usb device.form_factor=headset alsa.card=3 alsa.device=0 device.description=Plug" >> $O/modules.txt
pactl set-default-sink out
world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0
connected() { grep -a 'audio devices: connected' $O/broker.log > $O/connected.txt; grep -q ' in card=2;.*"Webcam"' $O/connected.txt && grep -q ' out card=3;.*"Plug"' $O/connected.txt; }
await 30 connected
dumpsys audio > $O/audio.txt 2>&1
world_stop
chk "both USB devices that were there before the start reach AudioService" "connected && grep -aq 'card=2;' $O/audio.txt && grep -aq 'card=3;' $O/audio.txt"
chk "no crash" "! grep -aqE 'FATAL EXCEPTION|Fatal signal' $O/broker.log $L"
world_end

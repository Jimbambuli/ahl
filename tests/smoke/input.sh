#!/bin/bash
# Smoke test "input": game controllers in the device world (AHL 8.3 §7), on the driver world.sh in a desktop session of the
# test's own. The controllers are uinput devices (uinput.py: visible system-wide while the test runs, so clearly named, and
# destroyed at its end): an Xbox 360 pad (045e:028e, AOSP's Vendor_045e_Product_028e.kl) and a pad without a key layout of
# its own (Generic.kl); beside them devices that are the desktop's and never a reader's: a keyboard, a mouse and a
# keyboard's media keys (a joystick to EventHub: a numbered button and a volume axis). No event is ever written to those.
# A controller as the kernel's hid-playstation makes a DualSense (054c:0ce6, AOSP's key layout with its sensors, which requires
# that driver: without the kernel's configs it counts as there, frameworks-native-0043): the pad, its
# motion sensors and its touchpad, three nodes of one device; its lights and battery are files of the device in sysfs, here a
# directory of the test that the world's /sys/dev/char names for the pad's nodes (the LEDs and the battery as the driver names
# them). And a device that only vibrates.
# The broker's reader has AOSP's EventHub on /dev/input (aosp/vendor/ahl/input, frameworks-native-0033).
#  world 1, /dev/input a directory of the test with links to the devices' nodes: only the desktop's devices at the start
#    (the app, gamepad, lists no controller and none of them); a pad comes, a second one; the app started anew lists both
#    with their identity, sources and axes and plays their rumble; buttons, sticks, triggers and the hat as KeyEvent and
#    MotionEvent; the seat's keyboard focus on a window of another client (testlaunch): the button held is cancelled, the
#    stick centred, what is pressed meanwhile reaches no app, and after the focus is back the next button does; a pad
#    goes; then a pad's events in a native app (nattest: AInputQueue). The DualSense: one InputDevice of the pad and its motion
#    sensors (InputReader puts them together as on a device), the app lists the accelerometer and the gyroscope and gets the
#    accelerometer's events; the touchpad is the desktop's (a pointer: closed, nothing read); the pad's lights (the app sets
#    them, the files have the values) and its battery; the device that only vibrates is one of Android's, its vibrator plays.
#  world 2, the machine's own /dev/input as ahl binds it natively: the pad there at the start is listed, a pad
#    made while the app runs comes (its node gets its permissions from udev after its creation) and goes; none of the
#    machine's keyboards and pointers is a device of Android's, none of the desktop's test devices stays open.
# usage: input.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
trap "" PIPE   # the uinput helper may have ended (its time limit) before "quit"
P=io.github.jimbambuli.ahl.gamepad; N=io.github.jimbambuli.ahl.nattest; F=$T/own/bin/fakein; TAG=$$
rm -rf $O/dev $O/a-log; mkdir -p $O/dev/input; rm -f $O/ctl $O/nodes $O/a-* $O/b-*
mkfifo $O/ctl
python3 -I $B/uinput.py $O/nodes "ahl test gamepad $TAG:045e:028e" "ahl test gamepad generic $TAG:1209:7a77" "ahl test keyboard $TAG:1209:7a7a" \
  "ahl test mouse $TAG:1209:7a7b" "ahl test media keys $TAG:1209:7a7c" "ahl test pad ds $TAG:054c:0ce6" "ahl test pad ds motion $TAG:054c:0ce6" \
  "ahl test pad ds touchpad $TAG:054c:0ce6" "ahl test vibra $TAG:1209:7a7e" < $O/ctl > $O/uinput.log 2>&1 & UP=$!
exec 7> $O/ctl
for i in $(seq 200); do [ $(wc -l < $O/nodes) -ge 9 ] && break; kill -0 $UP 2>/dev/null || break; sleep 0.05; done
node() { sed -n "s/^$1 //p" $O/nodes; }   # INDEX: the device's event node
if [ -z "$(node 8)" ]; then echo "input: no uinput devices"; cat $O/uinput.log; exit 1; fi
# the DualSense's device in sysfs (its nodes' /sys/dev/char entries; every other entry is the machine's): the LEDs of
# hid-playstation (a multicolour light bar, five player LEDs) and its battery
S=$O/sys/hid/0003:054C:0CE6.AHL0; rm -rf $O/sys; mkdir -p $O/sys/char $S/power_supply/ps-controller-battery-ahl
for e in /sys/dev/char/*; do ln -s "$(readlink -f $e)" $O/sys/char/${e##*/}; done
for i in 5 6; do n=$(node $i); mkdir -p $S/input/input99$i/${n##*/}; ln -sfn $S/input/input99$i/${n##*/} $O/sys/char/$(stat -c %Hr:%Lr $n); done
L5=$S/leds/input995:rgb:indicator; mkdir -p $L5; echo 255 > $L5/max_brightness; echo 0 > $L5/brightness; echo red green blue > $L5/multi_index; echo 0 0 0 > $L5/multi_intensity
for p in 1 2 3 4 5; do mkdir -p $S/leds/input995:white:player-$p; echo 1 > $S/leds/input995:white:player-$p/max_brightness; echo 0 > $S/leds/input995:white:player-$p/brightness; done
echo 73 > $S/power_supply/ps-controller-battery-ahl/capacity; echo Discharging > $S/power_supply/ps-controller-battery-ahl/status
c() { echo "$*" >&7; sleep 0.15; }   # a line for uinput.py
link() { ln -s /run/ahl-test/evdev/$(basename $(node $1)) $O/dev/input/event-ahl$1; }   # INDEX: the device in world 1's /dev/input
activate() { python3 -I $B/appdrive.py $O $L $O $F $1 minimize:0 >> $O/drive.txt 2>&1; }   # RESOURCE-CLASS: the desktop activates its window
has() { grep -qE -- "$2" $1; }
# PACKAGE: Android's focus came to a window of it (WindowManager's log), its motion events are delivered from then on
afocus() { grep -cE "Focus entering [0-9a-f]+ $1/" $L; }
nfocus() { grep -c "event hub source: the seat's keyboard focus $1" $L; }
fds() { for p in $(pgrep -s $BW); do ls -l /proc/$p/fd 2>/dev/null; done | grep -oE '/event[0-9]+$' | sort -u | tr -d /; }   # the event nodes the world has open
padid() { applog $P | sed -n "s/^.*PAD \(list\|added\) id \([0-9]*\) \"$1\".*/\2/p" | tail -1; }   # NAME: the app's id of the device

# ---- world 1
link 2; link 3; link 4; link 7
world_start --dev-bind /dev/input /run/ahl-test/evdev --bind $O/dev/input /dev/input --ro-bind $O/sys/char /sys/dev/char
install_apks $B/gamepad.apk $B/nattest.apk
start none $P/.Main; waitfor 'PAD list id' 20; sleep 1; applog $P > $O/a-none.txt
link 0; waitfor "PAD added id [0-9]+ \"ahl test gamepad $TAG\"" 10
link 1; waitfor "PAD added id [0-9]+ \"ahl test gamepad generic $TAG\"" 10
link 5; link 6; waitfor "PAD added id [0-9]+ \"ahl test pad ds $TAG\"" 10
link 8; waitfor "PAD added id [0-9]+ \"ahl test vibra $TAG\"" 10
applog $P > $O/a-plug.txt
# the app anew: both pads there at its start; their rumble (the app's outputs: a one shot, both motors, a waveform cancelled)
sh activity force-stop $P >> $O/drive.txt 2>&1; nb=$(applog $P | wc -l); nf=$(nfocus "on a window"); na=$(afocus $P)
start both $P/.Main; waitfor 'PAD cancelled' 20 2
waitfor "the seat's keyboard focus on a window" 10 $((nf + 1)) || activate $P
await 15 eval "[ \$(afocus $P) -gt $na ]"
P0=$(padid "ahl test gamepad $TAG"); P1=$(padid "ahl test gamepad generic $TAG"); P5=$(padid "ahl test pad ds $TAG"); P8=$(padid "ahl test vibra $TAG")
: ${P0:=none} ${P1:=none} ${P5:=none} ${P8:=none}
c 0 key 304 1; c 0 key 304 0; c 0 abs 0 32767; c 0 abs 0 0; c 0 abs 2 255; c 0 abs 2 0; c 0 abs 5 255; c 0 abs 5 0
c 0 abs 3 -32768; c 0 abs 3 0; c 0 abs 16 1; c 0 abs 16 0; c 0 abs 17 -1; c 0 abs 17 0
c 1 key 304 1; c 1 key 304 0; c 1 abs 2 255; c 1 abs 2 0; c 1 abs 3 -32768; c 1 abs 3 0
waitfor "PAD motion ACTION_MOVE dev $P1 .*RX=-1.000" 5
# the DualSense's accelerometer: 1 g along X, -1 g along Y, 2 g along Z (and the gyroscope beside it)
c 6 abs 0 4000 1 -4000 2 8000 3 1000; c 6 abs 0 4096 1 -4096 2 8192 3 1024; waitfor 'PAD sensor event type 1 x 9.8 y -9.8 z 19.6' 5
(cd $S/leds; grep -r . .) > $O/a-leds.txt 2>&1
# the seat's keyboard focus on another client's window, a button and a stick held
c 0 key 305 1; c 0 abs 1 32767; waitfor "PAD motion ACTION_MOVE dev $P0 .* Y=1.000" 5
ne=$(nfocus elsewhere); na=$(applog $P | wc -l)
$T/own/bin/testlaunch $P > $O/launch.txt 2> $O/launch.log & LP=$!
for i in $(seq 50); do grep -q '^token ' $O/launch.txt && break; sleep 0.1; done
[ $(nfocus elsewhere) -gt $ne ] || activate testlaunch
waitfor "the seat's keyboard focus elsewhere" 10 $((ne + 1))
# the reader's reset (SYN_DROPPED) at the app: the button cancelled, the stick centred (ViewRootImpl drops that motion when
# Android's focus left the window first: focus events go before input in InputDispatcher's queue)
reset() { applog $P | tail -n +$((na + 1)) > $O/a-elsewhere.txt; has $O/a-elsewhere.txt "PAD key up KEYCODE_BUTTON_B .* flags 0x28" &&
  has $O/a-elsewhere.txt "PAD motion ACTION_MOVE dev $P0 source 0x1000010\$|Dropping event \(no window focus\):MotionEvent \{ action=ACTION_MOVE.* deviceId=$P0, source=0x1000010,"; }
await 10 reset
c 0 key 307 1; c 0 key 307 0; c 0 abs 4 32767; c 0 abs 4 0; c 0 key 305 0; c 0 abs 1 0
applog $P | tail -n +$((na + 1)) > $O/a-elsewhere.txt
nf=$(nfocus "on a window"); kill $LP; wait $LP 2>/dev/null
[ $(nfocus "on a window") -gt $nf ] || activate $P
waitfor "the seat's keyboard focus on a window" 10 $((nf + 1)); sleep 0.3
c 0 key 308 1; c 0 key 308 0; waitfor 'PAD key up KEYCODE_BUTTON_Y' 5
fds > $O/a-fds.txt
rm $O/dev/input/event-ahl1; waitfor "PAD removed id $P1" 10
applog $P | tail -n +$((nb + 1)) > $O/a-both.txt
# a native app
sh activity force-stop $P >> $O/drive.txt 2>&1; nf=$(nfocus "on a window")
start native $N/android.app.NativeActivity
waitfor "the seat's keyboard focus on a window" 10 $((nf + 1)) || activate $N
waitfor 'NAT cmd GAINED_FOCUS' 15; c 0 key 304 1; c 0 key 304 0; c 0 abs 0 32767; c 0 abs 0 0; c 0 abs 2 255; c 0 abs 2 0; c 0 abs 16 1; c 0 abs 16 0
waitfor 'NAT motion action 2 source 1000010 .* axes 0.00,0.00,0.00,1.00' 5
world_stop
for i in 5 6 7 8; do c del $i; done   # the machine's /dev/input of world 2 has the pads alone
mv $O/logcat.txt $O/a-logcat.txt; mv $O/broker.log $O/a-broker.log; mv $O/log $O/a-log
A=$O/a-both.txt; LA=$O/a-logcat.txt
chk "no game controller: the app lists the seat's devices alone, none of the desktop's evdev devices" "has $O/a-none.txt 'PAD list id [0-9]+ \"AHL Wayland pointer\"' && ! has $O/a-none.txt 'gamepad=true|joystick=true|ahl test'"
chk "... which EventHub closed before it read anything (the keyboard, the mouse, the media keys: a joystick to EventHub)" "has $LA '\"ahl test keyboard $TAG\" is the desktop.s: closed' && has $LA '\"ahl test mouse $TAG\" is the desktop.s: closed' && has $LA '\"ahl test media keys $TAG\" is the desktop.s: closed'"
chk "... and the world has their nodes not open, the pad's it has" "has $O/a-fds.txt \"^$(basename $(node 0))\\\$\" && ! has $O/a-fds.txt \"^($(basename $(node 2))|$(basename $(node 3))|$(basename $(node 4)))\\\$\""
chk "a controller's touchpad (a DualSense's) is the desktop's (a pointer): closed before anything was read, its node not open" "has $LA '\"ahl test pad ds touchpad $TAG\" is the desktop.s: closed' && ! has $O/a-fds.txt \"^$(basename $(node 7))\\\$\""
chk "a DualSense: its pad and its motion sensors one InputDevice (InputReader's sub-devices), the accelerometer and the gyroscope of its key layout" "has $A 'PAD list id $P5 \"ahl test pad ds $TAG\" 054c:0ce6 .* gamepad=true joystick=true' && has $A 'PAD sensor id $P5 \".*\" type 1\$' && has $A 'PAD sensor id $P5 \".*\" type 4\$' && has $O/a-fds.txt \"^$(basename $(node 6))\\\$\""
chk "... the accelerometer's events reach the app's listener (1 g, -1 g, 2 g in m/s^2)" "has $A 'PAD sensor listening true' && has $A 'PAD sensor event type 1 x 9.8 y -9.8 z 19.6'"
chk "... its lights: the light bar (RGB) and the player LEDs from sysfs, set by the app (the files have the values)" "has $A 'PAD lights id $P5 .*rgb true' && grep -q '^./input995:rgb:indicator/multi_intensity:255 128 0\$' $O/a-leds.txt"
chk "... its battery: present, 73 %, discharging (the driver's power_supply)" "has $A 'PAD battery id $P5 present true capacity 0.73 status 3'"
chk "a device that only vibrates is one of Android's: listed with its vibrators, which play" "has $A 'PAD list id $P8 \"ahl test vibra $TAG\" 1209:7a7e ' && has $A 'PAD vibrators id $P8 \[0, 1\] default true' && has $O/uinput.log 'ff 8 strong 32768 weak 32768 ms 300'"
chk "a pad comes while the app runs: onInputDeviceAdded with its identity" "has $O/a-plug.txt 'PAD added id [0-9]+ \"ahl test gamepad $TAG\" 045e:028e desc [0-9a-f]{40} sources 0x1000511 gamepad=true joystick=true controller 1 external true'"
chk "a second pad comes: controller 2, the axes of Generic.kl (flat from evdev)" "has $O/a-plug.txt 'PAD added id [0-9]+ \"ahl test gamepad generic $TAG\" 1209:7a77 .* controller 2 .* X\[-1.000..1.000 flat 0.0039'"
chk "both pads there at the app's start: the Xbox pad's sources, buttons and axes of its key layout (X flat 4096, ABS_Z as LTRIGGER 0..1)" "has $A 'PAD list id $P0 \"ahl test gamepad $TAG\" 045e:028e desc [0-9a-f]{40} sources 0x1000511 gamepad=true joystick=true controller [12] external true kbdtype 1 A=true' && has $A 'PAD list id $P0 .* X\[-1.000..1.000 flat 0.1250 fuzz 0.0005\]' && has $A 'PAD list id $P0 .* LTRIGGER\[0.000..1.000 flat 0.0000' && has $A 'PAD list id $P1 \"ahl test gamepad generic $TAG\" 1209:7a77'"
chk "a button: KeyEvent BUTTON_A down and up (gamepad source, FLAG_FROM_SYSTEM)" "has $A 'PAD key down KEYCODE_BUTTON_A scan 304 dev $P0 source 0x501 flags 0x8' && has $A 'PAD key up KEYCODE_BUTTON_A scan 304 dev $P0'"
chk "a stick: MotionEvent of the joystick source, X 1.0 (normalised), ABS_RX as Z -1.0" "has $A 'PAD motion ACTION_MOVE dev $P0 source 0x1000010 X=1.000' && has $A 'PAD motion ACTION_MOVE dev $P0 source 0x1000010( .*)? Z=-1.000'"
chk "the triggers: ABS_Z as LTRIGGER 1.0, ABS_RZ as RTRIGGER 1.0" "has $A 'PAD motion ACTION_MOVE dev $P0 source 0x1000010 .*LTRIGGER=1.000' && has $A 'PAD motion ACTION_MOVE dev $P0 source 0x1000010 .*RTRIGGER=1.000'"
chk "the hat: HAT_X 1.0, HAT_Y -1.0, and the D-pad keys ViewRootImpl makes of it for an app that takes no joystick events" "has $A 'PAD motion ACTION_MOVE dev $P0 source 0x1000010 .*HAT_X=1.000' && has $A 'PAD motion ACTION_MOVE dev $P0 source 0x1000010 .*HAT_Y=-1.000' && has $A 'PAD key down KEYCODE_DPAD_RIGHT'"
chk "the second pad's own events (Generic.kl: ABS_Z as Z, ABS_RX as RX)" "has $A 'PAD key down KEYCODE_BUTTON_A scan 304 dev $P1' && has $A 'PAD motion ACTION_MOVE dev $P1 source 0x1000010( .*)? Z=1.000' && has $A 'PAD motion ACTION_MOVE dev $P1 source 0x1000010 .*RX=-1.000'"
chk "rumble: two vibrators, a one shot with amplitude 128, both motors apart, a waveform cancelled" "has $A 'PAD vibrators id $P0 \[0, 1\] default true amplitude true' && has $O/uinput.log 'ff 0 strong 32768 weak 32768 ms 300' && has $O/uinput.log 'ff 0 strong 65280 weak 16384 ms 200' && has $O/uinput.log 'ff 0 stop'"
chk "the seat's keyboard focus leaves Android's windows: the button held is cancelled (FLAG_CANCELED), the stick centred" "has $O/a-elsewhere.txt 'PAD key up KEYCODE_BUTTON_B scan 305 dev $P0 source 0x501 flags 0x28' && has $O/a-elsewhere.txt 'PAD motion ACTION_MOVE dev $P0 source 0x1000010\$|Dropping event \(no window focus\):MotionEvent \{ action=ACTION_MOVE.* deviceId=$P0, source=0x1000010,'"
chk "... the D-pad keys ViewRootImpl repeats for the stick held end with it" "[ \$(grep -c 'PAD key down KEYCODE_DPAD_DOWN' $O/a-elsewhere.txt) -le 1 ]"
chk "... and a button and a stick used meanwhile reach no app" "! has $A 'KEYCODE_BUTTON_X| RZ='"
chk "... the next button after the focus is back does" "has $A 'PAD key down KEYCODE_BUTTON_Y scan 308 dev $P0'"
chk "a pad goes: onInputDeviceRemoved" "has $A 'PAD removed id $P1'"
chk "a native app (AInputQueue): the button, the stick, the trigger, the hat" "has $LA 'NAT key down code 96 scan 304 .* source 501 flags 8' && has $LA 'NAT motion action 2 source 1000010 .* axes 1.00,0.00,0.00,0.00' && has $LA 'NAT motion action 2 source 1000010 .* axes 0.00,0.00,1.00,0.00' && has $LA 'NAT motion action 2 source 1000010 .* axes 0.00,0.00,0.00,1.00'"
chk "no crash (world 1)" "! grep -aqE 'FATAL EXCEPTION|Fatal signal' $LA"

# ---- world 2: the machine's /dev/input
unset WH; world_start --dev-bind /dev/input /dev/input
install_apks $B/gamepad.apk
nf=$(nfocus "on a window"); na=$(afocus $P); start host $P/.Main; waitfor 'PAD cancelled' 20
waitfor "the seat's keyboard focus on a window" 10 $((nf + 1)) || activate $P
await 15 eval "[ \$(afocus $P) -gt $na ]"
c add "ahl test gamepad late $TAG:1209:7a7d"
waitfor "PAD added id [0-9]+ \"ahl test gamepad late $TAG\"" 10
P2=$(padid "ahl test gamepad late $TAG"); : ${P2:=none}
c 9 key 304 1; c 9 key 304 0; waitfor "PAD key up KEYCODE_BUTTON_A scan 304 dev $P2" 5
fds > $O/b-fds.txt
c del 9; waitfor "PAD removed id $P2" 10
applog $P > $O/b-app.txt
world_stop
A=$O/b-app.txt
chk "the machine's /dev/input: the pad there at the start is listed" "has $A 'PAD list id [0-9]+ \"ahl test gamepad $TAG\" 045e:028e .* gamepad=true joystick=true'"
chk "... a pad made while the app runs comes (its node's permissions come after its creation), its button arrives, it goes" "has $A 'PAD added id $P2 \"ahl test gamepad late $TAG\" 1209:7a7d' && has $A 'PAD key down KEYCODE_BUTTON_A scan 304 dev $P2' && has $A 'PAD removed id $P2'"
chk "... none of the machine's keyboards and pointers is a device of Android's (beside the seat's and the virtual keyboard: game controllers only)" "[ \$(grep -E 'PAD (list|added) id' $A | grep -vE 'gamepad=true|joystick=true' | grep -cvE '\"(AHL Wayland pointer|AHL Wayland keyboard|AHL Wayland gestures|AHL Wayland touch screen|AHL Wayland relative pointer|AHL key mapping|Virtual)\"') = 0 ] && ! has $A 'ahl test (keyboard|mouse|media keys)'"
chk "... and the desktop's test devices are not open in the world, the pads are" "has $O/b-fds.txt \"^$(basename $(node 0))\\\$\" && has $O/b-fds.txt \"^$(basename $(node 9))\\\$\" && ! has $O/b-fds.txt \"^($(basename $(node 2))|$(basename $(node 3))|$(basename $(node 4)))\\\$\""
chk "... and the app's own sandbox has no /dev/input (the nodes are the input service's alone)" "has $A 'PAD sandbox /dev/input none' && ! has $A 'PAD sandbox /dev/input there'"
chk "no crash (world 2)" "! grep -aqE 'FATAL EXCEPTION|Fatal signal' $L"
echo quit >&7; exec 7>&-; wait $UP; cat $O/uinput.log >> $O/drive.txt
chk "the test's devices are gone" "grep -q 'uinput: 10 devices destroyed' $O/uinput.log && ! grep -q 'ahl test .* $TAG' /proc/bus/input/devices"
world_end

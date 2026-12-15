#!/bin/bash
# Smoke test "input": game controllers in the device world (AHL 8.3 §7), on the driver world.sh in a desktop session of the
# test's own. The controllers are uinput devices (uinput.py: visible system-wide while the test runs, so clearly named, and
# destroyed at its end): an Xbox 360 pad (045e:028e, AOSP's Vendor_045e_Product_028e.kl) and a pad without a key layout of
# its own (Generic.kl); beside them devices that are the desktop's and never a reader's: a keyboard, a mouse and a
# keyboard's media keys (a joystick to EventHub: a numbered button and a volume axis). No event is ever written to those.
# The broker's reader has AOSP's EventHub on /dev/input (aosp/vendor/ahl/input, frameworks-native-0033).
#  world 1, /dev/input a directory of the test with links to the devices' nodes: only the desktop's devices at the start
#    (the app, gamepad, lists no controller and none of them); a pad comes, a second one; the app started anew lists both
#    with their identity, sources and axes and plays their rumble; buttons, sticks, triggers and the hat as KeyEvent and
#    MotionEvent; the seat's keyboard focus on a window of another client (testlaunch): the button held is cancelled, the
#    stick centred, what is pressed meanwhile reaches no app, and after the focus is back the next button does; a pad
#    goes; then a pad's events in a native app (nattest: AInputQueue).
#  world 2, the machine's own /dev/input as apk-starter binds it natively: the pad there at the start is listed, a pad
#    made while the app runs comes (its node gets its permissions from udev after its creation) and goes; none of the
#    machine's keyboards and pointers is a device of Android's, none of the desktop's test devices stays open.
# usage: input.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
trap "" PIPE   # the uinput helper may have ended (its time limit) before "quit"
P=io.github.jimbambuli.ahl.gamepad; N=io.github.jimbambuli.ahl.nattest; F=$T/own/bin/fakein; TAG=$$
rm -rf $O/dev $O/a-log; mkdir -p $O/dev/input; rm -f $O/ctl $O/nodes $O/a-* $O/b-*
mkfifo $O/ctl
python3 -I $B/uinput.py $O/nodes "ahl test gamepad $TAG:045e:028e" "ahl test gamepad generic $TAG:1209:7a77" "ahl test keyboard $TAG:1209:7a7a" \
  "ahl test mouse $TAG:1209:7a7b" "ahl test media keys $TAG:1209:7a7c" < $O/ctl > $O/uinput.log 2>&1 & UP=$!
exec 7> $O/ctl
for i in $(seq 200); do [ $(wc -l < $O/nodes) -ge 5 ] && break; kill -0 $UP 2>/dev/null || break; sleep 0.05; done
node() { sed -n "s/^$1 //p" $O/nodes; }   # INDEX: the device's event node
if [ -z "$(node 4)" ]; then echo "input: no uinput devices"; cat $O/uinput.log; exit 1; fi
c() { echo "$*" >&7; sleep 0.15; }   # a line for uinput.py
link() { ln -s /run/ahl-test/evdev/$(basename $(node $1)) $O/dev/input/event-ahl$1; }   # INDEX: the device in world 1's /dev/input
activate() { python3 -I $B/appdrive.py $O $L $O $F $1 minimize:0 >> $O/drive.txt 2>&1; }   # RESOURCE-CLASS: the desktop activates its window
nfocus() { grep -c "event hub source: the seat's keyboard focus $1" $L; }
fds() { for p in $(pgrep -s $BW); do ls -l /proc/$p/fd 2>/dev/null; done | grep -oE '/event[0-9]+$' | sort -u | tr -d /; }   # the event nodes the world has open
padid() { applog $P | sed -n "s/^.*PAD \(list\|added\) id \([0-9]*\) \"$1\".*/\2/p" | tail -1; }   # NAME: the app's id of the device

# ---- world 1
link 2; link 3; link 4
world_start --dev-bind /dev/input /run/ahl-test/evdev --bind $O/dev/input /dev/input
install_apks $B/gamepad.apk $B/nattest.apk
start none $P/.Main; waitfor 'PAD list id' 20; sleep 1; applog $P > $O/a-none.txt
link 0; waitfor "PAD added id [0-9]+ \"ahl test gamepad $TAG\"" 10
link 1; waitfor "PAD added id [0-9]+ \"ahl test gamepad generic $TAG\"" 10
applog $P > $O/a-plug.txt
# the app anew: both pads there at its start; their rumble (the app's outputs: a one shot, both motors, a waveform cancelled)
sh activity force-stop $P >> $O/drive.txt 2>&1; nb=$(applog $P | wc -l); nf=$(nfocus "on a window")
start both $P/.Main; waitfor 'PAD cancelled' 20 2
waitfor "the seat's keyboard focus on a window" 10 $((nf + 1)) || activate $P
P0=$(padid "ahl test gamepad $TAG"); P1=$(padid "ahl test gamepad generic $TAG"); : ${P0:=none} ${P1:=none}
c 0 key 304 1; c 0 key 304 0; c 0 abs 0 32767; c 0 abs 0 0; c 0 abs 2 255; c 0 abs 2 0; c 0 abs 5 255; c 0 abs 5 0
c 0 abs 3 -32768; c 0 abs 3 0; c 0 abs 16 1; c 0 abs 16 0; c 0 abs 17 -1; c 0 abs 17 0
c 1 key 304 1; c 1 key 304 0; c 1 abs 2 255; c 1 abs 2 0; c 1 abs 3 -32768; c 1 abs 3 0
waitfor "PAD motion ACTION_MOVE dev $P1 .*RX=-1.000" 5
# the seat's keyboard focus on another client's window, a button and a stick held
c 0 key 305 1; c 0 abs 1 32767; waitfor "PAD motion ACTION_MOVE dev $P0 .* Y=1.000" 5
ne=$(nfocus elsewhere); na=$(applog $P | wc -l)
$T/own/bin/testlaunch $P > $O/launch.txt 2> $O/launch.log & LP=$!
for i in $(seq 50); do grep -q '^token ' $O/launch.txt && break; sleep 0.1; done
[ $(nfocus elsewhere) -gt $ne ] || activate testlaunch
waitfor "the seat's keyboard focus elsewhere" 10 $((ne + 1)); sleep 0.5
c 0 key 307 1; c 0 key 307 0; c 0 abs 4 32767; c 0 abs 4 0; c 0 key 305 0; c 0 abs 1 0; sleep 0.5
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
sleep 1; c 0 key 304 1; c 0 key 304 0; c 0 abs 0 32767; c 0 abs 0 0; c 0 abs 2 255; c 0 abs 2 0; c 0 abs 16 1; c 0 abs 16 0
waitfor 'NAT motion action 2 source 1000010 .* axes 0.00,0.00,0.00,1.00' 5
world_stop
mv $O/logcat.txt $O/a-logcat.txt; mv $O/broker.log $O/a-broker.log; mv $O/log $O/a-log
A=$O/a-both.txt; LA=$O/a-logcat.txt
has() { grep -qE -- "$2" $1; }
chk "no game controller: the app lists the seat's devices alone, none of the desktop's evdev devices" "has $O/a-none.txt 'PAD list id [0-9]+ \"AHL Wayland pointer\"' && ! has $O/a-none.txt 'gamepad=true|joystick=true|ahl test'"
chk "... which EventHub closed before it read anything (the keyboard, the mouse, the media keys: a joystick to EventHub)" "has $LA '\"ahl test keyboard $TAG\" is the desktop.s: closed' && has $LA '\"ahl test mouse $TAG\" is the desktop.s: closed' && has $LA '\"ahl test media keys $TAG\" is the desktop.s: closed'"
chk "... and the world has their nodes not open, the pad's it has" "has $O/a-fds.txt \"^$(basename $(node 0))\\\$\" && ! has $O/a-fds.txt \"^($(basename $(node 2))|$(basename $(node 3))|$(basename $(node 4)))\\\$\""
chk "a pad comes while the app runs: onInputDeviceAdded with its identity" "has $O/a-plug.txt 'PAD added id [0-9]+ \"ahl test gamepad $TAG\" 045e:028e desc [0-9a-f]{40} sources 0x1000511 gamepad=true joystick=true controller 1 external true'"
chk "a second pad comes: controller 2, the axes of Generic.kl (flat from evdev)" "has $O/a-plug.txt 'PAD added id [0-9]+ \"ahl test gamepad generic $TAG\" 1209:7a77 .* controller 2 .* X\[-1.000..1.000 flat 0.0039'"
chk "both pads there at the app's start: the Xbox pad's sources, buttons and axes of its key layout (X flat 4096, ABS_Z as LTRIGGER 0..1)" "has $A 'PAD list id $P0 \"ahl test gamepad $TAG\" 045e:028e desc [0-9a-f]{40} sources 0x1000511 gamepad=true joystick=true controller [12] external true kbdtype 1 A=true' && has $A 'PAD list id $P0 .* X\[-1.000..1.000 flat 0.1250 fuzz 0.0005\]' && has $A 'PAD list id $P0 .* LTRIGGER\[0.000..1.000 flat 0.0000' && has $A 'PAD list id $P1 \"ahl test gamepad generic $TAG\" 1209:7a77'"
chk "a button: KeyEvent BUTTON_A down and up (gamepad source, FLAG_FROM_SYSTEM)" "has $A 'PAD key down KEYCODE_BUTTON_A scan 304 dev $P0 source 0x501 flags 0x8' && has $A 'PAD key up KEYCODE_BUTTON_A scan 304 dev $P0'"
chk "a stick: MotionEvent of the joystick source, X 1.0 (normalised), ABS_RX as Z -1.0" "has $A 'PAD motion ACTION_MOVE dev $P0 source 0x1000010 X=1.000' && has $A 'PAD motion ACTION_MOVE dev $P0 source 0x1000010( .*)? Z=-1.000'"
chk "the triggers: ABS_Z as LTRIGGER 1.0, ABS_RZ as RTRIGGER 1.0" "has $A 'PAD motion ACTION_MOVE dev $P0 source 0x1000010 .*LTRIGGER=1.000' && has $A 'PAD motion ACTION_MOVE dev $P0 source 0x1000010 .*RTRIGGER=1.000'"
chk "the hat: HAT_X 1.0, HAT_Y -1.0, and the D-pad keys ViewRootImpl makes of it for an app that takes no joystick events" "has $A 'PAD motion ACTION_MOVE dev $P0 source 0x1000010 .*HAT_X=1.000' && has $A 'PAD motion ACTION_MOVE dev $P0 source 0x1000010 .*HAT_Y=-1.000' && has $A 'PAD key down KEYCODE_DPAD_RIGHT'"
chk "the second pad's own events (Generic.kl: ABS_Z as Z, ABS_RX as RX)" "has $A 'PAD key down KEYCODE_BUTTON_A scan 304 dev $P1' && has $A 'PAD motion ACTION_MOVE dev $P1 source 0x1000010( .*)? Z=1.000' && has $A 'PAD motion ACTION_MOVE dev $P1 source 0x1000010 .*RX=-1.000'"
chk "rumble: two vibrators, a one shot with amplitude 128, both motors apart, a waveform cancelled" "has $A 'PAD vibrators id $P0 \[0, 1\] default true amplitude true' && has $O/uinput.log 'ff 0 strong 32768 weak 32768 ms 300' && has $O/uinput.log 'ff 0 strong 65280 weak 16384 ms 200' && has $O/uinput.log 'ff 0 stop'"
chk "the seat's keyboard focus leaves Android's windows: the button held is cancelled (FLAG_CANCELED), the stick centred" "has $O/a-elsewhere.txt 'PAD key up KEYCODE_BUTTON_B scan 305 dev $P0 source 0x501 flags 0x28' && has $O/a-elsewhere.txt 'PAD motion ACTION_MOVE dev $P0 source 0x1000010\$'"
chk "... the D-pad keys ViewRootImpl repeats for the stick held end with it" "[ \$(grep -c 'PAD key down KEYCODE_DPAD_DOWN' $O/a-elsewhere.txt) -le 1 ]"
chk "... and a button and a stick used meanwhile reach no app" "! has $A 'KEYCODE_BUTTON_X| RZ='"
chk "... the next button after the focus is back does" "has $A 'PAD key down KEYCODE_BUTTON_Y scan 308 dev $P0'"
chk "a pad goes: onInputDeviceRemoved" "has $A 'PAD removed id $P1'"
chk "a native app (AInputQueue): the button, the stick, the trigger, the hat" "has $LA 'NAT key down code 96 scan 304 .* source 501 flags 8' && has $LA 'NAT motion action 2 source 1000010 .* axes 1.00,0.00,0.00,0.00' && has $LA 'NAT motion action 2 source 1000010 .* axes 0.00,0.00,1.00,0.00' && has $LA 'NAT motion action 2 source 1000010 .* axes 0.00,0.00,0.00,1.00'"
chk "no crash (world 1)" "! grep -aqE 'FATAL EXCEPTION|Fatal signal' $LA"

# ---- world 2: the machine's /dev/input
unset WH; world_start --dev-bind /dev/input /dev/input
install_apks $B/gamepad.apk
nf=$(nfocus "on a window"); start host $P/.Main; waitfor 'PAD cancelled' 20
waitfor "the seat's keyboard focus on a window" 10 $((nf + 1)) || activate $P
c add "ahl test gamepad late $TAG:1209:7a7d"
waitfor "PAD added id [0-9]+ \"ahl test gamepad late $TAG\"" 10
P2=$(padid "ahl test gamepad late $TAG"); : ${P2:=none}
c 5 key 304 1; c 5 key 304 0; waitfor "PAD key up KEYCODE_BUTTON_A scan 304 dev $P2" 5
fds > $O/b-fds.txt
c del 5; waitfor "PAD removed id $P2" 10
applog $P > $O/b-app.txt
world_stop
A=$O/b-app.txt
chk "the machine's /dev/input: the pad there at the start is listed" "has $A 'PAD list id [0-9]+ \"ahl test gamepad $TAG\" 045e:028e .* gamepad=true joystick=true'"
chk "... a pad made while the app runs comes (its node's permissions come after its creation), its button arrives, it goes" "has $A 'PAD added id $P2 \"ahl test gamepad late $TAG\" 1209:7a7d' && has $A 'PAD key down KEYCODE_BUTTON_A scan 304 dev $P2' && has $A 'PAD removed id $P2'"
chk "... none of the machine's keyboards and pointers is a device of Android's (beside the seat's and the virtual keyboard: game controllers only)" "[ \$(grep -E 'PAD (list|added) id' $A | grep -vE 'gamepad=true|joystick=true' | grep -cvE '\"(AHL Wayland pointer|Virtual)\"') = 0 ] && ! has $A 'ahl test (keyboard|mouse|media keys)'"
chk "... and the desktop's test devices are not open in the world, the pads are" "has $O/b-fds.txt \"^$(basename $(node 0))\\\$\" && has $O/b-fds.txt \"^$(basename $(node 5))\\\$\" && ! has $O/b-fds.txt \"^($(basename $(node 2))|$(basename $(node 3))|$(basename $(node 4)))\\\$\""
chk "... and the app's own sandbox has no /dev/input (the nodes are the input service's alone)" "has $A 'PAD sandbox /dev/input none' && ! has $A 'PAD sandbox /dev/input there'"
chk "no crash (world 2)" "! grep -aqE 'FATAL EXCEPTION|Fatal signal' $L"
echo quit >&7; exec 7>&-; wait $UP; cat $O/uinput.log >> $O/drive.txt
chk "the test's devices are gone" "grep -q 'uinput: 6 devices destroyed' $O/uinput.log && ! grep -q 'ahl test .* $TAG' /proc/bus/input/devices"
world_end

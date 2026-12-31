#!/bin/bash
# Smoke test "keylocks": Num Lock and Caps Lock are the desktop's (set before an app has the focus, toggled in it and in another window), and a key held over a change of
# windows stays down in none. The device world with a test desktop session (world.sh; AHL_TEST_COMPOSITOR=mutter: GNOME's), keys into hello's text field.
# usage: keylocks.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.hello; NUM=69 CAPS=58 KP0=82 A=30 CTRL=29 SHIFT=42 ALT=56 META=125
world_start; install_apks $B/hello.apk
start hello $P/.Main; waitfor 'HELLO window focus true' 30; input abs 5 5 sleep 100
nfocus() { grep -c "event hub source: the seat's keyboard focus $1" $L; }
more() { [ $(nfocus "$1") -gt $2 ]; }
activate() { [ "$AHL_TEST_COMPOSITOR" = mutter ] || python3 -I $B/appdrive.py $O $L $O $T/own/bin/fakein $1 minimize:0 >> $O/drive.txt 2>&1; }
# another window of the desktop has the keyboard; back: it is gone, the app has it
out() { local n=$(nfocus elsewhere); $T/own/bin/testlaunch $P >> $O/launch.txt 2>&1 & LP=$!; await 3 more elsewhere $n || activate testlaunch; await 10 more elsewhere $n || echo "out: no focus" >> $O/drive.txt; sleep 0.5; }
back() { local n=$(nfocus "on a window"); kill $LP; wait $LP 2> /dev/null; await 3 more "on a window" $n || activate $P; await 10 more "on a window" $n || echo "back: no focus" >> $O/drive.txt; sleep 1; }
press() { local k a=(); for k; do a+=(key $k 1 sleep 40 key $k 0 sleep 60); done; input "${a[@]}"; }
field() { grep -a 'HELLO text "' $L | tail -1 | sed 's/^.*HELLO text "\(.*\)".*$/\1/'; }
# typed WANTED STEPS: what the keys added to the field, in GOT
typed() { local w=$1 f=$(field); shift; "$@"; [ -z "$w" ] || await 5 is "$f$w"; sleep 0.5; GOT=$(field); GOT=${GOT#"$f"}; echo "typed '$GOT' wanted '$w': $*" >> $O/typed.txt; }
is() { [ "$(field)" = "$1" ]; }
# held KEYS -- CMD: CMD while the keys are down (one client of KWin's: its keys end with it)
held() { local k d=() u=(); while [ "$1" != -- ]; do d+=(key $1 1 sleep 40); u+=(key $1 0 sleep 40); shift; done; shift
  if [ "$AHL_TEST_COMPOSITOR" = mutter ]; then input "${d[@]}"; "$@"; input "${u[@]}"; return; fi
  rm -f $O/down $O/up; input "${d[@]}" mark $O/down until $O/up 60000 "${u[@]}" & local h=$!; await 10 test -e $O/down; "$@"; touch $O/up; wait $h; }

: > $O/typed.txt; tap EditText#1; waitfor 'HELLO edit focus true' 10; sleep 1
typed a press $A; R0=$GOT
out; press $NUM $CAPS; back
typed 0A press $KP0 $A; R1=$GOT
typed a input key $SHIFT 1 sleep 40 key $A 1 sleep 40 key $A 0 sleep 40 key $SHIFT 0 sleep 40; R2=$GOT
typed a press $CAPS $A; R3=$GOT
typed "" press $NUM $KP0; R4=$GOT
typed 0A press $NUM $CAPS $KP0 $A; R5=$GOT
typed aA input key $CAPS 1 key $CAPS 0 key $A 1 key $A 0 key $CAPS 1 key $CAPS 0 key $A 1 key $A 0; R6=$GOT
out; press $NUM $CAPS; back
typed a press $KP0 $A; R7=$GOT
out; press $NUM; back
typed 0a press $KP0 $A; R8=$GOT
typed a press $A; R9=$GOT
H1=; for k in $CTRL $SHIFT $ALT $META; do held $k -- out; back; typed a press $A; H1+=$GOT; done
H2=; for k in $CTRL $SHIFT $ALT $META; do out; held $k -- back; typed a press $A; H2+=$GOT; done
out; typed "" held $A -- back; H3=$GOT; typed a press $A; H4=$GOT
out; typed "" held $CAPS -- back; H5=$GOT; typed A press $A; H6=$GOT; typed a press $CAPS $A; H7=$GOT
dumpsys input > $O/input.txt
world_stop
chk "the field takes a key of the desktop's keyboard" "[ '$R0' = a ]"
chk "Num Lock and Caps Lock turned on before the app has the focus: 0A (got '$R1')" "[ '$R1' = 0A ]"
chk "... Shift with Caps Lock: a (got '$R2')" "[ '$R2' = a ]"
chk "Caps Lock off in the app, once: a (got '$R3')" "[ '$R3' = a ]"
chk "Num Lock off in the app: the keypad types nothing (got '$R4')" "[ -z '$R4' ]"
chk "both on again in the app: 0A (got '$R5')" "[ '$R5' = 0A ]"
chk "Caps Lock pressed twice without a pause, a letter after each: aA (got '$R6')" "[ '$R6' = aA ]"
chk "both off in another window: a (got '$R7')" "[ '$R7' = a ]"
chk "Num Lock on in another window: 0a (got '$R8')" "[ '$R8' = 0a ]"
chk "... and it stays so: a (got '$R9')" "[ '$R9' = a ]"
chk "Ctrl, Shift, Alt, Meta each held on leaving the app, let go elsewhere: up when it is back (got '$H1')" "[ '$H1' = aaaa ]"
chk "... each held on coming back, let go in the app: it does nothing and is up (got '$H2')" "[ '$H2' = aaaa ]"
chk "a letter held on coming back types nothing, the next press does (got '$H3', '$H4')" "[ -z '$H3' ] && [ '$H4' = a ]"
chk "Caps Lock pressed elsewhere and let go in the app: on, and off with the next press (got '$H6', '$H7')" "[ -z '$H5' ] && [ '$H6' = A ] && [ '$H7' = a ]"
chk "every change of windows reached Android" "! grep -q 'no focus' $O/drive.txt"
world_end

#!/bin/bash
# Smoke test "softkeyboard": the desktop's on-screen keyboard makes a maximized window lower while its user types (KWin maximizing every window as a phone's shell does, 480x1000; the
# keyboard is panel.py's panel): the app is laid out above it, but not made again, so what was typed stays, as on a device. Without a text field the same size is the window's own.
# usage: softkeyboard.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.hello; rm -f $O/steps.txt; export WORLD_OUTPUT=480x1000; mkdir -p $XDG_CONFIG_HOME
printf '[General]\ncount=1\nrules=all\n\n[all]\nDescription=all\ntypes=1\nmaximizehoriz=true\nmaximizehorizrule=3\nmaximizevert=true\nmaximizevertrule=3\n' > $XDG_CONFIG_HOME/kwinrulesrc
WORLD_MAX_S=280 world_start
mkfifo $O/panel.in; only_std python3 -I $B/panel.py < $O/panel.in > $O/panel.txt 2>&1 & PP=$!; exec 8> $O/panel.in
panel() { local n=$(grep -c '^done' $O/panel.txt); echo "$*" >&8; await 10 panel_done $((n + 1)); }
panel_done() { [ $(grep -c '^done' $O/panel.txt) -ge $1 ]; }
size() { grep -aoE "hwc3-wayland: task $1 at [0-9,]+ [0-9]+x[0-9]+" $L | tail -1 | awk '{print $NF}'; }
sized() { [ "$(size $1)" = $2 ]; }
made() { applog $P | grep -ac 'HELLO onCreate'; }
typed() { applog $P | sed -n 's/.*HELLO text "\(.*\)".*/\1/p' | tail -1; }
conf() { dumpsys activity activities | grep -A40 "Hist .*$P" | grep -m1 -oE 'CurrentConfiguration=.*' | grep -oE 'w[0-9]+dp h[0-9]+dp'; }
# NAME: the window's size, how often the activity was made, what its field has once more was typed, its configuration's size
step() { sleep 2; sh input text $2; sleep 1; echo "$1 $(size $T1) made $(($(made) - M)) typed $(typed) conf $(conf)" >> $O/steps.txt; }
seat_held   # KWin gives a text field its text input with the keyboard's focus
install_apks $B/hello.apk; start hello $P/.Main
waitfor "hwc3-wayland: keyboard focus on task" 20; T1=$(grep -aoE 'hwc3-wayland: keyboard focus on task [0-9]+' $L | tail -1 | grep -oE '[0-9]+$'); sleep 3
panel bottom 360; sleep 3; panel off; sleep 3   # (KWin's rule gives the new window its own size once more: from here on it is as large as the screen)
M=$(made); FULL=$(size $T1); W=${FULL%x*} HT=${FULL#*x}
step begun a; waitfor "hwc3-wayland: text input enabled on task $T1" 10   # the first key gives the field the focus
panel bottom 360; await 10 sized $T1 ${W}x$((HT - 360)); step shown b
panel off; await 10 sized $T1 $FULL; step gone c
panel bottom 360; await 10 sized $T1 ${W}x$((HT - 360)); step again d
panel left 100; await 10 sized $T1 $((W - 100))x$((HT - 360)); sleep 2; echo "narrower $(size $T1) made $(($(made) - M)) conf $(conf)" >> $O/steps.txt
panel off; await 10 sized $T1 $FULL; sleep 3
sh activity broadcast -a $P.INPUT_TYPE -p $P --ei type 0 > $O/broadcast.txt 2>&1; waitfor 'hwc3-wayland: text input disabled' 10; sleep 1; M=$(made)
panel bottom 360; await 10 sized $T1 ${W}x$((HT - 360)); sleep 2; echo "untyped $(size $T1) made $(($(made) - M)) conf $(conf)" >> $O/steps.txt
exec 8>&-; wait $PP
world_stop
is() { grep "^$1 " $O/steps.txt; }
st() { grep -qE "^$1\$" $O/steps.txt; }
LOW=${W}x$((HT - 360)) CF="w[0-9]+dp h$(is begun | grep -oE '[0-9]+dp$')"
chk "the desktop's keyboard panel makes the maximized window lower ($(is shown))" "[ -n '$FULL' ] && st 'shown $LOW .*'"
chk "... the activity stays, with what was typed" "st 'shown .* made 0 typed ab conf .*'"
chk "... its configuration is the one without the keyboard, as on a device" "st 'shown .* conf $CF'"
chk "the keyboard gone: the window's size again, the activity and its text stay ($(is gone))" "st 'gone $FULL made 0 typed abc conf $CF'"
chk "... and shown once more ($(is again))" "st 'again $LOW made 0 typed abcd conf $CF'"
chk "a window that also gets narrower has its own configuration ($(is narrower))" "st 'narrower $((W - 100))x$((HT - 360)) .*' && ! st 'narrower .* conf .* ${CF##* }'"
chk "without a text field the lower window is its new size, the activity made again for it ($(is untyped))" "st 'untyped $LOW made [1-9][0-9]* conf .*' && ! st 'untyped .* conf $CF'"
world_end

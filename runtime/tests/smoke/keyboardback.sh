#!/bin/bash
# Smoke test "keyboardback": Back while the desktop's on-screen keyboard is open closes that, as on a device; the next one is the app's. The keyboard is panel.py's, there while a text field has
# the desktop's text input (KWin maximizing every window as a phone's shell does, 480x1000). For an app with OnBackInvokedCallback and one with KEYCODE_BACK; a field that takes Back
# before the input method keeps it. Without a keyboard, and in a window that is lower for another reason, Back stays the app's.
# usage: keyboardback.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
Q=io.github.jimbambuli.ahl.field; rm -f $O/steps.txt; export WORLD_OUTPUT=480x1000; mkdir -p $XDG_CONFIG_HOME
printf '[General]\ncount=1\nrules=all\n\n[all]\nDescription=all\ntypes=1\nmaximizehoriz=true\nmaximizehorizrule=3\nmaximizevert=true\nmaximizevertrule=3\n' > $XDG_CONFIG_HOME/kwinrulesrc
WORLD_MAX_S=340 world_start
mkfifo $O/panel.in; exec 8<> $O/panel.in   # (open for both: it stays while no panel reads it)
size() { grep -aoE "hwc3-wayland: task $T1 at [0-9,]+ [0-9]+x[0-9]+" $L | tail -1 | awk '{print $NF}'; }
sized() { [ "$(size)" = $1 ]; }
pages() { applog $Q | grep -ac "PAGE $1"; }
typed() { applog $Q | sed -n 's/.*PAGE text "\(.*\)".*/\1/p' | tail -1; }
page() { M=$(pages onCreate) D=$(pages onDestroy) E=$(pages 'Back before'); sh activity start-activity -W -n $Q/$1 "${@:2}" > $O/start-page.txt 2>&1; await 10 more onCreate $M; }
more() { [ $(pages "$1") -gt $2 ]; }
gone() { more onDestroy $D; }
keyboard() { only_std python3 -I $B/panel.py "$@" < $O/panel.in > $O/panel-$((++K)).txt 2>&1 & PP=$!; sleep 1; }
without() { kill $PP; wait $PP; await 10 sized $FULL; sleep 1; }
# NAME: the window's size, whether the page is still there, its text, how often its field saw Back before the input method
step() { sleep 2; echo "$1 $(size) gone $(($(pages onDestroy) - D)) typed $(typed) before $(($(pages 'Back before') - E))" >> $O/steps.txt; }
install_apks $B/field.apk; start field $Q/android.app.Activity
waitfor "hwc3-wayland: keyboard focus on task" 20; T1=$(grep -aoE 'hwc3-wayland: keyboard focus on task [0-9]+' $L | tail -1 | grep -oE '[0-9]+$'); sleep 3
keyboard; echo "bottom 360" >&8; sleep 3; echo off >&8; sleep 3   # (KWin's rule gives the new window its own size once more: from here on it is as large as the screen)
FULL=$(size) LOW=${FULL%x*}x$((${FULL#*x} - 360)); without
for a in Page Old; do
  page .$a; text a; sleep 1; key 4; await 10 gone; step $a-none
  keyboard $L 360 200 100; page .$a; await 10 sized $LOW; text b; step $a-open
  key 4; await 10 sized $FULL; step $a-back
  text c; step $a-closed
  tap 'Page$1' $Q; await 10 sized $LOW; text d; step $a-tapped
  key 4; await 10 sized $FULL; sleep 1; key 4; await 10 gone; step $a-twice; without
done
keyboard $L 360 200 100; page .Old --ez takes true; await 10 sized $LOW; text e; sleep 1; key 4; step takes; without
sh activity force-stop $Q; sleep 1; start field $Q/android.app.Activity; sleep 3; T1=$(grep -aoE 'hwc3-wayland: keyboard focus on task [0-9]+' $L | tail -1 | grep -oE '[0-9]+$'); await 10 sized $FULL
keyboard; page .Page; text f; sleep 1; echo "bottom 360" >&8; await 10 sized $LOW; key 4; step low-first; key 4; await 10 gone; step low-second; without
exec 8>&-
world_stop
is() { grep "^$1 " $O/steps.txt; }
st() { grep -qE "^$1\$" $O/steps.txt; }
for a in Page Old; do
  chk "$a: without an on-screen keyboard Back is the app's ($(is $a-none))" "st '$a-none $FULL gone 1 typed a before .*'"
  chk "... the keyboard comes with the field ($(is $a-open))" "st '$a-open $LOW gone 0 typed b before 0'"
  chk "... Back closes it; the page and its text stay ($(is $a-back))" "st '$a-back $FULL gone 0 typed b before .*'"
  chk "... what is typed then comes in, without the keyboard ($(is $a-closed))" "st '$a-closed $FULL gone 0 typed bc before .*'"
  chk "... a tap into the field brings it again ($(is $a-tapped))" "st '$a-tapped $LOW gone 0 typed [bcd]{3} before .*'"
  chk "... and the Back after the one that closes it is the app's ($(is $a-twice))" "st '$a-twice $FULL gone 1 typed [bcd]{3} before .*'"
done
chk "the field of an app with KEYCODE_BACK sees Back before the input method ($(is Old-back))" "st 'Old-back .* before 1'"
chk "... and keeps it if it takes it: keyboard and page stay ($(is takes))" "st 'takes $LOW gone 0 typed e before 1'"
chk "a window that is lower for another reason loses one Back at most ($(is low-first); $(is low-second))" "st 'low-second $LOW gone 1 .*'"
world_end

#!/bin/bash
# Smoke test "keyboardback": Back while the desktop's on-screen keyboard is open closes that, as on a device; the next one is the app's. The keyboard is panel.py's, there while a text field has
# the desktop's text input, which says that it is open as Phosh's does (oskfake.py; KWin maximizing every window as a phone's shell does, 480x1000). For an app with OnBackInvokedCallback and
# one with KEYCODE_BACK; a field that takes Back before the input method keeps it. However its user touched the field meanwhile, and whatever was open before it. Without a keyboard, and in a
# window that is lower for another reason, Back is the app's. And a tap into the field brings a keyboard back that its user or Phosh's overview closed.
# usage: keyboardback.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
Q=io.github.jimbambuli.ahl.field; rm -f $O/steps.txt; export WORLD_OUTPUT=480x1000; mkdir -p $XDG_CONFIG_HOME
printf '[General]\ncount=1\nrules=all\n\n[all]\nDescription=all\ntypes=1\nmaximizehoriz=true\nmaximizehorizrule=3\nmaximizevert=true\nmaximizevertrule=3\n' > $XDG_CONFIG_HOME/kwinrulesrc
world_bus; WORLD_MAX_S=500 world_start
mkfifo $O/panel.in; exec 8<> $O/panel.in   # (open for both: it stays while no panel reads it)
size() { grep -aoE "hwc3-wayland: task $T1 at [0-9,]+ [0-9]+x[0-9]+" $L | tail -1 | awk '{print $NF}'; }
front() { T1=$(grep -aoE 'hwc3-wayland: keyboard focus on task [0-9]+' $L | tail -1 | grep -oE '[0-9]+$'); }
focused() { grep -ac 'hwc3-wayland: keyboard focus on task' $L; }
launch() { local n=$(focused); start "$@"; waitfor 'hwc3-wayland: keyboard focus on task' 10 $((n + 1)); sleep 1; front; }   # (start's NAME COMPONENT: its window has the focus)
sized() { [ "$(size)" = $1 ]; }
pages() { applog $Q | grep -ac "PAGE $1"; }
typed() { applog $Q | sed -n 's/.*PAGE text "\(.*\)".*/\1/p' | tail -1; }
page() { M=$(pages onCreate) D=$(pages onDestroy) E=$(pages 'Back before'); sh activity start-activity -W -n $Q/$1 "${@:2}" > $O/start-page.txt 2>&1; await 10 more onCreate $M; }
more() { [ $(pages "$1") -gt $2 ]; }
gone() { more onDestroy $D; }
panel() { only_std python3 -I $B/panel.py "$@" < $O/panel.in > $O/panel-$((++K)).txt 2>&1 & PP=$!; sleep 1; }   # room taken from the windows, no keyboard
keyboard() {   # the same as the desktop's on-screen keyboard
  local f=$O/panel-$((++K)).txt; : > $f; only_std python3 -I $B/panel.py "$@" < $O/panel.in > $f 2>&1 & PP=$!
  only_std tail -n +1 -f --pid=$PP $f | only_std python3 -I $B/oskfake.py $O/set.txt > $O/osk-$K.txt 2>&1 & OP=$!; sleep 1.5; }
without() { kill $PP; wait $PP $OP; OP=; await 10 sized $FULL; sleep 1; }
# NAME: the window's size, whether the page is still there, its text, how often its field saw Back before the input method
step() { sleep 2; echo "$1 $(size) gone $(($(pages onDestroy) - D)) typed $(typed) before $(($(pages 'Back before') - E))" >> $O/steps.txt; }
ready() {
  install_apks $B/field.apk; start field $Q/android.app.Activity
  waitfor "hwc3-wayland: keyboard focus on task" 20; T1=$(grep -aoE 'hwc3-wayland: keyboard focus on task [0-9]+' $L | tail -1 | grep -oE '[0-9]+$'); sleep 3
  panel; echo "bottom 360" >&8; sleep 3; echo off >&8; sleep 3   # (KWin's rule gives the new window its own size once more: from here on it is as large as the screen)
  FULL=$(size) LOW=${FULL%x*}x$((${FULL#*x} - 360)); without
}
ready
for a in Page Old; do
  page .$a; text a; sleep 1; key 4; await 10 gone; step $a-none
  keyboard $L 360 200 100; page .$a; await 10 sized $LOW; text b; step $a-open
  key 4; await 10 sized $FULL; step $a-back
  text c; step $a-closed
  tap 'Page$Field#1' $Q; await 10 sized $LOW; text d; step $a-tapped
  key 4; await 10 sized $FULL; sleep 1; key 4; await 10 gone; step $a-twice; without
done
keyboard $L 360 200 100; page .Old --ez takes true; await 10 sized $LOW; text e; sleep 1; key 4; step takes; without
# the user touches the field again below the open keyboard, selects its word, goes to the second field: Back closes the keyboard each time
touched() { keyboard $L 360 200 100; page .$1; await 10 sized $LOW; text ggg; sleep 1; "${@:3}"; sleep 1; step $2-low; key 4; await 5 sized $FULL; step $2; without; }
hold() { local x y; read -r x y < <(views $Q | python3 -I $B/viewdump.py --pick 'Page$Field#1'); sh input swipe 12 $y 12 $y 900 >> $O/drive.txt 2>&1; }
twice() { tap 'Page$Field#1' $Q; sleep 1; tap 'Page$Field#1' $Q; }
touched Page again twice; touched Old again-old twice; touched Page second tap 'Page$Field#2' $Q; touched Page select hold
touched Page anew sh activity broadcast -a $Q.RECREATE -p $Q
# closed by Back, and the activity is made again after that (Markor's is at each size in landscape): its field has the focus again, the keyboard stays away
keyboard $L 360 200 100; page .Page; await 10 sized $LOW; text m; sleep 1; key 4; await 5 sized $FULL; sh activity broadcast -a $Q.RECREATE -p $Q > /dev/null; await 5 more onCreate $((M + 1)); step remade; without
# another app whose text field has the keyboard is in front first: the window comes up below that keyboard, which goes with the other field and comes with its own
P=io.github.jimbambuli.ahl.hello; install_apks $B/hello.apk; sh activity force-stop $Q; keyboard $L 360 200 100
launch hello $P/.Main; text h; await 10 sized $LOW; sleep 1; launch field $Q/android.app.Activity; await 10 sized $FULL; sleep 1
page .Page; await 10 sized $LOW; text i; step behind-low; key 4; await 5 sized $FULL; step behind; key 4; await 10 gone; step behind-twice; without
# ... and the keyboard stays all the time (panel.py told so): known from the other window; the page is not made again when it goes
sh activity force-stop $Q; sleep 2; front; keyboard; text h; sleep 1; echo "bottom 360" >&8; await 10 sized $LOW; sleep 1; launch field $Q/.Page; D=$(pages onDestroy) M=$(pages onCreate)
text j; step stays-low; key 4; sleep 1; echo off >&8; await 10 sized $FULL; text k; step stays; echo "stays-made $(($(pages onCreate) - M))" >> $O/steps.txt; without
sh activity force-stop $P; sh activity force-stop $Q; sleep 1; launch field $Q/android.app.Activity; sleep 2; await 10 sized $FULL
# its user closes the keyboard, or Phosh's overview does: the field has the input still
keyboard $L 360 200 100; page .Page; await 10 sized $LOW; text l; sleep 1; echo off >&8; await 5 sized $FULL; step put-away; tap 'Page$Field#1' $Q; await 5 sized $LOW; step put-back
key 4; await 5 sized $FULL; sleep 1; key 4; await 10 gone; step put-twice; without
# lower, but for no keyboard
panel; page .Page; text p; sleep 1; echo "bottom 360" >&8; await 10 sized $LOW; key 4; await 10 gone; step lower; without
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
for a in "again the field touched again" "again-old the same in an app with KEYCODE_BACK" "second the second field" "select a word selected" "anew the activity made again below it"; do
  chk "${a#* }: Back closes the keyboard; the page and its text stay ($(is ${a%% *}-low); $(is ${a%% *}))" "st '${a%% *}-low $LOW gone 0 typed ggg .*' && st '${a%% *} $FULL gone 0 typed ggg .*'"
done
chk "an activity made again after Back has the keyboard closed still ($(is remade))" "st 'remade $FULL gone 0 typed m .*'"
chk "over another app whose field had the keyboard: Back closes it ($(is behind-low); $(is behind))" "st 'behind-low $LOW gone 0 typed i .*' && st 'behind $FULL gone 0 typed i .*'"
chk "... the next one is the app's ($(is behind-twice))" "st 'behind-twice $FULL gone 1 .*'"
chk "a page that starts below the other app's keyboard: Back closes that; the page is not made again ($(is stays-low); $(is stays); $(is stays-made))" "st 'stays-low $LOW gone 0 typed j .*' && st 'stays $FULL gone 0 typed jk .*' && st 'stays-made 0'"
chk "a tap brings a keyboard back that was closed while the field had the input ($(is put-away); $(is put-back))" "st 'put-away $FULL gone 0 typed l .*' && st 'put-back $LOW gone 0 typed l .*'"
chk "... Back closes that one too, the next is the app's ($(is put-twice))" "st 'put-twice $FULL gone 1 .*'"
chk "in a window that is lower, but for no keyboard, Back is the app's at once ($(is lower))" "st 'lower $LOW gone 1 typed p .*'"
chk "the world asks the keyboard whether it is open, and sets nothing; KWin's answers too" "[ ! -e $O/set.txt ] && ! grep -q 'does not tell of an on-screen keyboard' $O/broker.log && grep -q \"desktop input: the desktop's on-screen keyboard open\" $O/broker.log"
world_end

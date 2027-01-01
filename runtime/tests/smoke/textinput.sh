#!/bin/bash
# Smoke test "textinput": the desktop's text input for an app's text field (text-input-v3), test session as clipboard.sh (KWin, or Mutter).
# The only input method is AhlInputMethod; KWin's testim composes and commits, Mutter has none; keys type through the desktop keymap (German/US); password and TYPE_NULL fields change the enablement.
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; P=io.github.jimbambuli.ahl.hello
C=${AHL_TEST_COMPOSITOR:-kwin}; case $C in kwin|mutter) ;; *) echo "textinput.sh: AHL_TEST_COMPOSITOR kwin or mutter" >&2; exit 2;; esac
if [ -z "$AHL_WINDOW_SESSION" ]; then   # the test session's bus (no service activation: nothing outlives it)
  rm -rf $O/xdg; mkdir -p $O/xdg $O/home; chmod 700 $O/xdg
  export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg XDG_CONFIG_HOME=$O/home/.config XDG_DATA_HOME=$O/home/.local/share XDG_CACHE_HOME=$O/home/.cache
  export LANG=C.UTF-8 QT_QPA_PLATFORM=wayland DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus AHL_WINDOW_SESSION=1
  unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN
  exec dbus-run-session --config-file=$T/data/bus.conf -- bash $0 "$@"
fi
[ "$XDG_RUNTIME_DIR" = $O/xdg ] || exit 2   # never the desktop's own session
ok=0; : > $O/summary.txt; rm -f $O/done $O/shot-*.png $O/testim.log
H=$(mktemp -d /tmp/ahl-window.XXXXXX); mkdir -p $H.outside/log; : >> $H.outside/cmd.lock   # short: its sockets' paths have at most 108 bytes
mkdir -p $XDG_CONFIG_HOME/glib-2.0/settings
if [ $C = kwin ]; then   # the session's input method: KWin starts it and activates it for the focused text input
  printf '[Wayland]\nVirtualKeyboardEnabled=true\n' > $XDG_CONFIG_HOME/kwinrc
  printf '[Layout]\nLayoutList=de,us\nUse=true\nResetOldOptions=true\nOptions=caps:backspace\n' > $XDG_CONFIG_HOME/kxkbrc   # the desktop's layouts: German, then US; BackSpace on Caps Lock too
  TESTIM_LOG=$O/testim.log KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 kwin_wayland --virtual --no-lockscreen --socket ahlwin --width 1600 --height 1400 \
    --inputmethod $T/own/bin/testim > $O/kwin.log 2>&1 & KP=$!
else
  MUTTER_DEBUG=focus GSETTINGS_BACKEND=keyfile mutter --headless --wayland --no-x11 --wayland-display ahlwin --virtual-monitor 1600x1400@60 > $O/kwin.log 2>&1 & KP=$!
fi
for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahlwin ] && break; sleep 0.2; done
export WAYLAND_DISPLAY=ahlwin
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind /dev/fuse /dev/fuse --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --bind $H.outside $H.outside --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H
  --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk)   # as window.sh
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
setsid nice -n 19 "${SB[@]}" bash -c '/app/ahl/own/bin/ahl world & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > '$O'/logcat.txt 2>&1 &
  for i in $(seq '$(( ${AHL_PART_LIMIT:-180} * 10 ))'); do [ -e '$O'/done ] && break; kill -0 $w || break; sleep 0.1; done
  kill $w; wait $w' > $O/broker.log 2>&1 & BW=$!
. $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker.log $BW
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
sh() { timeout 120 $T/own/bin/ahl sandbox am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS
shell() { timeout 120 $T/own/bin/ahl sandbox am cmd "$@"; }    # the shell's own commands (config, start)
L=$O/logcat.txt; M=$O/testim.log; touch $M
waitfor() { for i in $(seq $(( $2 * 10 ))); do [ $(grep -cE "$1" $L) -ge ${3:-1} ] && return 0; sleep 0.1; done; return 1; }
mwait() { for i in $(seq $(( $2 * 10 ))); do [ $(grep -cE "$1" $M) -ge ${3:-1} ] && return 0; sleep 0.1; done; return 1; }
F=$T/own/bin/fakein
if [ $C = mutter ]; then   # the seat: a remote desktop session of Mutter with a screen cast of its monitor (as window.sh)
  . $B/pwprivate.sh; pw_private $O; PWP=$PW_D WPP=$PW_W
  mkfifo $O/seat.in; AHL_SEAT_SCREEN=1 python3 -I $B/mutterseat.py < $O/seat.in > $O/seat.txt 2>&1 & MS=$!; exec 7> $O/seat.in
  for i in $(seq 100); do grep -q '^ready' $O/seat.txt && break; sleep 0.1; done
fi
seat() { local n=$(grep -c '^done' $O/seat.txt); printf '%s\n' "$@" >&7
  for i in $(seq 600); do [ $(grep -c '^done' $O/seat.txt) -ge $((n + $#)) ] && break; sleep 0.1; done; }
# STEPS of the pointer and keyboard (abs X Y, btn CODE 1|0, key CODE 1|0, sleep MS; pixels = logical)
input() { if [ $C = kwin ]; then $F "$@"; else local a=(); while [ $# -gt 0 ]; do case $1 in abs|btn|key) a+=("$1 $2 $3"); shift 3;; sleep) a+=("sleep $2"); shift 2;; esac; done; seat "${a[@]}"; fi; }
shot() { if [ $C = kwin ]; then spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; else seat "shot $O/shot-$1.png"; fi; }
area() { python3 -I $B/windowshot.py $O/shot-$1.png $2 > $O/areas-$1-$2.txt 2>&1   # SHOT RRGGBB: the largest area of that colour, X Y W H
  awk '$1 == "area" && $4 * $5 > m {m = $4 * $5; a = $2 " " $3 " " $4 " " $5} END {if (m) print a}' $O/areas-$1-$2.txt; }
click() { input abs $1 $2 sleep 80 btn 272 1 sleep 60 btn 272 0 sleep 300; }
type() { for k in "$@"; do input key $k 1 sleep 40 key $k 0 sleep 60; done; }
hello() { sh activity broadcast -a io.github.jimbambuli.ahl.hello.$1 -p $P "${@:2}" >> $O/broadcast.txt 2>&1; }
IME=io.github.jimbambuli.ahl.inputmethod/.DesktopInputMethod
sh package install -S $(stat -c %s $B/hello.apk) < $B/hello.apk >> $O/install.txt 2>&1
sh input_method ime list -s > $O/ime-enabled.txt 2>&1; sh input_method ime list -a -s > $O/ime-all.txt 2>&1
sh settings get secure default_input_method > $O/ime-default.txt 2>&1
shell start $P > $O/start.txt 2>&1
waitfor 'HELLO onResume' 60 && waitfor "hwc3-wayland: task [0-9]+: app $P " 20
T1=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | head -1 | awk '{print $3}' | tr -d :)
waitfor "hwc3-wayland: -> broker: shown $T1( |\$)" 20; waitfor "HELLO views .* task $T1" 10; sleep 2
hello SERVICE --es name ahl.desktop_input; waitfor 'HELLO service ahl.desktop_input' 10
# 1. a click into hello's text field: the input method has the editor, the bridge enables text input
shot a; read -r X Y W Hh < <(area a 2a7f62)
read -r EX EY EW EH < <(grep -oE "HELLO views label [0-9]+,[0-9]+ [0-9]+x[0-9]+ edit [0-9]+,[0-9]+ [0-9]+x[0-9]+ .* task $T1" $L | tail -1 \
  | awk '{split($7, e, ","); split($8, s, "x"); print e[1], e[2], s[1], s[2]}')
read -r TH < <(grep -oE "hwc3-wayland: task $T1 at [0-9]+,[0-9]+ [0-9]+x[0-9]+" $L | tail -1 | awk '{split($6, s, "x"); print s[2]}')
# hello's colour reaches the window's bottom: click in the field's lower part, as clipboard.sh
WY=$(( ${Y:-0} + ${Hh:-0} - ${TH:-0} ))
[ -n "$Hh" ] && [ -n "$EH" ] && [ -n "$TH" ] && click $((X + EX + 40)) $((WY + EY + EH * 3 / 4))
waitfor "keyboard focus on task $T1\$" 5; waitfor 'HELLO edit focus true' 5
waitfor "AhlIme *: input of $P: type" 10; waitfor "hwc3-wayland: text input enabled on task $T1" 10
waitfor "hwc3-wayland: text input: the cursor at" 10
# 2. KWin: the input method composes and commits (steps 400 ms apart); Mutter: nothing composes
if [ $C = kwin ]; then mwait 'sent delete 2 before' 20; waitfor 'HELLO text "überall"' 10; sleep 1; fi
# 3. keys of the desktop's keyboard: space and x
N0=$(grep -c 'HELLO text ' $L); type 57 45
if [ $C = kwin ]; then waitfor 'HELLO text "überall x"' 5; else waitfor 'HELLO text " x"' 5; fi
# 3a. a tap where the cursor is already: the desktop is asked for its keyboard once more (its user may have put it away); nothing else changes
behind() { click $((X + EX + EW - 20)) $((WY + EY + EH * 3 / 4)); }
behind; sleep 1; read -r KA KC KD KR < <(echo $(for w in 'keyboard asked for' 'text input enabled' 'text input disabled' 'HELLO text '; do grep -c "$w" $L; done)); KS=$(grep -c commit_state $M) KX=$(grep -cE 'activate|reset' $M)
behind; waitfor 'hwc3-wayland: text input: the keyboard asked for' 5 $((KA + 1)); [ $C = mutter ] || mwait commit_state 5 $((KS + 1)); sleep 1
AGAIN="asked $(($(grep -c 'keyboard asked for' $L) - KA)) enabled $(($(grep -c 'text input enabled' $L) - KC)) disabled $(($(grep -c 'text input disabled' $L) - KD)) texts $(($(grep -c 'HELLO text ' $L) - KR))"
TOLD="state $(($(grep -c commit_state $M) - KS)) activate,reset $(($(grep -cE 'activate|reset' $M) - KX))"
sleep 1; QUIET=$(grep -c 'keyboard asked for' $L); type 30 14; sleep 1; QUIET=$(($(grep -c 'keyboard asked for' $L) - QUIET))   # (a, then BackSpace)
# 3b. the desktop's keymap: KWin's German (y/z swapped, space, ä, AltGr+Q, dead ^ then e), then US after a layout switch; Mutter: US
mod() { input key $1 1 sleep 30 key $2 1 sleep 30 key $2 0 sleep 30 key $1 0 sleep 60; }
if [ $C = kwin ]; then
  $F hold & FH=$!; sleep 0.5   # the seat keeps its keyboard meanwhile: the bridge hears the layout switch (wl_keyboard.modifiers)
  mod 42 30; type 44 21 57 40; mod 100 16; type 41 18
  waitfor 'HELLO text "überall xAyz ä@ê"' 5
  NK=$(grep -c "event hub source: the desktop's keymap, layout" $L)
  dbus-send --session --print-reply --dest=org.kde.keyboard /Layouts org.kde.KeyboardLayouts.setLayout uint32:1 > $O/setlayout.txt 2>&1
  waitfor "event hub source: the desktop's keymap, layout 1 " 10 $((NK + 1)); sleep 1
  type 44 21; waitfor 'HELLO text "überall xAyz ä@êzy"' 5
  ND=$(grep -c 'HELLO text "überall xAyz ä@êz"' $L); type 58; waitfor 'HELLO text "überall xAyz ä@êz"' 5 $((ND + 1)) && BS=ok; type 21
  kill $FH 2>/dev/null; wait $FH 2>/dev/null
else
  type 44 21; waitfor 'HELLO text " xzy"' 5
fi
# 4. the field a password's: text input enabled anew with its content type, no text told
NE=$(grep -c "hwc3-wayland: text input enabled on task $T1" $L); NA=$(grep -c 'activate #' $M)
hello INPUT_TYPE --ei type 129; waitfor 'HELLO edit input type 0x81' 10
waitfor "hwc3-wayland: text input enabled on task $T1: hint 0xc0 purpose 8" 10
[ $C = kwin ] && mwait 'activate #' 10 $((NA + 1)) && sleep 1
NS=$(grep -c 'surrounding_text' $M)
# 5. a view without text input (TYPE_NULL): text input disabled
ND=$(grep -c 'hwc3-wayland: text input disabled' $L)
hello INPUT_TYPE --ei type 0; waitfor 'HELLO edit input type 0x0' 10; waitfor 'hwc3-wayland: text input disabled' 10 $((ND + 1))
[ $C = kwin ] && mwait 'deactivate' 5

touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done
[ $C = mutter ] && { exec 7>&-; wait $MS 2>/dev/null; kill $WPP $PWP 2>/dev/null; wait $WPP $PWP 2>/dev/null; }
kill $KP 2>/dev/null; wait $KP 2>/dev/null
grep -E 'hwc3-wayland: .*(text input|keyboard focus|connected;)|HELLO (text|edit|service)|AhlIme|InputMethodManagerService' $L | cut -c1-240 > $O/textinput.txt
grep -E 'desktop input|desktop tasks: ime' $O/broker.log | cut -c1-240 >> $O/textinput.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
echo "compositor $C" >> $O/summary.txt
chk "the world's input method: AhlInputMethod the only enabled one and the default" "[ \"\$(grep -v '^D connected' $O/ime-enabled.txt | grep -c .)\" = 1 ] && grep -qx '$IME' $O/ime-enabled.txt && grep -qx '$IME' $O/ime-all.txt && grep -qx '$IME' $O/ime-default.txt"
chk "... it attached to the broker's ahl.desktop_input" "grep -q 'AhlIme *: attached to ahl.desktop_input' $L && grep -q 'desktop input: the input method attached' $O/broker.log"
chk "an app does not find ahl.desktop_input" "grep -q 'HELLO service ahl.desktop_input not found task $T1' $L"
chk "the bridge has the compositor's zwp_text_input_v3" "grep -q 'hwc3-wayland: connected;.* text input yes' $L"
chk "a click into hello's field: the input method has its editor, the bridge enables text input on its window (content type normal)" \
  "grep -q 'HELLO edit focus true' $L && grep -qE 'AhlIme *: input of $P: type 0x[0-9a-f]+' $L && grep -qE 'hwc3-wayland: text input enabled on task $T1: hint 0x[0-9a-f]+ purpose 0' $L"
read -r CX CY < <(grep -oE "hwc3-wayland: text input: the cursor at [0-9-]+,[0-9-]+ [0-9]+x[0-9]+ on task $T1" $L | head -1 | awk '{split($7, p, ","); print p[1], p[2]}')
chk "... the cursor's place on the window: in the field (${CX:-?},${CY:-?} in ${EX:-?},${EY:-?} ${EW:-?}x${EH:-?})" \
  "[ -n '$CX' ] && [ -n '$EH' ] && [ '$CX' -ge '$EX' ] && [ '$CX' -le $(( ${EX:-0} + ${EW:-0} )) ] && [ '$CY' -ge $(( ${EY:-0} - 4 )) ] && [ '$CY' -le $(( ${EY:-0} + ${EH:-0} )) ]"
if [ $C = kwin ]; then
  chk "the desktop's input method composes: \"ü\", \"üb\" as the field's composing text, then commits \"über\"" \
    "grep -q 'activate #1' $M && grep -q 'HELLO text \"ü\"' $L && grep -q 'HELLO text \"üb\"' $L && grep -q 'HELLO text \"über\"' $L"
  chk "... deletes the 2 bytes before the cursor and commits \"erall\": \"überall\"" "grep -q 'HELLO text \"überall\"' $L"
  chk "... the bridge tells the done events (KWin: the delete and the commit each in one) without their text (log: bytes only)" "grep -qE 'hwc3-wayland: text input: done [0-9]+ .*delete 2/0 bytes' $L && grep -qE 'hwc3-wayland: text input: done [0-9]+ .*commit 5 bytes' $L && ! grep -qE 'desktop tasks: .*(c3bc|überall)' $O/broker.log"
  chk "... the input method hears the field's text around the cursor (\"über\", cursor after it) and its content type" \
    "grep -q 'surrounding_text \"über\" cursor=5 anchor=5' $M && grep -qE 'content_type hint=0x[0-9a-f]+ purpose=0' $M"
fi
[ $C = kwin ] && chk "a key the desktop's keymap makes BackSpace (Caps Lock here) deletes the last character" "[ '$BS' = ok ]"
chk "keys of the desktop's keyboard type into the field through the input method (space, x)" \
  "grep -qE 'HELLO text \"(überall)? x\"' $L"
chk "a tap into the field whose input is on already asks the desktop for its keyboard, once, without ending the input ($AGAIN)" "[ '$AGAIN' = 'asked 1 enabled 0 disabled 0 texts 0' ]"
[ $C = kwin ] && chk "... KWin has its input method show itself, with the same input ($TOLD)" "[[ '$TOLD' = 'state '[1-9]*' activate,reset 0' ]]"
chk "... keys alone do not ask for it ($QUIET)" "[ '$QUIET' = 0 ]"
grep -E "event hub source: (the desktop's keymap|the seat has no keyboard)|InputReader: Device (added|removed): .*AHL Wayland|hwc3-wayland: the keyboard's (keymap|layout)|KeyboardLayoutManager|SELECT_KEYBOARD_LAYOUT" $L | cut -c1-240 > $O/keymap.txt
if [ $C = kwin ]; then
  chk "the desktop's keymap: German types its characters (Ayz ä@ê: capital, y and z, space, ä, AltGr @, dead key ê)" \
    "grep -q \"event hub source: the desktop's keymap, layout 0 \\\"German\\\"\" $L && grep -q 'HELLO text \"überall xAyz ä@ê\"' $L"
  chk "... the layout switched on the desktop while the app runs: the same keys type US (zy)" \
    "grep -q \"event hub source: the desktop's keymap, layout 1 \\\"English (US)\\\"\" $L && grep -q 'HELLO text \"überall xAyz ä@êzy\"' $L"
  chk "... nothing else typed" "! grep -q 'HELLO text \"überall xAyz ä@êzy[^\"]' $L"
else
  chk "the desktop's keymap (Mutter's: US) types the keys as US has them (z y)" "grep -q \"event hub source: the desktop's keymap, layout 0 \" $L && grep -q 'HELLO text \" xzy\"' $L"
fi
chk "keyboard and pointer of the seat two devices of Android's (the keyboard only KEYBOARD, the pointer only TOUCHSCREEN)" \
  "grep -qE \"InputReader: Device added: id=[0-9]+, eventHubId=2, name='AHL Wayland keyboard', .*sources=KEYBOARD\$\" $L && grep -qE \"InputReader: Device added: id=[0-9]+, eventHubId=1, name='AHL Wayland pointer', .*sources=TOUCHSCREEN( \\| MOUSE)?\$\" $L"
chk "the keyboard asks for no layout: no notification to select one (KeyboardLayoutManager, NOTE_SELECT_KEYBOARD_LAYOUT)" \
  "! grep -qE 'channel=PHYSICAL_KEYBOARD|Configure AHL Wayland' $L"
chk "the field a password's: text input enabled anew, purpose password, hints hidden text and sensitive data" "grep -q 'hwc3-wayland: text input enabled on task $T1: hint 0xc0 purpose 8' $L"
[ $C = kwin ] && chk "... the input method hears that content type, and no text of the field" \
  "grep -q 'content_type hint=0xc0 purpose=8' $M && [ \"\$(sed -n '/activate #$((NA + 1))/,\$p' $M | grep -c 'surrounding_text \"[^\"]')\" = 0 ]"
chk "a view without text input: text input disabled" "[ \$(grep -c 'hwc3-wayland: text input disabled' $L) -gt '${ND:-0}' ]"
chk "nothing of the text in the logs of the input method and the broker" "! grep -E 'AhlIme|desktop input' $L $O/broker.log | grep -qE 'über|erall'"
chk "every process ended with the test: the world's and the compositor" "! pgrep -s $BW > /dev/null && ! kill -0 $KP 2>/dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H $H.outside
cat $O/summary.txt
exit $ok

#!/bin/bash
# Smoke test "promptwindow": BiometricPrompt's dialog (the PIN) is the child of the app's window on the desktop and modal to it: it has the focus whichever of the two the
# desktop activates, comes where the app is, stays with an app that is minimized, and is gone with it; asked for again
# it is a new one, though the one before ends only after its start. KWin with two outputs; devtest asks for the PIN.
. "$(readlink -f "$1")"/broker/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.dev D=io.github.jimbambuli.ahl.desktopfiles
rm -f $O/windows.txt
js() { python3 -I $B/windowplace.py $O do $P "$1"; }
say() { echo "$1: app $(python3 -I $B/windowplace.py $O family $P); dialog $(python3 -I $B/windowplace.py $O family $D); focus $(dumpsys activity activities 2>/dev/null | grep -am1 'mCurrentFocus=')" >> $O/windows.txt; }
ask() { sh activity start-activity -f 0x14000000 -n $P/io.github.jimbambuli.ahl.dev.Main --es url "$1,biocredential" >> $O/drive.txt 2>&1; }   # MS: the app waits so long before it asks
shown() { await 20 eval "dumpsys activity activities 2>/dev/null | grep -q 'mCurrentFocus=.*BiometricPrompt'"; sleep 1; }
pins() { applog $P | grep -ac 'DEV bio succeeded'; }
pin() { local n=$(pins); text 1234; key ENTER; await 10 eval "[ \$(pins) -gt $n ]" && echo "$1 ok" >> $O/windows.txt; sleep 1; }
log() { cat $O/broker.log $L | grep -acE "$1"; }
WORLD_OUTPUTS=2 world_start; install_apks $B/dev.apk; sh lock_settings set-pin 1234 > $O/setpin.txt 2>&1
ask 500; shown; say open
js 'workspace.activeWindow = w'; sleep 1; say activated
js 'w.minimized = true'; sleep 1; js 'w.minimized = false; workspace.activeWindow = w'; sleep 1; say back; pin pin-back
ask 4000; sleep 1; js 'workspace.sendClientToScreen(w, workspace.screens[1])'; shown; say output
# the dialog's process is held until Android has started the second one: the first one cannot end before
h=$(world_pids "^$D\$" | head -1); s=$(log "biometric prompt of $P .*: the dialog started") d=$(log "biometric prompt: dialog for $P")
kill -STOP $h; ask 500; await 20 eval "[ \$(log 'biometric prompt of $P .*: the dialog started') -gt $s ]" && [[ $(sed 's/.*) //' /proc/$h/stat) = T* ]] && held=yes; sleep 0.5; kill -CONT $h
await 10 eval "[ \$(log 'biometric prompt: dialog for $P') -gt $d ]" && new=yes; shown; say second; pin pin-second
ask 4000; sleep 1; js 'w.minimized = true'; shown; say minimized; js 'w.minimized = false; workspace.activeWindow = w'; sleep 1; say restored; pin pin-restored
ask 500; shown; js 'w.closeWindow()'; await 10 eval "[ \"\$(python3 -I $B/windowplace.py $O family $D)\" = none ]"; say closed
# two requests before the broker's thread that tells the desktop of a dialog has seen the first one
ask 0; shown; key ESC; sleep 1; HB=$(grep -c 'the dialog started' $O/broker.log)
python3 -I $B/holdthread.py $BW desktop-tasks-t $O/broker.log 'biometric prompt of .*: the dialog started' 2 > $O/hold.txt 2>&1 & HP=$!
await 5 grep -q '^held' $O/hold.txt; ask 0; await 10 eval "[ \$(grep -c 'the dialog started' $O/broker.log) -gt $HB ]"; ask 0; wait $HP; shown; say both
world_stop
has() { grep "^$1: " $O/windows.txt | grep -qE "$2"; }
own="dialog parent=$P modal=true minimized=false active=true .*BiometricPrompt"
chk "the dialog's window is the child of the app's and modal to it, with the focus" "has open '$own'"
chk "... it keeps the focus when the desktop activates the app's window" "has activated '$own'"
chk "... and when that was minimized and comes back; the PIN goes to it" "has back '$own' && grep -qx 'pin-back ok' $O/windows.txt"
chk "the app on the second output: the dialog comes there" "has output 'app .*output=([^;]*); dialog parent=$P .*output=\\1;'"
chk "the app asks again and the dialog before ends only after the new one's start (${held:-not held}): the new one shows and takes the PIN" "[ '$held$new' = yesyes ] && has second '$own' && grep -qx 'pin-second ok' $O/windows.txt"
chk "the app minimized as it asks: the dialog has the focus, also once the app is back, and takes the PIN" "has minimized 'app .*minimized=true.*$own' && has restored '$own' && grep -qx 'pin-restored ok' $O/windows.txt"
chk "the app's window closed: the dialog goes with it" "has closed 'app none; dialog none'"
chk "two requests at once ($(tr '\n' ' ' < $O/hold.txt)$(($(grep -c 'the dialog started' $O/broker.log) - HB)) dialogs started): the one that shows is the child of the app's window" "grep -q '^released' $O/hold.txt && has both '$own'"
chk "the desktop's connection lives on (no protocol error)" "! grep -aq 'compositor.s connection broke' $L"
world_end

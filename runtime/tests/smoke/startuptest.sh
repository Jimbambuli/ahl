# Smoke test "startup" (sourced by pkg.sh): the launcher's activation token (XDG_ACTIVATION_TOKEN) at an app's start while no world runs. A desktop ends its own sign of a start (a busy
# pointer, a picture over all windows) with the first window that uses the token: that is AHL's splash screen; the app's window then gets a token of the splash screen's. Focus rules: only a window with a token.
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
C=${AHL_TEST_COMPOSITOR:-kwin} P=io.github.jimbambuli.ahl.hello BL=$AHL_HOME.outside/log/broker.log SL=$AHL_HOME.outside/log/splash.log
if [ $C = kwin ]; then
  printf '[Windows]\nFocusStealingPreventionLevel=2\n' > $XDG_CONFIG_HOME/kwinrc
  for i in $(seq 50); do gdbus call --session -d org.kde.KWin -o /KWin -m org.kde.KWin.reconfigure > /dev/null 2>&1 && break; sleep 0.2; done; sleep 1
else
  mkfifo $O/seat.in; python3 -I $T/broker/mutterseat.py < $O/seat.in > $O/seat.txt 2>&1 & MS=$!; exec 7> $O/seat.in
  waitlog $O/seat.txt '^ready' 20
fi
# Mutter: smart gives a new window the focus (the launcher's here), strict only one with a token
policy() { [ $C = kwin ] || { printf "[org/gnome/desktop/wm/preferences]\nfocus-new-windows='%s'\n" $1 > $XDG_CONFIG_HOME/glib-2.0/settings/keyfile; sleep 1.5; }; }
ahl() { timeout 90 $CLI "$@" 7>&-; }   # (the world would keep the seat's pipe open)
ahl --install $T/broker/hello.apk > $O/install.txt 2>&1; ahl stop > /dev/null 2>&1
launcher() { policy smart; $T/own/bin/testlaunch $P > $O/token-$1.txt 2> $O/launch-$1.log & LP=$!; waitlog $O/token-$1.txt '^token ' 10; TOK=$(sed -n 's/^token //p' $O/token-$1.txt); policy strict; }
# NAME SPLASH TOKEN: a start from nothing; its logs in OUTDIR, the splash screen's with what it says to the compositor
start() {
  AHL_SPLASH=$2 WAYLAND_DEBUG=1 XDG_ACTIVATION_TOKEN=$3 ahl $P > $O/start-$1.txt 2>&1; echo "rc $?" >> $O/start-$1.txt; sleep 2
  cp $BL $O/broker-$1.log; cp $SL $O/splash-$1.log 2> /dev/null; cp $O/launch-$1.log $O/launch-$1-then.log
  N=$(sed -n "s/.*desktop tasks: told app \([0-9]*\) $P .*/\1/p" $BL | tail -1); ahl stop > /dev/null 2>&1; kill $LP; wait $LP 2> /dev/null
}
line() { grep -nE "$2" $1 | head -1 | cut -d: -f1; }
before() { [ -n "$1" ] && [ -n "$2" ] && [ $1 -lt $2 ]; }

launcher menu; start menu 1 $TOK; S=$O/splash-menu.log
USED=$(line $S "xdg_activation_v1.*activate.*\"$TOK\"") FIRST=$(line $S 'wl_surface.*attach\(') ENTER=$(line $S 'wl_keyboard.*enter') ASKED=$(line $S 'get_activation_token')
OWN=$(sed -n 's/.*xdg_activation_token_v1.*done.*"\([^"]*\)".*/\1/p' $S | tail -1)
chk "a start from a menu: the splash screen uses the launcher's token, before its first picture" "grep -q 'rc 0' $O/start-menu.txt && [ -n '$TOK' ] && before '$USED' '$FIRST'"
chk "... once" "[ \$(grep -cE 'xdg_activation_v1.*activate\(' $S) = 1 ]"
chk "... and has the keyboard" "before '$USED' '$ENTER' && grep -q 'keyboard focus lost' $O/launch-menu-then.log"
chk "... then it asks for a token of its own for the app" "before '$ENTER' '$ASKED' && [ -n '$OWN' ] && [ '$OWN' != '$TOK' ]"
chk "... with which the app's window takes the focus" "grep -q 'desktop tasks: task $N started from the launcher' $O/broker-menu.log && grep -qx 'D desktop tasks: focus $N' $O/broker-menu.log"

launcher terminal; start terminal 1 ''; S=$O/splash-terminal.log
chk "a start without a token: the splash screen asks for no focus" "grep -q 'rc 0' $O/start-terminal.txt && grep -q 'wl_surface.*attach' $S && ! grep -qE 'xdg_activation_v1.*activate\(' $S"
# (KWin gives the splash screen's window the focus by itself)
[ $C = kwin ] || chk "... and while the user is at another window neither it nor the app has it" "! grep -q 'keyboard focus lost' $O/launch-terminal-then.log && ! grep -q 'get_activation_token' $S && ! grep -q 'started from the launcher' $O/broker-terminal.log"

launcher plain; start plain 0 $TOK
chk "without the splash screen the launcher's token is the app's window's" "grep -q 'rc 0' $O/start-plain.txt && grep -q 'desktop tasks: task $N started from the launcher' $O/broker-plain.log && grep -qx 'D desktop tasks: focus $N' $O/broker-plain.log && grep -q 'keyboard focus lost' $O/launch-plain-then.log"
[ $C = kwin ] || { exec 7>&-; wait $MS 2> /dev/null; }
sed -i "s/^/$C: /" $O/summary.txt; cat $O/summary.txt; [ $ok = 0 ]

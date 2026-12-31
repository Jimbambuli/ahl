# webview.sh: (source.sh, in a D-Bus session of its own) a newer WebView alone, by the system's update, below a running AHL: the open app goes on, AHL starts anew once none is open, and the
# new WebView is Android's. ~/in/webviews: "OLD NEW", their versions
read -r OLD NEW < $IN/webviews; . $IN/distribution.sh; . $IN/desktop.sh; A=$XDG_DATA_HOME/ahl
webview() { timeout 30 ahl shell dumpsys webviewupdate < /dev/null 2> /dev/null | sed -n 's/.*Current WebView package.*: (com.android.webview, \(.*\))/\1/p'; }
within() { local i; for i in $(seq $1); do ! eval "$2" || return 0; sleep 1; done; return 1; }
run --install $IN/hello.apk || bad=1; run $H || bad=1; front ahl.hello
v=$(webview); chk "the WebView is $v" '[ $v = $OLD ]'; p=$(pgrep -of "^$H"); b=$(cat $A.outside/version)
(HOME=${IN%/in}; upgrade) > $O/upgrade-webview 2>&1; r=$?; chk "the system's update, the WebView alone" "[ $r = 0 ]"; [ $r = 0 ] || tail -5 $O/upgrade-webview
chk "the running AHL sees it" 'within 90 "grep -q has.to.restart $A.outside/log/update.log"'
sleep 20; chk "the open app goes on, the same process" '[ "$(pgrep -of "^$H")" = "$p" ] && [ "$(cat $A.outside/version)" = "$b" ]'
# (after the update AHL's command does not talk to the world any more: the app ends as one that is killed)
kill -KILL $p; sleep 3; chk "the app is closed" '! pgrep -f "^$H" > /dev/null'
chk "with no app open it starts anew by itself" 'within 150 "[ \"\$(cat $A.outside/version)\" != \"\$b\" ] && [ -S $A/run/sock/shell.sock ]"'
run $H || bad=1; front ahl.hello; v=$(webview); chk "the WebView is $v" '[ $v = $NEW ]'
v=$(timeout 30 ahl shell dumpsys package com.android.webview < /dev/null 2> /dev/null | sed -n 's/^ *versionName=//p' | head -1); chk "... and Android's package manager has read the new one: $v" '[ $v = $NEW ]'
run stop; left; kill $W; exit $bad

# session.sh: (check.sh, in a D-Bus session of its own) the desktop: a headless Weston, and what the user does there
. $IN/distribution.sh; cd $IN/out
pkgs() { (cd $1; for f in *; do echo $1/$f; done); }
weston --backend=headless-backend.so --socket=ahl --width=1280 --height=800 --renderer=pixman > $O/weston 2>&1 & W=$!
for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahl ] && break; sleep 0.1; done; export WAYLAND_DISPLAY=ahl
H=io.github.jimbambuli.ahl.hello
run() { local t=$(date +%s%3N) r; timeout 170 ahl "$@" > $O/out 2>&1 < /dev/null; r=$?; echo "  ahl $*: rc $r, $(( $(date +%s%3N) - t )) ms $(grep -vE '^$|^(TotalTime|Complete)' $O/out | tail -3 | tr '\n' ' ' | cut -c1-600)"; return $r; }
front() { local f i w=$1; for i in $(seq 15); do sleep 1; f=$(timeout 30 ahl shell dumpsys activity activities < /dev/null 2> /dev/null | grep -m1 topResumed | grep -oE 'u0 [^ ]+'); [[ $f != *$w* ]] || break; done; chk "in front: $f" '[[ $f = *$w* ]]'; }
left() { sleep 1; n=$(pgrep -f 'ahl.D broker|app_process64' | wc -l); chk "ended, processes left: $n" '[ $n = 0 ]'; }
timeout 60 ahl check > $O/ahl-check 2>&1 < /dev/null; echo "  ahl check: rc $?"; sed 's/^/    /' $O/ahl-check | cut -c1-200   # (what it finds depends on the VM)
run || bad=1; front ahl.settings
run --install $IN/hello.apk || bad=1; run $H || bad=1; front ahl.hello
n=$(timeout 30 ahl shell dumpsys gfxinfo $H < /dev/null 2> /dev/null | grep -m1 'Total frames'); chk "$n" '[[ $n = *[1-9]* ]]'
chk "the app's menu entry starts /usr/bin/ahl" 'grep -qE "^Exec=\"?/usr/bin/ahl" $XDG_DATA_HOME/applications/*hello*.desktop'
chk "updates come with the system" 'grep -q "state system" $XDG_DATA_HOME/ahl.outside/updates'
run stop; left
add_files $(pkgs $V2) > $O/update 2>&1; r=$?; chk "updated to $V2" "[ $r = 0 ]"; [ $r = 0 ] || tail $O/update
v=$(ahl --version); chk "$v" '[[ $v = "ahl $V2 "* ]]'
run $H || bad=1; front ahl.hello   # (still installed)
# an update while it runs, an app open: that one goes on, no other starts between the versions, the world ends as at a session's end
run config logs verbose
echo "back to $V1 while it runs"; case $KIND in deb) $SU apt-get -qq install -y --allow-downgrades $(pkgs $V1 | sed 's|^|./|');; rpm) $SU dnf -q downgrade -y $(pkgs $V1 | sed 's|^|./|');; *) add_files $(pkgs $V1);; esac > $O/down 2>&1; r=$?; chk "installed under a running AHL" "[ $r = 0 ]"; [ $r = 0 ] || tail -5 $O/down
A=$XDG_DATA_HOME/ahl
within() { local i; for i in $(seq $1); do ! eval "$2" || return 0; sleep 1; done; return 1; }
chk "the running AHL sees it" 'within 60 "grep -q has.to.restart $A.outside/log/update.log"'; chk "the open app goes on" 'pgrep -f "^$H" > /dev/null'
run && bad=1; chk "no other app starts" 'grep -q "has to restart" $O/out'
run stop; left; chk "the state is written" 'grep -q "pending state written" $A.outside/log/broker.log'
run $H || bad=1; front ahl.hello; chk "now $V1" 'grep -q " $V1 " $A.outside/version'
# and with none open: the new version takes over by itself
timeout 60 ahl shell cmd activity force-stop $H < /dev/null; add_files $(pkgs $V2) > $O/update2 2>&1; r=$?; chk "updated under an AHL without an open app" "[ $r = 0 ]"
chk "$V2 took over by itself" 'within 90 "grep -q \" $V2 \" $A.outside/version && [ -S $A/run/sock/shell.sock ]"'
run $H || bad=1; front ahl.hello; run stop; left
# an AppImage beside it
printf '#!/bin/sh\n' > $HOME/ahl-x86_64.AppImage; ln -s $HOME/ahl-x86_64.AppImage $XDG_DATA_HOME/ahl.AppImage; echo x > $XDG_DATA_HOME/applications/io.github.Jimbambuli.AHL.desktop
timeout 170 ahl > $O/out 2>&1 < /dev/null; chk "the AppImage beside it is named: $(grep -m1 'here twice' $O/out | cut -c1-120)" 'grep -q "here twice.*$HOME/ahl-x86_64.AppImage --uninstall" $O/out'
rm $HOME/ahl-x86_64.AppImage; ahl --version > /dev/null; chk "a deleted AppImage's menu entry no longer hides the package's" '[ ! -L $XDG_DATA_HOME/ahl.AppImage ] && [ ! -e $XDG_DATA_HOME/applications/io.github.Jimbambuli.AHL.desktop ]'
run stop; left
grep -aE 'Abort message|FATAL EXCEPTION|Fatal signal|ANR in' $XDG_DATA_HOME/ahl/log/*.log $XDG_DATA_HOME/ahl.outside/log/*.log | head -5 | cut -c1-200
kill $W; exit $bad

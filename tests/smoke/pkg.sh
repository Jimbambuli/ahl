#!/bin/bash
# Packages through the command line on an assembled tree: a private headless KWin session (Mutter with AHL_TEST_COMPOSITOR=mutter, Phosh's with phoc; own HOME/XDG dirs, private D-Bus, test notification service) in which SCRIPT (bash, sourced) runs with:
#   CLI the tree's ahl, or AHL_TEST_CLI: an AppImage (AHL_HOME=OUTDIR/run/ahl); O OUTDIR; APPS, APPSLOG, DATA (session's XDG_DATA_HOME)
#   drive PACKAGE ACTION...  appdrive.py on that app's windows (returns 1 on a FAIL)
#   waitlog FILE REGEX [S]  wait until REGEX is in FILE (default 60 s)
#   desktop_exec PACKAGE  run the Exec line of the app's desktop entry
#   mine REGEX  the pids of this test's processes whose command line matches (other tests run the same apps)
# The broker gets no input devices, sound or camera unless the caller names them (AHL_INPUT, PULSE_SERVER, AHL_PIPEWIRE). env passed on: AHL_STARTER_APK, LANG.
# usage: pkg.sh TREE OUTDIR SCRIPT    exit status of SCRIPT; at the end the broker is stopped
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); S=$(readlink -f $3)
export DBUS_SYSTEM_BUS_ADDRESS=${AHL_SYSTEM_BUS:-unix:path=/nonexistent/system_bus}   # never the machine's own
W=${AHL_W:-1280} H=${AHL_H:-800}
RUN=$O/run; [ -d $RUN ] && rmtree $RUN > /dev/null
mkdir -p $RUN/xdg $RUN/home/.config $O/hooks; chmod 700 $RUN/xdg
rm -f $O/*.log $O/shot-*.png $O/drive-*.txt
export HOME=$RUN/home XDG_RUNTIME_DIR=$RUN/xdg XDG_DATA_HOME=$RUN/home/.local/share XDG_CONFIG_HOME=$RUN/home/.config
export XDG_CACHE_HOME=$RUN/home/.cache QT_QPA_PLATFORM=wayland LANG=${LANG:-C.UTF-8}
export AHL_HOME=$RUN/ahl AHL_OUT=$O/hooks AHL_INPUT=${AHL_INPUT-} AHL_PIPEWIRE=${AHL_PIPEWIRE-}
export AHL_LOGS=${AHL_LOGS-verbose}   # as build sets it: a part started alone reads the same lines
export AHL_SPLASH=${AHL_SPLASH-0}   # ahl's splash screen only where a test asks for it (part splash)
cat > $RUN/inner.sh <<IN
if [ "${AHL_TEST_COMPOSITOR:-kwin}" = mutter ]; then mkdir -p $XDG_CONFIG_HOME/glib-2.0/settings; GSETTINGS_BACKEND=keyfile mutter --headless --wayland --no-x11 --wayland-display ahl --virtual-monitor ${W}x${H}@60 > $O/kwin.log 2>&1 &
elif [ "${AHL_TEST_COMPOSITOR:-kwin}" = phoc ]; then printf '[output:HEADLESS-1]\\nmode = ${W}x$H\\nscale = 1\\n' > $O/phoc.ini   # wlroots names its socket wayland-0 itself
  ln -s wayland-0 $XDG_RUNTIME_DIR/ahl; WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=1 WLR_LIBINPUT_NO_DEVICES=1 GSETTINGS_BACKEND=memory phoc -C $O/phoc.ini > $O/kwin.log 2>&1 &
else KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 kwin_wayland --virtual --no-lockscreen --socket ahl --width $W --height $H > $O/kwin.log 2>&1 & fi
KP=\$!; for i in \$(seq 50); do [ -S $XDG_RUNTIME_DIR/ahl ] && break; sleep 0.2; done
export WAYLAND_DISPLAY=ahl
python3 -I $T/broker/notifyd.py $O/notify.log > $O/notifyd.log 2>&1 &
NP=\$!
T=$T CLI=${AHL_TEST_CLI:-$T/own/bin/ahl} O=$O APPS=$RUN/ahl/apps APPSLOG=$RUN/ahl/log DATA=$XDG_DATA_HOME
drive() { local p=\$1; shift; python3 -I $T/broker/appdrive.py $O $RUN/ahl/log/\$p.log $O/hooks $(readlink -f $T/own)/bin/fakein \$p "\$@" > $O/drive-\$p.txt 2>&1; local r=\$?; cat $O/drive-\$p.txt; [ \$r = 0 ] && ! grep -q '^FAIL' $O/drive-\$p.txt; }
waitlog() { for i in \$(seq \$(( \${3:-60} * 10 ))); do grep -qaE "\$2" "\$1" 2>/dev/null && return 0; sleep 0.1; done; echo "timeout: \$2 in \$1"; return 1; }
# this test's processes of a program (its sandboxes show this directory's files, in mountinfo by their path in the file system)
read -r FSR FST < <(findmnt -nro FSROOT,TARGET -T \$O); FSR=\${FSR%/}/\${O#\${FST%/}/}
mine() { local p; for p in \$(pgrep -u \$(id -u) -f "\$1"); do grep -qF -e "\$FSR/run/ahl/" -e "\$O/run/ahl/" /proc/\$p/mountinfo 2> /dev/null || grep -qF "\$O/run/" /proc/\$p/environ 2> /dev/null || continue; echo \$p; done; }
desktop_exec() { local e=$XDG_DATA_HOME/applications/io.github.Jimbambuli.AHL.\$1.desktop; [ -f \$e ] || { echo "no desktop entry \$e"; return 1; }
  eval "\$(sed -n 's/^Exec=//p' \$e)"; }
. $S; RC=\$?
\$CLI stop > /dev/null 2>&1
kill \$KP \$NP; wait
exit \$RC
IN
# the session, the world and the bus end with this script, whatever its end (dbus-run-session's bus outlives one that is killed; dbus-daemon may lose a parent-death signal when
# it starts): a process of its own, whose command line does not name the test, waits for that end
export CLI=${AHL_TEST_CLI:-$T/own/bin/ahl}
exec 3< <(exec dbus-daemon --nofork --print-address --config-file=$T/data/bus.conf); BUS=$!
setsid bash -c 'tail --pid=$1 -f /dev/null; timeout 60 "$CLI" stop; kill $2' - $$ $BUS 3<&- > /dev/null 2>&1 < /dev/null & END=$!
read -r DBUS_SESSION_BUS_ADDRESS <&3 || { echo "pkg.sh: no session bus"; exit 1; }; export DBUS_SESSION_BUS_ADDRESS
nice -n 19 ionice -c3 setpriv --pdeathsig TERM bash $RUN/inner.sh 3<&-; r=$?
kill -- -$END; kill $BUS; exit $r

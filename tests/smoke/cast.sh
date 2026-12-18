#!/bin/bash
# Smoke test "cast": an app's screen capture (MediaProjection) in the device world (owner's decision 18.12.2026, G15; AHL 8.3
# §8: Android's permission plus the desktop's consent), in a test session of its own as clipboard.sh (KWin). The app casttest
# asks for a MediaProjection (createScreenCaptureIntent). The consent is Android's dialog (AOSP's MediaProjection consent: the
# activity config_mediaProjectionPermissionDialogComponent names, in AHL's system package AhlDesktopFiles) AND the desktop's
# dialog (the ScreenCast portal: a real xdg-desktop-portal on the test session's bus with portalimpl.py's ScreenCast,
# portalimpl.sh, which answers as the user would). The source is Android's display (AOSP's: the projection mirrors the
# display into the app's virtual display), not the portal's stream: the test desktop's screen cast is a PipeWire stream of
# another colour (videotestsrc magenta ff00ff, as a compositor's), which must not show; casttest's window is green (00c000).
# The dialog's buttons are clicked by the desktop's pointer (KWin's fake input) where WindowManager's dump has them.
#  1. yes in both: Android's dialog shows first (the desktop is not asked before its yes), then the portal (CreateSession,
#     SelectSources of a monitor, Start), the app gets the projection (RESULT_OK with the token), its 400x400 display shows
#     Android's display (casttest's green, no magenta, black above the display fitted in), a second display on the token is
#     refused, and the projection's end closes the portal's session;
#  2. no in Android's dialog: RESULT_CANCELED, the desktop is not asked;
#  3. yes in Android's dialog, no in the desktop's: RESULT_CANCELED, the portal's session closed;
#  4. yes in both, the desktop ends the sharing (the portal's session closed by the desktop): Android's projection stops;
#  5. an app does not find the broker's service ahl.app_config (the screen cast's way from the dialog to the desktop).
# usage: cast.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; P=io.github.jimbambuli.ahl.casttest
if [ -z "$AHL_WINDOW_SESSION" ]; then   # the test session's bus (no service activation: nothing outlives it)
  rm -rf $O/xdg; mkdir -p $O/xdg $O/home; chmod 700 $O/xdg
  export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg XDG_CONFIG_HOME=$O/home/.config XDG_DATA_HOME=$O/home/.local/share XDG_CACHE_HOME=$O/home/.cache
  export LANG=C.UTF-8 QT_QPA_PLATFORM=wayland DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus AHL_WINDOW_SESSION=1
  unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN PIPEWIRE_REMOTE
  exec dbus-run-session --config-file=$T/data/bus.conf -- bash $0 "$@"
fi
[ "$XDG_RUNTIME_DIR" = $O/xdg ] || exit 2   # never the desktop's own session
ok=0; : > $O/summary.txt; rm -f $O/done $O/deny
H=$(mktemp -d /tmp/ahl-window.XXXXXX)   # short: its sockets' paths have at most 108 bytes
mkdir -p $XDG_CONFIG_HOME/glib-2.0/settings
KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 kwin_wayland --virtual --no-lockscreen --socket ahlwin --width 1600 --height 1400 > $O/kwin.log 2>&1 & KP=$!
for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahlwin ] && break; sleep 0.2; done
export WAYLAND_DISPLAY=ahlwin
# the desktop's screen cast: PipeWire (no devices of the machine) with a compositor's stream, the portal with its backend
mkdir -p $XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d
printf 'wireplumber.profiles = {\n  main = {\n%s  }\n}\n' "$(for m in alsa alsa-midi bluez bluez-midi v4l2 libcamera; do echo "    monitor.$m = disabled"; done)" \
  > $XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d/no-devices.conf
pipewire > $O/pipewire.log 2>&1 & PWP=$!
for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/pipewire-0 ] && break; sleep 0.1; done
wireplumber > $O/wireplumber.log 2>&1 & WPP=$!
gst-launch-1.0 -q videotestsrc is-live=true pattern=solid-color foreground-color=0xffff00ff ! video/x-raw,format=BGRx,width=1280,height=720,framerate=30/1 \
  ! pipewiresink mode=provide client-name=ahl-testscreen stream-properties=props,media.class=Video/Source,node.name=ahl-testscreen > $O/gst.log 2>&1 & GP=$!
for i in $(seq 50); do pw-cli ls Node 2>/dev/null | grep -q ahl-testscreen && break; sleep 0.1; done
AHL_IMPL_SCREEN=ahl-testscreen AHL_IMPL_SCREEN_DENY=$O/deny bash $B/portalimpl.sh $O/portal > /dev/null 2>&1 & PIP=$!
for i in $(seq 100); do dbus-send --session --print-reply --dest=org.freedesktop.DBus /org/freedesktop/DBus org.freedesktop.DBus.NameHasOwner \
  string:org.freedesktop.portal.Desktop 2>/dev/null | grep -q "boolean true" && break; sleep 0.1; done
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind-try /dev/udmabuf /dev/udmabuf --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H
  --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk)   # as window.sh
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
# the test session's bus in the world's sandbox (its own /tmp): the broker asks the portal there (as clipboard.sh)
BUSP=$(sed -n 's/^unix:path=\([^,]*\).*/\1/p' <<< "$DBUS_SESSION_BUS_ADDRESS"); [ -S "$BUSP" ] && SB+=(--bind $BUSP $BUSP)
setsid nice -n 19 "${SB[@]}" bash -c 'bash /app/ahl/broker/device-world.sh & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > '$O'/logcat.txt 2>&1 &
  for i in $(seq 1800); do [ -e '$O'/done ] && break; kill -0 $w || break; sleep 0.1; done
  kill $w; wait $w' > $O/broker.log 2>&1 & BW=$!
for i in $(seq 1200); do grep -q 'broker: serving /' $O/broker.log && break; kill -0 $BW 2>/dev/null || break; sleep 0.1; done
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
sh() { timeout 120 bash $B/box.sh am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS
L=$O/logcat.txt; I=$O/portal/impl.log; touch $I
waitfor() { for i in $(seq $(( $2 * 10 ))); do [ $(grep -cE "$1" $L) -ge ${3:-1} ] && return 0; sleep 0.1; done; return 1; }
iwait() { for i in $(seq $(( $2 * 10 ))); do [ $(grep -cE "$1" $I) -ge ${3:-1} ] && return 0; sleep 0.1; done; return 1; }
drive() { python3 -I $B/appdrive.py $O $L $O $T/own/bin/fakein $P "$@"; }   # KWin script steps on casttest's window
for a in casttest hello; do sh package install -S $(stat -c %s $B/$a.apk) < $B/$a.apk >> $O/install.txt 2>&1; done
# ask N [EXTRAS]: casttest started anew (its consent request, its task's window on the desktop); the dialog's views found
# (WindowManager's dump: the button's place on the display, less the task's place: on its window)
ask() { sh activity force-stop $P > /dev/null 2>&1; local n=$(grep -cE "hwc3-wayland: task [0-9]+: app $P " $L)
  sh activity start -n $P/.Main "${@:2}" > $O/start-$1.txt 2>&1
  waitfor "hwc3-wayland: task [0-9]+: app $P " 30 $((n + 1)); TK=$(grep -oE "hwc3-wayland: task [0-9]+: app $P " $L | tail -1 | awk '{print $3}' | tr -d :)
  waitfor "hwc3-wayland: -> broker: shown $TK( |\$)" 20
  local end=$(( $(date +%s) + 20 ))
  while [ $(date +%s) -lt $end ]; do sh window dump-visible-window-views > $O/views-$1.zip 2> /dev/null
    python3 -I $B/viewdump.py $O/views-$1.zip > $O/views-$1.txt 2> /dev/null; grep -q ' id/button1 \| android:id/button1 ' $O/views-$1.txt && break; sleep 0.2; done
  sleep 1; }
# press N BUTTON: the desktop's pointer on the dialog's button (id/button1 yes, id/button2 no); 1: no such button
press() { local v; v=$(python3 -I $B/viewdump.py --pick id/$2 < $O/views-$1.txt) || { echo "no $2" >> $O/drive.txt; return 1; }
  read -r BX BY <<< "$v"; read -r SX SY _ < <(grep -oE -- "hwc3-wayland: task $TK at [0-9]+,[0-9]+ [0-9]+x[0-9]+" $L | tail -1 | awk '{split($5, p, ","); print p[1], p[2]}')
  drive "tapxy:$((BX - ${SX:-0})),$((BY - ${SY:-0}))" >> $O/drive.txt 2>&1; }
done_n() { grep -cE "casttest *: done" $L; }
# 5. (first: the world ends after 30 s without an app's process) an app does not find ahl.app_config
sh activity start-activity -W -n io.github.jimbambuli.ahl.hello/.Main > $O/start-hello.txt 2>&1; waitfor 'HELLO onResume' 30
sh activity broadcast -a io.github.jimbambuli.ahl.hello.SERVICE -p io.github.jimbambuli.ahl.hello --es name ahl.app_config >> $O/broadcast.txt 2>&1
waitfor 'HELLO service ahl.app_config' 10; sh activity force-stop io.github.jimbambuli.ahl.hello > /dev/null 2>&1
# 1. yes in both
ask 1; NC1=$(grep -c '^CreateSession' $I); press 1 button1 && waitfor "casttest *: done" 60 1 && iwait '^Session.Close ' 10
# 2. no in Android's dialog
NC2=$(grep -c '^CreateSession' $I); ask 2; press 2 button2 && waitfor "casttest *: done" 30 2; sleep 1; NC2B=$(grep -c '^CreateSession' $I)
# 3. yes in Android's dialog, no in the desktop's
touch $O/deny; NS3=$(grep -c '^Start' $I); NX3=$(grep -c '^Session.Close ' $I); ND3=$(grep -cE "casttest *: done" $L)
ask 3; press 3 button1 && waitfor "casttest *: done" 30 $((ND3 + 1)) && iwait '^Session.Close ' 10 $((NX3 + 1)); rm -f $O/deny
# 4. yes in both, the desktop ends the sharing
NST=$(grep -cE "casttest *: stopped" $L)
ask 4 --ez hold true; press 4 button1 && waitfor "casttest *: holding" 60 && { kill -USR1 $(pgrep -P $PIP -f portalimpl.py) 2>/dev/null; waitfor "casttest *: stopped" 20 $((NST + 1)); }

touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done
kill $PIP 2>/dev/null; wait $PIP 2>/dev/null; kill $GP $WPP $PWP 2>/dev/null; wait $GP $WPP $PWP 2>/dev/null
kill $KP 2>/dev/null; wait $KP 2>/dev/null
grep -E 'casttest *:|AhlDesktop|MediaProjection|HELLO service' $L | cut -c1-240 > $O/cast.txt
grep -E 'screen cast' $O/broker.log | cut -c1-240 >> $O/cast.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
R="casttest *: "
chk "1. Android's dialog (AOSP's consent: its yes and no buttons) shows first: the desktop is not asked before its yes" \
  "grep -qE ' id/button1 | android:id/button1 ' $O/views-1.txt && grep -qE ' id/button2 | android:id/button2 ' $O/views-1.txt && [ '$NC1' = 0 ]"
chk "... then the desktop's: the ScreenCast portal (CreateSession, SelectSources of a monitor, Start)" \
  "grep -q '^CreateSession' $I && grep -qE \"^SelectSources .*'types': 1\" $I && grep -q '^Start' $I"
chk "... the app gets the projection (RESULT_OK with the token)" "grep -qE '${R}result 7 -1 true' $L"
chk "... its display 400x400 on the token" "grep -qE '${R}display [0-9]+ 400x400' $L"
read -r G M TOP < <(grep -oE "${R}frame 400x400 green [0-9]+ magenta [0-9]+ top [0-9a-f]+" $L | head -1 | awk '{print $5, $7, $9}')
chk "... the picture is Android's display (casttest's green ${G:-?} pixels, the desktop's stream's magenta ${M:-?}), the display fitted in (top ${TOP:-?})" \
  "[ '${G:-0}' -ge 1000 ] && [ '${M:-x}' = 0 ] && [ '$TOP' = 000000 ]"
chk "... a second display on the token: SecurityException" "grep -qE '${R}again SecurityException' $L"
chk "... the projection's end (the app's stop) closes the portal's session" "grep -qE '${R}stopped' $L && grep -q '^Session.Close ' $I"
chk "2. no in Android's dialog: RESULT_CANCELED, the desktop not asked" "grep -qE '${R}result 7 0 false' $L && [ '$NC2' = '$NC2B' ]"
chk "3. yes in Android's dialog, no in the desktop's: RESULT_CANCELED, the portal's session closed" \
  "[ \$(grep -cE '${R}result 7 0 false' $L) -ge 2 ] && [ \$(grep -c '^Start' $I) -gt '$NS3' ] && [ \$(grep -c '^Session.Close ' $I) -gt '$NX3' ]"
chk "4. the desktop ends the sharing (its session closed): Android's projection stops" \
  "grep -q '^Session.Closed ' $I && [ \$(grep -cE '${R}stopped' $L) -gt '$NST' ] && grep -qE '${R}holding' $L"
chk "5. an app does not find the broker's service ahl.app_config" "grep -q 'HELLO service ahl.app_config not found' $L"
chk "every process ended with the test: the world's, the portal's and the compositor" "! pgrep -s $BW > /dev/null && ! kill -0 $KP 2>/dev/null && ! kill -0 $PIP 2>/dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H
cat $O/summary.txt
exit $ok

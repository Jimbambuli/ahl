# world.sh: the smoke parts' driver on the device world (AHL draft 7.3 §14), sourced by a part's script. One place for what
# window.sh, sysserv.sh and e2e.sh do each: the world in a sandbox as ahl's (broker/device-world.sh), with or without
# a desktop session of the test's own, and AOSP's means to drive and read it, no hooks in the apps:
#   install and start through the unchanged PackageManager and ActivityManager (`cmd package install`, `cmd activity
#   start-activity -W`: its TotalTime is the time to the first frame drawn), the frames from `dumpsys gfxinfo`, views and their
#   places from WindowManager's view dump (`cmd window dump-visible-window-views`, viewdump.py), input through InputManager
#   (`cmd input tap|text|keyevent`), the apps' logs from their log files (AHL_LOG: PKG.log) and the world's logcat.
# env WORLD_SCALE (desktop): the scale of KWin's virtual output (kscreen-doctor) at the world's start.
# env WORLD_OUTPUT (desktop): the size of KWin's virtual output, WxH (default 1600x1400).
# usage (at the top of a part's script):  . $(dirname $0)/world.sh; world_init TREE OUTDIR [desktop] -- "$@"
#   desktop: a test session of its own (kwin_wayland --virtual, a private runtime directory on the test bus data/bus.conf);
#   never the desktop's own session. Then world_start [BWRAP-ARGS...], the steps, world_stop, chk ..., world_end.
# The views carry no text: WindowManager's dump leaves the views' text out (ViewDebug.dumpEncoded: no user properties), and
# uiautomator's needs AccessibilityManagerService, which the world has not (data/system-services.txt). A view is named by
# its resource id (id/NAME, PACKAGE:id/NAME) or by its class and number in the window (Button#2: the second android.widget.Button).

. $(dirname ${BASH_SOURCE[0]})/serving.sh
world_init() {   # TREE OUTDIR [desktop] -- ARGS (the script's, for its new start in the test session)
  T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; WMODE=${3:-plain}; [ "$3" = -- ] && WMODE=plain
  WORLD_OUTPUT=${WORLD_OUTPUT:-1600x1400}
  if [ $WMODE = desktop ] && [ -z "$AHL_WORLD_SESSION" ]; then   # the test session's bus (no service activation: nothing outlives it)
    while [ $# -gt 0 ] && [ "$1" != -- ]; do shift; done; shift
    rm -rf $O/xdg; mkdir -p $O/xdg $O/home; chmod 700 $O/xdg
    export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg XDG_CONFIG_HOME=$O/home/.config XDG_DATA_HOME=$O/home/.local/share XDG_CACHE_HOME=$O/home/.cache
    export LANG=C.UTF-8 QT_QPA_PLATFORM=wayland DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus AHL_WORLD_SESSION=1
    unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN
    exec dbus-run-session --config-file=$T/data/bus.conf -- bash $0 "$@"
  fi
  if [ $WMODE = desktop ]; then [ "$XDG_RUNTIME_DIR" = $O/xdg ] || exit 2   # never the desktop's own session
  else
    mkdir -p $O/xdg $O/home; chmod 700 $O/xdg
    export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg LANG=C.UTF-8
    export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/session_bus
    unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN
    unset XDG_DOWNLOAD_DIR XDG_DOCUMENTS_DIR XDG_PICTURES_DIR XDG_MUSIC_DIR XDG_VIDEOS_DIR; export XDG_CONFIG_HOME=$O/home/.config   # never the user's folders
  fi
  ok=0; : > $O/summary.txt; rm -f $O/done $O/shot-*.png; L=$O/logcat.txt
  trap world_reap EXIT
}
# at the script's end, whatever the end: the test's own buses (theirs and its fakes' sockets in OUTDIR) end with it
world_reap() { pkill -f -- "--address=unix:path=$O/" 2>/dev/null; return 0; }

# world_prio: WP, a command prefix giving the desktop's stand-ins (KWin, PipeWire, test cameras) their CPU share first, as window.sh
world_prio() {
  local ur=/run/user/$(id -u); WP=()
  [ -n "$WPOK" ] || { env XDG_RUNTIME_DIR=$ur DBUS_SESSION_BUS_ADDRESS=unix:path=$ur/bus systemd-run --user --scope -q -p CPUWeight=1000 true > /dev/null 2>&1 && WPOK=yes || WPOK=no; }
  [ $WPOK = yes ] && WP=(env XDG_RUNTIME_DIR=$ur DBUS_SESSION_BUS_ADDRESS=unix:path=$ur/bus systemd-run --user --scope -q -p CPUWeight=1000
    -p CollectMode=inactive-or-failed env XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS)
  return 0
}

world_pipewire() {   # [libcamera DIR]: a private PipeWire in the test's runtime directory (no device monitors), its default sink a
  # null sink "out"; for the world: world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0. It ends in world_stop.
  # libcamera DIR: WirePlumber's libcamera monitor too, on libcamera's virtual pipeline handler alone with its configuration
  # DIR/virtual.yaml (bound over the system's /usr/share/libcamera/pipeline/virtual), without the machine's /dev: never a
  # real camera
  local lc=disabled bw=
  if [ "$1" = libcamera ]; then
    lc="required, monitor.camera.seat-monitoring = disabled, support.logind = disabled"
    bw="bwrap --dev-bind / / --dev /dev --bind /dev/shm /dev/shm --dev-bind-try /dev/dma_heap /dev/dma_heap --ro-bind $2 /usr/share/libcamera/pipeline/virtual --die-with-parent --"
  fi
  mkdir -p $XDG_RUNTIME_DIR/pw/wireplumber/wireplumber.conf.d
  echo "wireplumber.profiles = { main = { monitor.alsa = disabled, monitor.alsa-midi = disabled, monitor.bluez = disabled,
  monitor.bluez-midi = disabled, monitor.v4l2 = disabled, monitor.libcamera = $lc } }" > $XDG_RUNTIME_DIR/pw/wireplumber/wireplumber.conf.d/90-ahl.conf
  export PIPEWIRE_RUNTIME_DIR=$XDG_RUNTIME_DIR PULSE_RUNTIME_PATH=$XDG_RUNTIME_DIR/pulse; unset PIPEWIRE_REMOTE; world_prio
  "${WP[@]}" pipewire > $O/pipewire.log 2>&1 & PWS=$!
  for i in $(seq 100); do [ -S $XDG_RUNTIME_DIR/pipewire-0 ] && break; sleep 0.1; done
  XDG_CONFIG_HOME=$XDG_RUNTIME_DIR/pw LIBCAMERA_PIPELINES_MATCH_LIST=virtual "${WP[@]}" $bw wireplumber > $O/wireplumber.log 2>&1 & PWS="$PWS $!"
  "${WP[@]}" pipewire-pulse > $O/pipewire-pulse.log 2>&1 & PWS="$PWS $!"
  for i in $(seq 100); do [ -S $XDG_RUNTIME_DIR/pulse/native ] && pactl info > /dev/null 2>&1 && break; sleep 0.1; done
  pactl load-module module-null-sink sink_name=out rate=48000 channels=2 > /dev/null; pactl set-default-sink out
}

world_bus() {   # a session bus of the test's own with its socket in OUTDIR, which the world's sandbox binds (the test session's bus
  # of dbus-run-session has its socket in the host's /tmp, which the sandbox does not see): for desktop services a part fakes on it
  # (before world_start); it ends in world_stop
  rm -f $O/bus.txt; dbus-daemon --session --nofork --print-address=1 --address=unix:path=$O/bus > $O/bus.txt 2>&1 & WBD=$!
  await 30 test -s $O/bus.txt
  export DBUS_SESSION_BUS_ADDRESS=$(head -1 $O/bus.txt)
}

world_start() {   # [BWRAP-ARGS...]: the world (and the desktop session's KWin); returns when the broker serves; it ends after
  # WORLD_MAX_S seconds at the latest (default: the part's bound AHL_PART_LIMIT, else 180)
  H=${WH:-$(mktemp -d /tmp/ahl-world.XXXXXX)}   # short: its sockets' paths have at most 108 bytes; WH: the data of a world before (a restart)
  if [ $WMODE = desktop ]; then
    # its log with KWin's decisions (activation, focus), as window.sh's
    world_prio; QT_LOGGING_RULES="kwin_core.debug=true" KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 "${WP[@]}" kwin_wayland --virtual --no-lockscreen --socket ahlworld --width ${WORLD_OUTPUT%x*} --height ${WORLD_OUTPUT#*x} > $O/kwin.log 2>&1 & KP=$!
    for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahlworld ] && break; sleep 0.2; done
    export WAYLAND_DISPLAY=ahlworld
    [ -z "$WORLD_SCALE" ] || kscreen-doctor output.1.scale.$WORLD_SCALE > $O/scale.txt 2>&1   # the output's scale (the desktop's display settings), before the world
  fi
  local SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
    --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
    --dev-bind-try /dev/udmabuf /dev/udmabuf --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H
    --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk)   # as ahl's world_sandbox; the starter app: its stand-in
  for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
  SB+=("$@")   # after the tree: a part's own binds may lie over a file of it
  : > $O/broker.log   # emptied here, not by the background job's redirection: a world before wrote "serving" into it too
  setsid nice -n 19 "${SB[@]}" bash -c 'bash /app/ahl/broker/device-world.sh & w=$!
    for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
    env -i /system/bin/logcat -b all > '$O'/logcat.txt 2>&1 &
    [ -z "$AHL_WORLD_IN" ] || $AHL_WORLD_IN &   # a part'"'"'s driver beside the broker (world_start --setenv AHL_WORLD_IN COMMAND)
    for i in $(seq '$(( ${WORLD_MAX_S:-${AHL_PART_LIMIT:-180}} * 10 ))'); do [ -e '$O'/done ] && break; kill -0 $w || break; sleep 0.1; done
    kill $w; wait $w' > $O/broker.log 2>&1 & BW=$!
  # (a bound in s, not in rounds of the loop: a busy machine makes each round longer; 180 s of an idle one, as build's bounds)
  await_serving $O/broker.log $BW
  export AHL_B=$B; . $B/layout.sh; ahl_layout $H; WL=$H/log
}

sh() { timeout 120 bash $B/box.sh am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS (uid 2000)
dumpsys() { timeout 60 bash $B/box.sh am cmd dumpsys "$@"; }
install_apks() { local a; for a; do sh package install $INSTALL_ARGS -S $(stat -c %s $a) < $a; done >> $O/install.txt 2>&1; }   # APK... (INSTALL_ARGS: pm's, e.g. --abi arm64-v8a)
uidof() { sh package list packages -U $1 | sed -n "s/^package:$1 uid:\([0-9]*\)$/\1/p"; }
applog() { cat $WL/$1.log $WL/$1.*.log 2>/dev/null; }   # PACKAGE: its processes' log (AHL_LOG; after world_stop the copy in OUTDIR/log)
# await S CMD...: CMD again until it holds, S seconds at most (a state, not a time; slow under load is fine, a hang ends at S)
await() { local t=$((SECONDS + $1)); shift; until "$@"; do [ $SECONDS -lt $t ] || return 1; sleep 0.1; done; }
# waitfor REGEX S [N]: N lines (default 1) matching in the world's logcat and the apps' logs, within S seconds
waitfor() { for i in $(seq $(( $2 * 10 ))); do [ $(cat $L $WL/*.log 2>/dev/null | grep -cE "$1") -ge ${3:-1} ] && return 0; sleep 0.1; done; return 1; }

# start NAME COMPONENT [INTENT-ARGS]: am start -W; OUTDIR/start-NAME.txt, the time to its first frame (TotalTime) in the summary
start() {
  local n=$1; shift; sh activity start-activity -W -n "$@" > $O/start-$n.txt 2>&1
  local t=$(sed -n 's/^TotalTime: //p' $O/start-$n.txt)
  [ -n "$t" ] && echo "time   $n: first frame $t ms after the start (am start -W TotalTime)" >> $O/times.txt
  grep -q '^Status: ok' $O/start-$n.txt
}
frames() { dumpsys gfxinfo $1 | sed -n 's/^Total frames rendered: //p' | head -1; }   # PACKAGE: frames its windows drew

# views [WINDOW-REGEX]: the visible windows' views (WindowManager's dump) as lines "WINDOW CLASS ID X Y W H" (display px)
views() { sh window dump-visible-window-views > $O/views.zip 2>/dev/null; python3 -I $B/viewdump.py $O/views.zip "${1:-.}"; }
# winpos PACKAGE: "X Y", the top left of the package's first window on the display (WindowManager: its frame)
winpos() { dumpsys window windows | awk -v p="$1/" 'index($0, "Window #") {f = index($0, p) > 0} f && match($0, / frame=\[-?[0-9]+,-?[0-9]+\]/) {s = substr($0, RSTART + 8, RLENGTH - 9); sub(",", " ", s); print s; exit}'; }
# tap SELECTOR [WINDOW-REGEX]: a tap (InputManager) in the middle of the view (see the head); fails if there is none
tap() {
  local v; for i in $(seq 50); do v=$(views "${2:-.}" | python3 -I $B/viewdump.py --pick "$1") && break; sleep 0.2; done
  [ -n "$v" ] || { echo "tap $1: no such view" >> $O/drive.txt; return 1; }
  echo "tap $1 at $v" >> $O/drive.txt; sh input tap $v >> $O/drive.txt 2>&1
}
text() { sh input text "$1" >> $O/drive.txt 2>&1; }   # into the focused view
key() { sh input keyevent "$@" >> $O/drive.txt 2>&1; }

chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }

world_stop() {   # the world ends, and with it every process of the test (the desktop session's KWin too); WKEEP=1: its data stays for a restart
  touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
  kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done
  [ -n "$KP" ] && { kill $KP 2>/dev/null; wait $KP 2>/dev/null; }; rm -f $O/done
  [ -n "$PWS" ] && { kill $PWS 2>/dev/null; wait $PWS 2>/dev/null; }
  [ -n "$WBD" ] && { kill $WBD 2>/dev/null; wait $WBD 2>/dev/null; }
  chk "every process ended with the world" "! pgrep -s $BW > /dev/null && { [ -z '$KP' ] || ! kill -0 $KP 2>/dev/null; }"
  mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; [ "$WKEEP" = 1 ] || { findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H; }; WL=$O/log
}
world_end() { cat $O/times.txt >> $O/summary.txt 2>/dev/null; cat $O/summary.txt; exit $ok; }

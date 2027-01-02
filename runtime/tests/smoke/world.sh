# world.sh: the smoke parts' driver on the device world, sourced by a part's script: the world in a sandbox as ahl's, with or without a test desktop session, driven by AOSP's own means (cmd package/activity/input/window, dumpsys gfxinfo), no hooks in apps.
# env AHL_TEST_COMPOSITOR=mutter (desktop): GNOME's compositor instead of KWin (parts with input and screenshot below).
#   =phoc: the phones' one (Phosh), its screenshots by grim; of input it has the pointer (wlrinput.py, which the part names in its files), no keys
# env WORLD_SCALE, WORLD_OUTPUT (desktop): scale and WxH (default 1600x1400) of KWin's virtual output; WORLD_OUTPUTS: so many of them.
# usage: . $(dirname $0)/world.sh; world_init TREE OUTDIR [desktop] -- "$@"; then world_start [BWRAP-ARGS...], steps, world_stop, chk ..., world_end.
# Views carry no text (WindowManager's dump omits it, no accessibility service); a view is named by resource id (id/NAME, PACKAGE:id/NAME) or class#number (Button#2).

. $(dirname ${BASH_SOURCE[0]})/serving.sh
. $(dirname ${BASH_SOURCE[0]})/pwprivate.sh
world_init() {   # TREE OUTDIR [desktop] -- ARGS (the script's, for its new start in the test session)
  T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; WMODE=${3:-plain}; [ "$3" = -- ] && WMODE=plain
  WORLD_OUTPUT=${WORLD_OUTPUT:-1600x1400}
  [[ $PATH = $T/bin:* ]] || export PATH=$T/bin:$PATH   # the tree's bwrap before the system's, as ahl does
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
  export AHL_LOGS=${AHL_LOGS-verbose}   # as build sets it: a part started alone reads the same lines
  ok=0; : > $O/summary.txt; rm -f $O/done $O/shot-*.png; L=$O/logcat.txt
  trap 'compositor_end; world_reap' EXIT
}
# at the script's end, whatever the end: the desktop session's compositor, by its pid (KWin has a capability: its environment is not readable), and
# the test's own buses end with it
compositor_end() { [ -z "$KP" ] || { kill $KP; for i in $(seq 50); do kill -0 $KP || break; sleep 0.1; done; kill -KILL $KP; } 2>/dev/null; KP=; }
world_reap() { kill $(world_pids "[-]-address=unix:path=$O/") 2>/dev/null; return 0; }
# world_pids REGEX: the pids of this test's processes whose command line matches, never another test's or the user's: by their environment, or
# (an app's, a service's) by the world's data directory among their mounts
world_pids() {
  local p; for p in $(pgrep -u $(id -u) -f -- "$1"); do
    if grep -qszxF -e "HOME=$HOME" -e "XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR" /proc/$p/environ || { [ -n "$WDIR" ] && grep -qsF "/${WDIR##*/}/" /proc/$p/mountinfo; }; then echo $p; fi
  done
}
world_none() { [ -z "$(world_pids "$1")" ]; }   # REGEX: no such process

# only_std CMD...: without the descriptors of whoever runs the test, such as a lock, which a compositor left over would keep
only_std() { local f; for f in /proc/$BASHPID/fd/*; do f=${f##*/}; [ $f -le 2 ] || [ $f = 255 ] || eval "exec $f>&-"; done; exec "$@"; }
# world_prio: WP, a command prefix giving the desktop's stand-ins their CPU share first, as window.sh
world_prio() {
  local ur=/run/user/$(id -u); WP=()
  [ -n "$WPOK" ] || { env XDG_RUNTIME_DIR=$ur DBUS_SESSION_BUS_ADDRESS=unix:path=$ur/bus systemd-run --user --scope -q -p CPUWeight=1000 true > /dev/null 2>&1 && WPOK=yes || WPOK=no; }
  [ $WPOK = yes ] && WP=(env XDG_RUNTIME_DIR=$ur DBUS_SESSION_BUS_ADDRESS=unix:path=$ur/bus systemd-run --user --scope -q -p CPUWeight=1000
    -p CollectMode=inactive-or-failed env XDG_RUNTIME_DIR=$XDG_RUNTIME_DIR DBUS_SESSION_BUS_ADDRESS=$DBUS_SESSION_BUS_ADDRESS)
  return 0
}

world_pipewire() {   # [libcamera DIR]: a private PipeWire in the test's runtime directory (no device monitors), its default sink a
  # null sink "out"; for the world: world_start --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0. Ends in world_stop.
  # A part that also runs with PulseAudio (AHL_TEST_SOUND=pulse, sound_private): world_start "${SOUND_ENV[@]}"
  # libcamera DIR: also WirePlumber's libcamera monitor on the virtual pipeline handler (config DIR/virtual.yaml), never a real camera
  export PIPEWIRE_RUNTIME_DIR=$XDG_RUNTIME_DIR PULSE_RUNTIME_PATH=$XDG_RUNTIME_DIR/pulse; unset PIPEWIRE_REMOTE; world_prio
  local PW_PREFIX=("${WP[@]}") PW_WP_PREFIX=
  [ "$1" != libcamera ] || PW_WP_PREFIX="bwrap --dev-bind / / --dev /dev --bind /dev/shm /dev/shm --dev-bind-try /dev/dma_heap /dev/dma_heap --ro-bind $2 /usr/share/libcamera/pipeline/virtual --die-with-parent --"
  if [ $# = 0 ]; then sound_private $O; else pw_private $O pulse $1; fi; PWS=$PW_PIDS
  pw_null_sink out rate=48000 channels=2
}

world_bus() {   # a session bus of the test's own with its socket in OUTDIR, which the world's sandbox binds (the test session's bus
  # of dbus-run-session has its socket in the host's /tmp, which the sandbox does not see): for desktop services a part fakes on it; ends in world_stop
  rm -f $O/bus.txt; dbus-daemon --config-file=$T/data/bus.conf --nofork --print-address=1 --address=unix:path=$O/bus > $O/bus.txt 2>&1 & WBD=$!
  await 30 test -s $O/bus.txt
  export DBUS_SESSION_BUS_ADDRESS=$(head -1 $O/bus.txt)
}

world_start() {   # [BWRAP-ARGS...]: the world (and the desktop session's KWin); returns when the broker serves; it ends after
  # WORLD_MAX_S seconds at the latest (default: the part's bound AHL_PART_LIMIT, else 180)
  H=${WH:-$(mktemp -d /tmp/ahl-world.XXXXXX)}   # short: its sockets' paths have at most 108 bytes; WH: the data of a world before (a restart)
  WDIR=$H
  mkdir -p $H.outside/log; : >> $H.outside/cmd.lock
  SEAT_HELD=
  if [ $WMODE = desktop ]; then
    # its log with KWin's decisions (activation, focus), as window.sh's
    if [ "$AHL_TEST_COMPOSITOR" = mutter ]; then   # GNOME's compositor, its seat over a remote desktop session (world_seat)
      mkdir -p $XDG_CONFIG_HOME/glib-2.0/settings; world_prio
      GSETTINGS_BACKEND=keyfile only_std "${WP[@]}" mutter --headless --wayland --no-x11 --wayland-display ahlworld --virtual-monitor $WORLD_OUTPUT@60 > $O/kwin.log 2>&1 & KP=$!
    elif [ "$AHL_TEST_COMPOSITOR" = phoc ]; then   # wlroots names its socket wayland-0 itself
      printf '[output:HEADLESS-1]\nmode = %s\nscale = 1\n' $WORLD_OUTPUT > $O/phoc.ini
      WLR_BACKENDS=headless WLR_HEADLESS_OUTPUTS=1 WLR_LIBINPUT_NO_DEVICES=1 GSETTINGS_BACKEND=memory only_std phoc -C $O/phoc.ini > $O/kwin.log 2>&1 & KP=$!
      for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/wayland-0 ] && break; sleep 0.2; done; ln -sfn wayland-0 $XDG_RUNTIME_DIR/ahlworld
    else
    world_prio; QT_LOGGING_RULES="kwin_core.debug=true" KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 only_std "${WP[@]}" kwin_wayland --virtual --no-lockscreen --socket ahlworld --width ${WORLD_OUTPUT%x*} --height ${WORLD_OUTPUT#*x} --output-count ${WORLD_OUTPUTS:-1} > $O/kwin.log 2>&1 & KP=$!
    fi
    for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahlworld ] && break; sleep 0.2; done
    export WAYLAND_DISPLAY=ahlworld
    [ "$AHL_TEST_COMPOSITOR" != mutter ] || world_seat
    [ -z "$WORLD_AFTER_KWIN" ] || $WORLD_AFTER_KWIN   # a part's own setting of the desktop before the world starts
    [ -z "$WORLD_SCALE" ] || kscreen-doctor output.1.scale.$WORLD_SCALE > $O/scale.txt 2>&1   # the output's scale (the desktop's display settings), before the world
  fi
  local SB=($T/bin/bwrap --allow-new-privs --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
    --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
    --dev-bind /dev/fuse /dev/fuse --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --bind $H.outside $H.outside --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H
    --setenv PATH /app/ahl/bin:/usr/bin:/bin
    --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk)   # as ahl's world_sandbox; the starter app: its stand-in
  for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
  SB+=("$@")   # after the tree: a part's own binds may lie over a file of it
  : > $O/broker.log   # emptied here, not by the background job's redirection: a world before wrote "serving" into it too
  setsid nice -n 19 "${SB[@]}" bash -c '/app/ahl/own/bin/ahl world & w=$!
    for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
    env -i /system/bin/logcat -b all > '$O'/logcat.txt 2>&1 &
    [ -z "$AHL_WORLD_IN" ] || $AHL_WORLD_IN &   # a part'"'"'s driver beside the broker (world_start --setenv AHL_WORLD_IN COMMAND)
    for i in $(seq '$(( ${WORLD_MAX_S:-${AHL_PART_LIMIT:-180}} * 10 ))'); do [ -e '$O'/done ] && break; kill -0 $w || break; sleep 0.1; done
    kill $w; wait $w' > $O/broker.log 2>&1 & BW=$!
  # a bound in s, not in rounds: a busy machine makes each round longer
  await_serving $O/broker.log $BW
  export AHL_B=$B; . $B/layout.sh; ahl_layout $H; WL=$H/log
}

world_seat() {   # Mutter's seat and screenshots (mutterseat.py) over a private PipeWire
  pw_private $O; PWS="$PW_D $PW_W"; mkfifo $O/seat.in
  AHL_SEAT_SCREEN=1 python3 -I $B/mutterseat.py < $O/seat.in > $O/seat.txt 2>&1 & exec 7> $O/seat.in
  await 10 grep -q '^ready' $O/seat.txt
}
# input STEPS: abs X Y, btn CODE 1|0, key CODE 1|0, sleep MS, on the test desktop's seat (screenshot pixels, scale 1)
input() {
  [ "$AHL_TEST_COMPOSITOR" != phoc ] || { python3 -I $B/wlrinput.py $WORLD_OUTPUT "$@"; return; }
  [ "$AHL_TEST_COMPOSITOR" = mutter ] || { seat_held; $T/own/bin/fakein "$@"; return; }
  local a=() n=$(grep -c '^done' $O/seat.txt)
  while [ $# -gt 0 ]; do case $1 in sleep) a+=("sleep $2"); shift 2;; *) a+=("$1 $2 $3"); shift 3;; esac; done
  printf '%s\n' "${a[@]}" >&7; await 60 seat_done $((n + ${#a[@]}))
}
# KWin's seat has a pointer, a keyboard and touch only while a device is there: one stays until KWin ends, as a desktop's mouse does. Else each input
# comes with a pointer of its own, and what KWin sends before the bridge has taken that (late on a busy machine) is lost
seat_held() {
  [ -z "$SEAT_HELD" ] || return 0; SEAT_HELD=yes
  local n=$(grep -c 'hwc3-wayland: the seat has touch' $L); only_std $T/own/bin/fakein hold > $O/fakein-hold.txt 2>&1 &
  await 10 seat_taken $((n + 1))
}
seat_taken() { [ $(grep -c 'hwc3-wayland: the seat has touch' $L) -ge $1 ]; }
seat_done() { [ $(grep -c '^done' $O/seat.txt) -ge $1 ]; }
# screenshot FILE of the test desktop
screenshot() {
  [ "$AHL_TEST_COMPOSITOR" != phoc ] || { grim $1; return; }
  [ "$AHL_TEST_COMPOSITOR" = mutter ] || { spectacle -b -n -f -o $1 > /dev/null 2>&1; return; }
  local n=$(grep -c '^done' $O/seat.txt); echo "shot $1" >&7; await 30 seat_done $((n + 1))
}

sh() { timeout 120 $T/own/bin/ahl sandbox am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS (uid 2000)
own_network() { [ "$AHL_OWN_NETWORK" != 0 ]; }   # each app in a network namespace of its own, its sockets by rust/appnet
# PACKAGE [off]: it may reach this computer's services at localhost, where a test's server is (AHL Settings' switch; without a network of its own an app does anyway)
computer() { timeout 60 $T/own/bin/ahl sandbox am config put $1 computer $([ "$2" = off ] || echo 1); }
dumpsys() { timeout 60 $T/own/bin/ahl sandbox am cmd dumpsys "$@"; }
install_apks() { local a; for a; do sh package install $INSTALL_ARGS -S $(stat -c %s $a) < $a; done >> $O/install.txt 2>&1; }   # APK... (INSTALL_ARGS: pm's, e.g. --abi arm64-v8a)
uidof() { sh package list packages -U $1 | sed -n "s/^package:$1 uid:\([0-9]*\)$/\1/p"; }
applog() { cat $WL/$1.log $WL/$1.*.log 2>/dev/null; }   # PACKAGE: its processes' log (AHL_LOG; after world_stop the copy in OUTDIR/log)
# await S CMD...: CMD again until it holds, S seconds at most (a state, not a time)
await() { local t=$((SECONDS + $1)); shift; until "$@"; do [ $SECONDS -lt $t ] || return 1; sleep 0.1; done; }
# waitfor REGEX S [N]: N lines (default 1) matching in the world's logcat and the apps' logs, within S seconds
waitfor() { for i in $(seq $(( $2 * 10 ))); do [ $(cat $L $WL/*.log 2>/dev/null | grep -cE "$1") -ge ${3:-1} ] && return 0; sleep 0.1; done; return 1; }

# the shared storage is mounted and MediaProvider has it: after user 0's unlock, beside the first apps, as on a device; what starts right after the world has it a moment later (await 60 storage_mounted)
storage_mounted() { grep -aq 'StorageManagerService: Volume emulated;0 broadcasting mounted' $L; }

# helper_box HELPER: what the sandbox of a HAL's helper of this world leaves it, in one line: its limits, its network, what is mounted (but /usr, AHL's programs, /proc and
# /dev), then "strays" and what it sees of the user's and the world's files (its root directory, from outside; "usr" first: it could be asked)
helper_box() {
  local p r d; p=$(pgrep -s $BW -x $1); [ -n "$p" ] || return 1; r=/proc/$p/root
  echo "$(sed -nE 's/^(NoNewPrivs|Seccomp|CapBnd|CapPrm):\t/\1=/p' /proc/$p/status | tr '\n' ' ')net=$(sed -n 's/^ *\([^ ]*\):.*/\1/p' /proc/$p/net/dev | tr '\n' ,)" \
    "mounts $(cut -d' ' -f5 /proc/$p/mountinfo | grep -vE "^(/|/usr|/etc/ld.so.cache|/lib|/lib64|/bin|/proc(/.*)?|/dev(/.*)?|/newroot|.*/native-[^/]*/[^/]*|.*/own)\$" | sort | tr '\n' ' ')" \
    "strays$([ ! -d $r/usr/bin ] || echo -n ' usr'; for d in /run/user /sys /data /system $H/apps $H/reg $H/log $H/broker/system $O/log $B; do [ ! -e $r$d ] || echo -n " $d"; done; find $r/home $r/root $r/tmp -xdev -type f -size +0 2> /dev/null | head -3 | tr '\n' ' ')"
}
# helper_end HELPER SERVICE: SIGKILL to a HAL's helper of this world (as if it crashed); whether the HAL ended with it and both started again
helper_end() {
  local n=$(grep -c "hals: started $2 " $O/broker.log) p=$(pgrep -s $BW -x $1); [ -n "$p" ] || return 1
  kill -KILL $p; await 60 started_after "$2" $n && await 10 pgrep -s $BW -x $1 > /dev/null; }
started_after() { [ $(grep -c "hals: started $1 " $O/broker.log) -gt $2 ]; }

# app_kill PACKAGE: SIGKILL to that app's process of this world alone (a descendant of its sandbox), as the kernel's when memory runs out
app_kill() {
  local p q; for p in $(pgrep -f "^$1\$"); do q=$p
    while [ "${q:-0}" -gt 1 ]; do [ "$q" = "$BW" ] && { kill -KILL $p; return; }; q=$(sed -n 's/^PPid:[[:space:]]*//p' /proc/$q/status 2> /dev/null); done; done
  echo "app_kill $1: no such process" >> $O/drive.txt; return 1
}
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
  local v l; for i in $(seq 50); do l=$(views "${2:-.}"); v=$(python3 -I $B/viewdump.py --pick "$1" <<< "$l") && break; sleep 0.2; done
  [ -n "$v" ] || { echo "tap $1: no such view" >> $O/drive.txt; return 1; }
  await 30 touchable $(python3 -I $B/viewdump.py --window "$1" <<< "$l") || echo "tap $1: its window takes no touch" >> $O/drive.txt
  echo "tap $1 at $v" >> $O/drive.txt; sh input tap $v >> $O/drive.txt 2>&1
}
# touchable HASH: that window is on the screen for the input dispatcher (the dump has a new window's views before that)
touchable() { dumpsys input | grep -E "[ :]name=$1 .* inputConfig=" | grep -qv 'inputConfig=[^,]*NOT_VISIBLE'; }
text() { sh input text "$1" >> $O/drive.txt 2>&1; }   # into the focused view
key() { sh input keyevent "$@" >> $O/drive.txt 2>&1; }

chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }

# staged devices for world_start "${STAGE[@]}" (ahl.Handheld): /sys without this computer's chassis, batteries and input devices
stage() {   # NAME CHASSIS BATTERY TOUCH KEYBOARD, then a USB mouse and keyboard on each
  local d=$O/sys-$1; rm -rf $d; mkdir -p $d/dmi $d/power/bat $d/input; [ -z "$2" ] || echo $2 > $d/dmi/chassis_type
  [ $3 = no ] || echo Battery > $d/power/bat/type
  dev() { mkdir -p $d/input/$1/device/id $d/input/$1/device/capabilities; echo $2 > $d/input/$1/device/id/bustype; echo $3 > $d/input/$1/device/properties
    echo $4 > $d/input/$1/device/capabilities/abs; echo $5 > $d/input/$1/device/capabilities/key; }
  [ $4 = no ] || dev event0 0018 2 260800000000000 "400 0 0 0 0 0"
  [ $5 = no ] || dev event1 0011 0 0 "402000000 3803078f800d001 feffffdfffefffff fffffffffffffffe"
  dev event2 0003 0 0 "1f0000 0 0 0 0"; dev event3 0003 0 0 "1000000000007 ff9f207ac14057ff febeffdfffefffff fffffffffffffffe"
  STAGE=(--ro-bind $d/dmi /sys/devices/virtual/dmi/id --ro-bind $d/power /sys/class/power_supply --ro-bind $d/input /sys/class/input); }

world_stop() {   # the world ends, and with it every process of the test (the desktop session's KWin too); WKEEP=1: its data stays for a restart
  touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
  kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done
  [ ! -p $O/seat.in ] || exec 7>&-
  [ -n "$KP" ] && { kill $KP 2>/dev/null; wait $KP 2>/dev/null; }; rm -f $O/done
  [ -n "$PWS" ] && { kill $PWS 2>/dev/null; wait $PWS 2>/dev/null; }
  [ -n "$WBD" ] && { kill $WBD 2>/dev/null; wait $WBD 2>/dev/null; }
  chk "every process ended with the world" "! pgrep -s $BW > /dev/null && { [ -z '$KP' ] || ! kill -0 $KP 2>/dev/null; }"
  mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; [ "$WKEEP" = 1 ] || { findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H $H.outside; }; WL=$O/log
}
world_end() { cat $O/times.txt >> $O/summary.txt 2>/dev/null; cat $O/summary.txt; exit $ok; }

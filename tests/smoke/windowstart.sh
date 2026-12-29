#!/bin/bash
# Smoke test "windowstart": which window has the focus after an app opened another one (KWin --virtual or Mutter --headless, own test session).
# A click in fixtest's Opener opens gamepad, a second window of its own, a document, a chooser, a link, or gamepad after 1 s; Opener ends itself before or after the start; a click on a notification.
# Each window comes to the front, as on a device. What an app in the background or the shell starts stays behind, but gets its window, also behind a fullscreen task.
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; FX=io.github.jimbambuli.ahl.fix; P=io.github.jimbambuli.ahl.hello; E=io.github.jimbambuli.ahl.gamepad
C=${AHL_TEST_COMPOSITOR:-kwin}; case $C in kwin|mutter) ;; *) echo "windowstart.sh: AHL_TEST_COMPOSITOR kwin or mutter" >&2; exit 2;; esac
if [ -z "$AHL_WINDOW_SESSION" ]; then   # the test session's bus (no service activation: nothing outlives it)
  rm -rf $O/xdg; mkdir -p $O/xdg $O/home; chmod 700 $O/xdg
  export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg XDG_CONFIG_HOME=$O/home/.config XDG_DATA_HOME=$O/home/.local/share XDG_CACHE_HOME=$O/home/.cache
  export LANG=C.UTF-8 QT_QPA_PLATFORM=wayland DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus AHL_WINDOW_SESSION=1
  export XDG_CURRENT_DESKTOP=$([ $C = kwin ] && echo KDE || echo GNOME)
  unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY AHL_RUN
  exec dbus-run-session --config-file=$T/data/bus.conf -- bash $0 "$@"
fi
[ "$XDG_RUNTIME_DIR" = $O/xdg ] || exit 2   # never the desktop's own session
ok=0; : > $O/summary.txt; rm -f $O/done $O/shot-*.png $O/notify.log
H=$(mktemp -d /tmp/ahl-wstart.XXXXXX); mkdir -p $H.outside/log; : >> $H.outside/cmd.lock   # short: its sockets' paths have at most 108 bytes
mkdir -p $XDG_CONFIG_HOME/glib-2.0/settings
printf '[Windows]\nFocusStealingPreventionLevel=2\n' > $XDG_CONFIG_HOME/kwinrc
policy() { printf "[org/gnome/desktop/wm/preferences]\nfocus-new-windows='%s'\n" $1 > $XDG_CONFIG_HOME/glib-2.0/settings/keyfile; [ $C = kwin ] || sleep 1.5; }   # Mutter: smart gives a new window the focus, strict only one with a token
policy smart
if [ $C = kwin ]; then
  QT_LOGGING_RULES="kwin_core.debug=true" KWIN_SCREENSHOT_NO_PERMISSION_CHECKS=1 kwin_wayland --virtual --no-lockscreen --socket ahlwin --width 1600 --height 1000 --output-count 2 > $O/kwin.log 2>&1 & KP=$!
else
  MUTTER_DEBUG=window-ops GSETTINGS_BACKEND=keyfile mutter --headless --wayland --no-x11 --wayland-display ahlwin --virtual-monitor 1600x1000 --virtual-monitor 1600x1000 > $O/kwin.log 2>&1 & KP=$!
fi
for i in $(seq 50); do [ -S $XDG_RUNTIME_DIR/ahlwin ] && break; sleep 0.2; done
export WAYLAND_DISPLAY=ahlwin
# output N scale:X|rotation:left|none|enable|disable: the desktop's display settings change its Nth monitor; prints the monitors as they are then
output() { if [ $C = kwin ]; then kscreen-doctor output.Virtual-$(($1 - 1)).${2/:/.}; kscreen-doctor -o | sed 's/\x1b\[[0-9;]*m//g' | grep -E "^Output|Geometry|enabled|disabled"; else python3 -I $B/mutteroutput.py $1 $2; fi; }
sleep 1; output 2 disable > $O/monitors.log 2>&1   # (the second one is for monitors() alone)
python3 -I $B/notifyd.py $O/notify.log > $O/notifyd.log 2>&1 & NP=$!
python3 -I $B/portalfake.py $O/pf > $O/portal.log 2>&1 & PF=$!
BUS=${DBUS_SESSION_BUS_ADDRESS#unix:path=}; BUS=${BUS%%,*}
SB=(bwrap --unshare-pid --unshare-ipc --die-with-parent --cap-drop ALL --tmpfs / --dev /dev --tmpfs /dev/shm --proc /proc --ro-bind /usr /usr
  --symlink usr/lib /lib --symlink usr/lib64 /lib64 --symlink usr/bin /bin --symlink usr/sbin /sbin --ro-bind /etc /etc --tmpfs /tmp
  --dev-bind /dev/fuse /dev/fuse --dev-bind-try /dev/dri /dev/dri --ro-bind /sys /sys --bind $O $O --bind $H $H --bind $H.outside $H.outside --setenv AHL_TREE /app/ahl --setenv AHL_HOME $H
  --bind $BUS $BUS --setenv AHL_STARTER_APK /app/ahl/broker/ststarter.apk)   # as window.sh, with the session's bus
for e in $T/*; do SB+=(--ro-bind $(readlink -f $e) /app/ahl/${e##*/}); [ -L $e ] && SB+=(--ro-bind $(readlink -f $e) $(readlink -f $e)); done
setsid nice -n 19 "${SB[@]}" bash -c '/app/ahl/own/bin/ahl world & w=$!
  for i in $(seq 300); do [ -S /dev/socket/logdr ] && break; sleep 0.1; done
  env -i /system/bin/logcat -b all > '$O'/logcat.txt 2>&1 &
  for i in $(seq '$(( ${AHL_PART_LIMIT:-180} * 10 ))'); do [ -e '$O'/done ] && break; kill -0 $w || break; sleep 0.1; done
  kill $w; wait $w' > $O/broker.log 2>&1 & BW=$!
. $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker.log $BW
export AHL_B=$B; . $B/layout.sh; ahl_layout $H
sh() { timeout 120 $T/own/bin/ahl sandbox am cmd cmd "$@"; }   # the shell's cmd SERVICE ARGS
L=$O/logcat.txt F=$T/own/bin/fakein
waitfor() { for i in $(seq $(( $2 * 10 ))); do [ $(grep -cE "$1" $L) -ge ${3:-1} ] && return 0; sleep 0.1; done; return 1; }
if [ $C = mutter ]; then
  . $B/pwprivate.sh; pw_private $O; PWP=$PW_D WPP=$PW_W
  mkfifo $O/seat.in; AHL_SEAT_SCREEN=1 python3 -I $B/mutterseat.py < $O/seat.in > $O/seat.txt 2>&1 & MSP=$!; exec 7> $O/seat.in
  for i in $(seq 100); do grep -q '^ready' $O/seat.txt && break; sleep 0.1; done
fi
seat() { local n=$(grep -c '^done' $O/seat.txt); printf '%s\n' "$@" >&7
  for i in $(seq 300); do [ $(grep -c '^done' $O/seat.txt) -ge $((n + $#)) ] && break; sleep 0.1; done; }
click() { if [ $C = kwin ]; then $F abs $1 $2 sleep 80 btn 272 1 sleep 50 btn 272 0 sleep 100
  else seat "abs $1 $2" "sleep 80" "btn 272 1" "sleep 50" "btn 272 0" "sleep 100"; fi; }
shot() { if [ $C = kwin ]; then spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; else seat "shot $O/shot-$1.png"; fi; }
clickon() {   # NAME RRGGBB [corner]: a click in the middle (the lower left corner) of the largest area of that colour (CX CY CW CH)
  shot $1; read -r _ CX CY CW CH < <(python3 -I $B/windowshot.py $O/shot-$1.png $2 | grep '^area ' | sort -k4nr | head -1)
  [ -z "$CH" ] || if [ -n "$3" ]; then click $((CX + 16)) $((CY + CH - 16)); else click $((CX + CW / 2)) $((CY + CH / 2)); fi > /dev/null 2>&1; }
newtask() { local v; for i in $(seq ${3:-200}); do v=$(tail -n +$(($1 + 1)) $L | grep -oE "hwc3-wayland: task [0-9]+: app ${2//./\\.} " | tail -1 | awk '{print $3}' | tr -d :); [ -n "$v" ] && break; sleep 0.1; done; echo $v; }   # LINES PACKAGE [TENTHS]
focus() { grep -oE "hwc3-wayland: keyboard focus on task [0-9]+" $L | tail -1 | awk '{print $6}'; }
open() { local n=$(wc -l < $L) t; sh activity start-activity -f 0x18000000 -n $1 >> $O/starts.txt 2>&1; t=$(newtask $n ${1%%/*})
  waitfor "hwc3-wayland: -> broker: shown $t( |\$)" 20; echo $t; }   # by the shell, no token: a new task
closeall() { local t; for t in $(grep -oE "hwc3-wayland: task [0-9]+: app " $L | awk '{print $3}' | tr -d : | sort -un); do
    grep -qE "hwc3-wayland: -> broker: gone $t\$" $L || sh activity stack remove $t > /dev/null 2>&1; done; sleep 1; }
how() { sh activity broadcast -n $FX/.Cmd --es cmd open --es how $1 > /dev/null 2>&1; }
both() {   # Opener with the focus (A), hello beside it (HE)
  closeall; sh activity force-stop $E > /dev/null 2>&1   # (gamepad starts cold, as an app the user has not used yet)
  policy smart; A=$(open $FX/.Opener); waitfor "keyboard focus on task $A\$" 10; policy strict; HE=$(open $P/.Main); how $1; sleep 1; }
# NAME PACKAGE: a click in Opener opens a window of PACKAGE: "NAME OPENER HELLO NEW FOCUS"
opened() {
  both $1; local a=$A p=$HE n t; n=$(wc -l < $L); clickon $1 bf3f8f; [ $1 = background ] && clickon $1-away 2a7f62 corner
  [ $1 = share ] && { waitfor 'Displayed com.android.intentresolver/.ChooserActivity' 30; sleep 2; shot chooser; click $((CX + CW / 2)) $((CY + CH - 74)) > /dev/null 2>&1; }   # its third target, "Start test"
  t=$(newtask $n $2); [ -n "$t" ] && waitfor "hwc3-wayland: -> broker: shown $t( |\$)" 20; sleep 2; shot $1-after
  echo "$1 ${a:-?} ${p:-?} ${t:-?} $(focus)" >> $O/opened.txt
}
: > $O/opened.txt
for a in fix hello gamepad st; do sh package install -S $(stat -c %s $B/$a.apk) < $B/$a.apk >> $O/install.txt 2>&1; done
sh package grant $FX android.permission.POST_NOTIFICATIONS >> $O/install.txt 2>&1
for a in $FX:500x400 $P:1000x800 $E:500x400; do timeout 120 $T/own/bin/ahl sandbox am cmd config put ${a%:*} size ${a#*:} >> $O/config.txt 2>&1; done
if [ -z "$AHL_START_ONLY" ]; then   # (AHL_START_ONLY: only what an app goes on to in its own window, the cases of AHL_START_AGAIN)
# a link, in the desktop's browser: the portal gets a token that the compositor takes
both link; TL=$A; clickon link bf3f8f; for i in $(seq 300); do grep -q '^OpenURI ' $O/portal.log && break; sleep 0.1; done
for c in ${AHL_START_CASES:-other own document late finish finished share background}; do
  case $c in own|document) opened $c $FX;; share) opened $c io.github.jimbambuli.ahl.st;; *) opened $c $E;; esac
done
fi
# WINDOW BESIDE CASE: Opener goes on to Next in its own task, or is made again: "WINDOW BESIDE CASE TASK SHOWN FOCUS TOPLEVELS": SHOWN 1 when the window shows it, TOPLEVELS made since (0: the window stayed)
#   WINDOW freeform (as the user has them) or fullscreen (the windowing mode); BESIDE alone, hello (its window beside, Opener active), away (hello active, nobody clicks) or home (the home key before, nobody clicks)
again() {
  local w=$1 b=$2 c=$3 a n nm col=3f9fbf m=; [ $w = fullscreen ] && m=" --windowingMode 1"
  closeall; policy smart; a=$(open "$FX/.Opener$m"); waitfor "keyboard focus on task $a\$" 10; policy strict; how $c
  case $b in hello) open $P/.Main > /dev/null;; away) policy smart; open $P/.Main > /dev/null; clickon $c-away 2a7f62 corner; policy strict;; home) sh input keyevent KEYCODE_HOME > /dev/null 2>&1;; esac
  sleep 1; n=$(wc -l < $L)
  case $c in recreate|locale|night) col=bf3f8f;; esac
  case $c in locale) sh locale set-app-locales $FX --locales $([ "$LOC" = fr ] && LOC=de || LOC=fr; echo $LOC);; night) sh uimode night yes;;
    *) if [ $b = away ] || [ $b = home ]; then sh activity broadcast -n $FX/.Cmd --es cmd go; else clickon $c-again bf3f8f; fi;; esac > /dev/null 2>&1
  for i in $(seq 40); do tail -n +$((n + 1)) $L | grep -qE "Displayed ${FX//./\\.}/" && break; sleep 0.1; done; sleep 1.5; shot again-$w-$b-$c
  nm=$(python3 -I $B/windowshot.py $O/shot-again-$w-$b-$c.png $col | awk '/^areas/ {print $2}')
  echo "$w $b $c ${a:-?} $([ ${nm:-0} -gt 0 ] && echo 1 || echo 0) $(focus) $(tail -n +$((n + 1)) $L | grep -cE "hwc3-wayland: task [0-9]+: xdg_toplevel \".*app id ${FX//./\\.} ")" >> $O/again.txt
  [ $c = night ] && sh uimode night no > /dev/null 2>&1
}
# NAME SIZE cold|warm [EXTRAS] [SECONDS]: fixtest's activity Shape$NAME started by the shell in a new task, SIZE its remembered window (dp, - for none), warm with its process running (another window of the app: closing the last one ends the process):
# "NAME SIZE STATE CREATES RELAUNCHES SIZES WINDOW", the sizes it was made at and its window's (without the window's session of the desktop, which gives it the size of the app's last one)
shape() {
  local n t; if [ $2 = - ]; then config $FX size; else config $FX size $2; fi
  [ $3 = cold ] && sh activity force-stop $FX > /dev/null 2>&1; closeall; config $FX session; [ $3 = warm ] && open $FX/.Opener > /dev/null; n=$(wc -l < $L); t=$(open "$FX/.Shape\$$1 ${4:-}"); sleep ${5:-1}
  echo "$1 $2 $3 $(tail -n +$((n + 1)) $L | grep -c "FIX *: shape create") $(tail -n +$((n + 1)) $L | grep -cE "wm_relaunch[a-z_]*_activity: \[0,[0-9]+,${t:-0},") $(tail -n +$((n + 1)) $L | grep -oE "shape create [A-Za-z]+ [0-9]+x[0-9]+" | awk '{print $4}' | paste -sd,) $(grep -oE "hwc3-wayland: task $t at [0-9,]+ [0-9]+x[0-9]+" $L | tail -1 | awk '{print $6}')" >> $O/shapes.txt
}
config() { timeout 120 $T/own/bin/ahl sandbox am cmd config put $1 $2 ${3:-} >> $O/config.txt 2>&1; }
: > $O/shapes.txt
for x in ${AHL_START_SHAPES-Plain:- Portrait:- Landscape:- Sensor:- PortraitFixed:- LandscapeFixed:- PortraitMax:- Least:- Portrait:900x560 Portrait:-:Landscape}; do IFS=: read -r a z next <<< "$x"; for st in cold warm; do shape $a $z $st "${next:+--es next $next}" ${next:+3}; done; done
config $FX size 500x400
# (fullscreen first: Android keeps the bounds an activity had as a freeform task)
: > $O/again.txt
for x in ${AHL_START_AGAIN-fullscreen:alone:finish-next freeform:alone:finish-next freeform:hello:finish-next freeform:alone:affinity-next freeform:alone:next-finish freeform:alone:finish-100-next freeform:alone:recreate freeform:alone:locale freeform:alone:night freeform:home:finish-next}; do IFS=: read -r w b c <<< "$x"; again $w $b $c; done
# the home key while the app draws its first frame (the user works in hello): "TASK SHOWN FOCUSED" (shown on the screen, the desktop's focus ever there), then the user gets the
# window back (KWin: as the task bar does; Mutter, which has none: the app's icon again): "TASK SHOWN FOCUS"
early() {
  # the activity's state and its process' (2: TOP) as Android has them
  state() { timeout 60 $T/own/bin/ahl sandbox am cmd dumpsys activity activities > $O/early-act.txt 2>&1
    echo "$(grep -A60 "Hist .*/.Slow " $O/early-act.txt | grep -oE "state=[A-Z]+" | head -1 | cut -d= -f2) $(sh activity get-uid-state $(sh package list packages -U $FX 2>/dev/null | sed -n "s/^package:$FX uid://p" | tr -d '\r') 2>/dev/null | grep -oE '^[0-9]+' | head -1)" >> $O/early-state.txt; }
  : > $O/early-state.txt
  local n t nm; policy smart; closeall; sh activity force-stop $FX > /dev/null 2>&1; config $FX session; t=$(open $P/.Main); waitfor "keyboard focus on task $t\$" 10; t=; n=$(wc -l < $L)
  sh activity start-activity -n $FX/.Slow >> $O/starts.txt 2>&1; for i in $(seq 100); do t=$(tail -n +$((n + 1)) $L | grep -oE "slow create task [0-9]+" | head -1 | awk '{print $4}'); [ -n "$t" ] && break; sleep 0.1; done
  sh input keyevent KEYCODE_HOME > /dev/null 2>&1; waitfor "hwc3-wayland: -> broker: shown ${t:-none}( |\$)" 15; sleep 2; shot early
  nm=$(python3 -I $B/windowshot.py $O/shot-early.png 7f6f2f | awk '/^areas/ {print $2}'); echo "${t:-?} ${nm:-?} $(tail -n +$((n + 1)) $L | grep -cE "hwc3-wayland: -> broker: focus ${t:-none}\$") $(tail -n +$((n + 1)) $L | grep -cE "hwc3-wayland: -> broker: shown ${t:-none}( |\$)")" > $O/early.txt
  state
  if [ $C = kwin ]; then python3 -I $B/appdrive.py $O $L $O $F $FX minimize:0 > $O/early-drive.txt 2>&1
  else   # a launcher's window gets the focus, its token goes with the start
    $T/own/bin/testlaunch $FX > $O/early-launch.txt 2> $O/early-launch.log & LP=$!; for i in $(seq 100); do grep -q '^token ' $O/early-launch.txt && break; sleep 0.1; done
    timeout 120 $T/own/bin/ahl sandbox am cmd content call --uri content://io.github.jimbambuli.ahl.appconfig --method activation --arg $FX --extra token:s:$(sed -n 's/^token //p' $O/early-launch.txt) > $O/early-drive.txt 2>&1
    sh activity start-activity -n $FX/.Slow >> $O/starts.txt 2>&1; sleep 1; kill $LP; wait $LP 2>/dev/null; fi
  waitfor "hwc3-wayland: -> broker: focus ${t:-none}\$" 10; sleep 2; shot early-back; nm=$(python3 -I $B/windowshot.py $O/shot-early-back.png 7f6f2f | awk '/^areas/ {print $2}'); echo "${t:-?} ${nm:-?} $(focus)" >> $O/early.txt; state
  config $P session   # (KWin gives an app's window the minimized state of its last one)
}
[ -n "$AHL_START_ONLY" ] && [ $AHL_START_ONLY != early ] || early
# what the user gets of a window the desktop has minimized: "CASE TASK BESIDE SHOWN ATTENTION FOCUS" (SHOWN: not minimized, - on Mutter, which does not tell; ATTENTION: the desktop marked it in its task bar)
window() { [ $C = kwin ] || { echo "- $(grep -c "Marking W[0-9]* ($2) as needing attention" $O/kwin.log)"; return; }; rm -f $O/kwin-dbus.log; python3 -I $B/appdrive.py $O $L $O $F $1 state: 2>&1 | sed -n 's/^STATE //p' | tail -1; }
minimized() { sh ahl.desktop_tasks request $1 minimize > /dev/null 2>&1; sleep ${2:-1}; }
token() { $T/own/bin/testlaunch $1 > $O/token.txt 2> $O/token.log & LP=$!; for i in $(seq 100); do grep -q '^token ' $O/token.txt && break; sleep 0.1; done
  timeout 120 $T/own/bin/ahl sandbox am cmd content call --uri content://io.github.jimbambuli.ahl.appconfig --method activation --arg $1 --extra token:s:$(sed -n 's/^token //p' $O/token.txt) > /dev/null 2>&1; }
# an app out of the user's sight starts activities by itself (fixtest's Later). LEAVE[-alone] (alone: no window of hello beside it) self (it moves its task to the back), first (the same in onCreate, then the home key), bar (the button of the
# world's window bar), desktop (KWin's own button; Mutter: its key Super+H), soon (bar, right after its first frame), home (the home key), stays (it stays, the user works in hello); PLAN its starts (MS:KIND,... since it was made).
# One line a start: "LEAVE KIND AT BAL WINDOW FOCUS": why Android allowed it (BLOCKED: it did not), the windows made since and whether one of them had the focus
background() {
  local w=$1 plan=$2 a n m x k at s e t back=; policy smart; closeall; sh activity force-stop $FX > /dev/null 2>&1; config $FX session; config $E session
  [[ $w = *-alone ]] || open $P/.Main > /dev/null; case ${w%-alone} in self) back="--ei back 13000";; first) back="--ei back 0";; esac
  n=$(wc -l < $L); sh activity start-activity -n $FX/.Later --es plan $plan $back >> $O/starts.txt 2>&1; a=$(newtask $n $FX); [[ $w = first* ]] || waitfor "hwc3-wayland: -> broker: shown ${a:-none}( |\$)" 20
  case ${w%-alone} in first) sleep 1; sh input keyevent KEYCODE_HOME > /dev/null 2>&1;;
    stays) sleep 2; clickon later 2a7f62 corner;;
    soon) minimized $a 0;;
    bar|desktop|home) sleep 10   # (beyond AOSP's grace period of 10 s after a start)
      case ${w%-alone} in home) sh input keyevent KEYCODE_HOME;; bar) sh ahl.desktop_tasks request $a minimize;;
        desktop) if [ $C = kwin ]; then python3 -I $B/appdrive.py $O $L $O $F $FX minimize:1; else sh activity task focus $a; sleep 1; seat "key 125 1" "key 35 1" "sleep 40" "key 35 0" "key 125 0"; fi;; esac > /dev/null 2>&1;; esac
  k=${plan##*,}; for i in $(seq 700); do tail -n +$((n + 1)) $L | grep -q "later starts ${k#*:} at ${k%:*}" && break; sleep 0.1; done; sleep 4; shot background-$w
  if [[ $plan = *:own* ]]; then   # the user gets the window back (KWin: as the task bar does; Mutter: the app's icon)
    if [ $C = kwin ]; then python3 -I $B/appdrive.py $O $L $O $F $FX minimize:0 > /dev/null 2>&1; else token $FX; sh activity start-activity -n $FX/.Later >> $O/starts.txt 2>&1; sleep 1; kill $LP; wait $LP 2>/dev/null; fi
    for i in $(seq 100); do tail -n +$((n + 1)) $L | grep -q "next create task $a\$" && break; sleep 0.1; done; sleep 1; shot background-$w-back; back=$(tail -n +$((n + 1)) $L | grep -c "next create task $a\$"); [ "$(focus)" = $a ] || back=0; fi
  for x in ${plan//,/ }; do at=${x%:*} k=${x#*:}; s=$(tail -n +$((n + 1)) $L | grep -n "later starts $k at $at\$" | cut -d: -f1); [ -z "$s" ] && { echo "$w $k $at none 0 0" >> $O/background.txt; continue; }
    s=$((n + s)); e=$(tail -n +$((s + 1)) $L | grep -n "later starts" | head -1 | cut -d: -f1); tail -n +$s $L | head -n ${e:-1000000} > $O/background-$w-$at.txt
    t=$(grep -oE "hwc3-wayland: -> broker: shown [0-9]+" $O/background-$w-$at.txt | awk '{print $NF}'); m=0; for x in $t; do grep -qE "hwc3-wayland: -> broker: focus $x\$" $O/background-$w-$at.txt && m=1; done
    [ $k = own ] && m=$back   # (own: whether it is there, with the focus, once the window is back)
    echo "$w $k $at $(if grep -q 'Background activity launch blocked' $O/background-$w-$at.txt; then echo BLOCKED; else grep -E "START u0 .*(gamepad|\.fix/)" $O/background-$w-$at.txt | grep -oE "BAL_[A-Z_]+" | head -1 | grep . || echo none; fi) $(echo $t | wc -w) $m" >> $O/background.txt; done
}
: > $O/background.txt
if [ -z "$AHL_START_ONLY" ] || [ $AHL_START_ONLY = background ]; then for x in ${AHL_START_BACKGROUND:-soon=8000:activity,10000:own,12000:context,14000:pending first-alone=5000:context home-alone=14000:dialog $([ $C = kwin ] && echo desktop=18000:activity) stays=8000:activity}; do background ${x%%=*} ${x#*=}; done; fi
hidden() {
  local t n o; policy smart; closeall
  # a click opens an app whose window is minimized
  t=$(open $E/.Main); minimized $t; o=$(open $FX/.Opener); waitfor "keyboard focus on task $o\$" 10; how other; policy strict; sleep 1; n=$(wc -l < $L); clickon hidden-click bf3f8f; sleep 4; echo "click $t $o $(window $E Gamepad) $(focus)" >> $O/hidden.txt
  # an app Android lets start from the background (SYSTEM_ALERT_WINDOW) opens a dialog in its own minimized window: the user works in hello
  policy smart; closeall; sh appops set $FX SYSTEM_ALERT_WINDOW allow; o=$(open $P/.Main); n=$(wc -l < $L); t=$(open "$FX/.Later --es plan 15000:dialog"); minimized $t; clickon hidden-hello 2a7f62 corner
  for i in $(seq 200); do tail -n +$((n + 1)) $L | grep -q "later starts dialog" && break; sleep 0.1; done; sleep 4; shot hidden-dialog; echo "dialog $t $o $(window $FX "Fix Game") $(focus)" >> $O/hidden.txt; sh appops set $FX SYSTEM_ALERT_WINDOW default
}
# ahl start PACKAGE, the way the command line asks the broker (AHL_START_ACTIVATION: the launcher's token)
ahlstart() { timeout 60 $T/own/bin/ahl ask $(find $H -name ahl.sock | head -1) start $1 >> $O/ahlstart.txt 2>&1 || echo "rc $?" >> $O/ahlstart.txt; }
# the user closes a minimized window (also: the world ends with it minimized), then opens the app again: ahl start in a terminal (shell, no token), from the launcher; back: from the launcher while it is minimized
again_minimized() {
  local t h n; for h in shell launcher back; do policy smart; closeall; t=$(open $P/.Main); waitfor "keyboard focus on task $t\$" 10; minimized $t; [ $h = back ] || closeall; n=$(wc -l < $L)
    if [ $h = shell ]; then ahlstart $P; else $T/own/bin/testlaunch $P > $O/token.txt 2> $O/token.log & LP=$!; for i in $(seq 100); do grep -q '^token ' $O/token.txt && break; sleep 0.1; done
      AHL_START_ACTIVATION=$(sed -n 's/^token //p' $O/token.txt) ahlstart $P; sleep 1; kill $LP; wait $LP 2>/dev/null; fi
    [ $h = back ] || t=$(newtask $n $P); sleep 3; shot closed-$h
    echo "$h $t $(window $P Hello) $(focus) $(python3 -I $B/windowshot.py $O/shot-closed-$h.png 2a7f62 | awk '/^areas/ {print $2}')" >> $O/closed.txt; done
}
: > $O/hidden.txt; : > $O/closed.txt
if [ -z "$AHL_START_ONLY" ] || [ $AHL_START_ONLY = hidden ]; then hidden; fi
if [ -z "$AHL_START_ONLY" ] || [ $AHL_START_ONLY = closed ]; then again_minimized; fi
if [ -z "$AHL_START_ONLY" ]; then
# a click on a notification while hello is active: the notification service sends the token of its window (here testlaunch's) before the action
both notify; minimized $A 0; for i in $(seq 100); do grep -q '|Open gamepad|' $O/notify.log && break; sleep 0.1; done
policy smart
$T/own/bin/testlaunch $E > $O/launch.txt 2> $O/launch.log & LP=$!; sleep 1
[ $C = kwin ] && python3 -I $B/appdrive.py $O $L $O $F testlaunch minimize:0 > $O/drive.txt 2>&1
for i in $(seq 100); do grep -q '^token ' $O/launch.txt && break; sleep 0.1; done; TOK=$(sed -n 's/^token //p' $O/launch.txt)
policy strict
n=$(wc -l < $L); NID=$(grep '|Open gamepad|' $O/notify.log | tail -1 | awk '{print $2}')
dbus-send --session --print-reply --dest=org.freedesktop.Notifications /org/freedesktop/Notifications io.github.jimbambuli.ahl.TestNotify.ClickToken uint32:${NID:-0} "string:$TOK" >> $O/drive.txt 2>&1
TG=$(newtask $n $E); waitfor "hwc3-wayland: -> broker: shown ${TG:-none}( |\$)" 20; sleep 2; shot notify-after; FG=$(focus); kill $LP; wait $LP 2>/dev/null
# behind a task that covers the others: hello in the windowing mode fullscreen (freeform tasks cover none in AOSP, whatever their size), the shell starts gamepad
policy smart; closeall; sh activity force-stop $E > /dev/null 2>&1; TM=$(open "$P/.Main --windowingMode 1"); waitfor "keyboard focus on task $TM\$" 10; policy strict
clickon fullscreen 2a7f62 corner; sleep 1; : > $O/covered.txt
for k in 1 2 3; do n=$(wc -l < $L); TC=$(open $E/.Main); echo "$k ${TC:-?} $(grep -cE "hwc3-wayland: -> broker: shown ${TC:-none}( |\$)" $L) $(focus)" >> $O/covered.txt; done
timeout 60 $T/own/bin/ahl sandbox am cmd dumpsys activity activities > $O/activities.txt 2>&1
# the desktop closes the only window, then the shell starts one: nothing is active that the focus could stay with
policy smart
closeall; TX=$(open $P/.Main); waitfor "keyboard focus on task $TX\$" 10; sh ahl.desktop_tasks request $TX close > /dev/null 2>&1; waitfor "hwc3-wayland: -> broker: gone $TX\$" 10; sleep 1
TY=$(open $E/.Main); waitfor "keyboard focus on task $TY\$" 10; FY=$(focus)
fi
# the user's monitors change: "upright SIZE TIMES", the first one turned (its size, how often the bridge told a scale); "again SCALE", unplugged, plugged in again and scaled (in 1/120)
monitors() {
  local n; policy smart; closeall; open $P/.Main > /dev/null; n=$(wc -l < $L); output 1 rotation:left > $O/monitor.txt 2>&1; sleep 3
  echo "upright $(grep -oE '1000x1600' $O/monitor.txt | head -1 | grep . || echo ?) $(tail -n +$((n + 1)) $L | grep -c 'hwc3-wayland: -> broker: scale ')" >> $O/monitors.txt; cat $O/monitor.txt >> $O/monitors.log
  { output 1 rotation:none; output 2 enable; sleep 2; output 1 disable; sleep 2; output 1 enable; sleep 2; n=$(wc -l < $L); output 1 scale:1.5; sleep 3; } >> $O/monitors.log 2>&1
  echo "again $(tail -n +$((n + 1)) $L | grep -oE 'broker: scale [0-9]+' | tail -1 | awk '{print $3}' | grep . || echo ?)" >> $O/monitors.txt; { output 1 scale:1; output 2 disable; } >> $O/monitors.log 2>&1; sleep 2
}
# an app turns Android's display (user_rotation) and turns it back while another one still draws its first frame: "TASK SHOWN SIZE" of an app opened then
turned() {
  local n t; policy smart; closeall; sh settings put system user_rotation 1 > /dev/null 2>&1; sleep 2; n=$(wc -l < $L)
  sh activity start-activity -n $FX/.Slow >> $O/starts.txt 2>&1; for i in $(seq 100); do tail -n +$((n + 1)) $L | grep -q "slow create task" && break; sleep 0.1; done
  sh settings put system user_rotation 0 > /dev/null 2>&1; sleep 8; t=$(open $E/.Main)
  echo "${t:-?} $(grep -cE "hwc3-wayland: -> broker: shown ${t:-none}( |\$)" $L) $(timeout 60 $T/own/bin/ahl sandbox am cmd dumpsys window displays 2> /dev/null | grep -oE 'cur=[0-9x]+' | head -1)" >> $O/turned.txt
}
: > $O/monitors.txt; : > $O/turned.txt   # (last: they change the desktop, and without a display no window comes)
if [ -z "$AHL_START_ONLY" ] || [ $AHL_START_ONLY = monitors ]; then monitors; fi
if [ -z "$AHL_START_ONLY" ] || [ $AHL_START_ONLY = turned ]; then turned; fi
touch $O/done; for i in $(seq 100); do kill -0 $BW 2>/dev/null || break; sleep 0.1; done
kill -KILL -- -$BW 2>/dev/null; for i in $(seq 100); do pgrep -s $BW > /dev/null || break; sleep 0.1; done
[ $C = mutter ] && { exec 7>&-; wait $MSP 2>/dev/null; kill $WPP $PWP 2>/dev/null; wait $WPP $PWP 2>/dev/null; }
kill $NP $PF $KP 2>/dev/null; wait $NP $PF $KP 2>/dev/null
grep -E 'hwc3-wayland|FIX|desktop tasks' $L $O/broker.log | cut -c1-240 > $O/windowstart.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
row() { grep "^$1 " $O/opened.txt; }
front() { [ -z "${AHL_START_CASES:-}" ] || [[ " $AHL_START_CASES " == *" $1 "* ]] || return 0
  chk "$2: its window is in front with the focus ($(row $1))" "row $1 | awk '{exit !(\$4 != \"?\" && \$5 == \$4)}'"; }
echo "compositor $C" >> $O/summary.txt
if [ -z "$AHL_START_ONLY" ]; then
front other "a click opens another app"
front own "a click opens a second window of the same app (NEW_TASK, MULTIPLE_TASK)"
front document "a click opens a document (NEW_DOCUMENT)"
front late "the app opens the other one 1 s after the click"
front finish "the app opens the other one and ends itself"
front finished "the app ends itself, then opens the other one"
front share "a click opens the chooser, a target is chosen there"
[ -n "${AHL_START_CASES:-}" ] || chk "the user went on to hello before the app opened another one: hello keeps the focus, the new window is there ($(row background))" "row background | awk '{exit !(\$4 != \"?\" && \$5 == \$3)}' && grep -qE \"hwc3-wayland: -> broker: shown \$(row background | awk '{print \$4}')( |\\\$)\" $L"
chk "a click on a notification: its window is in front with the focus, with the token of the notification service (task ${TG:-?}, focus ${FG:-?})" "[ -n '$TG' ] && [ '$FG' = '$TG' ]"
chk "a click on a link: the desktop's portal gets the link with an activation token of the compositor ($(grep '^OpenURI ' $O/portal.log))" "TK=\$(grep -oE 'broker: token $TL [^ ]{2,}' $L | awk '{print \$4}') && [ -n \"\$TK\" ] && grep '^OpenURI https://example.org/opened ' $O/portal.log | grep -qF \"'activation_token': '\$TK'\""
chk "apps the shell starts behind a task in the windowing mode fullscreen start and get their windows, the focus stays ($(tr '\n' ';' < $O/covered.txt) task $TM)" "[ \$(awk -v m=$TM '\$3 > 0 && \$4 == m' $O/covered.txt | wc -l) = 3 ]"
chk "a window opened after the active one was closed has the focus, none is given back to the closed one (closed $TX, new $TY, focus $FY)" "[ -n '$TY' ] && [ '$FY' = '$TY' ] && ! grep -q 'desktop tasks: task $TY started without the user' $O/broker.log"
chk "placing a new window (within the start) leaves the start's action as it is: no wtf of ActionChain" "grep -q 'desktop tasks: task [0-9]* .* placed: ' $O/broker.log && ! grep -qE 'improperly balanced ActionChain|Improperly balanced ActionChain|double-close action-chain' $L"
fi
while read -r w k at bal n f; do   # what an app starts by itself
  case $w:$k in
    stays:*) chk "an app in the user's sight opens another one by itself, 8 s after its start: it may ($bal)" "[ $bal = BAL_ALLOW_VISIBLE_WINDOW ] && [ $n = 1 ]";;
    *:own) chk "an app out of the user's sight goes on in its own window ($w, ${at%000} s): no window comes ($n), its activity is there when the user gets the window back ($f)" "[ ${f:-0} -gt 0 ] && [ $n = 0 ]";;
    *) chk "an app out of the user's sight ($w) starts another one by itself ${at%000} s after its own start ($k): Android blocks it ($bal), no window comes ($n)" "[ $bal = BLOCKED ] && [ $n = 0 ]";;
  esac
done < $O/background.txt
while read -r c t o s att f; do
  case $c in
    click) chk "a click opens an app whose window is minimized: it is back in front with the focus (task $t, focus $f, shown $s)" "[ '$f' = $t ] && [ '$s' != 0 ]";;
    dialog) chk "an app starts a system dialog in its minimized window without the user: the desktop marks the window ($att), the focus stays ($f), it stays minimized ($s)" "[ ${att:-0} -ge 1 ] && [ '$f' = $o ] && [ '$s' != 1 ]";;
  esac
done < $O/hidden.txt
while read -r h t s att f areas; do
  chk "an app whose window was minimized $([ $h = back ] && echo "comes back from the launcher" || echo "when it closed is opened again") (ahl start, $h): its window is on the screen with the focus (task $t, areas $areas, focus $f)" "[ ${areas:-0} -gt 0 ] && [ '$f' = $t ]"
done < $O/closed.txt
[ -n "$AHL_START_ONLY" ] || chk "the cases of windows out of sight ran" "[ $(cat $O/background.txt $O/hidden.txt $O/closed.txt | wc -l) -ge 11 ]"
if [ -s $O/early.txt ]; then
  read -r et es ef ew < $O/early.txt; read -r bt bs bf < <(sed -n 2p $O/early.txt)
  chk "the home key before the app's first frame: its window comes minimized, not on the screen and without the focus (task $et, areas on the screen $es, times focused $ef, window made $ew)" "[ '$es' = 0 ] && [ '$ef' = 0 ] && [ '$ew' = 1 ]"
  read -r hs hp < $O/early-state.txt; read -r rs rp < <(sed -n 2p $O/early-state.txt)
  chk "... and Android has the app behind the home screen: its activity is stopped, its process is not the top one (${hs:-?}, process state ${hp:-?})" "[ '$hs' = STOPPED ] && [ '${hp:-2}' -gt 2 ]"
  chk "... the user gets it back: it is on the screen with the focus (task $bt, areas $bs, focus $bf), resumed ($rs, process state $rp)" "[ '$rs' = RESUMED ] && [ '$rp' = 2 ] && [ '$bs' -gt 0 ] && [ '$bf' = $bt ]"
fi
while read -r a z st n re sizes win; do   # an activity's size is there before it is made (a window that is not resizable grows by the world's caption then, Mutter)
  fits=1; IFS=, read -ra made <<< "$sizes"; bar=0; [[ $a == *Fixed ]] && bar=60
  for m in "${made[@]}"; do [ ${m%x*} = "${win%x*}" ] && [ ${m#*x} -le "${win#*x}" ] && [ $((${win#*x} - ${m#*x})) -le $bar ] || fits=0; done
  chk "$a (remembered size $z, $st) and what it goes on to: each activity is made once, at the window's size (made $n times, $re of them again: $sizes, window $win)" "[ $re = 0 ] && [ $fits = 1 ] && [ $n = ${#made[@]} ]"
done < $O/shapes.txt
while read -r w b c t shown f new; do   # an app goes on in its own window
  case $b:$c in
    home:*) chk "the app goes on to its next activity after the home key ($w, $c): its window stays minimized" "[ $shown = 0 ] && [ '$f' = $t ]";;
    *:finish-*-next) chk "the app ends its last activity and starts the next one ${c//[^0-9]/} ms later ($w, $b): its window is there, a new one, as the task has ended (whether it has the focus is the compositor's: $f)" "[ $shown = 1 ] && [ $new = 1 ]";;
    *) chk "the app goes on in its own window ($w, $b, $c): the window stays, shows it and has the focus (task $t, focus $f, new windows $new)" "[ $shown = 1 ] && [ '$f' = $t ] && [ $new = 0 ]";;
  esac
done < $O/again.txt
if [ -s $O/monitors.txt ]; then
  read -r _ us ut < $O/monitors.txt; read -r _ as < <(sed -n 2p $O/monitors.txt)
  chk "the monitor is turned upright ($us): its scale is what it was (told $ut times)" "[ '$us' = 1000x1600 ] && [ '$ut' = 0 ]"
  chk "the first monitor, unplugged and plugged in again, gets another scale: the windows follow ($as/120)" "[ '$as' = $([ $C = kwin ] && echo 180 || echo 160) ]"
fi
if [ -s $O/turned.txt ]; then
  read -r tt ts tc < $O/turned.txt
  chk "Android's display turns back while an app still draws its first frame: it has its size again ($tc), an app opened then gets its window (task $tt)" "[ '$ts' != 0 ] && [ '$tc' = cur=1600x1000 ]"
fi
[ -n "$AHL_START_ONLY" ] || chk "the cases of the monitors and of the turned display ran" "[ $(cat $O/monitors.txt $O/turned.txt | wc -l) = 3 ]"
[ $(cat $O/again.txt $O/shapes.txt | wc -l) -gt 20 ] || [ -n "${AHL_START_CASES:-}$AHL_START_ONLY" ] || chk "the cases of the starts in a window ran" false
chk "every process ended with the test: the world's and the compositor" "! pgrep -s $BW > /dev/null && ! kill -0 $KP 2>/dev/null"
mkdir -p $O/log; cp -r $H/log/. $O/log/ 2>/dev/null; findmnt -rn -o TARGET | grep -q "^$H" || rm -rf $H $H.outside
cat $O/summary.txt
exit $ok

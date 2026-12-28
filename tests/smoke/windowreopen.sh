#!/bin/bash
# Smoke test "windowreopen": an app that ended opens again at once, in a window the user sees and that has the focus (KWin, own test session).
# AHL Settings (its home screen ends and starts with it) and another app: force-stopped, force-stopped right after Home, closed by its window's close button.
# usage: windowreopen.sh TREE OUTDIR AHL-SETTINGS-APK [ROUNDS [CASES]]
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
S=io.github.jimbambuli.ahl.settings/.MainActivity; A=io.github.jimbambuli.ahl.hello/.Main
N=${4:-4}; CASES=${5:-settings-stop settings-stop-later app-stop app-home-stop app-close settings-close}
if [ ! -f "$3" ]; then echo "FAIL AHL Settings' APK (AHL_SETTINGS_APK) missing" >> $O/summary.txt; ok=1; world_end; fi
world_start --ro-bind $(readlink -f $3) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk
install_apks $B/hello.apk
timeout 60 $T/own/bin/ahl sandbox am config put ${S%/*} background 1 >> $O/drive.txt 2>&1   # the world stays between two rounds, whatever moment its idle check meets
rm -f $O/rounds.txt

focused() { dumpsys window 2> /dev/null | grep -m1 'mCurrentFocus=' | grep -qE " ${1%/*}/[^ ]*\\${1#*/}}"; }   # COMPONENT: its window has Android's focus
# something is on the screen (KWin's output is black without a window)
visible() { spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; python3 -I -c "import sys; from PIL import Image; sys.exit(Image.open(sys.argv[1]).convert('L').getextrema()[1] == 0)" $O/shot-$1.png; }
task() { grep -aoE "hwc3-wayland: task [0-9]+: xdg_toplevel \"[^\"]*\" app id [^ ]*" $L | tail -1 | grep -oE 'task [0-9]+' | cut -d' ' -f2; }   # the newest window's

open() { sh activity start-activity -W -n $1 >> $O/drive.txt 2>&1; }
rounds() {   # CASE COMPONENT
  local i good=0 f v
  open $2; await 10 focused $2
  for i in $(seq $N); do
    case $1 in
      *-home-stop) key HOME; sh activity force-stop ${2%/*};;
      *-stop) sh activity force-stop ${2%/*};;
      *-stop-later) sh activity force-stop ${2%/*}; sleep 1.5;;   # its old window is gone
      *-close) sh ahl.desktop_tasks request $(task) close;;
    esac >> $O/drive.txt 2>&1
    open $2
    f=focus v=visible; await 6 focused $2 || f=NO-FOCUS; visible $1-$i || v=INVISIBLE
    echo "$1 $i: task $(task) $f $v" >> $O/rounds.txt
    [ $f$v = focusvisible ] && { good=$((good + 1)); rm -f $O/shot-$1-$i.png; }
  done
  chk "$1: opened again visible and with the focus, $good of $N" "[ $good = $N ]"
  sh activity force-stop ${2%/*} >> $O/drive.txt 2>&1
}
for c in $CASES; do case $c in settings-*) rounds $c $S;; *) rounds $c $A;; esac; done
chk "no app is told not to respond" "! grep -aqE 'ANR in ' $L"
world_stop; world_end

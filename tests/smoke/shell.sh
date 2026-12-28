#!/bin/bash
# Smoke test "shell": shell commands of a test on the device world (AOSP's UiAutomation contract) as a CTS test runs them: the instrumentation's executeShellCommand/Rwe run in the shell client (uid 2000) with stdin/out/err; only the instrumentation the system gave the connection to may use it, another app (shell2) is refused, and an app running shell commands itself runs them as itself.
# Also: the view dump of a window of the system process (the crash dialog) is whole when the pipes it goes through hold one page only (smallpipes.py; the kernel makes them small once a user has many: fs.pipe-user-pages-soft).
# usage: shell.sh TREE OUTDIR    exit 0 if all hold (OUTDIR/instrument.txt: the instrumentation's results)
. $(dirname $0)/world.sh; world_init "$1" "$2"
P=io.github.jimbambuli.ahl.shell; P2=io.github.jimbambuli.ahl.shell2
world_start
install_apks $B/shell.apk $B/shell2.apk
timeout 120 $T/own/bin/ahl sandbox am cmd instrument -w --no-hidden-api-checks $P/.Shell > $O/instrument.txt 2>&1
start app $P2/$P.Main
waitfor 'SHELLTEST app done' 60 || echo "no end of the app in 60 s" >> $O/drive.txt
sh settings get global ahl_shell_test > $O/set.txt
sh settings put global show_first_crash_dialog 1
sh activity start-activity -W -n $P2/$P.Main > $O/start.txt 2>&1
sh activity crash $P2 > $O/crash.txt 2>&1
dialog() { dumpsys window windows | grep -q 'Window #.*Application Error'; }
await 30 dialog || echo "no crash dialog in 30 s" >> $O/drive.txt
python3 -I $(dirname $0)/smallpipes.py $(pgrep -s $BW -f 'ahl\.D broker' | tail -1) $O/smallpipes.stop > $O/smallpipes.txt 2>&1 & SP=$!
await 10 grep -q '^watching' $O/smallpipes.txt
# each command makes three new pipes: one of its own, the starter's window's, the dialog's; more than two a dump: the dialog's was among them
whole=0 dumps=0 small=0; while [ $dumps -lt 10 ] || { [ $small -le $((2 * dumps)) ] && [ $dumps -lt 30 ]; }; do dumps=$((dumps + 1)); sh window dump-visible-window-views > $O/views-$dumps.zip 2> /dev/null
  python3 -I $B/viewdump.py $O/views-$dumps.zip 'Application Error' 2> /dev/null | python3 -I $B/viewdump.py --pick id/aerr_close > /dev/null && whole=$((whole + 1)); small=$(grep -c '^small' $O/smallpipes.txt); done
touch $O/smallpipes.stop; wait $SP
world_stop
. $(dirname $0)/shellcheck.sh || exit 1; shell_check
chk "a view dump of the system's own window through pipes of one page is whole ($whole of $dumps, $small pipes made small)" "[ $whole = $dumps ] && [ $small -gt $((2 * dumps)) ]"
world_end

#!/bin/bash
# Smoke test "shell": shell commands of a test on the device world (AOSP's UiAutomation contract) as a CTS test runs them: the instrumentation's executeShellCommand/Rwe run in the shell client (uid 2000) with stdin/out/err; only the instrumentation the system gave the connection to may use it, another app (shell2) is refused, and an app running shell commands itself runs them as itself.
# usage: shell.sh TREE OUTDIR    exit 0 if all hold (OUTDIR/instrument.txt: the instrumentation's results)
. $(dirname $0)/world.sh; world_init "$1" "$2"
P=io.github.jimbambuli.ahl.shell; P2=io.github.jimbambuli.ahl.shell2
world_start
install_apks $B/shell.apk $B/shell2.apk
timeout 120 bash $B/box.sh am cmd instrument -w --no-hidden-api-checks $P/.Shell > $O/instrument.txt 2>&1
start app $P2/$P.Main
waitfor 'SHELLTEST app done' 60 || echo "no end of the app in 60 s" >> $O/drive.txt
sh settings get global ahl_shell_test > $O/set.txt
world_stop
. $(dirname $0)/shellcheck.sh || exit 1; shell_check
world_end

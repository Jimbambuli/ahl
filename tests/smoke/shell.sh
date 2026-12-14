#!/bin/bash
# Smoke test "shell": a test's shell commands on the device world (AOSP's UiAutomation contract), as a CTS test runs them:
# the instrumentation (io.github.jimbambuli.ahl.shell, `am instrument`) has UiAutomation.executeShellCommand and
# executeShellCommandRwe run commands in the shell client that started it (UiAutomationConnection: Runtime.exec, uid
# 2000, the shell's commands of the device world), with standard input, output and error. Only the instrumentation
# the system handed the connection to may use it: another app (io.github.jimbambuli.ahl.shell2) that gets the connection
# is refused by the shell (the caller's uid as the broker forwards it), and an app that runs the shell's commands itself
# runs them as itself (a privileged setting is refused, it stays as the shell put it).
# usage: shell.sh TREE OUTDIR    exit 0 if all hold (OUTDIR/summary.txt; OUTDIR/instrument.txt: the instrumentation's results)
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

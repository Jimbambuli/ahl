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
install_apks $B/shell.apk $B/shell2.apk; U2=$(uidof $P2)
timeout 120 bash $B/box.sh am cmd instrument -w --no-hidden-api-checks $P/.Shell > $O/instrument.txt 2>&1
start app $P2/$P.Main
waitfor 'SHELLTEST app done' 60 || echo "no end of the app in 60 s" >> $O/drive.txt
SET=$(sh settings get global ahl_shell_test)
world_stop
r() { sed -n "s/^INSTRUMENTATION_RESULT: $1=//p" $O/instrument.txt; }
a() { grep -a "System.err: SHELLTEST app $1: " $O/logcat.txt | sed 's/.*SHELLTEST app [a-z]*: //' | head -1; }
chk "the instrumentation ran to its end" "grep -q '^INSTRUMENTATION_CODE: -1' $O/instrument.txt && [ -z \"\$(r error)\" ]"
chk "a test's shell command runs as the shell: id ($(r id))" "r id | grep -q '^uid=2000(shell) '"
chk "cmd SERVICE (native cmd over the shell's socket): cmd alarm get-config-version ($(r cmd))" "r cmd | grep -qE '^[0-9]+\$'"
chk "AOSP's scripts over cmd with the shell's permissions: settings put global, then get ($(r settings))" "[ \"\$(r settings)\" = 1 ]"
chk "executeShellCommandRwe: standard input to the command, its output back" "[ \"\$(r rwe_stdout)\" = 'from stdin' ]"
chk "executeShellCommandRwe: standard error apart from the output ($(r rwe_stderr))" "r rwe_stderr | grep -q 'nonexistent-ahl' && [ -z \"\$(r rwe_stdout2)\" ]"
chk "the connection called by its owner, the instrumentation ($(r owner))" "r owner | grep -q '^output: uid=2000(shell) '"
# AOSP 8.3 §6.2: the shell's rights stay with the instrumentation the system gave them to (UiAutomationConnection: the owner's uid)
chk "the connection handed to another app: the shell refuses it ($(r other))" "[ \"\$(r other)\" = 'SecurityException: Calling from not trusted UID!' ]"
chk "an app runs the shell's commands as itself, not as the shell ($(a id))" "a id | grep -q '^rc 0 uid=' && ! a id | grep -q 'uid=2000'"
chk "... a privileged setting from the app is refused, the shell's value stays ($(a settings); now $SET)" "a settings | grep -qi 'permission' && [ '$SET' = 1 ]"
world_end

# shellcheck.sh (sourced by tests/smoke/shell.sh and flatpak/devcase.sh, case shell): the checks of a run of the shell test
# (io.github.jimbambuli.ahl.shell's instrumentation, io.github.jimbambuli.ahl.shell2) on the files of that run in O:
# instrument.txt (`am instrument -w`: its INSTRUMENTATION_RESULT lines), logcat.txt (the app's "SHELLTEST app" lines),
# set.txt (the shell's value of the setting afterwards); chk of the caller.
shell_check() {
  r() { sed -n "s/^INSTRUMENTATION_RESULT: $1=//p" $O/instrument.txt; }
  a() { grep -a "System.err: SHELLTEST app $1: " $O/logcat.txt | sed 's/.*SHELLTEST app [a-z]*: //' | head -1; }
  local set=$(cat $O/set.txt 2>/dev/null)
  chk "the instrumentation ran to its end" "grep -q '^INSTRUMENTATION_CODE: -1' $O/instrument.txt && [ -z \"\$(r error)\" ]"
  chk "a test's shell command runs as the shell: id ($(r id))" "r id | grep -q '^uid=2000(shell) '"
  chk "cmd SERVICE (native cmd over the shell's socket): cmd alarm get-config-version ($(r cmd))" "r cmd | grep -qE '^[0-9]+\$'"
  chk "AOSP's scripts over cmd with the shell's permissions: settings put global, then get ($(r settings))" "[ \"\$(r settings)\" = 1 ]"
  chk "executeShellCommandRwe: standard input to the command, its output back" "[ \"\$(r rwe_stdout)\" = 'from stdin' ]"
  chk "executeShellCommandRwe: standard error apart from the output ($(r rwe_stderr))" "r rwe_stderr | grep -q 'nonexistent-ahl' && [ -z \"\$(r rwe_stdout2)\" ]"
  chk "the connection called by its owner, the instrumentation ($(r owner))" "r owner | grep -q '^output: uid=2000(shell) '"
  # AHL 8.3 §6.2: the shell's rights stay with the instrumentation the system gave them to (UiAutomationConnection: the owner's uid)
  chk "the connection handed to another app: the shell refuses it ($(r other))" "[ \"\$(r other)\" = 'SecurityException: Calling from not trusted UID!' ]"
  chk "an app runs the shell's commands as itself, not as the shell ($(a id | cut -c1-60))" "a id | grep -q '^rc 0 uid=' && ! a id | grep -q 'uid=2000'"
  chk "... a privileged setting from the app is refused, the shell's value stays ($(a settings | cut -c1-140); now $set)" "a settings | grep -q 'SecurityException: Permission Denial' && [ '$set' = 1 ]"
  # odsign.verification.success: the world's and its zygote's (libahl_d_appzygote), not in an app domain's view (zygote.te, not app.te)
  chk "the app and a program it runs do not read odsign.verification.success ($(a odsign))" "a odsign | grep -qx '\\[\\] \\[rc 0 *\\]'"
}

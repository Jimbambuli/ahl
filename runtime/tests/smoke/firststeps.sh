#!/bin/bash
# Smoke test "firststeps": AHL Settings' page First steps comes at the first start of a world without apps, with «Later» and with «Done» only then, from the page About at any time, and
# never by itself in a world that has an app, had AHL Settings open before (an update) or opens it for a page. The keyboard reaches its buttons. Nothing is downloaded. Needs AHL_SETTINGS_APK.
# usage: firststeps.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $0)/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.settings H0=io.github.jimbambuli.ahl.hello; A=$(readlink -f "$AHL_SETTINGS_APK")
[ -f "$A" ] || { echo "FAIL no AHL_SETTINGS_APK" | tee $O/summary.txt; exit 1; }
. $(dirname $(readlink -f $0))/settingsdrive.sh
# closed with Back first: a window that is ended while in front comes back minimized, without the keyboard
shut() { local i; for i in 1 2 3 4; do focused | grep -q "$P/.*MainActivity" || break; key 4; sleep 1.5; done; }
fresh() { shut; sh package clear $P >> $O/drive.txt 2>&1; sleep 2; }   # as in a new world
first() { seen shown_first_steps; }
apps() { waitview shown_apps 10 && ! first; }
tabto() {   # VIEW: Tab until it has the focus
  local i; await 15 eval 'focused | grep -q "$P/.*MainActivity"'
  for i in $(seq 40); do key 61; dumpsys activity top | grep -E "[{ ]V[^ ]{8} .F[^ ]* .*$1" > $O/focus.txt && return; done; false
}
testbus; WORLD_MAX_S=560 world_start --ro-bind $A /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk
window wide 1200x900; waitview shown_first_steps 20; sleep 1; shot wide
chk "a new world without apps: First steps, three steps, none done" "first && seen first_aurora_button && seen first_microg_button && seen first_apk_button"
echo "limits: $(txt first_limits)" >> $O/steps.txt
chk "the world's limits ($(txt first_limits)) are on the page, not over it" "! waitany snackbar_text 3 && { ! grep -qa 'self-test: \[' $L || [ -n \"\$(txt first_limits)\" ]; }"
texts; chk "nothing is set up by itself" "! grep -qE '^first_(aurora|microg)_state ' $O/texts.txt"
taprow first_later; chk "Later: the page Apps" "apps"; chk "Later says where the page is" "waitany snackbar_text 5"
window second 1200x900; chk "the second start after Later: Apps" "apps"
open_page about; taprow about_first_steps; chk "from the page About" "waitview shown_first_steps 10"
taprow first_done; chk "Done: back to About" "waitview shown_about 10 && ! first"
fresh; window again 480x800; waitview shown_first_steps 20; sleep 1; shot narrow; chk "narrow: the page lies over the list" "first && covered"
chk "narrow: Tab reaches Later, not the list under the page" "tabto first_later"
sh uimode night yes >> $O/drive.txt 2>&1; sleep 4; chk "the page stays with the dark theme" "first && covered"; sh uimode night no >> $O/drive.txt 2>&1; sleep 4
key 4; chk "Back: the page Apps" "apps"
fresh; window third 1200x900; waitview shown_first_steps 20; taprow first_done; chk "Done: the page Apps" "apps"
window fourth 1200x900; chk "the second start after Done: Apps" "apps"
# the keyboard: Tab to «Later», Enter
fresh; window keys 1200x900; waitview shown_first_steps 20
chk "Tab reaches Later" "tabto first_later"; key 66; chk "Enter presses it" "apps"
fresh; start page $P/.MainActivity --es page STORAGE; chk "opened for a page: that page, not First steps" "waitview shown_storage 20 && ! first"
sh activity force-stop $P; fresh; install_apks $B/hello.apk; window hello 1200x900; chk "a world with an app: Apps" "apps"
open_page about; taprow about_first_steps; chk "from About there too" "waitview shown_first_steps 10"; sleep 1; shot hello
chk "no crash of AHL Settings" "! grep -a -A3 'FATAL EXCEPTION' $L | grep -q 'Process: $P'"
world_stop
world_end

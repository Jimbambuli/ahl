#!/bin/bash
# AHL check of the page First steps with its setups, in a world of the runtime's tests/smoke/world.sh: no connection, a download that breaks off,
# one that goes on, Aurora Store and microG installed. Never the network: the source is 127.0.0.1 (ahl-check-first-steps-source.py) and the app a
# test build (ahl-check-first-steps-build.sh). When the page comes and goes: the runtime's smoke part firststeps.
# env: AHL_SETTINGS_APK (the test build), AURORA AURORA_VERSION GMS GMS_CODE VENDING VENDING_CODE (APKs and what they are), LOCALE (as de_DE),
#   SRC_PORT (the source's port), SHOTS (a directory for the pictures)
# usage: ahl-check-first-steps.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
HERE=$(dirname $(readlink -f $0)); WORLD_OUTPUT=1600x1400
. $1/broker/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.settings GP=com.google.android.gms VP=com.android.vending AP=com.aurora.store S=${AHL_SETTINGS_APK:?}
. $B/settingsdrive.sh
rm -f $O/steps.txt $O/shot-*.png $O/break; SHOTS=${SHOTS:-$O}; mkdir -p $SHOTS
pic() { sleep 1; shot $1; cp $O/shot-$1.png $SHOTS/$1.png; }
source_on() { python3 -I $HERE/ahl-check-first-steps-source.py ${SRC_PORT:-18204} $O ${AURORA:?} ${AURORA_VERSION:?} ${GMS:?} ${GMS_CODE:?} ${VENDING:?} ${VENDING_CODE:?} > $O/source.txt 2>&1 & SP=$!
  await 20 curl -sfo /dev/null http://127.0.0.1:${SRC_PORT:-18204}/index.json; }
there() { sh package list packages $1 | grep -qx "package:$1"; }
said() { txt $1 | grep -qE "$2"; }   # ID REGEX
shut() { local i; for i in 1 2 3 4; do [ "$(top)" = $P ] || break; views "$P/" | grep -q ' id/panes ' || break; key 4; sleep 1.5; done; }   # Back until the window is closed: a force stop would leave it minimized
night() { sh uimode night $1 >> $O/drive.txt 2>&1; sleep 4; }
setups() {   # NAME: the empty page, a download, one that breaks off, both set up
  pic $1-empty; night yes; chk "$1: the page stays with the dark theme" "seen shown_first_steps"; pic $1-empty-dark; night no
  echo 25 > $O/seconds
  taprow first_aurora_button; await 20 said first_aurora_state ' / '; chk "$1: a download tells how far it is ($(txt first_aurora_state))" "said first_aurora_state ' / '"; sleep 6; pic $1-loading
  night yes; pic $1-loading-dark; chk "$1: the download goes on over a new theme" "said first_aurora_state ' / ' || there $AP"; night no
  await 60 there $AP; sleep 2; chk "$1: Aurora Store is installed, no state is left" "there $AP && [ -z \"\$(txt first_aurora_state)\" ]"
  echo 4 > $O/seconds; touch $O/break; taprow first_microg_button; await 40 said first_microg_state 'microG'; sleep 1
  chk "$1: a download that breaks off is told in the row, nothing over the page ($(txt first_microg_state))" "said first_microg_state 'microG.*Download' && ! views . | grep -qE 'alertTitle|snackbar_text'"; pic $1-error
  night yes; pic $1-error-dark; night no
  rm $O/break; taprow first_microg_button; await 90 there $GP; sleep 3
  chk "$1: tried again, microG's two packages are installed, its button is gone" "there $GP && there $VP && ! seen first_microg_button"; pic $1-done
  night yes; pic $1-done-dark; night no
}
world_pipewire; testbus
SB_ARGS=(--ro-bind $(readlink -f $S) /tmp/ahl-settings.apk --setenv AHL_STARTER_APK /tmp/ahl-settings.apk --setenv AHL_PIPEWIRE $XDG_RUNTIME_DIR/pipewire-0)
LANG=${LOCALE:-en_US}.UTF-8 LC_ALL=${LOCALE:-en_US}.UTF-8 WORLD_MAX_S=900 world_start "${SB_ARGS[@]}"
window wide 1200x900; waitview shown_first_steps 20
chk "the first start shows First steps" "seen shown_first_steps"
taprow first_microg_button; await 30 said first_microg_state .; sleep 1; chk "no connection: said in the row ($(txt first_microg_state))" "said first_microg_state . && ! views . | grep -qE 'alertTitle|snackbar_text'"; pic wide-no-network
source_on; taprow first_aurora_button; await 20 there $AP; sleep 2; chk "Aurora Store after no connection" "there $AP"
sh package uninstall $AP >> $O/drive.txt 2>&1
shut; window wide2 1200x900; chk "the second start shows Apps" "seen shown_apps && ! seen shown_first_steps"
open_page about; taprow about_first_steps; waitview shown_first_steps 10
setups wide
for p in $AP $GP $VP; do sh package uninstall $p >> $O/drive.txt 2>&1; done
shut; window phone 412x870; open_page about; pic phone-about; taprow about_first_steps; waitview shown_first_steps 10
setups phone
kill $SP; wait $SP 2> /dev/null
chk "no crash of AHL Settings" "! grep -a -A3 'FATAL EXCEPTION' $L | grep -q 'Process: $P'"
world_stop
world_end

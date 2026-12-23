#!/bin/bash
# Selected CTS packages (data/cts.txt) on an assembled tree through `am instrument`; known failures: data/cts-exceptions.txt. Not part of the tree: `build --cts` builds the APKs and runs this.
# Lines "netns APK RUNNER CLASS..." and "btfake APK RUNNER CLASS..." run afterwards, each kind in a session of its own (session.sh net, bt); results are added to OUTDIR/results.txt.
# A netns stage that cannot make a test network ends with "cts: no test network".
# The whole CTS of the AOSP tree, in stages that go on where they ended: ctsplan.py (plan from module-info.json and data/cts-groups.txt), ctsfull.sh (CTS_RESUME, CTS_BUDGET of ctstest.sh), ctsresult.py summary.
# usage: AHL_CTS=DIR cts.sh TREE OUTDIR    env ONLY="APK ...", CTSLIST, LIMIT (s for a class), TEST_STALL (s without output: a test hangs)
T=$(readlink -f $1); mkdir -p $2; O=$(readlink -f $2); export CTSD=$(cd "$(dirname "$0")" && pwd -P)
# the device's language as CTS sets it up (English (United States)); the world would take the desktop's, and tests look for English texts
export LANG=en_US.UTF-8 LANGUAGE=en_US; unset LC_ALL LC_MESSAGES
# the starter app is the home screen (HOME role; tests go home with `am start -c HOME`): in a tree without it (no Flatpak) its stand-in
export AHL_STARTER_APK=${AHL_STARTER_APK-$T/broker/ststarter.apk}
# A run that is ended (watchdog, timeout, ^C) ends its device worlds too: ahl starts a broker in a session of its own, which the run's process group does not reach. Detached, as the group's end would end the stop as well.
stop_worlds() { local w; for w in $O/run/ahl $O-netns/run/ahl $O-btfake/run/ahl; do
  [ -e $w/broker.lock ] && AHL_HOME=$w setsid timeout 60 bash $T/broker/ahl stop < /dev/null > /dev/null 2>&1 & done; }
trap 'stop_worlds; exit 143' TERM INT HUP
exec 3>&1   # each test as it starts (ctstest.sh progress), for the caller's log
# (in the background: a signal's trap runs at once, not after the command)
AHL_HWUI_RENDERER=${AHL_HWUI_RENDERER-skiagl} bash $T/broker/pkg.sh $T $O $CTSD/ctstest.sh > $O.txt 2>&1 & wait $!; r=$?
grep -E "^(FAIL|cts:)" $O.txt
if grep -q '^netns ' ${CTSLIST:-$CTSD/../../data/cts.txt}; then
  bash $CTSD/session.sh net $T $O-netns $CTSD/ctstest.sh > $O-netns.txt 2>&1 & wait $! || r=1
  grep -E "^(FAIL|cts:)" $O-netns.txt; cat $O-netns/results.txt >> $O/results.txt 2>/dev/null
fi
if grep -q '^btfake ' ${CTSLIST:-$CTSD/../../data/cts.txt}; then
  bash $CTSD/session.sh bt $T $O-btfake $CTSD/ctstest.sh > $O-btfake.txt 2>&1 & wait $! || r=1
  grep -E "^(FAIL|cts:)" $O-btfake.txt; cat $O-btfake/results.txt >> $O/results.txt 2>/dev/null
fi
exit $r

#!/bin/bash
# Probe "setup" (no smoke part: it needs the internet): the real starter app's «Get apps (Aurora Store)», «Set up microG…»
# and `apk-starter --setup-microg` on the device world as apk-starter starts it, in a desktop session of the test's own
# (tests/smoke/pkg.sh) with a fake NetworkManager whose network is the machine's (nmfake.py host). The steps and checks
# are setupcheck.sh's: nothing of it is there before; Aurora Store installed, opened, an anonymous session, an app searched
# and installed; microG installed (companion first), again what is missing by the command line; signature spoofing, its
# services and its self-check page; an app built with Google Play Services reaches GmsCore.
# With SETUP_NEG=1 STARTER-APK is a variant built with other signers expected: every setup ends without an installation.
# In the Flatpak: flatpak/devcase.sh's cases setup and setupneg.
# usage: setup.sh TREE OUTDIR STARTER-APK [GAPP GPKG]   GAPP, GPKG: an app built with Google Play Services, its package
#   exit 0 if all checks hold (OUTDIR/summary.txt); screenshots OUTDIR/shot-*.png
D=$(dirname $(readlink -f $0)); T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2)
python3 -I $T/broker/nmfake.py $O/nm.ctl host > $O/nmfake.log 2>&1 & NM=$!
for i in $(seq 50); do grep -q '^bus ' $O/nmfake.log && break; sleep 0.1; done
export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^bus //p' $O/nmfake.log)
export GAPP=${4:+$(readlink -f $4)} GPKG=$5 SETUP_CHECK=$D/setupcheck.sh LANG=de_CH.UTF-8   # Aurora Store's places: as seen in this language
AHL_STARTER_APK=$(readlink -f $3) AHL_HWUI_RENDERER=skiagl bash $T/broker/pkg.sh $T $O $D/setup-in.sh; r=$?
kill $NM; wait $NM 2> /dev/null; exit $r

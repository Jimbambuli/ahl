#!/bin/bash
# Smoke test "microg": microG (GmsCore and the Play Store companion, APKs from microg.org/fdroid/repo, installed by the user) on the device world in a desktop session (world.sh), with signature spoofing for microG alone (frameworks/base signature-spoofing, signer in the product's overlay).
# Before microG a fake com.google.android.gms and the test app hold no FAKE_PACKAGE_SIGNATURE; with microG installed it and the companion hold it and show Google's certificate, the test app still gets nothing; gmstest checks authenticator, push, licensing and location; microG's self-check page is all ticked.
# usage: microg.sh TREE OUTDIR MICROG    MICROG: the directory with the two APKs (SHA-256 below, as the repository's index names them)
. $(dirname $(readlink -f $0))/world.sh; MG=$3; world_init "$1" "$2" desktop -- "$@"
A=$B VD=$B/viewdump.py MG_NET=false; . $B/microgcheck.sh   # the starter app's stand-in: no network location provider
mglog() { applog $P; }
mgshot() { spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; }
chk "microG's APKs are the repository's (SHA-256)" microg_apks
[ $ok = 0 ] || world_end
WORLD_MAX_S=560 world_start
microg_steps
world_stop
microg_checks $L
world_end

#!/bin/bash
# Smoke test "microg": microG (GmsCore and its companion of the Play Store, the APKs of microg.org/fdroid/repo, installed
# by the user) on the device world in a desktop session of the test's own (world.sh), and signature spoofing for microG
# alone (aosp/patches frameworks-base-0028, the signer in the product's overlay):
#  - before microG: a package named com.google.android.gms that asks for spoofing as microG does but has another signer
#    (fakegms) and the test app, which asks for it too, are reported with their own certificate and hold no
#    FAKE_PACKAGE_SIGNATURE; neither `pm grant` nor an app op gives it to them;
#  - microG installed: GmsCore and the companion hold the permission and are reported with Google's certificate
#    (PackageInfo.signatures and signingInfo), the package manager's own answer (hasSigningCertificate) stays microG's;
#    the test app still gets nothing;
#  - what an app with Play Services asks microG for (gmstest, public SDK): the account authenticator "com.google" and its
#    sign-in screen, the push registration, Play licensing, the location service of Play Services; microG, a user's app,
#    is not the system's network location provider, nor is an app's own (AHL Settings' is, which the stand-in has not);
#  - microG's own self-check page: every check of signature spoofing and of the installed packages is ticked.
# usage: microg.sh TREE OUTDIR MICROG    MICROG: the directory with the two APKs (their SHA-256 below, as the repository's
#   index names them); exit 0 if all checks hold (OUTDIR/summary.txt)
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

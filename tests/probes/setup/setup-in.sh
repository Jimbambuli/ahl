# setup-in.sh: sourced by tests/smoke/pkg.sh (setup.sh): the world as apk-starter starts it with the real starter app, then
# setupcheck.sh's steps and checks. env: SETUP_CHECK (setupcheck.sh), SETUP_NEG (1: the variant with other signers), GAPP, GPKG
VD=$T/broker/viewdump.py A=$T/broker SDATA=$APPS/io.github.jimbambuli.ahl.settings/ce BLOG=$AHL_HOME/log/broker.log
sh() { timeout 120 $CLI shell cmd "$@"; }
dsys() { timeout 60 $CLI shell dumpsys "$@"; }
cli() { timeout 120 $CLI "$@"; }
alog() { cat $APPSLOG/$1.log $APPSLOG/$1.*.log 2> /dev/null; }
sshot() { spectacle -b -n -f -o $O/shot-$1.png > /dev/null 2>&1; }
ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
. $SETUP_CHECK
$CLI > $O/cli-start.txt 2>&1
if [ -n "$SETUP_NEG" ]; then setup_neg_steps; setup_neg_checks; else setup_steps; setup_checks; fi
cat $O/summary.txt; [ $ok = 0 ]

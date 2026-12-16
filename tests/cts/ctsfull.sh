#!/bin/bash
# The whole CTS in stages that go on where they were ended: one stage per group of the plan (tests/cts/ctsplan.py: PLAN/list-GROUP.txt,
# every module a line of its own), each in a world of its own (cts.sh). A stage runs for at most CTS_BUDGET s (default
# 5400: under the two hours a watched run may take), then the next call goes on behind the last module that is done; so
# does a call after a run that was ended from outside (its watchdog, a reboot): a module that was under way goes on
# behind its last test, and the test it was ended in counts as crashed (ctstest.sh, CTS_RESUME).
# A hanging test is ended by ctstest.sh (TEST_STALL, OUTDIR/GROUP/hangs.txt), a world that ended is started again.
# AHL_CTS_TESTCASES: the AOSP build's testcases directory (PRODUCT_OUT/testcases, after `m $(cat PLAN/apks-GROUP.txt)`): what
# a stage's modules install and push is taken from there into AHL_CTS first.
# usage: AHL_CTS=DIR ctsfull.sh TREE OUTDIR PLAN [GROUP...]    (no GROUP: all of the plan, in its order)
# exit 0: every stage named is done (OUTDIR/summary.txt: every package's state and the red classes, whatever failed);
#      75: a stage is not finished, call again;  1: a stage could not run
T=$(readlink -f $1); mkdir -p $2; O=$(readlink -f $2); P=$(readlink -f $3); shift 3; D=$(cd "$(dirname "$0")" && pwd -P)
[ $# -gt 0 ] || set -- $(sed -n 's/^group //p' $P/groups.txt)
rc=0
for g in "$@"; do
  [ -s $P/list-$g.txt ] || { echo "ctsfull: no list of group $g in $P"; rc=1; break; }
  [ -e $O/$g.done ] && { echo "ctsfull: $g done before"; continue; }
  if [ -n "$AHL_CTS_TESTCASES" ]; then mkdir -p $AHL_CTS; miss=
    for m in $(cat $P/apks-$g.txt); do d=$AHL_CTS_TESTCASES/$m
      for f in $d/*; do [ -f "$f" ] && [[ $f != *.config ]] && cp -u $f $AHL_CTS/; done   # the files it pushes, its helpers
      # (a helper without a module directory of its own is in the directory of the module that has it as data)
      if [ -f $d/x86_64/$m.apk ]; then cp -u $d/x86_64/$m.apk $AHL_CTS/
      elif [ ! -f $AHL_CTS/$m.apk ]; then f=$(ls $AHL_CTS_TESTCASES/*/$m.apk 2> /dev/null | head -1)
        if [ -n "$f" ]; then cp -u $f $AHL_CTS/; else miss+=" $m"; fi; fi; done
    [ -z "$miss" ] || { echo "ctsfull: $g: not built:$miss"; rc=1; break; }; fi
  echo "ctsfull: $g starts ($(ls $O/$g/done 2> /dev/null | wc -l) of $(grep -cv '^\(setup\|teardown\) ' $P/list-$g.txt) modules done)"
  CTS_RESUME=1 CTSLIST=$P/list-$g.txt CTS_BUDGET=${CTS_BUDGET:-5400} bash $D/cts.sh $T $O/$g > >(tee $O/$g.sum) 2>&1
  [ -s $O/$g/results.txt ] || [ -d $O/$g/done ] || { echo "ctsfull: $g did not run ($O/$g.txt)"; rc=1; break; }
  if [ -e $O/$g/partial ] || [ -e $O/$g-netns/partial ] || [ -e $O/$g-btfake/partial ]; then echo "ctsfull: $g not finished, call again"; rc=75; break; fi
  : > $O/$g.done; echo "ctsfull: $g done"
done
cat $O/*/results.txt > $O/results.txt 2> /dev/null
python3 -I $D/ctsresult.py summary $O/results.txt $D/../../data/cts-exceptions.txt > $O/summary.txt
cat $O/*/hangs.txt 2> /dev/null | sed 's/^/hang     /' >> $O/summary.txt
tail -1 $O/summary.txt
exit $rc

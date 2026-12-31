#!/bin/bash
# run.sh VMTOOL OUT NAME...: AHL's packages built and tried in a VM of each distribution, one VM after the other: from its clean state built (build.sh), then, clean again, only the packages installed, started,
# updated and removed (check.sh). VMTOOL start|stop|clean NAME, VMTOOL ssh NAME COMMAND, VMTOOL ready NAME (what a desktop of the
# distribution has and the VM lacks: its kernel, a session at the seat), VMTOOL put NAME FILE... (into ~/in), VMTOOL get NAME DIR HERE. AHL_ANDROID=DIR: the archives of make-ahl
# android, core's of V1 and V2, with .sha256, parts-{V1,V2}.txt, the two archives of LINUX_SOURCES, hello.apk. ONLY=build or ONLY=check: that part, check with the packages in OUT
VM=$1 OUT=$2; shift 2; H=$(cd "$(dirname "$0")" && pwd) R=$(cd "$(dirname "$0")/../.." && pwd) V1=${V1:-2027.01.10-0001} V2=${V2:-2027.01.10-0002} rc=0
. $R/appimage/sources.sh; mkdir -p $OUT; git -C $R archive -o $OUT/runtime.tar HEAD
for n; do
  r=0; mkdir -p $OUT/$n
  if [ "$ONLY" != check ]; then
    $VM clean $n && $VM start $n && $VM ssh $n mkdir -p in && $VM put $n $H/*.{sh,py} $OUT/runtime.tar $AHL_ANDROID/ahl-*-x86_64.tar.zst{,.sha256} &&
      $VM put $n $(for f in $LINUX_SOURCES; do echo $AHL_ANDROID/$f; done) && $VM ssh $n bash in/build.sh $V1 $V2 < /dev/null 2>&1 | tee $OUT/$n/build.txt; r=${PIPESTATUS[0]}
    [ $r = 0 ] && rm -rf $OUT/$n/{out,log} && $VM get $n out $OUT/$n/ && $VM get $n log $OUT/$n/ || r=1
  fi
  if [ $r = 0 ] && [ "$ONLY" != build ]; then
    $VM clean $n && $VM start $n && $VM ready $n && $VM ssh $n mkdir -p in && $VM put $n $H/*.{sh,py} $AHL_ANDROID/hello.apk $AHL_ANDROID/parts-*.txt && $VM put $n $OUT/$n/out && $VM ssh $n bash in/check.sh $V1 $V2 < /dev/null 2>&1 | tee $OUT/$n/check.txt; r=${PIPESTATUS[0]}
    $VM get $n log $OUT/$n/
  fi
  [ -n "$KEEP" ] || { $VM stop $n; $VM clean $n; }
  echo "== $n: rc $r"; [ $r = 0 ] || rc=1
done
exit $rc

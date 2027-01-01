#!/bin/bash
# run.sh VMTOOL PACKAGES OUT NAME...: AHL's packages tried in a VM of each distribution, one VM after the other, from its clean state: only the packages installed, started, updated and removed (check.sh). They are
# made before, on any machine (make-ahl packages): PACKAGES/V1 and PACKAGES/V2, of all formats. VMTOOL start|stop|clean NAME, VMTOOL ssh NAME COMMAND, VMTOOL ready NAME (what a desktop of the
# distribution has and the VM lacks: its kernel, a session at the seat), VMTOOL put NAME FILE... (into ~/in), VMTOOL get NAME DIR HERE. AHL_ANDROID=DIR: parts-{V1,V2}.txt (out/parts-x86_64.txt of each), hello.apk
VM=$1 PK=$(readlink -f "$2") OUT=$3; shift 3; H=$(cd "$(dirname "$0")" && pwd) V1=${V1:-2027.01.10-0001} V2=${V2:-2027.01.10-0002} rc=0
. $H/distribution.sh names
for n; do
  r=1; mkdir -p $OUT/$n
  if $VM clean $n && $VM start $n && $VM ready $n && $VM ssh $n mkdir -p in/out/$V1 in/out/$V2 && $VM put $n $H/*.{sh,py} $AHL_ANDROID/hello.apk $AHL_ANDROID/parts-*.txt; then
    files=$(format_files $($VM ssh $n cat /etc/os-release < /dev/null | sed -n 's/^ID\(_LIKE\)*=//p' | tr -d '"'))
    rm -rf --one-file-system $OUT/$n/out; for v in $V1 $V2; do mkdir -p $OUT/$n/out/$v; ln $PK/$v/$files $OUT/$n/out/$v/ || exit 1; done
    $VM put $n $OUT/$n/out && $VM ssh $n bash in/check.sh $V1 $V2 < /dev/null 2>&1 | tee $OUT/$n/check.txt; r=${PIPESTATUS[0]}
    $VM get $n log $OUT/$n/
  fi
  [ -n "$KEEP" ] || { $VM stop $n; $VM clean $n; }
  echo "== $n: rc $r"; [ $r = 0 ] || rc=1
done
exit $rc

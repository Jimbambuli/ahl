#!/bin/bash
# repositories.sh VMTOOL PACKAGES OUT SIGNER NAME...: the package sources of AHL: made in the VM SIGNER (sign.sh) from PACKAGES/{V1,V2,webview} (make-ahl packages) and those released as V0 (AHL_V0=DIR, with the scripts of the commit V0_AT, default its tag), then in the VM of each distribution, one after
# the other and from its clean state, set up, installed from, attacked, updated and removed (source.sh). VMTOOL as for run.sh; ONLY=sign or ONLY=check: that part; AHL_ANDROID as for run.sh
VM=$1 PK=$(readlink -f "$2") OUT=$3 SIGNER=$4; shift 4; H=$(cd "$(dirname "$0")" && pwd) R=$(cd "$(dirname "$0")/../.." && pwd) V0=${V0:-2026.12.31-0003} V1=${V1:-2027.01.10-0001} V2=${V2:-2027.01.10-0002} rc=0
git -C $R archive -o $OUT/runtime.tar HEAD
if [ "$ONLY" != check ]; then
  rm -rf --one-file-system $OUT/packages $OUT/signed; mkdir -p $OUT/packages
  for v in $V1 $V2 webview; do mkdir $OUT/packages/$v; ln $PK/$v/* $OUT/packages/$v/ || exit 1; done
  mkdir $OUT/packages/$V0; ln $(ls $AHL_V0/ahl[-_]*${V0/-/.}-*{x86_64,amd64}.{deb,rpm,apk,pkg.tar.zst} 2> /dev/null) $OUT/packages/$V0/ || exit 1; git -C $R archive -o $OUT/old.tar ${V0_AT:-v$V0}
  $VM clean $SIGNER && $VM start $SIGNER && $VM ssh $SIGNER mkdir -p in && $VM put $SIGNER $H/* $OUT/{runtime,old}.tar $OUT/packages $AHL_ANDROID/parts-*.txt && $VM ssh $SIGNER bash in/sign.sh $V0 $V1 $V2 < /dev/null 2>&1 | tee $OUT/sign.txt; r=${PIPESTATUS[0]}
  [ $r = 0 ] && $VM get $SIGNER signed $OUT/ || r=1
  $VM stop $SIGNER; $VM clean $SIGNER; [ $r = 0 ] || { echo "== signing: rc $r"; exit 1; }
fi
[ "$ONLY" != sign ] || exit 0
for n; do
  mkdir -p $OUT/$n; one=$OUT/$n/signed; rm -rf --one-file-system $one; cp -rl $OUT/signed $one   # (only this distribution's packages go into its VM)
  own=$(. $H/distribution.sh names; format_files $([ "$KEEP" ] || $VM start $n > /dev/null; $VM ssh $n cat /etc/os-release < /dev/null | sed -n 's/^ID\(_LIKE\)*=//p' | tr -d '"')); own=${own##*[24].}
  find $one/*/upload -type f ! -name "*.$own" ! -name "*.$own.sig" ! -name '*.db*' -delete
  $VM clean $n && $VM start $n && $VM ready $n && $VM ssh $n mkdir -p in && $VM put $n $H/* $R/docs/packaging.md $AHL_ANDROID/{hello.apk,webviews,parts-*.txt} $one && $VM ssh $n bash in/source.sh $V0 $V1 $V2 < /dev/null 2>&1 | tee $OUT/$n/source.txt; r=${PIPESTATUS[0]}
  rm -rf --one-file-system $one $OUT/$n/sourcelog; $VM get $n log $OUT/$n/sourcelog
  [ -n "$KEEP" ] || { $VM stop $n; $VM clean $n; }
  echo "== $n: rc $r"; [ $r = 0 ] || rc=1
done
exit $rc

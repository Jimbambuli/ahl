#!/bin/bash
# webview-choice.sh: which WebView a build takes (components/webview.sh) and make-ahl webview's part in it, with a stand-in for components/webview/build.sh and
# without the network: the finished APK, the user's own build, back, a release. Output: one line per check, "ok"/"FAIL"; rc 1 if any failed.
set -u
unset ${!AHL_@}   # a build's environment names its real directories
RT=$(cd "$(dirname "$0")/.." && pwd -P)
T=$(mktemp -d); trap 'rm -rf $T' EXIT
FAILS=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; FAILS=$((FAILS + 1)); fi; }
R=$T/runtime C=$T/base/work X=$T/aosp; mkdir -p $R/components/webview $R/data $R/appimage $C/src/webview $X/vendor/ahl/webview
cp $RT/make-ahl $R/; cp $RT/components/arch.sh $R/components/; cp $RT/data/webview-sources.txt $R/data/; cp $RT/appimage/sources.sh $R/appimage/
echo finished > $T/finished.apk; F=$(sha256sum < $T/finished.apk | cut -d' ' -f1)
sed "s/^WV_SHA256_x86_64=.*/WV_SHA256_x86_64=$F/" $RT/components/webview.sh > $R/components/webview.sh
V=$(awk '$1 == "version" {print $2}' $R/data/webview-sources.txt); B=$(sed -n 's/^WV_BUILD=\([0-9]*\).*/\1/p' $R/components/webview.sh); N=$V; [ $B = 1 ] || N=$V-$B; cp $T/finished.apk $C/src/webview/ahl-webview-$N-x86_64.apk
cat > $R/components/webview/build.sh <<'EOS'
W=$AHL_WEBVIEW_DIR; echo "$*" >> $W.calls; [ "$1" != "${STOP:-}" ] || exit 75
[ "$1" != pack ] || { f=$(cat $W.name); mkdir -p $W/release; cat $W.apk > $W/release/$f; (cd $W/release && sha256sum $f > ${f%.apk}-SHA256SUMS); [ -z "${BAD:-}" ] || echo x >> $W/release/$f; }
EOS
W=$T/chromium; echo ahl-webview-$N-x86_64.apk > $W.name; echo own > $W.apk; OWN=$(sha256sum < $W.apk | cut -d' ' -f1)
mk() { env AHL_BASE=$T/base AHL_WEBVIEW_DIR=$W "$@" > $T/out 2>&1; }
pick() { ( set -eo pipefail; source $R/components/webview.sh; webview_pick x86_64 && echo "$WV_SUM $WV_WHAT" ) > $T/out 2>&1; }
apk() { ( set -eo pipefail; source $R/components/webview.sh; curl() { return 1; }; webview_apk x86_64 ) > $T/out 2>&1; }
tree() { cat $X/vendor/ahl/webview/webview-x86_64.apk; }
chk "nothing chosen: the finished APK" "pick && grep -qx '$F the finished APK' $T/out && apk && [ \$(tree) = finished ]"
chk "make-ahl webview that is interrupted chooses nothing" "! mk STOP=compile bash $R/make-ahl webview && grep -q 'goes on where it stopped' $T/out && pick && grep -q ^$F $T/out"
chk "... an APK that is not the one packed neither" "! mk BAD=1 bash $R/make-ahl webview && pick && grep -q ^$F $T/out"
rm $W.calls
chk "make-ahl webview: the version of data/webview-sources.txt, step by step" "mk bash $R/make-ahl webview && [ \"\$(paste -sd, $W.calls)\" = 'check,fetch $V,gen x86_64,compile x86_64,pack x86_64' ]"
chk "... the build takes it, with the checksum noted when it was packed" "pick && grep -qx '$OWN YOUR OWN BUILD (make-ahl webview)' $T/out && apk && [ \$(tree) = own ]"
chk "a release does not take it and says what to do" "! AHL_RELEASE=1 pick && grep -q 'make-ahl webview --finished' $T/out"
sed -i 's/^version [^ ]*/version 999.0.0.0/' $R/data/webview-sources.txt
chk "nor does a build of an AHL with another version" "! pick && grep -q 'your own build is $N, AHL has 999.0.0.0' $T/out"
cp $RT/data/webview-sources.txt $R/data/; echo changed >> $C/src/webview/own-x86_64.apk
chk "a changed file is refused" "! apk && grep -q 'not the checksum' $T/out && [ \$(tree) = own ]"
chk "an architecture without a finished APK: refused, its own build taken" "! ( source $R/components/webview.sh; WV_SHA256_arm64=; webview_pick arm64 ) 2> $T/out && grep -q 'no finished APK for arm64' $T/out && echo $N 123 > $C/src/webview/own-arm64 && ( source $R/components/webview.sh; webview_pick arm64 && [ \$WV_SUM = 123 ] )"
chk "make-ahl webview --finished: the finished APK again" "mk bash $R/make-ahl webview --finished && pick && grep -q ^$F $T/out && apk && [ \$(tree) = finished ]"
cp $T/finished.apk $W.apk
chk "an own build that is the same file: a release takes it" "mk bash $R/make-ahl webview && grep -q 'the same file' $T/out && AHL_RELEASE=1 pick"
[ $FAILS = 0 ] && echo "webview-choice: all checks ok" || { echo "webview-choice: $FAILS failed"; exit 1; }

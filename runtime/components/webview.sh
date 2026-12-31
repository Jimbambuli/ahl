# The WebView: Chromium's own with the patches of components/webview/patches, built with components/webview/build.sh (docs/webview.md).
# AHL's build takes the finished APK of the architecture, checked, from $C/src/webview, or once from the release it hangs at; or the
# user's own build of it, if chosen with make-ahl webview: $C/src/webview/own-ARCH.apk,
# beside it own-ARCH with "VERSION SHA256". Sourced by build, components/aosp.sh (sync_vendor puts it into the tree), device.sh (its key) and make-ahl.
WV_VERSION=$(awk '$1 == "version" {print $2}' $R/data/webview-sources.txt)
WV_BUILD=2   # which build of this version: one more when components/webview/patches or args.gn change, 1 with a new version
WV_NAME=$WV_VERSION; [ $WV_BUILD = 1 ] || WV_NAME=$WV_VERSION-$WV_BUILD   # in the names of the release and its files
WV_PART=${WV_NAME/-/.}   # the version of its package (data/parts.txt)
WV_SHA256_x86_64=0dc2e6562d34004a3fdcee676bf43a78e037db7226be61c0a9827e43ddb21068
WV_SHA256_arm64=b73b5f94a227764989e8614cc8de6d295c0131bbd3ff9d7bf1bccbc941f7ed8e
# webview_pick ARCH (x86_64, arm64): which APK this build takes: WV_APK, WV_SUM, WV_WHAT, and WV_URL (none for the user's own)
webview_pick() {
  local a=$1 n=WV_SHA256_$1 own=$C/src/webview/own-$1 v
  WV_URL=https://github.com/Jimbambuli/ahl/releases/download/webview-$WV_NAME/ahl-webview-$WV_NAME-$a.apk
  WV_APK=$C/src/webview/${WV_URL##*/} WV_SUM=${!n:-} WV_WHAT="the finished APK"
  if [ ! -f $own ]; then
    [ -n "$WV_SUM" ] || { echo "webview: no finished APK for $a yet ($n in components/webview.sh): make-ahl webview --arch builds it" >&2; return 1; }
    return 0
  fi
  read -r v WV_SUM < $own; WV_APK=$own.apk WV_URL= WV_WHAT="YOUR OWN BUILD (make-ahl webview)"
  [ "${AHL_RELEASE:-}" != 1 ] || [ "$WV_SUM" = "${!n:-}" ] \
    || { echo "webview: a release (AHL_RELEASE=1) takes the finished APK, chosen is your own build: make-ahl webview --finished" >&2; return 1; }
  [ "$v" = "$WV_NAME" ] \
    || { echo "webview: your own build is $v, AHL has $WV_NAME now: make-ahl webview builds it, make-ahl webview --finished takes the finished APK" >&2; return 1; }
}
webview_apk() {   # ARCH as webview_pick
  local to=$X/vendor/ahl/webview/webview-$1.apk WV_APK WV_SUM WV_WHAT WV_URL
  webview_pick $1 || return 1
  is() { echo "$WV_SUM  $1" | sha256sum -c --status 2> /dev/null; }
  if ! is $WV_APK; then
    [ -n "$WV_URL" ] || { echo "webview: $WV_APK has not the checksum noted for it, $WV_SUM: make-ahl webview again, or make-ahl webview --finished"; return 1; }
    mkdir -p ${WV_APK%/*}; echo "webview: download $WV_URL"
    curl -sSfL --retry 3 -o $WV_APK.part $WV_URL && is $WV_APK.part && mv $WV_APK.part $WV_APK \
      || { echo "webview: no $WV_APK with the checksum $WV_SUM"; return 1; }
  fi
  is $to || cp --reflink=auto $WV_APK $to   # the same file keeps its time: nothing to build again
}

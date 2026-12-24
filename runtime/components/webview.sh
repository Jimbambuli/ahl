# The WebView: Chromium's own, unchanged, built with components/webview/build.sh (docs/webview.md). AHL's build takes the finished APK of the architecture,
# checked, from $C/src/webview, or once from the release it hangs at. Sourced by components/aosp.sh (sync_vendor puts it into the tree) and device.sh (its key).
WV_VERSION=$(awk '$1 == "version" {print $2}' $R/data/webview-sources.txt)
WV_SHA256_x86_64=d6343ad765000f72bf4d2bb71e68c402b17e8f3f60d8ef59a9fb717a29850ef5
webview_apk() {   # ARCH (x86_64, arm64)
  local a=${1:-x86_64} n=WV_SHA256_${1:-x86_64} f to=$X/vendor/ahl/webview/webview.apk url
  [ -n "${!n:-}" ] || { echo "webview: no APK for $a"; return 1; }
  url=https://github.com/Jimbambuli/ahl/releases/download/webview-$WV_VERSION/ahl-webview-$WV_VERSION-$a.apk f=$C/src/webview/${url##*/}
  is() { echo "${!n}  $1" | sha256sum -c --status 2> /dev/null; }
  if ! is $f; then
    mkdir -p ${f%/*}; echo "webview: download $url"
    curl -sSfL --retry 3 -o $f.part $url && is $f.part && mv $f.part $f || { echo "webview: no $f with the checksum ${!n}"; return 1; }
  fi
  is $to || cp --reflink=auto $f $to   # the same file keeps its time: nothing to build again
}

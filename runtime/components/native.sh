# Our own programs outside the AOSP tree (rust/): the start, the helpers of the broker and of the HALs, the shared storage, the window and the tests'
# programs; beside them bwrap/bwrap. The recipe: linux.sh.
DEPS=""
keytext() {
  hashfiles quirks -name "*.rs"
  hashfiles components/linux.sh appimage/sources.sh appimage/bubblewrap-allow-new-privs.diff rust data/logo.txt data/dbus-names.txt \
    aosp/vendor/ahl/hal/codec2/ahl_vaapi.h aosp/vendor/ahl/hal/camera/ahl_camera.h \
    aosp/vendor/ahl/hal/bluetooth/ahl_bluetooth.h aosp/vendor/ahl/hal/nfc/ahl_nfc.h
  [ $ARCH = x86_64 ] || { hashfiles cross; echo "sysroot $SYSROOT_ID"; }
  echo "args $CROSS" | sed "s|$C|C|g"
  (. $R/components/linux.sh; $(linux_cargo) --version); cc --version | head -1; clang --version | head -1; meson --version; ninja --version
  pkg-config --modversion libavcodec libavutil libva 2>/dev/null || echo "no FFmpeg or libva .pc"
}
build() {
  local f bw=bubblewrap-0.13.1.tar.xz t=
  . $R/appimage/sources.sh; . $R/components/linux.sh; mkdir -p $C/src
  sum() { echo "${AI_SHA[$f]}  $1" | sha256sum -c --status 2> /dev/null; }
  for f in $bw $AI_CRATES; do
    sum $C/src/$f \
      || { curl -sSfL --retry 3 -o $C/src/$f.part.$$ "${AI_URL[$f]}" && sum $C/src/$f.part.$$ && mv $C/src/$f.part.$$ $C/src/$f; } \
      || { echo "native: no $f with its checksum"; return 1; }
  done
  take_slots 1
  renice -n 19 -p $BASHPID > /dev/null; ionice -c3 -p $BASHPID   # (build runs this in a shell of its own)
  [ -z "$CROSS" ] || t=$ARCH-unknown-linux-gnu
  LINUX_TESTS=1 linux_rust $BUILD/rust-$ARCH $OUT $C/src $t || return 1
  linux_bwrap $BUILD/bwrap-$ARCH $OUT/bwrap $C/src/$bw $CROSS
  release_slots
}

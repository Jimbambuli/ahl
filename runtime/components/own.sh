# own.sh APP ARCH [SYSROOT]: (programs.sh) AHL's own programs into APP/own, from APP/ahl (the sources), APP/crates, APP/rust-archives and
# APP/ff (sdk.sh). In the SDK of this machine's architecture, or beside it with SYSROOT for another one: clang against that one's SDK, nothing of it runs
set -e
APP=$1 ARCH=$2 SYSROOT=${3:-} R=$APP/ahl L=$APP/licenses

main() {
  . $R/components/linux.sh
  linux_compiler $APP/rust $APP/rust-archives/*.tar.xz
  [ -z "$SYSROOT" ] || other_architecture
  programs
}

# the same paths in the programs as from within the SDK, where APP is /app
other_architecture() {
  . $R/components/arch.sh
  A_CC=$(cross_cc $SYSROOT); TARGET=$ARCH-unknown-linux-gnu
  export RUSTFLAGS="--remap-path-prefix=$APP=/app"
}
programs() {
  local p
  rm -rf --one-file-system $APP/own $L; mkdir -p $L
  # (no settings of this user's cargo)
  ( export PKG_CONFIG_PATH=$SYSROOT/app/ff/lib/pkgconfig CARGO_HOME=$APP/cargo LINUX_JOBS=$(nproc) AHL_CARGO=$APP/rust/bin/cargo
    AHL_FFMPEG=static linux_rust $APP/src/b-rust $APP/own $APP/crates $TARGET
    linux_static $APP/src/b-rust $APP/own $ARCH )
  cp -r $APP/own/licenses/. $L/; install -Dm644 $APP/musl-COPYRIGHT $L/musl/COPYRIGHT
  for p in vaapi_codec camera desktop; do [ -x $APP/own/bin/ahl_$p ]; done   # (without FFmpeg the video codecs' program is left out)
}

main

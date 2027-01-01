#!/bin/bash
# packaged.sh APP ARCH LIBC SYSROOT SRC OUT: (programs.sh: programs_packaged) the Linux half of the distributions' packages for one C library, gnu or musl, the same for all distributions that
# have it: OUT/own, OUT/bin, OUT/venus. Both may run at the same time. With clang and lld against the libraries in SYSROOT, of this machine's architecture or another: nothing of it runs. What a distribution has differs in
# FFmpeg alone (linux_codecs). APP: the build's directory, kept with the crates Cargo has compiled; /app in SYSROOT, so that the programs have no path of this machine
set -e
APP=$1 ARCH=$2 LIBC=$3 SYSROOT=$4 SRC=$5 OUT=$6 H=$(cd "$(dirname "$0")/.." && pwd -P)
. $H/components/arch.sh; . $H/components/linux.sh; . $H/appimage/sources.sh
T=$ARCH-unknown-linux-$LIBC B=$APP/$LIBC A_CC=$(cross_cc $SYSROOT $LIBC)
export CARGO_HOME=$APP/cargo LINUX_JOBS=$(nproc) AHL_CARGO=$APP/rust/bin/cargo RUSTFLAGS="--remap-path-prefix=$APP=/app"
[ $LIBC = gnu ] || RUSTFLAGS+=" -Ctarget-feature=-crt-static"   # (it loads the desktop's libraries)

mkdir -p $B
ln -sfn $APP $SYSROOT/app
(flock 9; linux_compiler $APP/rust $(for f in $AI_RUST; do echo $SRC/$f; done)) 9> $APP/rust.lock
trap 'kill $(jobs -p) 2> /dev/null || true' EXIT
( R=$APP/ahl   # (the sources' copy: programs.sh)
  if [ $LIBC = gnu ]; then   # (beside the others, with a directory of its own: each is linked as a whole, on one processor)
    ( mkdir -p $B/alone/out/bin; linux_crates $B/alone $SRC $T; RUSTFLAGS="--remap-path-prefix=$APP=/app" linux_static $B/alone $B/alone/out $ARCH ) & alone=$!
  fi
  linux_rust $B/rust $OUT/own $SRC $T
  if [ $LIBC = gnu ]; then wait $alone; rm -f $OUT/own/bin/{ahl,ahl_desktop}; cp $B/alone/out/bin/{ahl,ahl_desktop} $OUT/own/bin/; install -Dm644 $H/appimage/musl-COPYRIGHT $OUT/own/licenses/musl/COPYRIGHT; fi
  rm -f $OUT/own/bin/ahl_vaapi_codec   # (with an FFmpeg of the SDK's)
  linux_codecs $B/rust $OUT/own $T $APP $(for f in $PACKAGES_FFMPEG; do echo $SRC/$f; done) )
R=$H; cross_meson $SYSROOT $LIBC > $B/cross.ini
linux_bwrap $B/bwrap $OUT/bin $SRC/bubblewrap-*.tar.* --cross-file $B/cross.ini
linux_venus $B/venus $OUT/venus $SRC/virglrenderer-*.tar.* --cross-file $B/cross.ini

# linux.sh: (sourced with R set) the Linux half of AHL, the programs that link a distribution's libraries, with Meson. One recipe for the build's components (native.sh, venus.sh), the
# AppImage (appimage/sdk.sh) and a distribution (make-ahl linux); the other half: android.sh. Each takes a build directory and DESTDIR, then Meson's further arguments; compiler and
# flags are the environment's (CC, CFLAGS, LDFLAGS), LINUX_JOBS the jobs
linux_build() {   # BUILD SOURCE ARGUMENTS...
  local b=$1 s=$2; shift 2
  meson setup $([ ! -d $b ] || echo --reconfigure) $b $s --prefix=/ --libdir=lib "$@"
  meson compile -C $b -j ${LINUX_JOBS:-4}
}
# the helpers of the broker and of the HALs (native/, broker/jni): DESTDIR/bin
linux_native() { local b=$1 o=$2; shift 2; linux_build $b $R/native "$@"; DESTDIR=$o meson install -C $b --no-rebuild --quiet; }
# bubblewrap with --allow-new-privs (broker/box.sh): DESTDIR/bwrap; its archive: appimage/sources.sh
linux_bwrap() {   # BUILD DESTDIR ARCHIVE
  local b=$1 o=$2 a=$3; shift 3
  linux_source $b "$a" $R/appimage/bubblewrap-allow-new-privs.diff
  linux_build $b/b $b --buildtype=release -Dselinux=disabled -Dman=disabled -Dtests=false -Dbash_completion=disabled -Dzsh_completion=disabled "$@"
  install -D $b/b/bwrap $o/bwrap; install -Dm644 -t $o/licenses/bubblewrap $b/COPYING*
}
# Venus' render server: DESTDIR/{bin,lib,libexec}; what it is: venus.sh
linux_venus() {   # BUILD DESTDIR ARCHIVE
  local b=$1 o=$2 a=$3; shift 3
  linux_source $b "$a" $R/components/venus/*.diff
  linux_build $b/b $b --buildtype=release -Dvenus=true -Dtests=false "$@"
  DESTDIR=$o meson install -C $b/b --no-rebuild --quiet; rm -rf $o/include $o/lib/pkgconfig; install -Dm644 $b/COPYING $o/licenses/COPYING
}
linux_source() {   # DIR ARCHIVE PATCH...: unpacked anew, with the patches
  local d=$1 a=$2 p; shift 2
  [ ! -e $d ] || rm -rf --one-file-system $d; mkdir -p $d; tar -xf "$a" -C $d --strip-components=1 --no-same-owner
  for p in "$@"; do patch -s -d $d -p1 < $p; done
}

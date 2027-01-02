# linux.sh: (sourced with R set) the Linux half of AHL, the programs that link a distribution's libraries, with Meson. One recipe for the build's
# components (native.sh, venus.sh), the
# AppImage (own.sh, appimage/sdk.sh) and a distribution (make-ahl linux); the other half: android.sh. Each takes a build directory and DESTDIR, then Meson's
# further arguments; compiler and
# flags are the environment's (CC, CFLAGS, LDFLAGS), LINUX_JOBS the jobs
linux_build() {   # BUILD SOURCE ARGUMENTS...
  local b=$1 s=$2; shift 2
  meson setup $([ ! -d $b ] || echo --reconfigure) $b $s --prefix=/ --libdir=lib "$@"
  meson compile -C $b -j ${LINUX_JOBS:-4}
}
# AHL's own programs in Rust (rust/), one of each crate that is one: DESTDIR/bin. Nothing is loaded from the network: the crates of Cargo.lock are taken
# from CRATES, a directory with
# their archives (appimage/sources.sh: AI_CRATES), whose checksums Cargo.lock has. LINUX_TESTS=1: the tests' programs too. The video codecs' program
# only where FFmpeg and libva are;
# AHL_FFMPEG=static: FFmpeg's libraries are archives. TARGET: another architecture's, with A_CC's compiler as the linker (build)
linux_rust() {   # BUILD DESTDIR CRATES [TARGET]
  local b=$1 o=$2 s=$3 t=${4:-} v=$1/vendor f n c x=() p   # (v: linux_crates)
  c=$(linux_cargo) || return 1
  mkdir -p $o/bin $o/licenses; linux_crates $b $s $t || return 1
  [ -z "$t" ] || x=(--target $t --config "target.$t.linker=\"$b/linker\"")
  f=$b/${t:+$t/}release; [ ! -d $f ] || find $f -maxdepth 1 -type f -perm -u+x -delete   # (a program that is no more)
  p=("${LINUX_TESTS:+--workspace --exclude ahl_vaapi_codec}")
  ! (linux_target "$t"; ${PKG_CONFIG:-pkg-config} --exists libavcodec libavutil libva) || p+=("-p ahl_vaapi_codec")
  for n in "${p[@]}"; do
    (linux_target "$t"; cd $R/rust && RUSTC=${c/%cargo*/rustc${c##*cargo}} $c build $n --release --offline --locked --target-dir $b -j ${LINUX_JOBS:-4} "${x[@]}" \
    --config 'source.crates-io.replace-with="ahl"' --config "source.ahl.directory=\"$v\"") || return 1
  done
  find $f -maxdepth 1 -type f -perm -u+x -exec install -t $o/bin {} +
  # the helpers are one program by the names of its table
  for n in $(sed -n 's/^    ("\(ahl_[a-z_]*\)", .*/\1/p' $R/rust/helpers/src/main.rs); do ln -sfn ahl_helpers $o/bin/$n; done
  # the licences of what is in the programs: Rust's own library and the crates, but those for other systems
  f=$(${c/%cargo*/rustc${c##*cargo}} --print sysroot); mkdir -p $o/licenses/rust-std
  for n in $f/share/doc/rust $f/share/licenses/rust /usr/share/licenses/rust /usr/share/doc/libstd-rust-dev; do
    [ ! -f $n/LICENSE-MIT ] || { cp $n/LICENSE-MIT $n/COPYRIGHT $o/licenses/rust-std/; break; }
    # (rust-lang.org's archives: a page with all notices, the text itself beside Cargo alone)
    [ ! -f $n/COPYRIGHT-library.html ] || [ ! -f ${n%/*}/cargo/LICENSE-MIT ] || { cp $n/COPYRIGHT-library.html ${n%/*}/cargo/LICENSE-MIT $o/licenses/rust-std/; break; }
  done
  for n in $v/*/; do n=${n%/} f=${n##*/}; f=$o/licenses/rust-${f%%-[0-9]*}
    case $f in */rust-windows-*) ;; *) mkdir -p $f; find $n -maxdepth 1 \( -name 'LICENSE*' -o -name 'COPYRIGHT*' \) -exec cp -t $f {} +;; esac; done
}
# BUILD/vendor: the crates of Cargo.lock from CRATES; BUILD/linker: A_CC's compiler for TARGET
linux_crates() {   # BUILD CRATES [TARGET]
  local v=$1/vendor n f
  [ ! -e $v ] || rm -rf --one-file-system $v; mkdir -p $v
  while read -r n f; do
    echo "$f  $2/$n.crate" | sha256sum -c --quiet || return 1
    tar -xzf $2/$n.crate -C $v --no-same-owner; echo "{\"files\":{},\"package\":\"$f\"}" > $v/$n/.cargo-checksum.json
  done < <(awk -F'"' '/^name = /{n=$2} /^version = /{v=$2} /^checksum = /{print n "-" v, $2}' $R/rust/Cargo.lock)
  [ -z "${3:-}" ] || { printf '#!/bin/sh\nexec %s "$@"\n' "$A_CC" > $1/linker; chmod +x $1/linker; }
}
# in a subshell: for the programs that ask the C compiler and pkg-config for a library of TARGET
linux_target() {   # TARGET
  [ -z "$1" ] || export CC=$A_CC PKG_CONFIG_SYSROOT_DIR=$SYSROOT PKG_CONFIG_LIBDIR=$SYSROOT/usr/lib/${1%%-*}-linux-gnu/pkgconfig:$SYSROOT/usr/lib/pkgconfig:$SYSROOT/usr/share/pkgconfig
}
# the video codecs' program for every FFmpeg that distributions have, one for each major version of its libraries (their structures differ): DESTDIR/bin/ahl_vaapi_codec-N, N that of
# libavcodec; AHL starts the one whose library is there (rust/sandbox/src/render.rs). FFmpeg itself is not built: its headers say how the structures are, and the program is linked with
# libraries that have nothing but the names. Without versions of the symbols: distributions have others. APP is /app in SYSROOT; after linux_crates
linux_codecs() {   # BUILD DESTDIR TARGET APP ARCHIVE...
  local b=$1 o=$2 t=$3 app=$4 c a d n u names; shift 4
  c=$(linux_cargo) || return 1
  names=$(grep -oE '\bfn (av|avcodec)_[a-z0-9_]+\(' $R/rust/vaapi_codec/src/ffi/raw.rs | sed 's/fn //; s/(//')
  for a in "$@"; do
    d=$app/ffmpeg-${t##*-}; [ ! -e $d ] || rm -rf --one-file-system $d; mkdir -p $d/{include,lib}
    tar -xf $a -C $d/include --strip-components=1 --no-same-owner --wildcards '*/libavcodec/*.h' '*/libavutil/*.h'
    printf '#define AV_HAVE_BIGENDIAN 0\n#define AV_HAVE_FAST_UNALIGNED 0\n' > $d/include/libavutil/avconfig.h
    n=$(sed -n 's/^#define LIBAVCODEC_VERSION_MAJOR *//p' $d/include/libavcodec/version_major.h) u=$(sed -n 's/^#define LIBAVUTIL_VERSION_MAJOR *//p' $d/include/libavutil/version.h)
    linux_names $d libavcodec $n $(grep -E '^(avcodec_|av_packet_|av_new_packet)' <<< "$names") || return 1
    linux_names $d libavutil $u $(grep -vE '^(avcodec_|av_packet_|av_new_packet)' <<< "$names") || return 1
    (linux_target $t; export PKG_CONFIG_PATH=$SYSROOT/app/${d##*/}; cd $R/rust && RUSTC=${c/%cargo*/rustc${c##*cargo}} $c build -p ahl_vaapi_codec --release --offline --locked --target-dir $b -j ${LINUX_JOBS:-4} \
      --target $t --config "target.$t.linker=\"$b/linker\"" --config 'source.crates-io.replace-with="ahl"' --config "source.ahl.directory=\"$b/vendor\"") || return 1
    readelf -d $b/$t/release/ahl_vaapi_codec | grep -q "NEEDED.*libavcodec.so.$n\]" || { echo "the video codecs' program is not linked with libavcodec.so.$n" >&2; return 1; }
    install $b/$t/release/ahl_vaapi_codec $o/bin/ahl_vaapi_codec-$n
  done
}
linux_names() {   # DIR LIBRARY VERSION NAME...
  local d=$1 l=$2 v=$3; shift 3
  printf 'void %s(void) {}\n' "$@" | $A_CC -shared -fPIC -nostdlib -Wl,-soname,$l.so.$v -x c -o $d/lib/$l.so - || return 1
  printf '%s\n' "Name: $l" "Description: $l" "Version: $v" "Cflags: -I/app/${d##*/}/include" "Libs: -L/app/${d##*/}/lib -l${l#lib}" > $d/$l.pc
}
# DIR: the compiler of rust-lang.org's archives (appimage/sources.sh: AI_RUST)
linux_compiler() {   # DIR ARCHIVE...
  local d=$1 t c; shift
  [ "$(cat $d/done 2> /dev/null)" != "${*##*/}" ] || return 0
  [ ! -e $d ] || rm -rf --one-file-system $d; mkdir -p $d
  for t in "$@"; do
    mkdir $d/x; tar -xf $t -C $d/x --strip-components=1
    for c in $(cat $d/x/components); do cp -r $d/x/$c/. $d/; done
    rm -r $d/x
  done
  echo "${*##*/}" > $d/done
}
# the AppImage's programs that run whatever C library the system has, so that they can tell what it lacks: ahl itself and ahl_desktop, static with musl,
# in the place of linux_rust's.
# After linux_rust, with its BUILD and DESTDIR. AHL_CARGO's Rust has musl's target; another architecture's is linked as there
linux_static() {   # BUILD DESTDIR ARCHITECTURE
  local b=$1 o=$2 t=$3-unknown-linux-musl c n x=()
  c=$(linux_cargo) || return 1
  [ $3 = $(uname -m) ] || x=(--config "target.$t.linker=\"$b/linker\"")
  for n in "-p ahl" "-p ahl_helpers --no-default-features --features desktop"; do
    (cd $R/rust && RUSTC=${c/%cargo*/rustc${c##*cargo}} $c build $n --release --offline --locked --target $t \
    --target-dir $b/static -j ${LINUX_JOBS:-4} "${x[@]}" --config 'source.crates-io.replace-with="ahl"' --config "source.ahl.directory=\"$b/vendor\"") || return 1
  done
  install $b/static/$t/release/ahl $o/bin/ahl; rm -f $o/bin/ahl_desktop; install $b/static/$t/release/ahl_helpers $o/bin/ahl_desktop
  for n in ahl ahl_desktop; do ! readelf -d $o/bin/$n | grep -q NEEDED || { echo "$n is not static" >&2; return 1; }; done
}
# the cargo that is new enough for rust/Cargo.toml's rust-version: AHL_CARGO, the system's, or one it has beside that (Ubuntu's cargo-1.89)
linux_cargo() {
  local c v m; m=$(sed -n 's/^rust-version = "\(.*\)"/\1/p' $R/rust/Cargo.toml)
  for c in ${AHL_CARGO:-cargo $(compgen -c cargo-1. | sort -ruV)}; do
    v=$($c --version 2> /dev/null | cut -d' ' -f2); [ -n "$v" ] && [ "$(printf '%s\n' $m $v | sort -V | head -1)" = $m ] && { echo $c; return 0; }
  done
  echo "AHL's own programs need Rust $m or later (cargo and rustc; AHL_CARGO names another cargo)" >&2; return 1
}
# bubblewrap with --allow-new-privs (rust/sandbox): DESTDIR/bwrap; its archive: appimage/sources.sh
linux_bwrap() {   # BUILD DESTDIR ARCHIVE
  local b=$1 o=$2 a=$3; shift 3
  linux_source $b "$a" $R/appimage/bubblewrap-allow-new-privs.diff
  linux_build $b/b $b --buildtype=release -Dselinux=disabled -Dman=disabled -Dtests=false -Dbash_completion=disabled -Dzsh_completion=disabled "$@"
  install -D $b/b/bwrap $o/bwrap; install -Dm644 -t $o/licenses/bubblewrap $b/COPYING*
}
# Venus' render server: DESTDIR/{bin,lib,libexec}; what it is: venus.sh. No platform: AHL runs it without the GL renderer (--no-virgl), so no EGL, GLX, GBM
# and X11, nor (vrend) that renderer itself with libepoxy
linux_venus() {   # BUILD DESTDIR ARCHIVE
  local b=$1 o=$2 a=$3; shift 3
  . $R/components/quirks.sh
  linux_source $b "$a" $R/components/venus/*.diff $(quirk_patches virglrenderer)
  linux_build $b/b $b --buildtype=release -Dvenus=true -Dplatforms= -Dvrend=false -Dtests=false "$@"
  DESTDIR=$o meson install -C $b/b --no-rebuild --quiet; rm -rf $o/include $o/lib/pkgconfig; install -Dm644 $b/COPYING $o/licenses/COPYING
  # (Meson goes on without libdrm; the composer's server does not start then)
  grep -qF '[--sync-objects]' $o/bin/virgl_test_server || { echo "ERROR: the render server was built without --sync-objects: libdrm (its development files) is missing" >&2; return 1; }
}
linux_source() {   # DIR ARCHIVE PATCH...: unpacked anew, with the patches
  local d=$1 a=$2 p; shift 2
  [ ! -e $d ] || rm -rf --one-file-system $d; mkdir -p $d; tar -xf "$a" -C $d --strip-components=1 --no-same-owner
  for p in "$@"; do patch -s -d $d -p1 < $p; done
}

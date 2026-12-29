# sdk.sh: (appimage/build.sh, in the SDK) the programs of the AppImage: AHL's own into /app/own, those beside them into /app/bin, /app/lib and /app/licenses
set -e
L=/app/licenses

main() {
  cd /app; mkdir -p bin lib licenses src
  unpack
  dbus_proxy
  ffmpeg
  rust
  own_programs
  pcsc
  zsyncmake
  sdk_libraries
  bash /app/updatetool.sh
}

# the sources, but those that others unpack
unpack() { local t; for t in *.tar.*; do [[ $t = @(bubblewrap|rustc|cargo|rust-std)-* ]] || tar -xf $t -C src; done; }

dbus_proxy() {
  cd /app/src/xdg-dbus-proxy-*
  meson setup b --prefix=/app -Dman=disabled -Dtests=false
  ninja -C b xdg-dbus-proxy
  install -s b/xdg-dbus-proxy /app/bin/; install -Dm644 -t $L/xdg-dbus-proxy COPYING
}

# FFmpeg: the parsers and decoders with VA-API, and the VA-API encoders, that rust/vaapi_codec names; nothing else, static
ffmpeg() {
  local d=h264,hevc,vp8,vp9,av1
  # glibc 2.44 has new versions of two functions of FFmpeg's expressions; the old ones are in every glibc
  cat > /app/src/oldglibc.h <<'EOS'
#ifndef __ASSEMBLER__
#if defined(__x86_64__)
#define V "GLIBC_2.2.5"
#else
#define V "GLIBC_2.17"
#endif
__asm__(".symver sinh,sinh@" V "\n.symver cosh,cosh@" V);
#undef V
#endif
EOS
  cd /app/src/ffmpeg-*
  ./configure --prefix=/app/ff --disable-everything --disable-autodetect --disable-programs --disable-doc --disable-network --disable-avdevice --disable-avformat --disable-avfilter --disable-swscale \
    --disable-swresample --enable-vaapi --enable-static --disable-shared --enable-pic --enable-decoder=$d --enable-parser=$d --enable-hwaccel=h264_vaapi,hevc_vaapi,vp8_vaapi,vp9_vaapi,av1_vaapi \
    --enable-encoder=h264_vaapi,hevc_vaapi --enable-bsf=vp9_superframe_split,av1_frame_split --disable-x86asm --extra-cflags="-include /app/src/oldglibc.h"
  make -j$(nproc) install; install -Dm644 -t $L/ffmpeg COPYING.LGPLv2.1 LICENSE.md
}

# /app/rust: the compiler of rust-lang.org's archives (sources.sh: AI_RUST)
rust() {
  local t d
  cd /app; mkdir rust
  for t in {rustc,cargo,rust-std}-*.tar.xz; do
    mkdir rust/x; tar -xf $t -C rust/x --strip-components=1
    for d in $(cat rust/x/components); do cp -r rust/x/$d/. rust/; done
    rm -r rust/x
  done
}
# AHL's own programs and bubblewrap: /app/own (build.sh takes them)
own_programs() {
  local p
  ( export PKG_CONFIG_PATH=/app/ff/lib/pkgconfig R=/app/ahl LINUX_JOBS=$(nproc) AHL_CARGO=/app/rust/bin/cargo
    . $R/components/linux.sh
    AHL_FFMPEG=static linux_rust /app/src/b-rust /app/own /app
    linux_static /app/src/b-rust /app/own $(uname -m)
    linux_bwrap /app/src/b-bwrap /app/own $(ls /app/bubblewrap-*.tar.*) )
  cp -r /app/own/licenses/. $L/; install -Dm644 /app/musl-COPYRIGHT $L/musl/COPYRIGHT
  for p in vaapi_codec camera desktop; do [ -x /app/own/bin/ahl_$p ]; done   # (without FFmpeg the video codecs' program is left out)
}

# pcsc-lite's client library, which not every desktop has (the NFC helper loads it): newer than the desktop's pcscd or older, both agree on the protocol
pcsc() {
  cd /app/src/pcsc-lite-*
  meson setup b --prefix=/app --libdir=lib -Dlibsystemd=false -Dlibudev=false -Dusb=false -Dserial=false -Dpolkit=false
  ninja -C b libpcsclite.so.1 libpcsclite_real.so.1
  install -Dm755 -t /app/lib b/libpcsclite.so.1 b/libpcsclite_real.so.1; install -Dm644 -t $L/pcsc-lite COPYING
}
zsyncmake() {
  local d
  cd /app/src/zsync-*
  CFLAGS="-O2 -std=gnu89 -w" ./configure --prefix=/app
  for d in librcksum libzsync zlib; do make -C $d; done
  make zsyncmake; install zsyncmake /app/bin/
}
# libraries that not every desktop has with this soname
sdk_libraries() {
  local p from=/usr/lib/$(cc -print-multiarch)
  cp -L $from/libturbojpeg.so.0 $from/libepoxy.so.0 /app/lib/
  for p in jpeg libepoxy; do
    (cd /usr/share/licenses/freedesktop-sdk/$p && find . -type f -exec install -Dm644 {} $L/$p/{} \;)
    [ -d $L/$p ]
  done
}

main

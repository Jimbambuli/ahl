# sdk.sh: (components/programs.sh, in the SDK) the programs of others in the AppImage: into /app/bin, /app/lib and /app/licenses; FFmpeg's libraries, which AHL's own link (components/own.sh), into /app/ff
set -e
L=/app/licenses
export SOURCE_DATE_EPOCH=0   # (OpenSSL has the time of its build in it)

main() {
  cd /app; mkdir -p bin lib licenses src
  unpack
  dbus_proxy
  ffmpeg
  bwrap
  pcsc
  zsyncmake
  sdk_libraries
  bash /app/updatetool.sh
}

# the sources, but bubblewrap's, which its recipe unpacks
unpack() { local t; for t in *.tar.*; do [[ $t = bubblewrap-* ]] || tar -xf $t -C src; done; }

dbus_proxy() {
  cd /app/src/xdg-dbus-proxy-*
  meson setup b --prefix=/app -Dman=disabled -Dtests=false
  ninja -C b xdg-dbus-proxy
  install -s b/xdg-dbus-proxy /app/bin/; install -Dm644 -t $L/xdg-dbus-proxy COPYING
}

# FFmpeg: the parsers and decoders with VA-API, and the VA-API encoders, that rust/vaapi_codec names; nothing else, static
ffmpeg() {
  local d=h264,hevc,vp8,vp9,av1
  # glibc 2.44 has new versions of two functions of FFmpeg's expressions; the old ones are in every glibc. vaMapBuffer2 is in libva from 2.21 on
  cat > /app/src/older.h <<'EOS'
#ifndef __ASSEMBLER__
#if defined(__x86_64__)
#define V "GLIBC_2.2.5"
#else
#define V "GLIBC_2.17"
#endif
__asm__(".symver sinh,sinh@" V "\n.symver cosh,cosh@" V);
#undef V
#include <va/va.h>
#pragma weak vaMapBuffer2
static inline VAStatus map_buffer(VADisplay d, VABufferID b, void **at, uint32_t flags)
{
	return vaMapBuffer2 ? vaMapBuffer2(d, b, at, flags) : vaMapBuffer(d, b, at);
}
#define vaMapBuffer2 map_buffer
#endif
EOS
  cd /app/src/ffmpeg-*
  ./configure --prefix=/app/ff --disable-everything --disable-autodetect --disable-programs --disable-doc --disable-network --disable-avdevice --disable-avformat --disable-avfilter --disable-swscale \
    --disable-swresample --enable-vaapi --enable-static --disable-shared --enable-pic --enable-decoder=$d --enable-parser=$d --enable-hwaccel=h264_vaapi,hevc_vaapi,vp8_vaapi,vp9_vaapi,av1_vaapi \
    --enable-encoder=h264_vaapi,hevc_vaapi --enable-bsf=vp9_superframe_split,av1_frame_split --disable-x86asm --extra-cflags="-include /app/src/older.h"
  make -j$(nproc) install; install -Dm644 -t $L/ffmpeg COPYING.LGPLv2.1 LICENSE.md
}

# bubblewrap with --allow-new-privs, by the recipe of components/linux.sh (programs.sh: bwrap_recipe)
bwrap() {
  ( R=/app LINUX_JOBS=$(nproc); . /app/bwrap.sh; linux_bwrap /app/src/b-bwrap /app/own $(ls /app/bubblewrap-*.tar.*) )
  cp /app/own/bwrap /app/bin/; cp -r /app/own/licenses/. $L/
}

# pcsc-lite's client library, which not every desktop has (the NFC helper loads it): newer than the desktop's pcscd or older, both agree on the protocol
pcsc() {
  cd /app/src/pcsc-lite-*
  meson setup b --prefix=/app --libdir=lib -Dlibsystemd=false -Dlibudev=false -Dusb=false -Dserial=false -Dpolkit=false
  ninja -C b libpcsclite.so.1 libpcsclite_real.so.1
  install -Dm755 -t /app/lib b/libpcsclite.so.1 b/libpcsclite_real.so.1; install -Dm644 -t $L/pcsc-lite COPYING
}
# for the build alone, no part of the AppImage. The last one in C: from 0.7 on zsync is Go's
zsyncmake() {
  local d
  cd /app/src/zsync-*
  CFLAGS="-O2 -w" ./configure --prefix=/app
  for d in librcksum libzsync zlib; do make -C $d; done
  make zsyncmake; install zsyncmake /app/bin/
}
# libraries that not every desktop has with this soname
sdk_libraries() {
  local p from=/usr/lib/$(cc -print-multiarch)
  cp -L $from/libturbojpeg.so.0 /app/lib/
  for p in jpeg; do
    (cd /usr/share/licenses/freedesktop-sdk/$p && find . -type f -exec install -Dm644 {} $L/$p/{} \;)
    [ -d $L/$p ]
  done
}

main

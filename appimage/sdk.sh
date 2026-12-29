# sdk.sh: (appimage/build.sh, in the SDK) the programs of the AppImage: AHL's own into /app/own, those beside them into /app/bin, /app/lib and /app/licenses
set -e
cd /app; mkdir -p bin lib licenses src; for t in *.tar.*; do [[ $t = @(bubblewrap|rustc|cargo|rust-std)-* ]] || tar -xf $t -C src; done
L=/app/licenses
cd /app/src/xdg-dbus-proxy-*; meson setup b --prefix=/app -Dman=disabled -Dtests=false; ninja -C b xdg-dbus-proxy
install -s b/xdg-dbus-proxy /app/bin/; install -Dm644 -t $L/xdg-dbus-proxy COPYING
# glibc 2.44 has new versions of two functions of FFmpeg's expressions; the old ones are in every glibc
printf '%s\n' '#ifndef __ASSEMBLER__' '#if defined(__x86_64__)' '#define V "GLIBC_2.2.5"' '#else' '#define V "GLIBC_2.17"' '#endif' '__asm__(".symver sinh,sinh@" V "\n.symver cosh,cosh@" V);' '#undef V' '#endif' > /app/src/oldglibc.h
# FFmpeg: the parsers and decoders with VA-API, and the VA-API encoders, that rust/vaapi_codec names; nothing else, static
cd /app/src/ffmpeg-*
D=h264,hevc,vp8,vp9,av1
./configure --prefix=/app/ff --disable-everything --disable-autodetect --disable-programs --disable-doc --disable-network --disable-avdevice --disable-avformat --disable-avfilter --disable-swscale \
  --disable-swresample --enable-vaapi --enable-static --disable-shared --enable-pic --enable-decoder=$D --enable-parser=$D --enable-hwaccel=h264_vaapi,hevc_vaapi,vp8_vaapi,vp9_vaapi,av1_vaapi \
  --enable-encoder=h264_vaapi,hevc_vaapi --enable-bsf=vp9_superframe_split,av1_frame_split --disable-x86asm --extra-cflags="-include /app/src/oldglibc.h"
make -j$(nproc) install; install -Dm644 -t $L/ffmpeg COPYING.LGPLv2.1 LICENSE.md
# AHL's own programs and bubblewrap: /app/own (build.sh takes them)
cd /app; mkdir rust; for t in {rustc,cargo,rust-std}-*.tar.xz; do mkdir rust/x; tar -xf $t -C rust/x --strip-components=1; for d in $(cat rust/x/components); do cp -r rust/x/$d/. rust/; done; rm -r rust/x; done
(export PKG_CONFIG_PATH=/app/ff/lib/pkgconfig R=/app/ahl LINUX_JOBS=$(nproc); . $R/components/linux.sh
 export AHL_CARGO=/app/rust/bin/cargo; AHL_FFMPEG=static linux_rust /app/src/b-rust /app/own /app; linux_static /app/src/b-rust /app/own $(uname -m); linux_bwrap /app/src/b-bwrap /app/own $(ls /app/bubblewrap-*.tar.*))
cp -r /app/own/licenses/. $L/; install -Dm644 /app/musl-COPYRIGHT $L/musl/COPYRIGHT
for p in vaapi_codec camera desktop; do [ -x /app/own/bin/ahl_$p ]; done   # (without FFmpeg the video codecs' program is left out)
# pcsc-lite's client library, which not every desktop has (the NFC helper loads it): newer than the desktop's pcscd or older, both agree on the protocol
cd /app/src/pcsc-lite-*; meson setup b --prefix=/app --libdir=lib -Dlibsystemd=false -Dlibudev=false -Dusb=false -Dserial=false -Dpolkit=false
ninja -C b libpcsclite.so.1 libpcsclite_real.so.1; install -Dm755 -t /app/lib b/libpcsclite.so.1 b/libpcsclite_real.so.1; install -Dm644 -t $L/pcsc-lite COPYING
cd /app/src/zsync-*; CFLAGS="-O2 -std=gnu89 -w" ./configure --prefix=/app; for d in librcksum libzsync zlib; do make -C $d; done; make zsyncmake; install zsyncmake /app/bin/
# libraries that not every desktop has with this soname
G=$(cc -print-multiarch); cp -L /usr/lib/$G/libturbojpeg.so.0 /usr/lib/$G/libepoxy.so.0 /app/lib/
for p in jpeg libepoxy; do (cd /usr/share/licenses/freedesktop-sdk/$p && find . -type f -exec install -Dm644 {} $L/$p/{} \;); [ -d $L/$p ]; done
bash /app/updatetool.sh

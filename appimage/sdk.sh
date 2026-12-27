# sdk.sh: (appimage/build.sh, in the SDK) the programs of the AppImage beside AHL's own, into /app/bin, /app/lib and /app/licenses
set -e
cd /app; mkdir -p bin lib licenses src; for t in *.tar.*; do tar -xf $t -C src; done
L=/app/licenses
cd /app/src/bubblewrap-*; patch -p1 < /app/bubblewrap-allow-new-privs.diff   # --allow-new-privs (broker/box.sh)
meson setup b --prefix=/app -Dselinux=disabled -Dman=disabled -Dtests=false -Dbash_completion=disabled -Dzsh_completion=disabled; ninja -C b bwrap
install -s b/bwrap /app/bin/; install -Dm644 -t $L/bubblewrap COPYING*
cd /app/src/xdg-dbus-proxy-*; meson setup b --prefix=/app -Dman=disabled -Dtests=false; ninja -C b xdg-dbus-proxy
install -s b/xdg-dbus-proxy /app/bin/; install -Dm644 -t $L/xdg-dbus-proxy COPYING
# glibc 2.44 has new versions of two functions of FFmpeg's expressions; the old ones are in every glibc
printf '%s\n' '#ifndef __ASSEMBLER__' '#if defined(__x86_64__)' '#define V "GLIBC_2.2.5"' '#else' '#define V "GLIBC_2.17"' '#endif' '__asm__(".symver sinh,sinh@" V "\n.symver cosh,cosh@" V);' '#undef V' '#endif' > /app/src/oldglibc.h
# FFmpeg: the parsers and decoders with VA-API, and the VA-API encoders, that native/vaapi.c names; nothing else, static
cd /app/src/ffmpeg-*
D=h264,hevc,vp8,vp9,av1
./configure --prefix=/app/ff --disable-everything --disable-autodetect --disable-programs --disable-doc --disable-network --disable-avdevice --disable-avformat --disable-avfilter --disable-swscale \
  --disable-swresample --enable-vaapi --enable-static --disable-shared --enable-pic --enable-decoder=$D --enable-parser=$D --enable-hwaccel=h264_vaapi,hevc_vaapi,vp8_vaapi,vp9_vaapi,av1_vaapi \
  --enable-encoder=h264_vaapi,hevc_vaapi --enable-bsf=vp9_superframe_split,av1_frame_split --disable-x86asm --extra-cflags="-include /app/src/oldglibc.h"
make -j$(nproc) install; install -Dm644 -t $L/ffmpeg COPYING.LGPLv2.1 LICENSE.md
export PKG_CONFIG_PATH=/app/ff/lib/pkgconfig; N=/app/native
cc -O2 -Wall -s -pthread $(pkg-config --cflags libavcodec libavutil libva) -I$N -o /app/bin/ahl_vaapi_codec $N/vaapi.c $(pkg-config --static --libs libavcodec libavutil libva | sed 's/-latomic//g')   # (this compiler's own atomics; not every desktop has libatomic)
# pcsc-lite's client library, which not every desktop has (the NFC helper loads it): newer than the desktop's pcscd or older, both agree on the protocol
cd /app/src/pcsc-lite-*; meson setup b --prefix=/app --libdir=lib -Dlibsystemd=false -Dlibudev=false -Dusb=false -Dserial=false -Dpolkit=false
ninja -C b libpcsclite.so.1 libpcsclite_real.so.1; install -Dm755 -t /app/lib b/libpcsclite.so.1 b/libpcsclite_real.so.1; install -Dm644 -t $L/pcsc-lite COPYING
cd /app/src/zsync-*; CFLAGS="-O2 -std=gnu89 -w" ./configure --prefix=/app; for d in librcksum libzsync zlib; do make -C $d; done; make zsyncmake; install zsyncmake /app/bin/
# libraries that not every desktop has with this soname
G=$(cc -print-multiarch); cp -L /usr/lib/$G/libjpeg.so.62 /usr/lib/$G/libepoxy.so.0 /app/lib/
for p in jpeg libepoxy; do (cd /usr/share/licenses/freedesktop-sdk/$p && find . -type f -exec install -Dm644 {} $L/$p/{} \;); [ -d $L/$p ]; done
bash /app/updatetool.sh

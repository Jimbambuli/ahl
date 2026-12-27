# Our own C code outside the AOSP tree (Meson): the audio HAL's audio helpers ahl_audio_pipewire (PipeWire) and ahl_audio_pulse, the broker's desktop helper ahl_desktop (D-Bus), the Codec2 HAL's VA-API helper ahl_vaapi, the camera HAL's camera helper ahl_camera, the sensors HAL's sensors helper ahl_sensors, the Bluetooth helper ahl_bluetooth, the GNSS HAL's location helper ahl_location, the radio HAL's modem helper ahl_modem, the fingerprint HAL's fingerprint helper ahl_fprint, the NFC HAL's NFC helper ahl_nfc, the broker's MIDI helper ahl_midi, the splash screen ahl_splash and the test tools. ccache via Meson.
DEPS=""
MESON_ARGS=""
# PipeWire's and PulseAudio's headers where the machine has none: org.freedesktop.Sdk's (architecture independent)
PW_INC=${AHL_PW_INC:-$C/flatpak-sdk/runtime/org.freedesktop.Sdk/aarch64/26.08/active/files/include}
[ $ARCH = x86_64 ] && [ -f $PW_INC/pipewire-0.3/pipewire/version.h ] && MESON_ARGS="-Dpw_include=$PW_INC"
[ -z "$CROSS" ] || MESON_ARGS=$CROSS
keytext() {
  hashfiles appimage/sources.sh appimage/bubblewrap-allow-new-privs.diff native aosp/vendor/ahl/hal/audio/ahl_audio.h aosp/vendor/ahl/hal/codec2/ahl_vaapi.h aosp/vendor/ahl/hal/camera/ahl_camera.h aosp/vendor/ahl/hal/sensors/ahl_sensors.h aosp/vendor/ahl/hal/bluetooth/ahl_bluetooth.h aosp/vendor/ahl/hal/gnss/ahl_location.h aosp/vendor/ahl/hal/radio/ahl_modem.h aosp/vendor/ahl/hal/fingerprint/ahl_fprint.h aosp/vendor/ahl/hal/nfc/ahl_nfc.h; [ $ARCH = x86_64 ] || { hashfiles cross; echo "sysroot $SYSROOT_ID"; }
  echo "args $MESON_ARGS" | sed "s|$C|C|g"
  cc --version | head -1; clang --version | head -1; meson --version; ninja --version; wayland-scanner --version 2>&1
  pkg-config --modversion wayland-client wayland-protocols
  pkg-config --modversion libpipewire-0.3 2>/dev/null || echo "no libpipewire-0.3.pc"
  pkg-config --modversion libpulse 2>/dev/null || echo "no libpulse.pc"
  pkg-config --modversion libavcodec libavutil libva 2>/dev/null || echo "no FFmpeg or libva .pc"
  pkg-config --modversion gio-unix-2.0 libjpeg 2>/dev/null || echo "no GIO or libjpeg .pc"
  pkg-config --modversion pangocairo 2>/dev/null || echo "no pangocairo .pc"
  pkg-config --modversion gtk+-3.0 2>/dev/null || echo "no gtk+-3.0 .pc"
  if [ -f $PW_INC/pipewire-0.3/pipewire/version.h ]; then sha256sum < $PW_INC/pipewire-0.3/pipewire/version.h; fi
}
# bubblewrap with --allow-new-privs (broker/box.sh), of the AppImage's source (appimage/sources.sh): the tree's own programs for the desktop, bwrap/bwrap.
# The AppImage has one built in its SDK instead
bwrap() {
  local f=bubblewrap-0.13.1.tar.xz B=$BUILD/bwrap-$ARCH; . $R/appimage/sources.sh; mkdir -p $C/src
  sum() { echo "${AI_SHA[$f]}  $1" | sha256sum -c --status 2> /dev/null; }
  sum $C/src/$f || { curl -sSfL --retry 3 -o $C/src/$f.part.$$ "${AI_URL[$f]}" && sum $C/src/$f.part.$$ && mv $C/src/$f.part.$$ $C/src/$f; } || { echo "native: no $f with its checksum"; return 1; }
  [ ! -e $B ] || rm -rf --one-file-system $B; mkdir -p $B; tar -xf $C/src/$f -C $B --strip-components=1; patch -d $B -p1 < $R/appimage/bubblewrap-allow-new-privs.diff
  meson setup $B/b $B $CROSS -Dselinux=disabled -Dman=disabled -Dtests=false -Dbash_completion=disabled -Dzsh_completion=disabled > $LOG.setup-bwrap
  ninja -C $B/b bwrap; install -D $B/b/bwrap $OUT/bwrap/bwrap
}
build() {
  local B=$BUILD/native-$ARCH
  take_slots 1
  if [ -d $B ]; then meson setup --reconfigure $B $R/native $MESON_ARGS --prefix=/ --libdir=lib > $LOG.setup
  else meson setup $B $R/native $MESON_ARGS --prefix=/ --libdir=lib > $LOG.setup; fi
  ninja -C $B -t clean > /dev/null   # a new key: every object anew. Sources of git archive have the commit's time, ninja would keep an older state's objects
  nice -n 19 ionice -c3 meson compile -C $B -j 4
  DESTDIR=$OUT meson install -C $B --no-rebuild --quiet
  bwrap || return 1
  # the helpers' sources for the package, which builds them against other libraries than this machine's (appimage/hostlibs.sh)
  mkdir -p $OUT/src; cp $R/native/vaapi.c $R/native/vaapi_helper.c $R/aosp/vendor/ahl/hal/codec2/ahl_vaapi.h $OUT/src/
  cp $R/native/audio_pipewire.c $R/native/audio_pulse.c $R/native/audio_common.[ch] $R/aosp/vendor/ahl/hal/audio/ahl_audio.h $R/native/desktop.c $OUT/src/
  cp $R/native/camera.c $R/aosp/vendor/ahl/hal/camera/ahl_camera.h $OUT/src/
  cp $R/native/sensors.c $R/aosp/vendor/ahl/hal/sensors/ahl_sensors.h $OUT/src/
  cp $R/native/bluetooth.c $R/aosp/vendor/ahl/hal/bluetooth/ahl_bluetooth.h $OUT/src/
  cp $R/native/location.c $R/aosp/vendor/ahl/hal/gnss/ahl_location.h $OUT/src/
  cp $R/native/modem.c $R/aosp/vendor/ahl/hal/radio/ahl_modem.h $OUT/src/
  cp $R/native/fprint.c $R/aosp/vendor/ahl/hal/fingerprint/ahl_fprint.h $OUT/src/
  cp $R/native/nfc.c $R/aosp/vendor/ahl/hal/nfc/ahl_nfc.h $OUT/src/
  cp $R/native/splash.c $R/native/splash-logo.h $OUT/src/
  cp $R/native/seat.c $R/native/midi.c $OUT/src/
  release_slots
}

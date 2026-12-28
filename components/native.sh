# Our own C code outside the AOSP tree (Meson): the audio HAL's audio helpers ahl_audio_pipewire (PipeWire) and ahl_audio_pulse, the broker's desktop helper ahl_desktop (D-Bus), the Codec2 HAL's VA-API helper ahl_vaapi, the camera HAL's camera helper ahl_camera, the sensors HAL's sensors helper ahl_sensors, the Bluetooth helper ahl_bluetooth, the GNSS HAL's location helper ahl_location, the radio HAL's modem helper ahl_modem, the fingerprint HAL's fingerprint helper ahl_fprint, the NFC HAL's NFC helper ahl_nfc, the broker's MIDI helper ahl_midi, the broker's small programs (broker/jni), the splash screen ahl_splash and the test tools; beside them bwrap/bwrap. The recipe: linux.sh. ccache via Meson.
DEPS=""
MESON_ARGS=""
# PipeWire's and PulseAudio's headers where the machine has none: org.freedesktop.Sdk's (architecture independent)
PW_INC=${AHL_PW_INC:-$C/flatpak-sdk/runtime/org.freedesktop.Sdk/aarch64/26.08/active/files/include}
[ $ARCH = x86_64 ] && [ -f $PW_INC/pipewire-0.3/pipewire/version.h ] && MESON_ARGS="-Dpw_include=$PW_INC"
[ -z "$CROSS" ] || MESON_ARGS=$CROSS
keytext() {
  hashfiles components/linux.sh appimage/sources.sh appimage/bubblewrap-allow-new-privs.diff rust native broker/jni aosp/vendor/ahl/hal/audio/ahl_audio.h aosp/vendor/ahl/hal/codec2/ahl_vaapi.h aosp/vendor/ahl/hal/camera/ahl_camera.h aosp/vendor/ahl/hal/sensors/ahl_sensors.h aosp/vendor/ahl/hal/bluetooth/ahl_bluetooth.h aosp/vendor/ahl/hal/gnss/ahl_location.h aosp/vendor/ahl/hal/radio/ahl_modem.h aosp/vendor/ahl/hal/fingerprint/ahl_fprint.h aosp/vendor/ahl/hal/nfc/ahl_nfc.h; [ $ARCH = x86_64 ] || { hashfiles cross; echo "sysroot $SYSROOT_ID"; }
  echo "args $MESON_ARGS" | sed "s|$C|C|g"
  (. $R/components/linux.sh; $(linux_cargo) --version); cc --version | head -1; clang --version | head -1; meson --version; ninja --version; wayland-scanner --version 2>&1
  pkg-config --modversion wayland-client wayland-protocols
  pkg-config --modversion libpipewire-0.3 2>/dev/null || echo "no libpipewire-0.3.pc"
  pkg-config --modversion libpulse 2>/dev/null || echo "no libpulse.pc"
  pkg-config --modversion libavcodec libavutil libva 2>/dev/null || echo "no FFmpeg or libva .pc"
  pkg-config --modversion gio-unix-2.0 libjpeg 2>/dev/null || echo "no GIO or libjpeg .pc"
  pkg-config --modversion pangocairo 2>/dev/null || echo "no pangocairo .pc"
  pkg-config --modversion gtk+-3.0 2>/dev/null || echo "no gtk+-3.0 .pc"
  if [ -f $PW_INC/pipewire-0.3/pipewire/version.h ]; then sha256sum < $PW_INC/pipewire-0.3/pipewire/version.h; fi
}
build() {
  local B=$BUILD/native-$ARCH f bw=bubblewrap-0.13.1.tar.xz t=
  . $R/appimage/sources.sh; . $R/components/linux.sh; mkdir -p $C/src
  sum() { echo "${AI_SHA[$f]}  $1" | sha256sum -c --status 2> /dev/null; }
  for f in $bw $AI_CRATES; do
    sum $C/src/$f || { curl -sSfL --retry 3 -o $C/src/$f.part.$$ "${AI_URL[$f]}" && sum $C/src/$f.part.$$ && mv $C/src/$f.part.$$ $C/src/$f; } || { echo "native: no $f with its checksum"; return 1; }
  done
  take_slots 1
  [ ! -d $B ] || ninja -C $B -t clean > /dev/null   # a new key: every object anew. Sources of git archive have the commit's time, ninja would keep an older state's objects
  renice -n 19 -p $BASHPID > /dev/null; ionice -c3 -p $BASHPID   # (build runs this in a shell of its own)
  linux_native $B $OUT $MESON_ARGS -Dtools=true
  [ -z "$CROSS" ] || t=$ARCH-unknown-linux-gnu
  linux_rust $BUILD/rust-$ARCH $OUT $C/src $t || return 1
  linux_bwrap $BUILD/bwrap-$ARCH $OUT/bwrap $C/src/$bw $CROSS
  release_slots
}

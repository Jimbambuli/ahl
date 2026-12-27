# hostlibs.sh AHL: our glibc code that links libraries of the desktop's side, built against the Flatpak runtime (SDK) instead of the build machine's (other sonames), replacing it in AHL (/app/ahl):
#   - ahl_vaapi and ahl_vaapi_codec (FFmpeg, libva; decoders/encoders from the Platform extension org.freedesktop.Platform.codecs-extra) from own/flatpak-src (components/native.sh, native/meson.build)
#   - the broker's desktop helper ahl_desktop (GIO), the HAL helpers ahl_audio_pipewire (PipeWire), ahl_audio_pulse (libpulse), ahl_camera (PipeWire, GIO, libjpeg), ahl_sensors, ahl_bluetooth, ahl_location, ahl_modem, ahl_fprint (GIO), ahl_nfc (loads pcsc-lite's client library, the manifest's module pcsc-lite), ahl_splash (GTK 3), ahl_seat (wayland-client, wayland-protocols), the broker's ahl_midi (PipeWire), all from own/flatpak-src
set -e
A=$1
L='-Wl,--disable-new-dtags,-rpath,$ORIGIN/../lib'   # the libraries the AppImage brings along (appimage/build.sh); not there in the Flatpak
cc -O2 -Wall $(pkg-config --cflags gio-unix-2.0) -o $A/own/bin/ahl_desktop $A/own/flatpak-src/desktop.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall -pthread $(pkg-config --cflags libpipewire-0.3) -I$A/own/flatpak-src -o $A/own/bin/ahl_audio_pipewire $A/own/flatpak-src/audio_pipewire.c $A/own/flatpak-src/audio_common.c $(pkg-config --libs libpipewire-0.3)
cc -O2 -Wall -pthread $(pkg-config --cflags libpulse) -I$A/own/flatpak-src -o $A/own/bin/ahl_audio_pulse $A/own/flatpak-src/audio_pulse.c $A/own/flatpak-src/audio_common.c $(pkg-config --libs libpulse)
cc -O2 -Wall -o $A/own/bin/ahl_vaapi $A/own/flatpak-src/vaapi_helper.c
cc -O2 -Wall -pthread $(pkg-config --cflags libavcodec libavutil libva) -I$A/own/flatpak-src -o $A/own/bin/ahl_vaapi_codec $A/own/flatpak-src/vaapi.c $(pkg-config --libs libavcodec libavutil libva)
cc -O2 -Wall -pthread $(pkg-config --cflags libpipewire-0.3 gio-unix-2.0 libjpeg) -I$A/own/flatpak-src $L -o $A/own/bin/ahl_camera $A/own/flatpak-src/camera.c $(pkg-config --libs libpipewire-0.3 gio-unix-2.0 libjpeg)
cc -O2 -Wall $(pkg-config --cflags gio-unix-2.0) -I$A/own/flatpak-src -o $A/own/bin/ahl_sensors $A/own/flatpak-src/sensors.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall $(pkg-config --cflags gio-unix-2.0) -I$A/own/flatpak-src -o $A/own/bin/ahl_bluetooth $A/own/flatpak-src/bluetooth.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall $(pkg-config --cflags gio-unix-2.0) -I$A/own/flatpak-src -o $A/own/bin/ahl_location $A/own/flatpak-src/location.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall $(pkg-config --cflags gio-unix-2.0) -I$A/own/flatpak-src -o $A/own/bin/ahl_modem $A/own/flatpak-src/modem.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall $(pkg-config --cflags gio-unix-2.0) -I$A/own/flatpak-src -o $A/own/bin/ahl_fprint $A/own/flatpak-src/fprint.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall -pthread -I$A/own/flatpak-src $L -o $A/own/bin/ahl_nfc $A/own/flatpak-src/nfc.c
cc -O2 -Wall $(pkg-config --cflags gtk+-3.0) -I$A/own/flatpak-src -o $A/own/bin/ahl_splash $A/own/flatpak-src/splash.c $(pkg-config --libs gtk+-3.0) -lm
P=$(pkg-config --variable=pkgdatadir wayland-protocols)/unstable/xdg-output/xdg-output-unstable-v1.xml   # as native/meson.build makes them
wayland-scanner client-header $P $A/own/flatpak-src/xdg-output-unstable-v1-client-protocol.h
wayland-scanner private-code $P $A/own/flatpak-src/xdg-output-unstable-v1-protocol.c
cc -O2 -Wall $(pkg-config --cflags wayland-client) -I$A/own/flatpak-src -o $A/own/bin/ahl_seat $A/own/flatpak-src/seat.c $A/own/flatpak-src/xdg-output-unstable-v1-protocol.c $(pkg-config --libs wayland-client)
cc -O2 -Wall $(pkg-config --cflags libpipewire-0.3) -o $A/own/bin/ahl_midi $A/own/flatpak-src/midi.c $(pkg-config --libs libpipewire-0.3)

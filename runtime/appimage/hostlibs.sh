# hostlibs.sh DIR: (appimage/build.sh, in the SDK) our glibc code that links libraries of the desktop's side, DIR/src (components/native.sh) to DIR/bin: the broker's desktop
# helper ahl_desktop (GIO), ahl_splash (GTK 3), ahl_seat (wayland-client) and ahl_midi (PipeWire), and the HALs' helpers. ahl_vaapi_codec: sdk.sh
set -e
A=$1; mkdir -p $A/bin
L='-Wl,--disable-new-dtags,-rpath,$ORIGIN/../lib'   # the libraries the AppImage brings along (build.sh)
cc -O2 -Wall $(pkg-config --cflags gio-unix-2.0) -o $A/bin/ahl_desktop $A/src/desktop.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall -pthread $(pkg-config --cflags libpipewire-0.3) -I$A/src -o $A/bin/ahl_audio_pipewire $A/src/audio_pipewire.c $A/src/audio_common.c $(pkg-config --libs libpipewire-0.3)
cc -O2 -Wall -pthread $(pkg-config --cflags libpulse) -I$A/src -o $A/bin/ahl_audio_pulse $A/src/audio_pulse.c $A/src/audio_common.c $(pkg-config --libs libpulse)
cc -O2 -Wall -o $A/bin/ahl_vaapi $A/src/vaapi_helper.c
cc -O2 -Wall -pthread $(pkg-config --cflags libpipewire-0.3 libjpeg) -I$A/src $L -o $A/bin/ahl_camera $A/src/camera.c $(pkg-config --libs libpipewire-0.3 libjpeg)
cc -O2 -Wall $(pkg-config --cflags gio-unix-2.0) -I$A/src -o $A/bin/ahl_sensors $A/src/sensors.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall $(pkg-config --cflags gio-unix-2.0) -I$A/src -o $A/bin/ahl_bluetooth $A/src/bluetooth.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall $(pkg-config --cflags gio-unix-2.0) -I$A/src -o $A/bin/ahl_location $A/src/location.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall $(pkg-config --cflags gio-unix-2.0) -I$A/src -o $A/bin/ahl_modem $A/src/modem.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall $(pkg-config --cflags gio-unix-2.0) -I$A/src -o $A/bin/ahl_fprint $A/src/fprint.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall -pthread -I$A/src $L -o $A/bin/ahl_nfc $A/src/nfc.c
cc -O2 -Wall $(pkg-config --cflags gtk+-3.0) -I$A/src -o $A/bin/ahl_splash $A/src/splash.c $(pkg-config --libs gtk+-3.0) -lm
P=$(pkg-config --variable=pkgdatadir wayland-protocols)/unstable/xdg-output/xdg-output-unstable-v1.xml   # as native/meson.build makes them
wayland-scanner client-header $P $A/src/xdg-output-unstable-v1-client-protocol.h
wayland-scanner private-code $P $A/src/xdg-output-unstable-v1-protocol.c
cc -O2 -Wall $(pkg-config --cflags wayland-client) -I$A/src -o $A/bin/ahl_seat $A/src/seat.c $A/src/xdg-output-unstable-v1-protocol.c $(pkg-config --libs wayland-client)
cc -O2 -Wall $(pkg-config --cflags libpipewire-0.3) -o $A/bin/ahl_midi $A/src/midi.c $(pkg-config --libs libpipewire-0.3)

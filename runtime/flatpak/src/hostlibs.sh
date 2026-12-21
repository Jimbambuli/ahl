# hostlibs.sh AHL : our glibc code that links libraries of the desktop's side, built against the Flatpak runtime (SDK) instead
#   of the build machine's, whose libraries have other sonames (same sources as there), replacing the build machine's in AHL
#   (/app/ahl):
#   - the desktop bridge's D-Bus library (ahl.DesktopBridge, libahl_dbusbridge: GIO) from broker/flatpak-src
#     (components/broker.sh)
#   - the Codec2 HAL's VA-API helper (ahl_vaapi) and its codec process (ahl_vaapi_codec: FFmpeg, libva) from own/flatpak-src (components/native.sh, native/meson.build):
#     the Platform's FFmpeg, whose decoders and encoders of every codec come with the Platform's extension
#     org.freedesktop.Platform.codecs-extra (installed with the runtime, on its library path)
#   - the camera HAL's camera helper (ahl_camera: PipeWire, GIO, libjpeg, pangocairo) from own/flatpak-src
#   - the sensors HAL's sensors helper (ahl_sensors: GIO) from own/flatpak-src
#   - the Bluetooth stack's Bluetooth helper (ahl_bluetooth: GIO) from own/flatpak-src
#   - the GNSS HAL's location helper (ahl_location: GIO) from own/flatpak-src
#   - the radio HAL's modem helper (ahl_modem: GIO) from own/flatpak-src
#   - the fingerprint HAL's fingerprint helper (ahl_fprint: GIO) from own/flatpak-src
#   - ahl's splash screen (ahl_splash: GTK 3) from own/flatpak-src
#   - the seat helper (ahl_seat: wayland-client) from own/flatpak-src
set -e
A=$1
cc -O2 -shared -fPIC -Wall $(pkg-config --cflags gio-unix-2.0) -o $A/broker/libahl_dbusbridge.so $A/broker/flatpak-src/jni/dbus_bridge.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall -o $A/own/bin/ahl_vaapi $A/own/flatpak-src/vaapi_helper.c
cc -O2 -Wall -pthread $(pkg-config --cflags libavcodec libavutil libva) -I$A/own/flatpak-src -o $A/own/bin/ahl_vaapi_codec $A/own/flatpak-src/vaapi.c $(pkg-config --libs libavcodec libavutil libva)
cc -O2 -Wall -pthread $(pkg-config --cflags libpipewire-0.3 gio-unix-2.0 libjpeg pangocairo) -I$A/own/flatpak-src -o $A/own/bin/ahl_camera $A/own/flatpak-src/camera.c $(pkg-config --libs libpipewire-0.3 gio-unix-2.0 libjpeg pangocairo)
cc -O2 -Wall $(pkg-config --cflags gio-unix-2.0) -I$A/own/flatpak-src -o $A/own/bin/ahl_sensors $A/own/flatpak-src/sensors.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall $(pkg-config --cflags gio-unix-2.0) -I$A/own/flatpak-src -o $A/own/bin/ahl_bluetooth $A/own/flatpak-src/bluetooth.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall $(pkg-config --cflags gio-unix-2.0) -I$A/own/flatpak-src -o $A/own/bin/ahl_location $A/own/flatpak-src/location.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall $(pkg-config --cflags gio-unix-2.0) -I$A/own/flatpak-src -o $A/own/bin/ahl_modem $A/own/flatpak-src/modem.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall $(pkg-config --cflags gio-unix-2.0) -I$A/own/flatpak-src -o $A/own/bin/ahl_fprint $A/own/flatpak-src/fprint.c $(pkg-config --libs gio-unix-2.0)
cc -O2 -Wall $(pkg-config --cflags gtk+-3.0) -o $A/own/bin/ahl_splash $A/own/flatpak-src/splash.c $(pkg-config --libs gtk+-3.0)
cc -O2 -Wall $(pkg-config --cflags wayland-client) -o $A/own/bin/ahl_seat $A/own/flatpak-src/seat.c $(pkg-config --libs wayland-client)

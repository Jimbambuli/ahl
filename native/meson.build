project('ahl-native', 'c', default_options: ['buildtype=release', 'warning_level=1', 'c_std=gnu2x'])
# Own C code of the runtime outside the AOSP tree: the audio HAL's audio helpers, the broker's desktop helper, the Codec2 HAL's VA-API helper, the camera HAL's
# camera helper, the sensors HAL's sensors helper, the Bluetooth helper, the MIDI helper, the broker's small programs and the test tools (option tools).

cc = meson.get_compiler('c')
# libraries the AppImage brings along, for those a desktop may lack (option bundled)
bundled = get_option('bundled') ? '$ORIGIN/../lib' : ''
wl = dependency('wayland-client')
scanner = find_program('wayland-scanner', native: true)
wlp = dependency('wayland-protocols', native: true).get_variable('pkgdatadir')

proto = {}
foreach p : [['xdg-shell', wlp / 'stable/xdg-shell/xdg-shell.xml'],
             ['input-method-unstable-v1', wlp / 'unstable/input-method/input-method-unstable-v1.xml'],
             ['xdg-activation-v1', wlp / 'staging/xdg-activation/xdg-activation-v1.xml'],
             ['xdg-output-unstable-v1', wlp / 'unstable/xdg-output/xdg-output-unstable-v1.xml'],
             ['linux-dmabuf-v1', wlp / 'stable/linux-dmabuf/linux-dmabuf-v1.xml'],
             ['fake-input', files('fake-input.xml')]]
  proto += {p[0]: [
    custom_target(p[0] + '-h', input: p[1], output: p[0] + '-client-protocol.h', command: [scanner, 'client-header', '@INPUT@', '@OUTPUT@']),
    custom_target(p[0] + '-c', input: p[1], output: p[0] + '-protocol.c', command: [scanner, 'private-code', '@INPUT@', '@OUTPUT@'])]}
endforeach

# PipeWire's headers from pkg-config, else those of option pw_include (org.freedesktop.Sdk's) with the machine's libpipewire-0.3.so.0
pipewire = dependency('libpipewire-0.3', required: false)
if not pipewire.found() and get_option('pw_include') != '' and cc.has_header('pipewire/pipewire.h',
    args: ['-I' + get_option('pw_include') / 'pipewire-0.3', '-I' + get_option('pw_include') / 'spa-0.2'])
  pipewire = declare_dependency(compile_args: ['-I' + get_option('pw_include') / 'pipewire-0.3', '-I' + get_option('pw_include') / 'spa-0.2'],
    link_args: ['-l:libpipewire-0.3.so.0'])
endif

# the audio helper of the audio HAL (aosp/vendor/ahl/hal/audio, protocol ahl_audio.h): its streams on the desktop's PipeWire; not
# built without it
if pipewire.found()
  executable('ahl_audio_pipewire', 'audio_pipewire.c', 'audio_common.c', include_directories: include_directories('../aosp/vendor/ahl/hal/audio'),
             dependencies: [pipewire, dependency('threads')], install: true)
endif

# the same where the desktop has PulseAudio and no PipeWire; headers as PipeWire's
pulse = dependency('libpulse', required: false)
if not pulse.found() and get_option('pw_include') != '' and cc.has_header('pulse/pulseaudio.h', args: ['-I' + get_option('pw_include')])
  pulse = declare_dependency(compile_args: ['-idirafter', get_option('pw_include')], link_args: ['-l:libpulse.so.0'])
endif
if pulse.found()
  executable('ahl_audio_pulse', 'audio_pulse.c', 'audio_common.c', include_directories: include_directories('../aosp/vendor/ahl/hal/audio'),
             dependencies: pulse, install: true)
endif

# test tools: input driver (org_kde_kwin_fake_input) and test input method (KWin --inputmethod)
gio = dependency('gio-unix-2.0', required: false)
if get_option('tools')
  executable('fakein', 'fakein.c', proto['fake-input'], dependencies: wl, install: true)
  executable('testim', 'testim.c', proto['input-method-unstable-v1'], dependencies: wl, install: true)
  executable('testdnd', 'testdnd.c', proto['xdg-shell'], dependencies: gio.found() ? [wl, gio] : wl,   # --ft: the FileTransfer portal
             c_args: gio.found() ? ['-DWITH_GIO'] : [], install: true)   # W10: a drag source (and target) of the test
  # W4: a launcher of the desktop that hands out an activation token (xdg-activation-v1), as a menu or dock does
  executable('testlaunch', 'testlaunch.c', proto['xdg-shell'], proto['xdg-activation-v1'], dependencies: wl, install: true)
endif

# the seat helper: whether the desktop's seat has touch (the world's feature android.hardware.touchscreen, device-world.sh), the first
# output's scale (the display's density, ahl.DesktopDensity) and the layouts of buffers the desktop takes (ahl.DesktopBuffers)
executable('ahl_seat', 'seat.c', proto['xdg-output-unstable-v1'], proto['linux-dmabuf-v1'], dependencies: wl, install: true)

# what broker/check.sh asks of the kernel, the Vulkan loader (loaded by the helper itself) and the compositor
executable('ahl_check', 'check.c', dependencies: [wl, dependency('vulkan').partial_dependency(compile_args: true, includes: true), cc.find_library('dl', required: false)], install: true)

# the desktop helper of the broker (ahl.DesktopBridge): the desktop's D-Bus (GIO); not built without it
if gio.found()
  executable('ahl_desktop', 'desktop.c', dependencies: gio, install: true)
endif

# the VA-API helper of the Codec2 HAL (aosp/vendor/ahl/hal/codec2, protocol ahl_vaapi.h): FFmpeg's decoders on VA-API of the
# machine; not built without them. The helper itself (ahl_vaapi) links none of them: it stays for as long as the HAL, its
# codec process (ahl_vaapi_codec) only while a codec is in use
ffstatic = get_option('ffmpeg_static')
vaapi_deps = [dependency('libavcodec', required: false, static: ffstatic), dependency('libavutil', required: false, static: ffstatic), dependency('libva', required: false),
              dependency('threads')]
if vaapi_deps[0].found() and vaapi_deps[1].found() and vaapi_deps[2].found()
  executable('ahl_vaapi', 'vaapi_helper.c', include_directories: include_directories('../aosp/vendor/ahl/hal/codec2'), install: true)
  executable('ahl_vaapi_codec', 'vaapi.c', include_directories: include_directories('../aosp/vendor/ahl/hal/codec2'),
             dependencies: vaapi_deps, install: true)
endif

# the MIDI helper of the broker (ahl.DesktopMidi): the desktop's MIDI devices from PipeWire; testmidi: such a device of the tests
if pipewire.found()
  executable('ahl_midi', 'midi.c', dependencies: pipewire, install: true)
  if get_option('tools')
    executable('testmidi', 'testmidi.c', dependencies: pipewire, install: true)
  endif
endif

# the camera helper of the camera HAL (aosp/vendor/ahl/hal/camera, protocol ahl_camera.h): the desktop's cameras from PipeWire,
# raw frames as JPEG (libjpeg-turbo); not built without them
camera_deps = [pipewire, dependency('libjpeg', required: false), dependency('threads')]
if pipewire.found() and camera_deps[1].found()
  executable('ahl_camera', 'camera.c', include_directories: include_directories('../aosp/vendor/ahl/hal/camera'),
             dependencies: camera_deps, install_rpath: bundled, install: true)
endif

# the sensors helper of the sensors HAL (aosp/vendor/ahl/hal/sensors, protocol ahl_sensors.h): the desktop's sensors from
# iio-sensor-proxy on the system bus (GIO); not built without it
if gio.found()
  executable('ahl_sensors', 'sensors.c', include_directories: include_directories('../aosp/vendor/ahl/hal/sensors'),
             dependencies: gio, install: true)
endif

# the location helper of the GNSS HAL (aosp/vendor/ahl/hal/gnss, protocol ahl_location.h): the desktop's location from
# GeoClue through the location portal on the session bus (GIO); not built without it
if gio.found()
  executable('ahl_location', 'location.c', include_directories: include_directories('../aosp/vendor/ahl/hal/gnss'),
             dependencies: gio, install: true)
endif

# the modem helper of the radio HAL (aosp/vendor/ahl/hal/radio, protocol ahl_modem.h): the desktop's modem from ModemManager
# on the system bus (GIO); not built without it
if gio.found()
  executable('ahl_modem', 'modem.c', include_directories: include_directories('../aosp/vendor/ahl/hal/radio'),
             dependencies: gio, install: true)
endif

# the fingerprint helper of the fingerprint HAL (aosp/vendor/ahl/hal/fingerprint, protocol ahl_fprint.h): the desktop's reader
# from fprintd on the system bus (GIO); not built without it
if gio.found()
  executable('ahl_fprint', 'fprint.c', include_directories: include_directories('../aosp/vendor/ahl/hal/fingerprint'),
             dependencies: gio, install: true)
endif

# the NFC helper of the NFC HAL (aosp/vendor/ahl/hal/nfc, protocol ahl_nfc.h): the desktop's contactless reader from pcscd; it loads
# pcsc-lite's client library itself where there is one
executable('ahl_nfc', 'nfc.c', include_directories: include_directories('../aosp/vendor/ahl/hal/nfc'),
           dependencies: [dependency('threads'), cc.find_library('dl', required: false)], install_rpath: bundled, install: true)

# the Bluetooth helper of the Bluetooth stack (aosp/vendor/ahl/bluetooth, protocol aosp/vendor/ahl/hal/bluetooth/
# ahl_bluetooth.h): the desktop's BlueZ on the system bus (GIO); not built without it
if gio.found()
  executable('ahl_bluetooth', 'bluetooth.c', include_directories: include_directories('../aosp/vendor/ahl/hal/bluetooth'),
             dependencies: gio, install: true)
endif

# the splash screen while the world starts (broker/ahl): GTK 3; not built without it
gtk3 = dependency('gtk+-3.0', required: false)
if gtk3.found()
  executable('ahl_splash', 'splash.c', dependencies: [gtk3, meson.get_compiler('c').find_library('m')], install: true)
endif

# the broker's small programs (broker/jni): a command of the running broker (ask), a socket whose messages are dropped (discard), the sandboxes' symbolic links (links), read-only views for descriptors handed
# to apps (reader), the shared storage's FUSE mounts in front of MediaProvider's session (storage) and one of them for the sandbox it then starts (storagemount)
foreach p : ['ask', 'discard', 'links', 'reader', 'storage', 'storagemount']
  executable(p, '../broker/jni' / p + '.c', dependencies: dependency('threads'), install: true)
endforeach

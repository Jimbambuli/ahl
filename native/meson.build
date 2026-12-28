project('ahl-native', 'c', default_options: ['buildtype=release', 'warning_level=1', 'c_std=gnu2x'])
# Own C code of the runtime outside the AOSP tree: the camera HAL's camera helper. All else is in rust/.

cc = meson.get_compiler('c')
# libraries the AppImage brings along, for those a desktop may lack (option bundled)
bundled = get_option('bundled') ? '$ORIGIN/../lib' : ''

# PipeWire's headers from pkg-config, else those of option pw_include (org.freedesktop.Sdk's) with the machine's libpipewire-0.3.so.0
pipewire = dependency('libpipewire-0.3', required: false)
if not pipewire.found() and get_option('pw_include') != '' and cc.has_header('pipewire/pipewire.h',
    args: ['-I' + get_option('pw_include') / 'pipewire-0.3', '-I' + get_option('pw_include') / 'spa-0.2'])
  pipewire = declare_dependency(compile_args: ['-I' + get_option('pw_include') / 'pipewire-0.3', '-I' + get_option('pw_include') / 'spa-0.2'],
    link_args: ['-l:libpipewire-0.3.so.0'])
endif

# the camera helper of the camera HAL (aosp/vendor/ahl/hal/camera, protocol ahl_camera.h): the desktop's cameras from PipeWire,
# raw frames as JPEG (libjpeg-turbo); not built without them
camera_deps = [pipewire, dependency('libjpeg', required: false), dependency('threads')]
if pipewire.found() and camera_deps[1].found()
  executable('ahl_camera', 'camera.c', include_directories: include_directories('../aosp/vendor/ahl/hal/camera'),
             dependencies: camera_deps, install_rpath: bundled, install: true)
endif

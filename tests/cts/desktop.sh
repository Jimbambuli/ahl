# desktop.sh (sourced in pkg.sh's session by device.sh): the desktop a CTS world runs on: cameras, microphone, sound, a mouse, the consent to screen captures. DEV: its processes, for the caller to end.
# Camera and microphone: a private PipeWire with a test picture and tone; CTS_CAMERA=libcamera: libcamera's virtual pipeline instead
# (as tests/smoke/world.sh world_pipewire libcamera): the first at the CDD's 2 MP camera sizes, the second, external, at 640x480 and 320x240.
PWC=$XDG_CONFIG_HOME/wireplumber/wireplumber.conf.d; mkdir -p $PWC; LC=disabled; BW=
if [ "$CTS_CAMERA" = libcamera ]; then
  LC="required, monitor.camera.seat-monitoring = disabled, support.logind = disabled"; mkdir -p $O/lcvirt
  ffmpeg -v error -y -f lavfi -i smptebars=size=1920x1080 -frames:v 1 $O/lcvirt/bars.jpg
  vcam() {   # NAME LOCATION SIZE...: a camera of libcamera's virtual.yaml
    printf '"%s":\n  supported_formats:\n' $1; local l=$2; shift 2
    for z in "$@"; do printf '  - width: %s\n    height: %s\n    frame_rates:\n    - 30\n' ${z%x*} ${z#*x}; done
    printf '  frames:\n    path: "%s"\n  location: "%s"\n  model: "AHL test camera"\n' $O/lcvirt/bars.jpg $l
  }
  { printf '%%YAML 1.1\n---\n'; vcam AHLVirtual0 CameraLocationBack 1920x1080 1280x720 640x480 320x240
    vcam AHLVirtual1 CameraLocationExternal 640x480 320x240; } > $O/lcvirt/virtual.yaml
  BW="bwrap --dev-bind / / --dev /dev --bind /dev/shm /dev/shm --dev-bind-try /dev/dma_heap /dev/dma_heap --ro-bind $O/lcvirt /usr/share/libcamera/pipeline/virtual --die-with-parent --"
fi
echo "wireplumber.profiles = { main = { monitor.alsa = disabled, monitor.alsa-midi = disabled, monitor.bluez = disabled,
  monitor.bluez-midi = disabled, monitor.v4l2 = disabled, monitor.libcamera = $LC } }" > $PWC/90-ahl.conf
export PIPEWIRE_RUNTIME_DIR=$XDG_RUNTIME_DIR DBUS_SYSTEM_BUS_ADDRESS=$AHL_SYSTEM_BUS; unset PIPEWIRE_REMOTE PULSE_SERVER   # never the machine's system bus (Avahi)
pipewire > $O/pipewire.log 2>&1 & DEV=$!
for i in $(seq 100); do [ -S $XDG_RUNTIME_DIR/pipewire-0 ] && break; sleep 0.1; done
LIBCAMERA_PIPELINES_MATCH_LIST=virtual $BW wireplumber > $O/wireplumber.log 2>&1 & DEV="$DEV $!"; pipewire-pulse > $O/pipewire-pulse.log 2>&1 & DEV="$DEV $!"
for i in $(seq 100); do [ -S $XDG_RUNTIME_DIR/pulse/native ] && pactl info > /dev/null 2>&1 && break; sleep 0.1; done
# the test tone into a sink; its monitor is the microphone (a sink's monitor is no AudioManager device)
pactl load-module module-null-sink sink_name=ahl-testmic > /dev/null; pactl set-default-sink ahl-testmic
pactl load-module module-remap-source master=ahl-testmic.monitor source_name=ahl-mic > /dev/null; pactl set-default-source ahl-mic
# The first is the device's back and front camera, the second an external one (hal/camera). With pipewiresink's pool the live source makes all missed frames at once after a pause; own buffers and a leaky queue never wait, frames nobody takes are dropped.
if [ "$CTS_CAMERA" = libcamera ]; then   # both there; the first is the desktop's default camera (the device's back and front)
  for i in $(seq 100); do [ $(pw-cli ls Node 2>/dev/null | grep -c libcamera_input) = 2 ] && break; sleep 0.1; done
  wpctl set-default $(pw-dump 2>/dev/null | python3 -I -c "import json, sys; print(next(o['id'] for o in json.load(sys.stdin) if o.get('info', {}).get('props', {}).get('node.name') == 'libcamera_input.AHLVirtual0'))") > $O/wpctl.log 2>&1
fi
for c in $([ "$CTS_CAMERA" = libcamera ] || echo 1 2); do
gst-launch-1.0 -q videotestsrc is-live=true pattern=smpte ! video/x-raw,format=YUY2,width=640,height=480,framerate=30/1 ! \
  queue leaky=downstream max-size-buffers=1 max-size-bytes=0 max-size-time=0 ! pipewiresink mode=provide use-bufferpool=false client-name=ahl-testcam$c \
  stream-properties=props,media.class=Video/Source,media.role=Camera,node.name=ahl-testcam$c,node.description=AHL-Testcamera$c >> $O/gst.log 2>&1 & DEV="$DEV $!"
done
gst-launch-1.0 -q audiotestsrc is-live=true wave=sine freq=660 volume=0.5 ! audio/x-raw,format=S16LE,rate=48000,channels=1 ! pulsesink device=ahl-testmic > $O/gst-mic.log 2>&1 & DEV="$DEV $!"
for i in $(seq 50); do pw-cli ls Node 2>/dev/null | grep -q ahl-testcam2 && break; sleep 0.1; done
export AHL_PIPEWIRE=$XDG_RUNTIME_DIR/pipewire-0 PULSE_SERVER=unix:$XDG_RUNTIME_DIR/pulse/native
# A mouse as a desktop has one (headless KWin has a pointer only while a fake-input client is connected), resting in the corner: a window appearing under it gets a hover, and a hovering mouse makes the dispatcher refuse an app's injected pointer events.
FAKEIN=$(readlink -f $T/own)/bin/fakein
$FAKEIN abs $(( ${AHL_W:-1280} - 1 )) $(( ${AHL_H:-800} - 1 )) hold > $O/fakein.log 2>&1 & DEV="$DEV $!"
# The desktop's consent to a screen capture (ahl.DesktopScreenCast), without which every MediaProjection is refused
python3 -I $CTSD/portal.py > $O/portal.log 2>&1 & DEV="$DEV $!"

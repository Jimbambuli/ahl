#!/bin/bash
# Smoke test "camhelper": the camera helper alone, in its sandbox, with a program in the place of the HAL (camhelper.py). Test cameras on a private PipeWire (pwprivate.sh), never a real
# one: one per format the helper reads, all of a width whose rows have gaps at their ends. No world.
# usage: camhelper.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; ok=0; : > $O/summary.txt; rm -f $O/again $O/*.jpg $O/hal.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
[ -n "$XDG_RUNTIME_DIR" ] && [ "$XDG_RUNTIME_DIR" != /run/user/$(id -u) ] || { echo "camhelper: no runtime directory of the test's own"; exit 3; }
unset PIPEWIRE_REMOTE PULSE_SERVER WAYLAND_DISPLAY DISPLAY; export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/session_bus
export PIPEWIRE_RUNTIME_DIR=$XDG_RUNTIME_DIR; . $B/pwprivate.sh
trap 'kill $PW_PIDS $CAMS $H 2> /dev/null' EXIT
cam() {   # cam NAME CAPS...: a test camera, until PipeWire ends
  gst-launch-1.0 -q videotestsrc is-live=true pattern=smpte ! "${@:2}" ! pipewiresink mode=provide max-lateness=100000000 \
    stream-properties=props,media.class=Video/Source,media.role=Camera,node.name=ahl-$1,node.description=AHL-$1 client-name=ahl-$1 >> $O/gst-$1.log 2>&1 &
  CAMS="$CAMS $!"
}
FORMATS="YUY2 UYVY I420 NV12 RGB BGR RGBx BGRx RGBA BGRA"; SIZE=width=642,height=480,framerate=15/1
pw_private $O
for f in $FORMATS; do cam $f video/x-raw,format=$f,$SIZE; done; cam JPEG video/x-raw,$SIZE ! jpegenc ! image/jpeg
for i in $(seq 100); do [ $(pw-cli ls Node 2> /dev/null | grep -c 'node.name = "ahl-') = 11 ] && break; sleep 0.1; done
export AHL_N=$T/own AHL_TREE=$T AHL_HOME=$O/home AHL_SYS=$O/home/broker AHL_RUN=$O/run AHL_PIPEWIRE=$XDG_RUNTIME_DIR/pipewire-0; mkdir -p $AHL_SYS $AHL_RUN/device
printf '\x06\0\0\0\0\0\xff\x7f' > $AHL_RUN/device/app-seccomp.bpf   # (a filter that allows every system call: a world's is in part camera)
HELPER=($AHL_N/bin/ahl sandbox helper camera)
timeout 30 "${HELPER[@]}" > $O/asked.txt 2> $O/asked.log; echo "rc $?" >> $O/asked.txt
AHL_PIPEWIRE= timeout 30 "${HELPER[@]}" > $O/asked-none.txt 2> $O/asked-none.log; echo "rc $?" >> $O/asked-none.txt
timeout 120 python3 -I $B/camhelper.py $O "${HELPER[@]}" serve > $O/hal.txt 2> $O/helper.log & H=$!
for i in $(seq 600); do [ -e $O/again ] && break; kill -0 $H 2> /dev/null || break; sleep 0.1; done
kill $PW_PIDS $CAMS 2> /dev/null; wait $PW_PIDS $CAMS 2> /dev/null; CAMS=
pw_private $O; cam back video/x-raw,format=YUY2,$SIZE
wait $H; echo "rc $?" >> $O/hal.txt; H=
v() { sed -n "s/^$1: //p" $O/hal.txt; }
chk "asked: a camera and its size, without PipeWire none ($(tr '\n' ' ' < $O/asked.txt)/ $(tr '\n' ' ' < $O/asked-none.txt))" "[ '$(tr '\n' ' ' < $O/asked-none.txt)' = 'rc 0 ' ] && grep -qx camera $O/asked.txt && grep -qx 'rc 0' $O/asked.txt"
chk "every test camera is a device, the first one two ($(v devices))" "[ '$(v devices)' = 12 ]"
for f in $FORMATS JPEG; do   # the bars of smpte at a quarter of the height, white to blue
  ffmpeg -v error -y -i $O/$f.jpg -f rawvideo -pix_fmt rgb24 $O/frame.rgb 2> /dev/null
  s=$(python3 -I -c "
import sys
d = open(sys.argv[1], 'rb').read(); w, h = 642, 480
bit = lambda x, y: ''.join('1' if v > 128 else '0' for v in d[(y * w + x) * 3:][:3])
print(*(bit(w * (2 * i + 1) // 14, h // 4) for i in range(7))) if len(d) == w * h * 3 else print('no frame')" $O/frame.rgb)
  chk "$f: its frames have the test picture ($s; $(v $f))" "[ '$s' = '111 110 011 010 101 100 001' ]"
  rm -f $O/frame.rgb
done
chk "a file shorter than the HAL says, and a size the camera has not, are refused ($(v refused))" "[ '$(v refused)' = '-22 -22' ]"
chk "a second device of a camera that streams is busy ($(v busy))" "[ '$(v busy)' = -16 ]"
chk "a start that is stopped at once: both are answered ($(v stopped))" "[ '$(v stopped)' = '-19 0' ] || [ '$(v stopped)' = '0 0' ]"
chk "a stream that fails while its camera stays: the device goes and comes, so that nobody waits for its next frame, and streams again ($(v failed))" "[ '$(v failed)' = 'gone, come, streams' ]"
chk "a message of another size, a buffer and a device that are not there: it goes on ($(v wrong))" "[ '$(v wrong)' = 'goes on' ]"
chk "its sandbox: no file of the user's, no socket of PipeWire's, no network, no camera ($(v sees))" "[ '$(v sees)' = 'home no, runtime no, net lo, video no, NoNewPrivs 1, Seccomp 2, CapBnd 0' ]"
chk "PipeWire starts anew with another socket: its cameras go, the one that comes then streams ($(v again))" "[ '$(v again)' = 'gone 12, come 2, streams' ]"
chk "the helper ends with the HAL ($(v end))" "[ '$(v end)' = 'ended 0' ]"
cat $O/summary.txt; exit $ok

#!/bin/bash
# Smoke test "helpers": the HALs' helpers alone, a script in the HAL's place (`HELPER 9 PROGRAM`). ahl_vaapi: a codec process that is killed is followed by another one, the HAL learns of it; a picture that does not fit its buffer, a new size within an encoder's stream and a stream larger than the HAL offers are refused.
# usage: helpers.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker; ok=0; : > $O/summary.txt
chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/session_bus
unset PULSE_SERVER WAYLAND_DISPLAY DISPLAY PIPEWIRE_REMOTE
for s in 1280x720 8192x4352; do ffmpeg -hide_banner -loglevel error -y -f lavfi -i "color=gray:s=$s:r=1:d=1" -frames:v 1 -c:v libx265 -preset ultrafast -x265-params log-level=error -pix_fmt yuv420p -f hevc $O/$s.hevc; done
# the codec process in its sandbox, as box.sh starts it (without the system calls' filter, which a world makes: media2)
export AHL_N=$T/own AHL_RUN=$O/run; . $B/layout.sh; . $B/render-server.sh; mkdir -p $AHL_RUN/device; codec_sandbox; C=("${CODEC_SANDBOX[@]:4}"); for i in ${!C[@]}; do [ "${C[i]}" != --seccomp ] || unset "C[i]" "C[i+1]"; done
timeout 90 $T/own/bin/ahl_vaapi 9 "${C[@]}" 9 -- /usr/bin/python3 -I $B/vaapihelper.py $O/1280x720.hevc $O/8192x4352.hevc > $O/vaapi.txt 2> $O/vaapi.log
v() { sed -n "s/^$1: //p" $O/vaapi.txt; }
M=$(v mask); has() { [ $(( ${M:-0} >> $1 & 1 )) = 1 ]; }
chk "the codec helper answers (mask ${M:-none})" "[ -n '$M' ]"
if [ "${M:-0}" != 0 ]; then
  chk "a codec process killed between two requests: the next one is answered ($(v killed))" "[ '$(v killed)' = answered ]"
  chk "it sees the GPU, no file of the user's, no network ($(v sees))" "[ '$(v sees)' = 'home no, data no, net lo, gpu yes' ]"
  chk "... killed with a request on its way: the HAL learns of it, the next one is answered ($(v taken))" "[ '$(v taken)' = answered ]"
else echo "note the machine's VA-API driver has no codecs: the codec helper's other checks not run" >> $O/summary.txt; fi
if has 1; then
  chk "a 1280x720 stream decodes ($(v small))" "[ '$(v small)' = '1280x720 done 0' ]"
  chk "a stream of 8192x4352 is not decoded: larger than the HAL offers ($(v large))" "[ -n '$(v large)' ] && ! grep -q '^large: .*8192x' $O/vaapi.txt"
fi
if has 8; then
  chk "a 640x480 picture is encoded ($(v encode))" "[ '$(v encode)' = 0 ]"
  chk "a picture of another size in the same stream is refused ($(v resize))" "[ '$(v resize)' = -22 ]"
  chk "a 1280x720 picture in a buffer of 640x480 is refused before the driver has it ($(v short))" "[ '$(v short)' = -22 ] && grep -q 'has no plane 0 of 1280x720' $O/vaapi.log"
fi
cat $O/summary.txt; exit $ok

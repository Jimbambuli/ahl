#!/bin/bash
# Smoke test "magnet": the desktop's magnetometer in the device world (AHL 8.3 §8: sensors), where SensorFW runs it, on the
# driver world.sh in a desktop session of the test's own. SensorFW is a fake one (sensorfwfake.py) on a bus of the test's own
# as the world's system bus and its data socket in OUTDIR (SENSORFW_SOCKET_PATH, as waydroid-sensors names it); never the
# machine's system bus or /run/sensord.sock. No iio-sensor-proxy: the sensors of sens.sh are not there.
#  - SensorService (unchanged) has the magnetic field sensors of AOSP's sensors multi-HAL (unchanged) with AHL's sub-HAL, which
#    gets them from the sensors helper (aosp/vendor/ahl/hal/sensors, native/sensors.c) on SensorFW's magnetometer;
#  - world 1, SensorFW with a magnetometer at the start: the app senstest (public SDK) lists the magnetic field sensor and the
#    uncalibrated one (continuous, SensorFW's intervals and range), the feature compass; listening at SENSOR_DELAY_NORMAL a
#    session of SensorFW runs at 200 ms; the events have the field in µT (SensorFW's nT / 1000), the bias of the uncalibrated
#    one (raw - calibrated), the calibration level as the accuracy, and the time the field was measured (SensorFW's
#    timestamp, CLOCK_MONOTONIC, as elapsedRealtimeNanos: older than the frame); a change of the field; the app unregisters:
#    the session stops and is released; SensorFW goes: silent; it comes back: a new session, events again; a session SensorFW
#    refuses fails the app's registerListener;
#  - world 2, no SensorFW at the start: no magnetic field sensor, no feature compass; SensorFW comes: its magnetometer is
#    a dynamic sensor (both kinds) with events; it goes: they are disconnected.
# usage: mag.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.senstest; HL=vendor.sensors-hal-multihal.log
rm -rf $O/steps.txt $O/fake*.log $O/[ab]-*.txt $O/a-log
fake() {   # LOG ARGS...: the fake SensorFW (sensorfwfake.py ARGS) on the bus OUTDIR/sysbus, its data socket OUTDIR/sensord.sock; its commands through c
  rm -f $O/ctl $O/sysbus; mkfifo $O/ctl; FL=$O/$1; shift
  python3 -I $B/sensorfwfake.py $O/sysbus $O/sensord.sock "$@" < $O/ctl > $FL 2>&1 & FP=$!
  exec 7> $O/ctl
  for i in $(seq 100); do grep -q '^bus ' $FL && break; sleep 0.1; done
}
c() { local n=$(grep -c '^done ' $FL); echo "$*" >&7; for i in $(seq 50); do [ $(grep -c '^done ' $FL) -gt $n ] && break; sleep 0.1; done; }   # a command, done
calls() { grep -c "^call $1" $FL; }
mark() { N0=$(applog $P | wc -l); }
since() { applog $P | tail -n +$((N0 + 1)) | grep -a 'SENS '; }
step() {   # NAME REGEX [S]: a line of the app since mark comes within S seconds (default 10); the result in OUTDIR/steps.txt
  for i in $(seq $(( ${3:-10} * 10 ))); do since | grep -qE "$2" && { echo "$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done
  echo "$1 missing" >> $O/steps.txt; return 1
}
none() { sleep ${3:-2}; if since | grep -qE "$2"; then echo "$1 came" >> $O/steps.txt; else echo "$1 ok" >> $O/steps.txt; fi; }   # NAME REGEX [S]: no such line
app() { sh activity start-activity -n $P/.Main "$@" >> $O/drive.txt 2>&1; }   # the running app's commands (a new intent)
stepped() { grep -qx "$1 ok" $O/steps.txt; }
age() {   # REGEX: "AGE TIMESTAMP" (ms, ns) of the app's events since mark that match, one per line
  since | grep -E "$1" | sed -n 's/.* age \(-\?[0-9]*\) ts \([0-9]*\)$/\1 \2/p'; }
# FILE: each event's (age() lines) timestamp is that of a frame of the fake SensorFW (us of CLOCK_MONOTONIC as CLOCK_BOOTTIME ns)
fromframes() { python3 -I -c "
import sys, time
off = time.clock_gettime_ns(time.CLOCK_BOOTTIME) - time.clock_gettime_ns(time.CLOCK_MONOTONIC)
fr = [int(l.split()[2]) * 1000 + off for l in open(sys.argv[2]) if l.startswith('frame ') and len(l.split()) == 3]
ts = [int(l.split()[1]) for l in open(sys.argv[1]) if l.strip()]
sys.exit(not ts or any(min(abs(t - f) for f in fr) > 1000000 for t in ts))" $1 $FL 2>/dev/null; }
WENV="--setenv DBUS_SYSTEM_BUS_ADDRESS unix:path=$O/sysbus --setenv SENSORFW_SOCKET_PATH $O/sensord.sock"

# ---- world 1: SensorFW with a magnetometer at the start
fake fake1.log own
world_start $WENV
install_apks $B/senstest.apk
mark; start list $P/.Main --es mode list; step list 'SENS done' 30; since > $O/a-list.txt
sh activity force-stop $P >> $O/drive.txt 2>&1
mark; start listen $P/.Main --es mode mag; step register 'SENS register 2 true'; step register-uncal 'SENS register 14 true'
step first 'SENS mag 2 20.0 -5.0 -40.0 acc 3 age ' 15; step first-uncal 'SENS mag 14 21.0 -4.0 -41.0 1.0 1.0 -1.0 acc .* age ' 15
for i in $(seq 150); do [ $(age 'SENS mag 2 ' | wc -l) -ge 5 ] && break; sleep 0.1; done; age 'SENS mag 2 ' > $O/a-ages.txt; since > $O/a-listen.txt
S1=$(sed -n 's/^socket \([0-9]*\)$/\1/p' $FL | head -1)   # the app's session (the helper asked for others before: SensorFW's info)
mark; c set 1000 2000 3000 2000 3000 2000 1; step change 'SENS mag 2 1.0 2.0 3.0 acc 1 age '; step change-uncal 'SENS mag 14 2.0 3.0 2.0 1.0 1.0 -1.0 acc .* age '
# the app unregisters: the session stops and is released
mark; app --es do stop; step unregistered 'SENS unregistered'
for i in $(seq 50); do [ $(calls 'releaseSensor magnetometersensor') -ge 1 ] && break; sleep 0.1; done
mark; c set 7000 7000 7000 7000 7000 7000 3; none stopped-silent 'SENS mag [0-9]+ 7.0 7.0 7.0 '
# SensorFW goes and comes back
app --es do stop; sh activity force-stop $P >> $O/drive.txt 2>&1
mark; start listen2 $P/.Main --es mode mag; step again 'SENS mag 2 7.0 7.0 7.0 acc 3 ' 15
# events of frames before the drop may still be on their way; none made up after it
r0=$(calls 'requestSensor magnetometersensor'); mark; c drop; sleep 2; age 'SENS mag ' > $O/a-dropped.txt
if fromframes $O/a-dropped.txt || [ ! -s $O/a-dropped.txt ]; then echo "dropped-silent ok" >> $O/steps.txt; else echo "dropped-silent came" >> $O/steps.txt; fi
c set 8000 8000 8000 8000 8000 8000 2; c own; step back 'SENS mag 2 8.0 8.0 8.0 acc 2 ' 15
echo "requests before $r0 after $(calls 'requestSensor magnetometersensor')" > $O/a-requests.txt
# a session SensorFW refuses
app --es do stop; sh activity force-stop $P >> $O/drive.txt 2>&1
c refuse; mark; start refused $P/.Main --es mode mag; step refused 'SENS register 2 false' 15
c allow
dumpsys sensorservice > $O/a-dumpsys.txt 2>&1
world_stop
cp $WL/$HL $O/a-hal.log 2>/dev/null; cp $O/logcat.txt $O/a-logcat.txt; cp $O/broker.log $O/a-broker.log; mv $O/log $O/a-log
kill $FP 2>/dev/null; exec 7>&-; wait $FP 2>/dev/null

# ---- world 2: no SensorFW at the start; it comes and goes
fake fake2.log
world_start $WENV
install_apks $B/senstest.apk
mark; start list2 $P/.Main --es mode list; step list2 'SENS done' 30; since > $O/b-list.txt
sh activity force-stop $P >> $O/drive.txt 2>&1
mark; start listen3 $P/.Main --es mode mag; step listen3 'SENS done' 30
c own; step dynamic 'SENS dynamic connected 2 android.sensor.magnetic_field .* mode 0 wakeup false dynamic true listed true register true' 15
step dynamic-uncal 'SENS dynamic connected 14 android.sensor.magnetic_field_uncalibrated .* dynamic true listed true register true' 15
step dynamic-event 'SENS mag 2 20.0 -5.0 -40.0 acc 3 ' 15
mark; c drop; step dynamic-gone 'SENS dynamic disconnected 2 listed false' 15; step dynamic-gone-uncal 'SENS dynamic disconnected 14 listed false' 15
since > $O/b-listen.txt
world_stop
cp $WL/$HL $O/b-hal.log 2>/dev/null; cp $O/logcat.txt $O/b-logcat.txt
kill $FP 2>/dev/null; exec 7>&-; wait $FP 2>/dev/null

A=$O/a-list.txt; B2=$O/b-list.txt
chk "SensorService's magnetic field sensors are those of AOSP's sensors multi-HAL, started through the sensors helper on SensorFW" "grep -q 'hals: started vendor.sensors-hal-multihal ' $O/a-broker.log && grep -aq 'ahl_sensors: magnetic_field there' $O/a-hal.log"
chk "the app lists the magnetic field sensor: continuous, SensorFW's fastest and slowest interval (10 ms, 1 s), range (4912 µT) and resolution (1 µT; SensorService rounds the values to it)" "grep -qE 'SENS default magnetic 2 android.sensor.magnetic_field \".*\" vendor \"SensorFW\" range 4912.0 resolution 1.0 power 0.001 delay 10000..1000000 mode 0 wakeup false dynamic false' $A"
chk "... the uncalibrated one alike, the feature compass" "grep -qE 'SENS default magnetic_uncalibrated 14 android.sensor.magnetic_field_uncalibrated .* vendor \"SensorFW\" range 4912.0 .* delay 10000..1000000 mode 0 ' $A && grep -q 'SENS feature compass true' $A"
chk "... no other sensor made up from it (no accelerometer, light, orientation)" "grep -q 'SENS default accelerometer null' $A && grep -q 'SENS default light null' $A && grep -q 'SENS default orientation null' $A"
chk "listening at SENSOR_DELAY_NORMAL: a session of SensorFW's magnetometer, its data socket, started at 200 ms" "stepped register && stepped register-uncal && [ -n \"$S1\" ] && grep -q '^call start $S1\$' $O/fake1.log && grep -q '^call setInterval $S1 200\$' $O/fake1.log"
chk "the events: the field in µT, the calibration level as the accuracy; the uncalibrated: raw and bias" "stepped first && stepped first-uncal && stepped change && stepped change-uncal"
chk "... with the time the field was measured (SensorFW's timestamp, 300 ms before its frame), not the time it came" "fromframes $O/a-ages.txt && awk '\$1 < 300 { bad = 1 } END { exit bad }' $O/a-ages.txt"
chk "the app unregisters: the session stops and is released, no more events" "stepped unregistered && grep -q '^call stop $S1\$' $O/fake1.log && grep -q '^call releaseSensor magnetometersensor $S1 ' $O/fake1.log && stepped stopped-silent"
chk "SensorFW goes: silent; it comes back: a new session, events again" "stepped again && stepped dropped-silent && stepped back && awk '{ exit !(\$5 > \$3) }' $O/a-requests.txt"
chk "a session SensorFW refuses: the app's registerListener is false" "stepped refused"
chk "no SensorFW at the start: no magnetic field sensor, no feature compass" "grep -q 'SENS default magnetic null' $B2 && grep -q 'SENS default magnetic_uncalibrated null' $B2 && grep -q 'SENS feature compass false' $B2"
chk "SensorFW comes: its magnetometer is a dynamic sensor (both kinds) with events" "stepped dynamic && stepped dynamic-uncal && stepped dynamic-event"
chk "SensorFW goes: they are disconnected" "stepped dynamic-gone && stepped dynamic-gone-uncal"
world_end

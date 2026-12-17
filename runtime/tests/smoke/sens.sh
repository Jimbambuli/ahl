#!/bin/bash
# Smoke test "sensors": the desktop's sensors in the device world (AHL 8.3 §8), on the driver world.sh in a desktop session of
# the test's own. The desktop's sensors are those of a fake iio-sensor-proxy (sensorfake.py) on a bus of the test's own as
# the world's system bus; never the machine's system bus.
#  - SensorService (unchanged) has the sensors of AOSP's sensors multi-HAL (unchanged) with AHL's sub-HAL, which gets them
#    from the sensors helper (aosp/vendor/ahl/hal/sensors, native/sensors.c);
#  - world 1, the service with a light, a proximity and an orientation sensor at the start: the app senstest (public SDK)
#    lists them with the features, gets the reading of now and every change as a SensorEvent, a flush; the display's
#    rotation with the orientation; a sensor that goes and comes back, the service that goes and comes back; no events
#    while the app's uid is idle (SensorService's rule), again after; the claims are released when the app unregisters;
#    a claim the desktop refuses (polkit) fails the app's registerListener, the reason is in the HAL's log, and the sensor
#    registers when the desktop allows it again;
#  - world 2, no service at the start: no sensor and no feature; the service comes: its sensors are dynamic sensors
#    (DynamicSensorCallback), with events; it goes: they are disconnected.
# usage: sens.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.senstest; HL=vendor.sensors-hal-multihal.log
rm -rf $O/steps.txt $O/fake*.log $O/[ab]-*.txt $O/a-log
fake() {   # LOG ARGS...: the fake service (sensorfake.py ARGS) on the bus OUTDIR/sysbus; its commands through c
  rm -f $O/ctl $O/sysbus; mkfifo $O/ctl; FL=$O/$1; shift
  python3 -I $B/sensorfake.py $O/sysbus "$@" < $O/ctl > $FL 2>&1 & FP=$!
  exec 7> $O/ctl
  for i in $(seq 100); do grep -q '^bus ' $FL && break; sleep 0.1; done
}
c() { local n=$(grep -c '^done ' $FL); echo "$*" >&7; for i in $(seq 50); do [ $(grep -c '^done ' $FL) -gt $n ] && break; sleep 0.1; done; }   # a command, done
calls() { grep -c "^call $1\$" $FL; }
mark() { N0=$(applog $P | wc -l); }
since() { applog $P | tail -n +$((N0 + 1)) | grep -a 'SENS '; }
step() {   # NAME REGEX [S]: a line of the app since mark comes within S seconds (default 10); the result in OUTDIR/steps.txt
  for i in $(seq $(( ${3:-10} * 10 ))); do since | grep -qE "$2" && { echo "$1 ok" >> $O/steps.txt; return 0; }; sleep 0.1; done
  echo "$1 missing" >> $O/steps.txt; return 1
}
none() { sleep ${3:-2}; if since | grep -qE "$2"; then echo "$1 came" >> $O/steps.txt; else echo "$1 ok" >> $O/steps.txt; fi; }   # NAME REGEX [S]: no such line
app() { sh activity start-activity -n $P/.Main "$@" >> $O/drive.txt 2>&1; }   # the running app's commands (a new intent)
rotation() { dumpsys window displays 2> /dev/null | grep -m1 -oE 'mRotation=ROTATION_[0-9]+'; }   # the display's
stepped() { grep -qx "$1 ok" $O/steps.txt; }

# ---- world 1: the sensors there at the start
fake fake1.log own HasAmbientLight=true LightLevel=120.0 HasProximity=true HasAccelerometer=true 'AccelerometerOrientation="normal"'
world_start --setenv DBUS_SYSTEM_BUS_ADDRESS unix:path=$O/sysbus
install_apks $B/senstest.apk
mark; start list $P/.Main --es mode list; step list 'SENS done' 30; since > $O/a-list.txt
sh activity force-stop $P >> $O/drive.txt 2>&1
mark; start listen $P/.Main; step first-light 'SENS event 5 120.0 age ok' 30; step first-proximity 'SENS event 8 5.0 age ok'; step first-orientation 'SENS event 27 0.0 age ok'
since > $O/a-listen.txt
mark; c set LightLevel 300.5; step light 'SENS event 5 300.5 age ok'
c set ProximityNear true; step near 'SENS event 8 0.0 age ok'
# the display's rotation with the device on its side, Android's auto-rotate setting on (off by default)
echo "auto-rotate $(sh settings get system accelerometer_rotation) $(rotation)" > $O/a-rotation.txt
sh settings put system accelerometer_rotation 1 >> $O/drive.txt 2>&1
c set AccelerometerOrientation '"left-up"'; step left-up 'SENS event 27 3.0 age ok'
sleep 2; echo "auto-rotate $(sh settings get system accelerometer_rotation) left-up $(rotation)" >> $O/a-rotation.txt; dumpsys window displays > $O/a-displays.txt 2>&1
sh settings put system accelerometer_rotation 0 >> $O/drive.txt 2>&1
c set AccelerometerOrientation '"normal"'; step normal 'SENS event 27 0.0 age ok'
mark; app --es do flush; step flush-light 'SENS flush complete 5$'; step flush-proximity 'SENS flush complete 8$'; step flush-orientation 'SENS flush complete 27$'
# a sensor of the list goes and comes back
mark; c set HasProximity false; c set ProximityNear false; none gone-silent 'SENS event 8 '
c set HasProximity true; step back-proximity 'SENS event 8 5.0 age ok'
# the service goes and comes back
mark; c drop; c set LightLevel 50.0; none dropped-silent 'SENS event 5 '
c own; step back-light 'SENS event 5 50.0 age ok'
# the app's uid idle: SensorService sends it no events
# (its activity finished, its process cached and its listener still registered; `am make-uid-idle` instead of the minute
# ActivityManager waits)
mark; app --es do finish; step finish 'SENS finish'; sleep 2
sh activity make-uid-idle $P > $O/idle.txt 2>&1
for i in $(seq 50); do dumpsys sensorservice > $O/a-dumpsys-idle.txt 2>&1; grep -q 'has sensor access: false' $O/a-dumpsys-idle.txt && break; sleep 0.1; done
mark; c set LightLevel 77.0; none idle-silent 'SENS event 5 77.0'
start front $P/.Main; step front 'SENS done'
c set LightLevel 88.0; step active-light 'SENS event 5 88.0 age ok'
r0=$(calls ReleaseLight); mark; app --es do stop; step unregistered 'SENS unregistered'
for i in $(seq 50); do [ $(calls ReleaseLight) -gt $r0 ] && [ $(calls ReleaseProximity) -ge 1 ] && [ $(calls ReleaseAccelerometer) -ge 1 ] && break; sleep 0.1; done
dumpsys sensorservice > $O/a-dumpsys.txt 2>&1
# a claim the desktop refuses (polkit: no active session)
c refuse Light; mark; app --es do register; step refused-light 'SENS register 5 false'; step refused-other 'SENS register 8 true'
app --es do stop; step refused-stop 'SENS unregistered'
c allow Light; mark; app --es do register; step allowed-light 'SENS register 5 true'; step allowed-reading 'SENS event 5 88.0 age ok'
world_stop
cp $WL/$HL $O/a-hal.log 2>/dev/null; cp $O/logcat.txt $O/a-logcat.txt; cp $O/broker.log $O/a-broker.log; mv $O/log $O/a-log
kill $FP 2>/dev/null; exec 7>&-; wait $FP 2>/dev/null

# ---- world 2: no service at the start; it comes and goes
fake fake2.log HasAmbientLight=true LightLevel=42.0
world_start --setenv DBUS_SYSTEM_BUS_ADDRESS unix:path=$O/sysbus
install_apks $B/senstest.apk
mark; start list2 $P/.Main --es mode list; step list2 'SENS done' 30; since > $O/b-list.txt
sh activity force-stop $P >> $O/drive.txt 2>&1
mark; start listen2 $P/.Main; step listen2 'SENS done' 30
c own; step dynamic-light 'SENS dynamic connected 5 android.sensor.light .* dynamic true listed true register true' 15; step dynamic-light-first 'SENS event 5 42.0 age ok'
c set LightLevel 43.5; step dynamic-light-change 'SENS event 5 43.5 age ok'
c set HasProximity true; step dynamic-proximity 'SENS dynamic connected 8 android.sensor.proximity .* wakeup true dynamic true' 15; step dynamic-proximity-first 'SENS event 8 5.0 age ok'
mark; c drop; step dynamic-gone-light 'SENS dynamic disconnected 5 listed false' 15; step dynamic-gone-proximity 'SENS dynamic disconnected 8 listed false' 15
c set LightLevel 44.0; c own; step dynamic-again 'SENS dynamic connected 5 ' 15; step dynamic-again-first 'SENS event 5 44.0 age ok'
since > $O/b-listen.txt
dumpsys sensorservice > $O/b-dumpsys.txt 2>&1
world_stop
cp $WL/$HL $O/b-hal.log 2>/dev/null
kill $FP 2>/dev/null; exec 7>&-; wait $FP 2>/dev/null

A=$O/a-list.txt; B2=$O/b-list.txt
chk "SensorService's sensors are those of AOSP's sensors multi-HAL, started through the sensors helper" "grep -q 'hals: started vendor.sensors-hal-multihal ' $O/a-broker.log && grep -aq 'ahl_sensors: light there' $O/a-hal.log"
chk "the app lists the light sensor (on change, lux), the features follow" "grep -qE 'SENS default light 5 android.sensor.light \"Desktop ambient light sensor\" .* mode 1 wakeup false dynamic false' $A && grep -q 'SENS feature light true proximity true accelerometer false' $A"
chk "... the proximity sensor (on change, wake-up, as an app's default one)" "grep -qE 'SENS default proximity 8 android.sensor.proximity .* range 5.0 .* mode 1 wakeup true dynamic false' $A"
chk "... the device orientation sensor, and no accelerometer made up from it" "grep -qE 'SENS default orientation 27 android.sensor.device_orientation .* mode 1 ' $A && grep -q 'SENS default accelerometer null' $A"
chk "the listener gets the readings of now when it registers (light in lux, far, the device as built)" "stepped first-light && stepped first-proximity && stepped first-orientation"
chk "... and every change as a SensorEvent with the time of now: light, near, the left side up, as built again" "stepped light && stepped near && stepped left-up && stepped normal"
chk "the display does not rotate with the device, also with auto-rotate on: AOSP's rule for a PC device (DisplayRotation is fixed to the user's rotation, its orientation listener off)" "grep -q '^auto-rotate 1 left-up mRotation=ROTATION_0\$' $O/a-rotation.txt && grep -A12 '^  DisplayRotation' $O/a-displays.txt | grep -q 'mEnabled=false'"
chk "the sensors are claimed from the service while the app listens" "[ $(grep -c '^call ClaimLight$' $O/fake1.log) -ge 1 ] && [ $(grep -c '^call ClaimProximity$' $O/fake1.log) -ge 1 ] && [ $(grep -c '^call ClaimAccelerometer$' $O/fake1.log) -ge 1 ]"
chk "a flush completes for each sensor" "stepped flush-light && stepped flush-proximity && stepped flush-orientation"
chk "a sensor of the list that goes is silent, and reports again when it is back (claimed anew)" "stepped gone-silent && stepped back-proximity && [ $(grep -c '^call ClaimProximity$' $O/fake1.log) -ge 2 ]"
chk "the service goes and comes back: the light reports again" "stepped dropped-silent && stepped back-light"
chk "an app whose uid is idle gets no events (SensorService's rule), again when it is in front" "stepped finish && grep -q 'senstest.* has sensor access: false' $O/a-dumpsys-idle.txt && stepped idle-silent && stepped front && stepped active-light"
chk "the claims are released when the app unregisters" "stepped unregistered && [ $(grep -c '^call ReleaseLight$' $O/fake1.log) -ge 1 ] && [ $(grep -c '^call ReleaseProximity$' $O/fake1.log) -ge 1 ] && [ $(grep -c '^call ReleaseAccelerometer$' $O/fake1.log) -ge 1 ]"
chk "a claim the desktop refuses: the app's registerListener is false (the sensor is not activated), the reason in the HAL's log; the other sensor registers" "stepped refused-light && stepped refused-other && grep -aq 'ClaimLight: .*Not authorized: the sensor is not activated' $O/a-hal.log"
chk "... the desktop allows it again: the sensor registers, with the reading of now" "stepped allowed-light && stepped allowed-reading"
chk "no service at the start: no sensor but the dynamic sensors' meta sensor, no feature" "grep -q 'SENS sensors 1$' $B2 && grep -q 'SENS sensor 32 android.sensor.dynamic_sensor_meta' $B2 && grep -q 'SENS default light null' $B2 && grep -q 'SENS feature light false proximity false accelerometer false' $B2 && grep -q 'SENS dynamic discovery true dynamic sensors 0' $B2"
chk "the service comes: its light sensor is a dynamic sensor with the reading of now and its changes" "stepped dynamic-light && stepped dynamic-light-first && stepped dynamic-light-change"
chk "... a second sensor of it comes: the proximity sensor" "stepped dynamic-proximity && stepped dynamic-proximity-first"
chk "the service goes: the dynamic sensors are disconnected; it comes again: connected anew" "stepped dynamic-gone-light && stepped dynamic-gone-proximity && stepped dynamic-again && stepped dynamic-again-first"
world_end

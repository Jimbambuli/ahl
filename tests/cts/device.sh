# device.sh (for pkg.sh, from tradefed.sh): this session is an adb device for Tradefed: a world with AOSP's adbd (tests/cts/adbd) at O/adbd.sock,
# started again whenever it ends (adb reboot, a crash) until O/stop is there. AHL_ADB_KEY: the public key of the test's own adb server.
. $CTSD/desktop.sh   # cameras, microphone, sound, a mouse, the consent to screen captures
export AHL_TEST_ADBD=1
. $T/broker/layout.sh; ahl_layout $AHL_HOME
mkdir -p $AHL_SHELL/misc/adb; cp $AHL_ADB_KEY $AHL_SHELL/misc/adb/adb_keys
ln -sfn $AHL_SHELL/adbd.sock $O/adbd.sock
short=0
while [ ! -e $O/stop ] && [ $short -lt 3 ]; do t0=$SECONDS
  $CLI boot || break
  echo "device: world $(date +%T) after $((SECONDS - t0)) s" >> $O/device.log
  # until the world ends (its lock is free) or the run does
  while [ ! -e $O/stop ] && ! flock -n $AHL_HOME/broker.lock true; do sleep 0.5; done
  cp $AHL_HOME.outside/log/broker.log $O/broker-$(date +%H%M%S).log 2> /dev/null
  # no loop of crashes; a reboot is none
  { [ $((SECONDS - t0)) -ge 20 ] || grep -q 'sys.powerctl: the broker ends' $AHL_HOME.outside/log/broker.log; } && short=0 || short=$((short + 1))
done
[ $short -lt 3 ] || echo "device: ended three times within 20 s, given up" >> $O/device.log
$CLI stop > /dev/null 2>&1
kill $DEV

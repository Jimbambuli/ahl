# device.sh (for pkg.sh): this session is an adb device for Tradefed: a world with AOSP's adbd (tests/cts/adbd) at O/adbd.sock, started
# again whenever it ends (adb reboot, a crash) until O/stop is there. AHL_ADB_KEY: the public key of the test's own adb server.
# What the desktop has (cameras, microphone, sound, a mouse): the first part of ctstest.sh.
. <(sed '/^CTS=/,$d' $CTSD/ctstest.sh)
export AHL_TEST_ADBD=1 AHL_TREE=$T AHL_B=$T/broker
. $AHL_B/layout.sh; ahl_layout $AHL_HOME
mkdir -p $AHL_SHELL/misc/adb; cp $AHL_ADB_KEY $AHL_SHELL/misc/adb/adb_keys
ln -sfn $AHL_SHELL/adbd.sock $O/adbd.sock
short=0
while [ ! -e $O/stop ] && [ $short -lt 3 ]; do t0=$SECONDS
  $CLI boot || break
  bash $AHL_B/box.sh adbd >> $O/adbd.log 2>&1 & AD=$!
  echo "device: world $(date +%T) after $((SECONDS - t0)) s" >> $O/device.log
  # until the world ends (its lock is free) or the run does
  while [ ! -e $O/stop ] && ! flock -n $AHL_HOME/broker.lock true; do sleep 0.5; kill -0 $AD 2> /dev/null || { echo "device: adbd ended" >> $O/device.log; [ -e $O/stop ] || { bash $AHL_B/box.sh adbd >> $O/adbd.log 2>&1 & AD=$!; sleep 2; }; }; done
  kill $AD 2> /dev/null; wait $AD
  cp $AHL_HOME/log/broker.log $O/broker-$(date +%H%M%S).log 2> /dev/null
  [ $((SECONDS - t0)) -ge 20 ] && short=0 || short=$((short + 1))   # no loop of crashes
done
[ $short -lt 3 ] || echo "device: ended three times within 20 s, given up" >> $O/device.log
$CLI stop > /dev/null 2>&1
kill $DEV

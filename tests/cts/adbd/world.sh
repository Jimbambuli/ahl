# Sourced by broker/device-world.sh in a CTS test world, before the broker starts. Part of the tree's test part (device/test), which the package leaves out.
# test networks (session.sh net): /dev/tun is the device's name for the node ahl passes on; the broker's preload testtap.c, in a directory its linker namespace has to name
if [ -n "$AHL_TEST_TAPS" ]; then ln -s net/tun /dev/tun; TT=:$DV/test/lib64/libahl_t_testtap.so
  sed -i "0,/^namespace\.default\.permitted\.paths += /s##namespace.default.permitted.paths += $DV/test/lib64\n&#" $WP/linkerconfig/ld.config.txt; fi
# adbd, started by this world as init does (ahl sandbox adbd waits for the broker), and again when it ends; TC: run-as in the broker (tests/cts/broker)
if [ -n "$AHL_TEST_ADBD" ]; then TC=:$B/test/adbd.dex
  # the volume's own directories, bound for the shell as vold does: there before MediaProvider makes them, adbd starts with the world
  mkdir -p $AHL_STORE/0/Android/data $AHL_STORE/0/Android/obb $AHL_SHELL/local/tmp
  rm -f $AHL_RUN/sock/runas.sock   # the last start's: the shell of a restarted world would keep that one
  ( for i in $(seq 20); do r=0; until [ -S $AHL_RUN/sock/runas.sock ]; do sleep 0.2; done; rm -f $AHL_SHELL/adbd.sock $AHL_SHELL/jdwp.sock; AHL_WAIT=1 $N/bin/ahl sandbox adbd || r=$?; echo "adbd ended: $r"; sleep 1; done ) >> $AHL_LOG/adbd.log 2>&1 < /dev/null & fi

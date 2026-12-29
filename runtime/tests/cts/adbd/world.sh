#!/bin/bash
# What a CTS test world has beyond the world, run by ahl world before the broker starts (with DEVICE and PUBLIC, the device build and what every sandbox reads); ends when it is
# prepared. Part of the tree's test part (device/test), which the package leaves out.
set -e
# test networks (session.sh net): /dev/tun is the device's name for the node ahl passes on; the broker's preload testtap.c is in a directory its linker namespace has to name
if [ -n "$AHL_TEST_TAPS" ]; then ln -s net/tun /dev/tun
  sed -i "0,/^namespace\.default\.permitted\.paths += /s##namespace.default.permitted.paths += $DEVICE/test/lib64\n&#" $PUBLIC/linkerconfig/ld.config.txt; fi
# adbd, started by this world as init does (ahl sandbox adbd waits for the broker), and again when it ends
if [ -n "$AHL_TEST_ADBD" ]; then
  # the volume's own directories, bound for the shell as vold does: there before MediaProvider makes them, adbd starts with the world
  mkdir -p $AHL_STORE/0/Android/data $AHL_STORE/0/Android/obb $AHL_SHELL/local/tmp
  rm -f $AHL_RUN/sock/runas.sock   # the last start's: the shell of a restarted world would keep that one
  ( for i in $(seq 20); do r=0; until [ -S $AHL_RUN/sock/runas.sock ]; do sleep 0.2; done; rm -f $AHL_SHELL/adbd.sock $AHL_SHELL/jdwp.sock; AHL_WAIT=1 $AHL_N/bin/ahl sandbox adbd || r=$?; echo "adbd ended: $r"; sleep 1; done ) >> $AHL_LOG/adbd.log 2>&1 < /dev/null & fi

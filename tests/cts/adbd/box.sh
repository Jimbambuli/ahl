# Sourced by broker/box.sh (role adbd): what a CTS test world's adbd has beyond the shell client's sandbox. Part of the tree's test
# part (device/test), which the Flatpak leaves out: without this file there is no adbd.
# AOSP's adbd, unchanged, in the shell's own sandbox (uid 2000, no capability, no network). It listens at the shell's /data/adbd.sock
# alone (build.prop here), its key check is AOSP's (/data/misc/adb/adb_keys). Beyond the shell: logd's reader socket, as a device's
# shell has it (group log), and the debuggable apps' JDWP (jdwp_relay).
TD=$DV/test/adbd
rm -f $SH/adbd.sock $SH/jdwp.sock
cl=(/system/bin/sh /test/adbd/init.sh)
xb=(--ro-bind $DV/test /test --bind $DW/socket/logdr /dev/socket/logdr --setenv PATH $DP:/test/bin)

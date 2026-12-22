# Sourced by broker/box.sh (role adbd): what a CTS test world's adbd has beyond the shell client's sandbox. Part of the tree's test
# part (device/test), which the Flatpak leaves out: without this file there is no adbd.
# AOSP's adbd, unchanged, in the shell's own sandbox (uid 2000, no capability, no network). It listens at the shell's /data/adbd.sock
# alone (build.prop here), its key check is AOSP's (/data/misc/adb/adb_keys). Beyond the shell: logd's reader socket, as a device's
# shell has it (group log), and the debuggable apps' JDWP (jdwp_relay).
# adbd itself writes the shared storage (adb push /sdcard/...), so it has the shell's preload too, whose libbinder_ndk its linker namespace lacks.
LC=com.android.adbd/ld.config.txt; sed 's/^namespace.default.link.system.shared_libs = /&libbinder_ndk.so:/' $WP/linkerconfig/$LC > $R/adbd-ld.config.txt
# the volume's own directories, bound for the shell as vold does: there before MediaProvider makes them, adbd starts with the world
mkdir -p $AHL_STORE/0/Android/data $AHL_STORE/0/Android/obb
rm -f $SH/adbd.sock $SH/jdwp.sock
cl=(/system/bin/sh /test/adbd/init.sh)
xb=(--ro-bind $DV/test /test --ro-bind $DV/test/lib64 /system_ext/lib64 --ro-bind $R/adbd-ld.config.txt /linkerconfig/$LC
  --bind $DW/socket/logdr /dev/socket/logdr --setenv PATH $DP:/test/bin)

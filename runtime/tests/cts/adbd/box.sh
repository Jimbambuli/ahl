# Sourced by broker/box.sh (role adbd): what a CTS test world's adbd has beyond the shell client's sandbox. Part of the tree's test
# part (device/test), which the Flatpak leaves out: without this file there is no adbd.
# AOSP's adbd, unchanged, in the shell's own sandbox (uid 2000, no capability, no network). It listens at the shell's /data/adbd.sock
# alone (build.prop here), its key check is AOSP's (/data/misc/adb/adb_keys). Beyond the shell: logd's reader and command sockets, as a device's
# shell has them (group log), the resolver's (native DNS tests), the debuggable apps' JDWP (jdwp_relay), /dev/uinput (the world's own, broker/jni/uinput_device.c; CTS's uinput command), run-as (run_as.c), and the world's processes: it is started in the
# world (world.sh) and stays in its pid namespace, with the pids ActivityManager knows. As on a device it cannot touch those: /proc is
# read only, and adbd_rights' Landlock domain refuses signals, ptrace and all of /proc that asks for it.
# /product and /system_ext/etc, which a device's shell can list.
# Thread priorities: shell_prio.c in the place of libahl_d_prio, where every linker namespace finds it.
# adbd itself writes the shared storage (adb push /sdcard/...), so it has the shell's preload too, whose libbinder_ndk its linker namespace lacks.
LC=com.android.adbd/ld.config.txt; sed 's/^namespace.default.link.system.shared_libs = /&libbinder_ndk.so:/' $WP/linkerconfig/$LC > $R/adbd-ld.config.txt
# the volume's own directories, bound for the shell as vold does: there before MediaProvider makes them, adbd starts with the world
mkdir -p $AHL_STORE/0/Android/data $AHL_STORE/0/Android/obb
rm -f $SH/adbd.sock $SH/jdwp.sock
cl=(/system/bin/sh /test/adbd/init.sh)
un=(--unshare-ipc --unshare-uts --hostname localhost --unshare-net --unshare-cgroup-try) pr=(--ro-bind /proc /proc)
xb=(--ro-bind $DV/test /test --ro-bind $DV/test/lib64 /system_ext/lib64 --ro-bind $DV/system/system_ext/etc /system_ext/etc --symlink /system/product /product --ro-bind $R/adbd-ld.config.txt /linkerconfig/$LC
  --bind $DW/socket/logdr /dev/socket/logdr --bind $DW/socket/logd /dev/socket/logd --bind $DW/socket/dnsproxyd /dev/socket/dnsproxyd --bind $DW/socket/uinput /dev/socket/uinput --bind $AHL_RUN/sock/runas.sock /dev/socket/ahl_runas --setenv PATH $DP:/test/bin
  --ro-bind $DV/test/lib64/libahl_t_prio.so /system/lib64/libahl_d_prio.so --setenv LD_PRELOAD /system/lib64/libahl_d_prio.so:/system/lib64/libahl_d_storage.so)

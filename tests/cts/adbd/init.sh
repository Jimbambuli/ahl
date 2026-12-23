# init's part for adbd in its sandbox (box.sh): the JDWP relay beside it, its control socket, its own preload (adbd_rights)
umask 000
/test/bin/ahl_t_jdwp /data/jdwp.sock &
# (its APEX's linker namespace takes a library of /system_ext/lib64: box.sh puts the test part's there)
exec /system/bin/ahl_init_sockets adbd:seqpacket:0660 -- /system/bin/env AHL_T_PRELOAD=/system/lib64/libahl_d_uinput.so:$LD_PRELOAD LD_PRELOAD=/system_ext/lib64/libahl_t_adbd.so:$LD_PRELOAD \
  /apex/com.android.adbd/bin/adbd --root_seclabel=u:r:su:s0

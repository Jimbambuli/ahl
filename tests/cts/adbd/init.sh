# init's part for adbd in its sandbox (box.sh): the JDWP relay beside it, its control socket, its own preload (adbd_rights)
umask 000
/test/bin/ahl_t_jdwp /data/jdwp.sock &
export AHL_T_PRELOAD=$LD_PRELOAD LD_PRELOAD=/test/lib64/libahl_t_adbd.so:$LD_PRELOAD
exec /system/bin/ahl_init_sockets adbd:seqpacket:0660 -- /apex/com.android.adbd/bin/adbd --root_seclabel=u:r:su:s0

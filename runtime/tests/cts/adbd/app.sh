# Sourced by broker/box.sh (role appzygote) in a CTS test world: the shell's /data/local/tmp to read, as AOSP's policy gives it to every
# app domain but isolated ones (shell_data_file; seal.h keeps it from those), and for a debuggable app run-as' part in its sandbox (run_as.c).
mkdir -p $AHL_SHELL/local/tmp
dbg=(--ro-bind $AHL_SHELL/local/tmp /data/local/tmp)
[ -z "$AHL_APP_JDWP" ] || dbg+=(--ro-bind $DV/test/bin/run-as /test/run-as)

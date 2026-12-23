# Sourced by broker/box.sh (role appzygote) for a debuggable app of a CTS test world: run-as' part in the app's sandbox (run_as.c), and
# the shell's /data/local/tmp to read, as every app has it on a device.
mkdir -p $AHL_SHELL/local/tmp
dbg=(--ro-bind $DV/test/bin/run-as /test/run-as --ro-bind $AHL_SHELL/local/tmp /data/local/tmp)

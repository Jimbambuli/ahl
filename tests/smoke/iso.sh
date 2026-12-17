#!/bin/bash
# Smoke test "iso": isolated processes (android:isolatedProcess; libahl_d_appzygote isolate(), jni/seal.h; AHL draft 8.3 §6.3) of
# io.github.jimbambuli.ahl.isotest on the device world try every known way to what is the app's (files, sockets, the broker
# as the app, other processes), to the host and to privileges, with direct system calls (Try.all). Three runs: with the
# kernel's Landlock, and as on a kernel with an older ABI (5) and without Landlock (0): the device world's
# libahl_d_appzygote replaced by a test build of it (components/broker.sh, appzygote-abiN.so). In every run the isolated
# processes start, under seccomp (no network, nothing written, no other process); what Landlock adds is checked where the
# ABI has it, and its report (the app's log; the self-test's property for the kernel's run). What the service manager lets an
# isolated process find: what isolated_app finds on a device (AOSP's policy, ahl.Broker.Sm.canFind), no Codec2 among it.
# The properties it reads: isolated_app's areas, not the others of its app's view (Props.isolated).
# The other way: what the app reaches of its isolated process (procfs, process_vm_readv, pidfd_getfd; a signal recorded).
# A fourth run, arm64: the app installed with --abi arm64-v8a, so that every call is made by arm64 code through the native
# bridge (jni/iso.c); with the kernel's Landlock. Its isolated processes reach what those of the run kernel reach, no more:
# every way gives the same result (AHL 8.3 §13 step 8: identical security regressions).
# The app zygote (android:useAppZygote, service IsoZ): its preload (Preload.doPreload) runs in AOSP's child zygote in the app's
# sandbox, confined as an isolated process (no app data, no network, nothing written); IsoZ's isolated process, forked from
# it, has the preload's state and reaches what the app's other isolated process reaches, no more.
# usage: iso.sh TREE OUTDIR    exit 0 if only the ways named below are open (OUTDIR/summary.txt; OUTDIR/MODE-iso.txt)
#   env ISO_MODES (default "kernel abi5 abi0 arm64")
. $(dirname $0)/world.sh; world_init "$1" "$2"
P=io.github.jimbambuli.ahl.isotest
. $(dirname $0)/isocheck.sh || exit 1   # MAY*, iso_check
run() {   # MODE ABI (empty: the kernel's)
  local m=$1 abi=$2 x=()
  [ -n "$abi" ] && x=(--ro-bind $B/appzygote-abi$abi.so /app/ahl/device/system/lib64/libahl_d_appzygote.so --ro-bind $B/appzygote-abi$abi.so $(readlink -f $T/device)/system/lib64/libahl_d_appzygote.so)
  world_start "${x[@]}"
  INSTALL_ARGS=$([ $m = arm64 ] && echo "--abi arm64-v8a") install_apks $B/isotest.apk
  start $m $P/.Main
  waitfor 'System.err: ISO done' 120 || echo "$m: no end in 120 s" >> $O/drive.txt
  world_stop
  applog $P | sed -n 's/.*System.err: \(ISO .*\)/\1/p' > $O/$m-iso.txt; cp $O/broker.log $O/$m-broker.log; cp $O/logcat.txt $O/$m-logcat.txt
  iso_check $m "$abi"
}
for m in ${ISO_MODES:-kernel abi5 abi0 arm64}; do case $m in kernel|arm64) run $m "";; abi*) run $m ${m#abi};; esac; done
world_end

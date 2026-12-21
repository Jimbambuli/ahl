#!/bin/bash
# Smoke test "iso": isolated processes (android:isolatedProcess, app zygote IsoZ) of the isotest app on the device world try every known way to the app's files, sockets, the broker, other processes, the host and privileges, with direct syscalls (Try.all).
# Runs: kernel Landlock, ABI 5 and ABI 0 (test builds of libahl_d_appzygote), and arm64 (every call by arm64 code through the native bridge, results identical to the run kernel's).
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

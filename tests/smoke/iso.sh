#!/bin/bash
# Smoke test "iso": isolated processes (android:isolatedProcess, app zygote IsoZ) of the isotest app on the device world try every known way to the app's files, sockets, the broker, other processes, the host and privileges, with direct syscalls (Try.all).
# Runs: kernel Landlock, ABI 5, 1 and 0 (test builds of libahl_d_appzygote), and arm64 (every call by arm64 code through the native bridge, results identical to the run kernel's).
# usage: iso.sh TREE OUTDIR    exit 0 if only the ways named below are open (OUTDIR/summary.txt; OUTDIR/MODE-iso.txt)
#   env ISO_MODES (default "kernel abi5 abi0 arm64 open abi1 abi0open"; the last three with an app that makes itself dumpable, abi0open says what that opens without Landlock)
. $(dirname $0)/world.sh; world_init "$1" "$2"
P=io.github.jimbambuli.ahl.isotest
. $(dirname $0)/isocheck.sh || exit 1   # MAY*, iso_check
. $(dirname $0)/missing.sh
run() {   # MODE ABI (empty: the kernel's)
  local m=$1 abi=$2 x=()
  [ -n "$abi" ] && x=(--ro-bind $B/appzygote-abi$abi.so /app/ahl/device/system/lib64/libahl_d_appzygote.so --ro-bind $B/appzygote-abi$abi.so $(readlink -f $T/device)/system/lib64/libahl_d_appzygote.so)
  rm -rf --one-file-system "$O/log"   # (the world's before)
  world_start "${x[@]}"
  INSTALL_ARGS=$([ $m = arm64 ] && echo "--abi arm64-v8a") install_apks $B/isotest.apk
  start $m $P/.Main $([[ $m = open || $m = abi1 || $m = abi0open ]] && echo "--ez dumpable true")
  waitfor 'System.err: ISO done' 120
  world_stop
  chk "$m: the app's checks came to their end" "applog $P | grep -q 'System.err: ISO done'"
  applog $P | sed -n 's/.*System.err: \(ISO .*\)/\1/p' > $O/$m-iso.txt; cp $O/broker.log $O/$m-broker.log; cp $O/logcat.txt $O/$m-logcat.txt
  if [ $m = abi0open ]; then iso_dumpable $m 1 OPEN; else iso_check $m "$abi"; fi
}
[ $(uname -m) = aarch64 ] && bridge= || bridge=arm64   # an arm64 machine has no bridge: its kernel run is arm64 code already
for m in ${ISO_MODES:-kernel abi5 abi0 $bridge open abi1 abi0open}; do case $m in kernel|arm64|open) run $m "";; abi0open) run $m 0;; abi*) run $m ${m#abi};; esac; done
world_end

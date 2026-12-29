#!/bin/bash
# Smoke test "bthelper": the Bluetooth helper alone, in its sandbox, against the fake BlueZ (btfake.py) with a program in the place of its service (bthelper.py). No world.
# usage: bthelper.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1); O=$(mkdir -p $2 && readlink -f $2); B=$T/broker
export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent/system_bus DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent/session_bus
export AHL_N=$T/own AHL_TREE=$T AHL_HOME=$O/home AHL_SYS=$O/home/broker AHL_RUN=$O/home/run; rm -rf --one-file-system $AHL_HOME; mkdir -p $AHL_SYS $AHL_RUN/device
printf '\x06\0\0\0\0\0\xff\x7f' > $AHL_RUN/device/app-seccomp.bpf   # (a filter that allows every system call: a world makes the apps' own)
ln -sfn $AHL_SYS/misc/ahl_bluetooth/bonds $O/bonds
timeout 120 python3 -I $B/bthelper.py $O $AHL_N/bin/ahl sandbox helper bluetooth serve > $O/summary.txt 2> $O/err.txt; r=$?
[ $r = 0 ] || { echo "FAIL rc $r" >> $O/summary.txt; tail -3 $O/err.txt >> $O/summary.txt; }
cat $O/summary.txt; exit $r

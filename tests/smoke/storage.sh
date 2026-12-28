#!/bin/bash
# Smoke test "storage": see storage.py. usage: storage.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
T=$(readlink -f $1) O=$(mkdir -p $2 && readlink -f $2); mkdir -p $O/home $O/xdg; chmod 700 $O/xdg
export HOME=$O/home XDG_RUNTIME_DIR=$O/xdg LANG=C.UTF-8; unset DBUS_SESSION_BUS_ADDRESS WAYLAND_DISPLAY DISPLAY PULSE_SERVER
exec python3 -I $T/broker/storage.py $T/own/bin $O

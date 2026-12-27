#!/bin/bash
# Smoke test "propsvc": the property service (ahl_property_area serve) outlives its clients: one gone before its answer does not end it (nor the world), one that sends nothing or half a message holds the others up for init's 2 s at most.
# usage: propsvc.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" -- "$@"
rm -f $O/clients.txt
WORLD_MAX_S=200 world_start --setenv AHL_WORLD_IN "/usr/bin/python3 -I /app/ahl/broker/propsvc.py $O/clients.txt"
for i in $(seq 600); do grep -q '^value: ' $O/clients.txt 2> /dev/null && break; sleep 0.1; done   # a dead service leaves no such line
grep "the broker ended" $O/broker.log > $O/ended.txt
world_stop
within() { awk -v n="$1:" -v s=$2 '$1 == n && $2 == "0" && $3 <= s {f = 1} END {exit !f}' $O/clients.txt; }   # NAME SECONDS: set within
chk "a client that keeps to the protocol sets a property" "within before 2"
chk "50 clients gone before their answer: the service still serves" "within gone 5"
chk "a client that sends nothing holds the next one up for 2 s at most" "within silent 5"
chk "... so does one that never ends its message" "within half 5"
chk "the world still runs, the last value is set" "grep -qx 'value: half' $O/clients.txt && ! grep -q 'the broker ended' $O/ended.txt"
world_end

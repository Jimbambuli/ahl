#!/bin/bash
# Smoke test "halrestart": a native service that ends again and again (killed as soon as it runs) is started again each time, from start to start after 5, 10, 20 and 40 s (ahl.Hals), never without a pause and never for the last time.
# usage: halrestart.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt); halrestart.sh in OUTDIR: the part beside the broker
if [ "$1" = in ]; then
  O=$2; for i in $(seq 3000); do [ -e $O/go ] && break; sleep 0.1; done
  hal() { local c a; for c in /proc/[0-9]*/cmdline; do a=; read -r -d '' a 2> /dev/null < $c; [ "$a" = /vendor/bin/hw/android.hardware.power-service.example ] && { c=${c%/cmdline}; echo ${c#/proc/}; return; }; done; }
  for k in 1 2 3 4 5 6; do   # its process alone, not the launcher's, which has the path in its arguments
    for i in $(seq 300); do p=$(hal); [ -n "$p" ] && break; sleep 0.2; done
    [ -n "$p" ] || break
    echo "kill $k" >> $O/kills.txt; kill -KILL $p; sleep 0.5
  done
  touch $O/killed; exit
fi
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" -- "$@"
S=vendor.power-default; rm -f $O/go $O/killed $O/kills.txt
WORLD_MAX_S=280 world_start --setenv AHL_WORLD_IN "bash /app/ahl/broker/halrestart.sh in $O"
dumpsys android.hardware.power.IPower/default > /dev/null 2>&1   # the HALs start with the first lookup
touch $O/go; await 200 test -e $O/killed
world_stop
grep -a "hals: $S exited" $O/broker.log > $O/exits.txt; N=$(grep -c . $O/exits.txt)
W=$(sed -n 's/.*restarting in \([0-9]*\) ms.*/\1/p' $O/exits.txt | tr '\n' ' ')
chk "ended six times, it was started again each time before ($(grep -c . $O/kills.txt) kills, $N exits)" "[ \$(grep -c . $O/kills.txt) = 6 ] && [ $N = 6 ]"
chk "the pauses grow, 60 s at most ($W ms)" "awk '{exit !(NF == 6 && \$2 > 5000 && \$3 > 1.5 * \$2 && \$4 > 1.5 * \$3 && \$5 > 1.2 * \$4 && \$6 <= 60000)}' <<< '$W'"
world_end

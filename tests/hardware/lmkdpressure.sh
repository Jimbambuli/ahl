#!/bin/bash
# Memory pressure test "lmkdpressure" of lmkd alone (AHL 8.3 §6.4, named exception lmkd), for a TEST MACHINE ONLY, as
# mempressure.sh: it drives the whole machine short of memory (tests/hardware/mempress.py). For a test machine without a
# Vulkan GPU, on which the world does not come up to its apps: the world's real lmkd, started as always, with
# lmkclient.py in ActivityManagerService's place and its processes in the apps' (cached 950, 920, 910, 900; previous 700,
# service 500, perceptible 200, foreground 0).
#  - 40 s from the world's start without pressure: lmkd ends nothing;
#  - under pressure (until 15 s after the last cached process ended, at most 120 s): lmkd ends the four cached processes,
#    the highest oom adj first, each for a breached watermark, and none of the others, however long the shortage lasts
#    while the machine has swap left (half of it at most used; the product's ro.lmk.*: aosp/vendor/ahl/product/ahl_x86_64.mk);
#  - 20 s after it: no further kill;
#  - then the machine about to run out of memory (its swap filled until 3 % are free, at most 180 s, until the foreground
#    process ended): lmkd ends the others too, the previous app, the service, the perceptible and the foreground app in
#    this order (the highest oom adj first), each for low swap or a critical stall (the full stall above
#    ro.lmk.stall_limit_critical); the world lives on (the broker, lmkd,
#    its client), and neither systemd-oomd nor the kernel's OOM killer ended a process of the world.
# Not checked here (no ActivityManagerService): its memory level and the exit records, see mempressure.sh.
# usage: THIS_IS_A_TEST_MACHINE=1 bash lmkdpressure.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
[ "$THIS_IS_A_TEST_MACHINE" = 1 ] || { echo "This test drives the whole machine short of memory: run it on a test machine only, with THIS_IS_A_TEST_MACHINE=1."; exit 3; }
[ -d "$1" ] && [ -n "$2" ] || { sed -n '2,13p' "$0"; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd)
export WORLD_MAX_S=400
. "$(readlink -f "$1")"/broker/world.sh; world_init "$1" "$2" -- "$@"
rm -f $O/press-stop $O/client-stop $O/client.txt $O/press.txt
SM=$(cd $HERE/../smoke && pwd)
world_start --ro-bind $SM $SM --setenv AHL_WORLD_IN "python3 -I $SM/lmkclient.py $O"
for i in $(seq 200); do grep -qs registered $O/client.txt && break; sleep 0.1; done
kills() { grep -c 'LMKD-KILL' $O/client.txt; }
sleep 40; K0=$(kills)
echo "before: kills $K0; $(tail -1 $O/client.txt)" >> $O/summary.txt
python3 -I $HERE/mempress.py $O 120 256 & GP=$!
n=0; for i in $(seq 120); do sleep 1; kill -0 $GP 2>/dev/null || break
  grep -q "LMKD-KILL \(previous\|service\|perceptible\|foreground\)" $O/client.txt && break
  [ $(grep -c "LMKD-KILL cached" $O/client.txt) = 4 ] && { n=$((n + 1)); [ $n -ge 15 ] && break; }
done
touch $O/press-stop; wait $GP; echo "generator rc $? after $(tail -1 $O/press.txt); highest pressure $(awk '{for (i = 1; i < NF; i++) if ($i == "psi" && $(i + 1) > m) m = $(i + 1)} END {print m}' $O/press.txt) % (some avg10)" >> $O/summary.txt
K1=$(kills); sleep 20; K2=$(kills); A1=$(grep ' alive ' $O/client.txt | tail -1 | sed 's/.* alive //')
grep 'registered\|LMKD-KILL' $O/client.txt >> $O/summary.txt; echo "alive: $A1" >> $O/summary.txt
grep -a 'lowmemorykiller: Kill ' $L | sed 's/.*lowmemorykiller: //' > $O/kills.txt; cat $O/kills.txt >> $O/summary.txt
chk "from the world's start without pressure lmkd ended nothing" "[ '$K0' = 0 ]"
chk "under pressure lmkd ended the four cached processes, the highest oom adj first" "[ \"\$(sed -n 's/.*LMKD-KILL \\([a-z0-9]*\\) .*/\\1/p' $O/client.txt | tr '\\n' ' ')\" = 'cached950 cached920 cached910 cached900 ' ]"
chk "each for a breached watermark" "[ \$(grep -c . $O/kills.txt) = 4 ] && ! grep -qv 'watermark is breached' $O/kills.txt"
chk "the previous app, the service, the perceptible and the foreground app are alive" "[ '$A1' = previous700,service500,perceptible200,foreground0 ]"
chk "no further kill after the pressure ended" "[ '$K1' = 4 ] && [ '$K2' = 4 ]"
# the machine about to run out of memory
J0=$(date '+%Y-%m-%d %H:%M:%S'); mv $O/press.txt $O/press-1.txt; rm -f $O/press-stop
python3 -I $HERE/mempress.py $O 180 256 3 & GP=$!
for i in $(seq 180); do sleep 1; kill -0 $GP 2>/dev/null || break; grep -q "LMKD-KILL foreground" $O/client.txt && break; done
touch $O/press-stop; wait $GP; echo "emergency: generator rc $? after $(tail -1 $O/press.txt); highest pressure $(awk '{for (i = 1; i < NF; i++) if ($i == "psi") {if ($(i + 1) > s) s = $(i + 1); if ($(i + 2) > f) f = $(i + 2)}} END {print s " some, " f " full"}' $O/press.txt) % (avg10); lowest swap free $(awk '{for (i = 1; i < NF; i++) if ($i == "swapfree" && (m == "" || $(i + 1) < m)) m = $(i + 1)} END {print m}' $O/press.txt) MB" >> $O/summary.txt
sleep 5; touch $O/client-stop; sleep 2
grep 'LMKD-KILL\| end ' $O/client.txt | tail -n +5 >> $O/summary.txt
grep -a 'lowmemorykiller: Kill ' $L | sed 's/.*lowmemorykiller: //' | tail -n +5 > $O/kills-2.txt; cat $O/kills-2.txt >> $O/summary.txt
journalctl --since "$J0" -o short-monotonic 2>/dev/null | grep -aE 'systemd-oomd|Out of memory|oom-kill' > $O/oom.txt; sed 's/^/oom: /' $O/oom.txt >> $O/summary.txt
LP=$(for p in /proc/[0-9]*; do [ "$(tr '\0' ' ' < $p/cmdline 2>/dev/null)" = "/system/bin/lmkd " ] && echo ${p#/proc/}; done | head -1)
chk "about to run out of memory, lmkd ended the others too, the highest oom adj first: the previous app, the service, the perceptible and the foreground app" \
  "[ \"\$(sed -n 's/.*LMKD-KILL \\([a-z0-9]*\\) .*/\\1/p' $O/client.txt | tr '\\n' ' ')\" = 'cached950 cached920 cached910 cached900 previous700 service500 perceptible200 foreground0 ' ]"
# a kill's reason (lmkd's log) and the machine's stall when it came (the client's line: psi SOME FULL, avg10)
paste -d '|' $O/kills-2.txt <(grep LMKD-KILL $O/client.txt | tail -n +5 | sed 's/.* psi [0-9.]* \([0-9.]*\).*/\1/') > $O/why-2.txt
chk "each for low swap or a critical stall (full avg10 above ro.lmk.stall_limit_critical)" "[ \$(grep -c . $O/why-2.txt) = 4 ] && awk -F'|' -v lim=\$(sed -n 's/^ro.lmk.stall_limit_critical=//p' $T/device/product/etc/build.prop) '!(\$1 ~ /swap is low|low on swap/ || (lim != \"\" && \$2 + 0 > lim + 0)) {bad = 1} END {exit bad}' $O/why-2.txt"
chk "the world lives on: lmkd, its client (all its processes ended by lmkd)" "[ -n '$LP' ] && grep -q ' end killcount 8 alive \$' $O/client.txt && kill -0 $BW"
chk "neither systemd-oomd nor the kernel's OOM killer ended a process of the world (the kernel's may end the generator)" "! grep -qi 'systemd-oomd.*kill' $O/oom.txt && ! grep 'oom-kill:' $O/oom.txt | grep -qv ',pid=$GP,'"
world_stop
world_end

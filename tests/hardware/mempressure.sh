#!/bin/bash
# Memory pressure test "mempressure" of lmkd (AHL 8.3 §6.4, named exception lmkd), for a TEST MACHINE ONLY: it drives the
# whole machine short of memory for up to 90 s (tests/hardware/mempress.py: anonymous memory down to 256 MB available, or
# into its swap). On a desktop in use that stalls every program, and systemd-oomd or the kernel's OOM killer may end any of
# them. It is no smoke part for that reason (build runs every part); without pressure the part lmkd checks the same world.
# The world as the smoke parts start it (world.sh), three apps: isoapp2 on top, isoapp before it, hello a cached process.
#  - 20 s without pressure: lmkd ends nothing, ActivityManagerService's memory level is normal;
#  - under pressure: lmkd ends a cached process (its log line "Kill ... oom_score_adj N", N of a cached process), counted
#    by ActivityManagerService (dumpsys activity lmk); the process' exit record has the reason LOW_MEMORY
#    (ApplicationExitInfo, dumpsys activity exit-info); ActivityManagerService's memory level rises above normal
#    (LowMemDetector's level, taken after a kill that was not its own); the pressure ends with the first kill and a
#    level seen, at the latest after 90 s;
#  - after it: the app on top and the system are alive, the world answers; within 20 s no further kill.
# The world needs the machine's Vulkan GPU to come up to its apps (SurfaceFlinger); on a test machine without one
# lmkdpressure.sh checks lmkd alone.
# usage: THIS_IS_A_TEST_MACHINE=1 bash mempressure.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
#   TREE: a built tree (build), e.g. copied from the build machine with its links followed (tar -h).
[ "$THIS_IS_A_TEST_MACHINE" = 1 ] || { echo "This test drives the whole machine short of memory: run it on a test machine only, with THIS_IS_A_TEST_MACHINE=1."; exit 3; }
[ -d "$1" ] && [ -n "$2" ] || { sed -n '2,18p' "$0"; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd)
export WORLD_MAX_S=600
. "$(readlink -f "$1")"/broker/world.sh; world_init "$1" "$2" -- "$@"
P=io.github.jimbambuli.ahl.hello A=io.github.jimbambuli.ahl.isoapp A2=io.github.jimbambuli.ahl.isoapp2 N=io.github.jimbambuli.ahl.isotest.NsProbe
rm -f $O/press-stop $O/press.txt $O/levels.txt
world_start
exec 9> $H/run/cmd.lock; flock -s 9
kills() { dumpsys activity lmk | sed -n 's/^ *Total number of kills: //p'; }
level() { dumpsys activity processes | grep -o 'mLastMemoryLevel=[0-9]*' | head -1 | cut -d= -f2; }
ampid() { dumpsys activity processes | grep -oE "ProcessRecord\{[0-9a-f]+ [0-9]+:$1/" | sed -E 's/.* ([0-9]+):.*/\1/' | head -1; }
install_apks $B/hello.apk $B/isoapp.apk $B/isoapp2.apk
start hello $P/.Main; sleep 2; start isoapp $A/$N --es step mark; sleep 2; start isoapp2 $A2/$N --es step mark; sleep 5
dumpsys activity processes > $O/am-before.txt 2>&1
sleep 20; K0=$(kills); L0=$(level); PT=$(ampid $A2)
echo "before: kills ${K0:-none} level ${L0:-none} hello $(ampid $P) top $PT; $(grep -E '^(MemTotal|MemAvailable|SwapTotal|SwapFree)' /proc/meminfo | tr -s ' \n' ' ')" >> $O/summary.txt
python3 -I $HERE/mempress.py $O 90 256 & GP=$!
K1=$K0; LMAX=0
for i in $(seq 90); do sleep 1; kill -0 $GP 2>/dev/null || break
  l=$(level); k=$(kills); echo "$i level ${l:-?} kills ${k:-?}" >> $O/levels.txt
  [ -n "$l" ] && [ "$l" -gt "$LMAX" ] && LMAX=$l; [ -n "$k" ] && K1=$k
  [ "${K1:-0}" -gt "${K0:-0}" ] && [ $LMAX -gt 0 ] && break
done
touch $O/press-stop; wait $GP; echo "generator rc $? after $(tail -1 $O/press.txt)" >> $O/summary.txt
dumpsys activity exit-info > $O/exit-info.txt 2>&1
grep -a 'lowmemorykiller: Kill ' $L | sed "s/.*lowmemorykiller: //" > $O/kills.txt
K2=$(kills); sleep 20; K3=$(kills)
VP=$(sed -n "1s/^Kill '[^']*' (\([0-9]*\)).*/\1/p" $O/kills.txt); VA=$(sed -n '1s/.* oom_score_adj \([0-9-]*\) .*/\1/p' $O/kills.txt)
echo "pressure: kills $K1 highest level $LMAX first victim pid ${VP:-none} oom_score_adj ${VA:-none}; after: kills $K2, 20 s later $K3" >> $O/summary.txt
chk "before the pressure lmkd ended nothing, the memory level was normal" "[ '$K0' = 0 ] && [ '$L0' = 0 ]"
chk "under pressure lmkd ended a cached process first" "[ -n '$VP' ] && [ '${VA:-0}' -ge 900 ]"
chk "ActivityManagerService counts lmkd's kills" "[ '${K2:-0}' -ge 1 ] && [ '${K2:-0}' = \$(grep -c . $O/kills.txt) ]"
chk "the victim's exit record has the reason LOW_MEMORY" "[ -n '$VP' ] && grep -A1 ' pid=$VP ' $O/exit-info.txt | grep -q 'reason=3 (LOW_MEMORY)'"
chk "ActivityManagerService's memory level rose above normal" "[ $LMAX -ge 1 ]"
chk "the app on top and the system are alive, the world answers" "[ -n '$PT' ] && [ '$(ampid $A2)' = '$PT' ] && sh package list packages $P | grep -q $P"
chk "no further kill after the pressure ended" "[ -n '$K2' ] && [ '$K3' = '$K2' ]"
world_stop
world_end

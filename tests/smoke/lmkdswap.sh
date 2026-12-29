#!/bin/bash
# Smoke test "lmkdswap": the world's lmkd with the machine's swap full (a desktop's zram is full for days while RAM is page cache): lmkd must end no app for that, but must for real shortage.
# Nothing of the machine's memory is taken: the real lmkd, lmkclient.py in AMS's place and a /proc/meminfo of the test's own (AHL_TEST_MEMINFO) whose values the test sets; the stall is a real one of a test cgroup (lmkstall.py).
# Cases: swap full without stall ends nothing; stall with free memory below the min watermark and 16 GB file pages ends the four cached processes only; with no file pages the previous app and the service too, but none the user sees or hears (ro.lmk.kill_min_score).
[ -n "$2" ] || { sed -n '2,15p' "$0"; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd)
export WORLD_MAX_S=${WORLD_MAX_S:-520}
. "$(readlink -f "$1")"/broker/world.sh; world_init "$1" "$2" -- "$@"
UR=/run/user/$(id -u)
SC=(env XDG_RUNTIME_DIR=$UR DBUS_SESSION_BUS_ADDRESS=unix:path=$UR/bus systemd-run --user --scope -q -p MemoryHigh=128M -p MemoryMax=400M -p MemorySwapMax=0)
"${SC[@]}" true > /dev/null 2>&1 || { echo "no user scope with memory limits (systemd-run --user): not run"; exit 3; }
rm -f $O/client-stop $O/client.txt
# meminfo STATE: ok = free memory and swap; swapfull = swap full, free memory below the min watermark, 16 GB file pages; empty = the same without file pages
meminfo() {
  local free=$((20 * 1024 * 1024)) swap=8388604 cache=1048576 act=524288 inact=524288
  case $1 in
    swapfull) free=8192; swap=1024; cache=16777216; act=8388608; inact=8388608;;
    empty) free=8192; swap=1024; cache=40960; act=20480; inact=20480;;
  esac
  cat > $O/meminfo.new <<EOM
MemTotal:       33554432 kB
MemFree:        $free kB
MemAvailable:   $((free + act + inact)) kB
Buffers:            1024 kB
Cached:         $cache kB
SwapCached:            0 kB
Active:         $((act + 1048576)) kB
Inactive:       $((inact + 1048576)) kB
Active(anon):    1048576 kB
Inactive(anon):  1048576 kB
Active(file):   $act kB
Inactive(file): $inact kB
Unevictable:           0 kB
SwapTotal:       8388604 kB
SwapFree:       $swap kB
Dirty:                 0 kB
Shmem:              1024 kB
SReclaimable:      10240 kB
SUnreclaim:        10240 kB
KernelStack:        1024 kB
PageTables:         1024 kB
EOM
  cat $O/meminfo.new > $O/meminfo   # the same file, so the bind shows the new content
}
meminfo ok
world_start --setenv AHL_TEST_MEMINFO $O/meminfo --setenv AHL_WORLD_IN "python3 -I /app/ahl/broker/lmkclient.py $O"
for i in $(seq 200); do grep -qs registered $O/client.txt && break; sleep 0.1; done
exec 9> $AHL_OUTSIDE/cmd.lock; flock -s 9   # a command's lock as ahl sandbox am holds it: the broker stays while no app runs (ahl.DeviceLife)
kills() { grep -c 'LMKD-KILL' $O/client.txt; }
sleep 30; K0=$(kills)
echo "before: kills $K0; $(tail -1 $O/client.txt)" >> $O/summary.txt
meminfo swapfull
timeout 400 python3 -I $HERE/lmkstall.py $O/stall.bin "${SC[@]}" timeout 400 > $O/stall.txt 2>&1 & GP=$!
for i in $(seq 90); do sleep 1; echo $i >> $O/wait.txt; [ $(grep -c 'LMKD-KILL cached' $O/client.txt) = 4 ] && break; done
sleep 20; K1=$(kills); A1=$(grep ' alive ' $O/client.txt | tail -1 | sed 's/.* alive //')
grep -a "lowmemorykiller: Kill 'python3'" $L | sed 's/.*lowmemorykiller: //' | head -4 > $O/kills-1.txt   # (the client's processes: the world's own cached apps go too)
cp $O/client.txt $O/client-1.txt; cat $O/kills-1.txt >> $O/summary.txt; echo "alive after the first stall: $A1; psi $(tail -1 $O/client.txt | sed 's/.* psi \([0-9. ]*\) alive.*/\1/')" >> $O/summary.txt
chk "no stall and the swap full: lmkd ended nothing (kills $K0)" "[ '$K0' = 0 ]"
chk "the swap full, free memory below the min watermark, file pages for 16 GB: lmkd ended the four cached processes, the highest oom adj first" "[ \"\$(sed -n 's/.*LMKD-KILL \\([a-z0-9]*\\) .*/\\1/p' $O/client-1.txt | tr '\\n' ' ')\" = 'cached950 cached920 cached910 cached900 ' ]"
chk "... each for the breached watermark, none for swap" "[ \$(grep -c . $O/kills-1.txt) = 4 ] && ! grep -qv 'watermark is breached' $O/kills-1.txt && ! grep -q 'swap is low' $O/kills-1.txt"
chk "... the previous app, the service, the perceptible, the visible and the foreground app live on for 20 s of stall" "[ '$A1' = previous700,service500,perceptible200,visible100,foreground0 ] && [ \$(grep -c 'LMKD-KILL \\(previous\\|service\\|perceptible\\|visible\\|foreground\\)' $O/client-1.txt) = 0 ]"
meminfo empty
for i in $(seq 240); do sleep 1; echo $i >> $O/wait.txt; grep -q 'LMKD-KILL service' $O/client.txt && break; done
# nothing is left to end: lmkd's processor time over 30 s of the same stall (clock ticks, 100 a second)
below() { local p=$1; while [ "${p:-0}" -gt 1 ]; do [ $p = $BW ] && return 0; p=$(awk '/^PPid/ {print $2}' /proc/$p/status 2>/dev/null); done; return 1; }
LP=$(for p in /proc/[0-9]*; do [ "$(tr '\0' ' ' < $p/cmdline 2>/dev/null)" = "/system/bin/lmkd " ] && below ${p#/proc/} && echo ${p#/proc/}; done | head -1)
ticks() { awk '{print $14 + $15}' /proc/$LP/stat; }
sleep 2; C0=$(ticks); sleep 30; C1=$(ticks); A2=$(grep ' alive ' $O/client.txt | tail -1 | sed 's/.* alive //'); P2=$(tail -1 $O/client.txt | sed 's/.* psi \([0-9. ]*\) alive.*/\1/')
echo "nothing left to end: alive $A2; psi $P2; lmkd $LP took $((C1 - C0)) ticks in 30 s" >> $O/summary.txt
kill $GP 2>/dev/null; wait $GP 2>/dev/null; kill $(world_pids "$HERE/lmkstall.py") 2>/dev/null; rm -f $O/stall.bin $O/stall.bin.control
sleep 3; touch $O/client-stop; sleep 2
grep -a "lowmemorykiller: Kill 'python3'" $L | sed 's/.*lowmemorykiller: //' | tail -n +5 > $O/kills-2.txt; cat $O/kills-2.txt >> $O/summary.txt
chk "no file pages left: lmkd ended the previous app, then the service, no other" "[ \"\$(sed -n 's/.*LMKD-KILL \\([a-z0-9]*\\) .*/\\1/p' $O/client.txt | tr '\\n' ' ')\" = 'cached950 cached920 cached910 cached900 previous700 service500 ' ]"
chk "... the perceptible, the visible and the foreground app live on for 30 s of stall, still under way" "[ '$A2' = perceptible200,visible100,foreground0 ] && awk -v p='$P2' 'BEGIN {exit !(p + 0 > 5)}'"
chk "... lmkd does not spin without anything to end: under 3 % of a processor" "[ -n '$C0' ] && [ $((C1 - C0)) -lt 90 ]"
chk "... each for low swap" "[ \$(grep -c . $O/kills-2.txt) = 2 ] && ! grep -qvi 'swap is low\\|low on swap' $O/kills-2.txt"
chk "the world lives on: lmkd, its client" "kill -0 $BW && grep -q ' end killcount [0-9]* alive perceptible200,visible100,foreground0\$' $O/client.txt"
chk "the stall's cgroup took no more than its limit (the machine's memory was not used)" "! grep -qi 'killed\\|memoryerror' $O/stall.txt"
world_stop
world_end

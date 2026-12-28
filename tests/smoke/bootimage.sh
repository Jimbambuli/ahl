#!/bin/bash
# Smoke test "bootimage": a kernel without userfaultfd (nouffd.py), for which the build's boot image does not fit: odrefresh compiles it at the first start, the next one finds it, and the system
# server and an app run with it. usage: bootimage.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
[ -n "$AHL_NOUFFD" ] || AHL_NOUFFD=1 exec python3 -I $(dirname $(readlink -f $0))/nouffd.py bash $0 "$@"
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" -- "$@"
P=io.github.jimbambuli.ahl.gesturetest D=misc/apexdata/com.android.art
below() { ps -eo pid=,ppid= | awk -v r=$BW '{up[$1] = $2} END {for (p in up) {q = p; while (q in up && q != r) q = up[q]; if (q == r) print p}}'; }
for n in 1 2; do
  t=$(date +%s%N); [ $n = 1 ] && export WKEEP=1 || export WKEEP= WH=$H
  world_start; echo "time   start $n: $(( ($(date +%s%N) - t) / 1000000 )) ms, $(grep -o 'boot image: ready.*' $O/broker.log)" >> $O/times.txt
  [ $n = 2 ] || install_apks $B/gesturetest.apk
  sh activity start-activity -W -n $P/.Main > $O/start-$n.txt 2>&1
  for p in $(below); do c=$(tr '\0' ' ' < /proc/$p/cmdline 2> /dev/null); echo "$(awk '/apexdata.*boot.*\.oat/ {n++} END {print n + 0}' /proc/$p/maps 2> /dev/null) $(readlink /proc/$p/exe) $c"; done | grep -a 'app_process64' > $O/maps-$n.txt
  ls $H/broker/$D > $O/dir-$n.txt 2>&1; world_stop; cp $O/broker.log $O/broker-$n.log
done
chk "the first start compiles it once" "grep -q 'boot image: compiled for a kernel without userfaultfd' $O/broker-1.log && grep -q 'boot image: ready' $O/broker-1.log"
chk "... whole or not at all: nothing is left of the work ($(tr '\n' ' ' < $O/dir-1.txt))" "[ \"\$(cat $O/dir-1.txt)\" = dalvik-cache ]"
chk "the next start finds it" "! grep -q 'boot image: compiled' $O/broker-2.log && grep -q 'boot image: ready' $O/broker-2.log"
chk "the system server and the app's zygote run with it" "grep -q '^[1-9].*ahl.D broker' $O/maps-2.txt && [ \$(grep -c '^[1-9]' $O/maps-2.txt) -ge 2 ]"
chk "the app starts" "grep -q 'Status: ok' $O/start-1.txt && grep -q 'Status: ok' $O/start-2.txt"
world_end

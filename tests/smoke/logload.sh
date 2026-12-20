#!/bin/bash
# Smoke test "logload": no log line lost on a desktop whose logd socket holds the kernel's 10 lines (net.unix.max_dgram_qlen
# where no systemd-sysctl sets it; AOSP's init.rc sets 2400). The world runs in a network namespace of its own, which has the
# kernel's value; prov's receiver logs a burst from 8 threads at once (LOGBURST), every line reaches logcat and liblog drops
# none (its event 1006 counts the lines it dropped).
# usage: logload.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
if [ "$3" = world ]; then
  . $(dirname $0)/world.sh; world_init "$1" "$2"
  PV=io.github.jimbambuli.ahl.prov N=$(( ${LOGLOAD_THREADS:-8} * ${LOGLOAD_LINES:-250} ))
  cat /proc/sys/net/unix/max_dgram_qlen > $O/qlen.txt
  world_start
  install_apks $B/prov.apk
  sh activity broadcast -a io.github.jimbambuli.ahl.LOGBURST -n $PV/io.github.jimbambuli.ahl.hello.Rcv --ei threads ${LOGLOAD_THREADS:-8} --ei lines ${LOGLOAD_LINES:-250} > $O/broadcast.txt 2>&1
  waitfor "RCV $PV logburst" 60; sleep 3   # (logcat reads the last ones)
  world_stop
  grep -a ' BURST *: t ' $L | sort -u | wc -l > $O/seen.txt
  # liblog's count of dropped lines: an event 1006 with the number (logcat without the event tag map: "[1006] : N")
  grep -a '\[1006\]\|I liblog *: [0-9]' $L > $O/dropped.txt
  grep -a "RCV $PV logburst" $L $WL/$PV.log 2> /dev/null | head -1 > $O/burst.txt
  chk "the world's network namespace has the kernel's queue length: $(cat $O/qlen.txt)" "[ \"\$(cat $O/qlen.txt)\" = 10 ]"
  chk "a burst of $N lines from 8 threads: $(grep -o 'logburst .*' $O/burst.txt)" "[ -s $O/burst.txt ]"
  chk "every line in logcat: $(cat $O/seen.txt) of $N" "[ \"\$(cat $O/seen.txt)\" = $N ]"
  chk "liblog dropped none (no event 1006): $(wc -l < $O/dropped.txt) events" "[ ! -s $O/dropped.txt ]"
  world_end
fi
if [ "$3" != in ]; then   # a user namespace with our uid and a network namespace of its own (its queue length the kernel's)
  O=$(mkdir -p $2 && readlink -f $2); rm -f $O/summary.txt
  nice -n 19 timeout 280 unshare -n -U --map-user=$(id -u) --map-group=$(id -g) --keep-caps bash $(readlink -f $0) "$1" $O in; r=$?
  [ -s $O/summary.txt ] || { echo "FAIL the test ended early (rc $r)" >> $O/summary.txt; r=1; }
  exit $r
fi
ip link set lo up
setpriv --inh-caps=-all --ambient-caps=-all bash $0 $1 $2 world

# smoke.sh: (sourced by build) runs the smoke parts, tests/smoke/parts/*.part, on the assembled tree. docs/tests.md says how to write one.
# From build: TREE, LOGD, PARTS (",a,b," or empty: all), KEEP_GOING. A part's file has group, order, files, perhaps limit and slow, and part(), which calls guard,
# open_part and failed.
# The parts run in AHL_SMOKE_GROUPS (default 3, one slot each) groups at the same time, each part with a private runtime directory, compositor socket, bus and output
# directory; groups share the tree and the dexopt image (read only). A group takes the next part no other has taken: they end together; group 0 runs alone after the others.
FAILED_PARTS=()

smoke() {
  exec 3>&1   # guard: hang messages to build's output
  export PCSCLITE_CSOCK_NAME=/nonexistent/pcscd.comm   # never the machine's pcscd and its readers: the part nfc brings its own
  export AHL_LOGS=verbose   # every line in the worlds' logs (the starter's «Verbose logs», ahl world): the parts read them
  SGROUPS=${AHL_SMOKE_GROUPS:-3}; [ $SGROUPS -ge 1 ] && [ $SGROUPS -le 3 ] || { echo "AHL_SMOKE_GROUPS: 1 to 3"; exit 2; }
  : > $LOGD/failed-parts
  take_slots $SGROUPS smoke; SGROUPS=${#HELD[@]}; [ $SGROUPS -le 3 ] || SGROUPS=3   # fewer slots (see slots_waited): fewer groups
  if [ -z "$PARTS" ] || wanted device; then smoke_device; fi
  export AHL_SYSTEM_BUS=unix:path=$LOGD/nobus   # never the machine's own system bus (its modem, readers, Bluetooth): the tests bring theirs
  smoke_dexopt
  if [ $SGROUPS = 1 ]; then smoke_parts; else smoke_groups; fi
  release_slots
  [ ${#FAILED_PARTS[@]} = 0 ] || { echo "failed smoke parts: ${FAILED_PARTS[*]}"; exit 1; }
}
wanted() { [[ $PARTS == *,$1,* ]]; }   # PART: --parts names it

# the device world, init's role, the broker
smoke_device() {
  local t=$(date +%s) o=$LOGD/smoke-device
  if guard $o env bash $TREE/broker/device.sh $TREE $o > $o.txt 2>&1; then echo "device   ok $(( $(date +%s) - t )) s ($o)"; return; fi
  echo "device   FAILED ($o/summary.txt)"; grep FAIL $o/summary.txt || :; tail -15 $o/broker.log || :; failed device
}
# apps compiled at install (ART Service, artd, dex2oat), the system server's code: always, its image is shared by the parts
smoke_dexopt() {
  local t=$(date +%s) o=$LOGD/smoke-dexopt
  ! open_part dexopt || return 0
  if guard $o env bash $TREE/broker/dexopt.sh $TREE $o > $o.txt 2>&1; then echo "dexopt   ok $(( $(date +%s) - t )) s ($o)"; return; fi
  echo "dexopt   FAILED ($o/summary.txt)"; grep FAIL $o/summary.txt || :; failed dexopt
}

# --- the groups
part_field() { sed -n "s/^$2=//p" $1; }   # PART-FILE NAME: its value
mine() {   # PART-FILE: it is asked for and one of this group (AHL_SMOKE_GROUP)
  local part=$(basename $1 .part) group; group=$(part_field $1 group)
  : ${group:?no smoke group for part $part}
  [ -z "$PARTS" ] || wanted $part || return 1
  [ $SGROUPS != 1 ] || return 0
  if [ $group = 0 ] || [ $AHL_SMOKE_GROUP = 0 ]; then [ $group = $AHL_SMOKE_GROUP ]; return; fi
  mkdir $LOGD/smoke-taken/$part 2> /dev/null   # a fixed share left one group idle for up to 18 min of a run (r345)
}
parts_in_order() { local f; for f in $R/tests/smoke/parts/*.part; do echo "$(part_field $f order) $f"; done | sort -n | cut -d' ' -f2; }
smoke_parts() {   # every part of one group, in the order of the parts' files
  local f
  set +e   # a failed print of the diagnostics must not skip `failed` and the parts after it
  for f in $(parts_in_order); do
    mine $f || continue
    unset -f part; limit= slow=; . $f; part
  done
}
smoke_groups() {
  local g t=$(date +%s) all=$(seq $SGROUPS)
  rm -f $LOGD/stalled; [ ! -e $LOGD/smoke-taken ] || rmtree $LOGD/smoke-taken > /dev/null; mkdir $LOGD/smoke-taken
  guarded_groups "smoke groups" $all
  guarded_groups "smoke group 0" 0
  for g in 0 $all; do cat $LOGD/smoke-group$g.out; done
  [ ! -e $LOGD/stalled ] || { echo "smoke    STALLED ($LOGD/stalled)"; exit 1; }
  echo "smoke    $SGROUPS groups in $(( $(date +%s) - t )) s"
  [ ! -s $LOGD/failed-parts ] || mapfile -t FAILED_PARTS < $LOGD/failed-parts
}
# guarded_groups LABEL GROUP...: at the same time, until all have ended, or stand still (stall_guard)
guarded_groups() {
  local label=$1 g guard pids=(); shift
  for g; do ( AHL_SMOKE_GROUP=$g; smoke_parts ) > $LOGD/smoke-group$g.out 2>&1 & pids+=($!); done
  stall_guard "$label" "${pids[@]}" & guard=$!
  wait "${pids[@]}" || true   # these only: a bare wait would wait for the lock helpers too, which end with build
  kill $guard 2> /dev/null || true; wait $guard 2> /dev/null || true
}

# --- for the parts' files
# failed PART: noted; without --keep-going it ends the run (in a group: the group)
failed() { FAILED_PARTS+=("$1"); echo "$1" >> $LOGD/failed-parts; [ -n "$KEEP_GOING" ] || exit 1; }
# open_part PART: one whose function the product does not have yet (tests/smoke/new-path-open.txt: part, reason) is named, not run
open_part() {
  local reason; reason=$(awk -v p=$1 '$1 == p {$1 = ""; print substr($0, 2)}' $R/tests/smoke/new-path-open.txt)
  [ -n "$reason" ] && printf '%-8s open on the new path: %s\n' $1 "$reason"
}
# guard OUTDIR COMMAND...: the part in tools/wd.sh, the one watchdog. A part without progress hangs: no new file or output in OUTDIR or OUTDIR.txt and no CPU for 90 s, or
# longer than its limit (default 300 s). Then its processes' stacks go to OUTDIR/wd.log.hang, they end and build says "hang: PART ...". Its processes: its process group
# and those naming OUTDIR. A client of the world's shell still there after slow s (default 90): the world does not answer, stacks of the part's processes then (WD_SLOW)
guard() {
  local o=$1 part bound status; shift; part=${o##*/smoke-}; [ "$part" = "$o" ] && part=${o##*/}
  fresh_outdir $o || return 1
  bound=$(bound_now ${limit:-300})   # (AHL_PART_LIMIT: the world's bound too)
  mkdir -p $o; echo "bound $bound s (load $(cut -d' ' -f1 /proc/loadavg), $(nproc) CPUs)" > $o/wd.log
  # WD_RUN set: a part is no run of its own in wd.sh's register
  AHL_PART_LIMIT=$bound WD_RUN=${WD_RUN:-part} WD_KEEP_OUTPUT=1 WD_WATCH="$o $o.txt" WD_MARK=$o WD_SLOW="${slow:-90} ^/system/bin/app_process64 .*ahl\.D shell " \
    bash $R/tools/wd.sh 90 $bound $o/wd.log -- bash $R/tools/appscope.sh "$@" 3>&-; status=$?
  [ $status = 124 ] && echo "hang: $part: $(tail -1 $o/wd.log)" >&3
  [ $status = 0 ] || echo "rc $status at $(date '+%F %T')" > $o/wd.failed
  return $status
}
# fresh_outdir OUTDIR: a part waiting for a line of its app's log must not find the last run's. What a hung part left stays beside it (wd.log.hang is the only record of a
# hang that does not come again), and so does what a failed part left, with its output: a rare failure has no other record. The latest three of a part
fresh_outdir() {
  local o=$1 now=$(date +%Y%m%d-%H%M%S) old
  [ ! -e $o/wd.log.hang ] || mv $o $o.hang-$now
  if [ -e $o/wd.failed ]; then
    mv $o $o.failed-$now; [ ! -e $o.txt ] || cp $o.txt $o.failed-$now/part.txt
    for old in $(ls -d $o.failed-* | sort | head -n -3); do rmtree $old > /dev/null; done
  fi
  [ ! -e $o ] || rmtree $o > /dev/null
}
# bound_now SECONDS: a bound in seconds of an idle machine: on a busy one it grows with the load per CPU, at most 3 times
bound_now() { awk -v n=$(nproc) -v l=$1 '{f = $1 / n; print int(l * (f < 1 ? 1 : f > 3 ? 3 : f))}' /proc/loadavg; }

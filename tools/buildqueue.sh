# buildqueue.sh: (sourced by build) several builds on one machine at the same time: the run slots, the queue for the AOSP tree, the guard against runs that stand still.
# From build: BASE, X (the AOSP tree), LOGD

# --- locks
# A lock is held by a helper process (flock -o), never by an fd of build: programs build starts (test compositors, daemons) would inherit it and a leaked one keeps
# the lock for good. The helper ends with build (tail --pid).
# lock_hold FILE: one try; on success LOCKPID is the helper's pid
lock_hold() {
  local i
  flock -n -o -E 75 "$1" tail --pid=$$ -f /dev/null > /dev/null 2>&1 < /dev/null & LOCKPID=$!
  for i in $(seq 100); do
    kill -0 $LOCKPID 2> /dev/null || return 1                          # locked by another: flock ended
    flock -n "$1" true 2> /dev/null || { sleep 0.2; kill -0 $LOCKPID 2> /dev/null && return 0; return 1; }
    sleep 0.05
  done
  lock_free $LOCKPID; return 1
}
lock_free() {   # HELPER'S_PID...
  local p
  for p in "$@"; do grep -qa 'lock' /proc/$p/cmdline 2> /dev/null && { pkill -P $p 2> /dev/null; kill $p 2> /dev/null || :; }; done
  true
}
# lock_holders FILE: the pids that /proc/locks names (one not found is in another pid namespace or an inherited fd)
lock_holders() { awk -v i=":$(stat -c %i $1):" 'index($6 ":", i) {print $5}' /proc/locks; }

# --- the machine's slots: run.lock.1..NSLOTS, each <= 4 cores, held only while building
NSLOTS=${AHL_SLOTS:-$(( $(nproc) >= 32 ? $(nproc) / 4 : 4 ))}   # 4, or a quarter of the threads from 32 up
SLOT_WAIT=${AHL_SLOT_WAIT:-600}
declare -a HELD=()
SQ_BASE=$BASE SQ_SLOTS=$NSLOTS; . $R/tools/slotq.sh   # their queue (first come, first served), shared with bin/slot.sh
busy_slots() {   # "SLOT:pidN ..."
  local n
  for n in $(seq 1 $NSLOTS); do [ ! -e $BASE/run.lock.$n ] || lock_holders $BASE/run.lock.$n | sed "s/.*/$n:pid&/" | tr '\n' ' '; done
}
# try_slots N: all or nothing, one try, so no build waits while holding part of the slots (no deadlock)
try_slots() {
  local n
  [ ${#HELD[@]} -ge $1 ] && return 0
  for n in $(seq 1 $NSLOTS); do
    lock_hold $BASE/run.lock.$n && HELD+=($LOCKPID)
    [ ${#HELD[@]} -ge $1 ] && return 0
  done
  lock_free "${HELD[@]}"; HELD=(); return 1
}
# slots_waited SECONDS N: prints the new N. After 10 minutes at the front of the queue the busy slots are reported and one slot less is taken (at least 1), so a slot
# held for good does not block the build
slots_waited() {
  if [ $(($1 % SLOT_WAIT)) = 0 ]; then echo "build: waited $1 s for $2 slots, busy: $(busy_slots)" >&2; [ $2 -gt 1 ] && { echo $(($2 - 1)); return; }; fi
  echo $2
}
# take_slots N LABEL: a ticket in the slots' queue; at the front all N at once, tried every 2 s; the waiting time goes to the log
take_slots() {
  local n=$1 waited=0 since=$(date +%s); SQ_LABEL="build-$2 (pid $$)"
  sq_join build-$2 $n; sq_turn 2147483647
  until try_slots $n; do sleep 2; waited=$((waited + 2)); n=$(slots_waited $waited $n); done
  sq_got; echo "build: $n slots for $2 after $(( $(date +%s) - since )) s ($waited s of it at the front)" >&2
}
release_slots() { lock_free "${HELD[@]}"; HELD=(); sq_leave; }

# --- runs that stand still
STALL_SECS=${AHL_STALL_SECS:-90}   # without progress; 0: no guard
tree_pids() { local p; for p in "$@"; do echo $p; tree_pids $(pgrep -P $p 2> /dev/null); done; }   # PID...: with all below them
tree_cpu() {   # PID...: the CPU time of them and all below them, in ticks
  local p sum=0 ticks
  for p in $(tree_pids "$@"); do ticks=$(sed 's/^.*) //' /proc/$p/stat 2> /dev/null | awk '{print $12 + $13}'); sum=$((sum + ${ticks:-0})); done
  echo $sum
}
alive_any() { local p; for p in "$@"; do kill -0 $p 2> /dev/null && return 0; done; return 1; }
waits_of() { ps -o pid,ppid,etime,stat,wchan:22,args -p "$(tree_pids "$@" | paste -sd,)" 2> /dev/null | cut -c1-200; }   # PID...: what each process waits for (wchan)
stall_report() {   # FILE TEXT PID...: also the slots' holders and the newest logs
  { echo "build: STALLED: $2"; date
    waits_of "${@:3}"
    echo "slots busy: $(busy_slots)"; echo "newest logs:"; find $LOGD -type f -printf '%TT %p\n' 2> /dev/null | sort | tail -5; } > $1
  cat $1
}
# stall_guard LABEL PID...: (in the background) ends the processes below the PIDs and writes LOGD/stalled after STALL_SECS without progress: CPU time, or a changed file in LOGD
stall_guard() {
  local label=$1 last= now since; shift
  [ "$STALL_SECS" -gt 0 ] || return 0
  since=$(date +%s)
  while alive_any "$@"; do
    now="$(tree_cpu "$@") $(find $LOGD -type f -printf '%T@\n' 2> /dev/null | sort -n | tail -1)"
    if [ "$now" != "$last" ]; then last=$now; since=$(date +%s)
    elif [ $(( $(date +%s) - since )) -ge $STALL_SECS ]; then
      stall_report $LOGD/stalled "$label: no progress for $STALL_SECS s" "$@" >&2
      kill $(tree_pids "$@") 2> /dev/null; sleep 5; kill -9 $(tree_pids "$@") 2> /dev/null; return 0
    fi
    sleep 5
  done
}

# --- the AOSP tree takes one build at a time and m uses the whole machine, so builds that need it queue first come, first served. A ticket is a file in QDIR (name:
# nanoseconds + pid of build; content: pid, label, key, enq, run); the oldest live ticket takes the tree lock, the others wait holding nothing. A build whose key an older
# ticket is building waits for its result in the store. Light components and smoke parts do not queue; smoke parts still share the slots.
QDIR=${AHL_QUEUE:-$BASE/queue-$(basename "$(readlink -f $X)")} MYTICKET= TREELOCK=
# tree_lock: the tree's lock without the queue (waits); TREELOCK is its helper
tree_lock() { until lock_hold $X-tree.lock; do sleep 5; done; TREELOCK=$LOCKPID; }
tk() { sed -n "s/^$2=//p" $QDIR/$1 2> /dev/null | head -1 || true; }   # TICKET FIELD
queue_live() {   # the live tickets, oldest first; one of a dead build is removed
  local t
  for t in $(ls $QDIR 2> /dev/null | grep -E '^[0-9]{19}-[0-9]+$' | sort); do
    if kill -0 "$(tk $t pid)" 2> /dev/null; then echo $t; else rm -f $QDIR/$t; fi
  done
}
queue_expect() {   # LABEL: the typical duration in s (median of the last 5 recorded), empty if none
  tail -n 200 $QDIR/durations 2> /dev/null | awk -v l=$1 '$1 == l {print $2}' | tail -5 | sort -n | awk '{a[NR]=$1} END {if (NR) print a[int((NR + 1) / 2)]}'
}
queue_status() {   # position, and the expected wait for the tickets ahead (a running one by what is left of it)
  local t ahead=0 wait=0 unknown= expect run now=$(date +%s)
  for t in $(queue_live); do
    [ $t = $MYTICKET ] && break
    ahead=$((ahead + 1)); expect=$(queue_expect $(tk $t label))
    if [ -z "$expect" ]; then unknown=" (and more: no earlier duration known)"; continue; fi
    run=$(tk $t run); [ -z "$run" ] || expect=$(( expect - (now - run) ))
    [ $expect -gt 0 ] || expect=0; wait=$((wait + expect))
  done
  echo "position $((ahead + 1)), $ahead ahead, expected wait about $((wait / 60)) min$unknown"
}
queue_join() {   # LABEL KEY: MYTICKET
  MYTICKET=$(printf '%019d-%d' $(date +%s%N) $$)
  printf 'pid=%d\nlabel=%s\nkey=%s\nenq=%d\n' $$ $1 $2 $(date +%s) > $QDIR/.new-$MYTICKET && mv $QDIR/.new-$MYTICKET $QDIR/$MYTICKET
}
queue_leave() {   # the ticket away; the duration of what ran is recorded
  [ -n "$MYTICKET" ] || return 0
  local run label; run=$(tk $MYTICKET run); label=$(tk $MYTICKET label)
  [ -z "$run" ] || { mkdir -p $QDIR; echo "$label $(( $(date +%s) - run ))" >> $QDIR/durations; }
  rm -f $QDIR/$MYTICKET; MYTICKET=; lock_free ${TREELOCK:-}; TREELOCK=
}
queue_same() {   # LABEL KEY: a ticket ahead of mine that builds the same
  local t other=
  for t in $(queue_live); do
    [ $t != $MYTICKET ] || break
    [ "$(tk $t label)" != $1 ] || [ "$(tk $t key)" != $2 ] || other=$t
  done
  echo $other
}
# queue_enter LABEL KEY DEST: 0 = my turn, I hold the tree lock (queue_leave when done); 1 = another build built the same KEY, DEST is there
queue_enter() {
  local label=$1 key=$2 dest=$3 other since=$(date +%s)
  mkdir -p $QDIR; trap queue_leave EXIT
  while :; do
    queue_join $label $key
    other=$(queue_same $label $key); [ -n "$other" ] || break
    rm -f $QDIR/$MYTICKET; MYTICKET=   # not a second time: its result
    echo "build: queue $label ${key:0:12}: another build (pid $(tk $other pid)) builds it, waiting for its result"
    until [ -d $dest ] || [ ! -e $QDIR/$other ] || ! kill -0 "$(tk $other pid)" 2> /dev/null; do sleep 5; done
    [ ! -d $dest ] || return 1
  done
  queue_wait $label "$label ${key:0:12}"
  TREELOCK=$LOCKPID; printf 'run=%d\n' $(date +%s) >> $QDIR/$MYTICKET
  echo "build: queue $label ${key:0:12}: my turn after $(( $(date +%s) - since )) s"
}
# queue_wait LABEL TEXT: until my ticket is the oldest and I have the tree lock. The one waited for shows progress by its CPU time; without, it ends the build
queue_wait() {
  local status last= front pid now seen= since=$(date +%s)
  while :; do
    status=$(queue_status); [ "$status" = "$last" ] || { echo "build: queue $2: $status"; last=$status; }
    front=$(queue_live | head -1)
    if [ "$front" = $MYTICKET ]; then
      ! lock_hold $X-tree.lock || return 0
      pid=$(tree_builders); now="my turn, the tree lock is held by pid $pid, cpu $(tree_cpu $pid)"; pid=${pid%% *}
    else pid=$(tk $front pid); now="ahead: pid $pid cpu $(tree_cpu $pid)"; fi
    if [ "$now" != "$seen" ]; then seen=$now; since=$(date +%s)
    elif [ $STALL_SECS -gt 0 ] && [ $(( $(date +%s) - since )) -ge $STALL_SECS ]; then
      { echo "build: STALLED: queue $1: no progress for $STALL_SECS s ($now)"; waits_of ${pid:-$$}; } >&2
      queue_leave; exit 1
    fi
    sleep 5
  done
}
tree_builders() {   # the builds that hold the tree lock: a holder is a helper, `tail --pid=<its build>`
  local p holders builds
  holders=$(lock_holders $X-tree.lock | paste -sd' ')
  builds=$(for p in $holders; do tr '\0' ' ' < /proc/$p/cmdline 2> /dev/null | sed -n 's/.*--pid=\([0-9]*\).*/\1/p'; done | paste -sd' ')
  echo ${builds:-$holders}
}

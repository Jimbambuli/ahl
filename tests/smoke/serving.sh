# serving.sh: sourced by the parts that start the broker themselves (world.sh's world_start too).
# await_serving LOG [PID]: waits until the broker serves (LOG has «broker: serving /»). The bound is in seconds, not in rounds of a
# loop (a round takes longer than its sleep on a busy machine): WORLD_START_S, else 180 s scaled by the load as world_start's. It
# ends at once when PID (the world's session) is gone. Else «FAIL the world serves (...)» in OUTDIR/summary.txt and the
# summary on the output, the world's session ends and the part ends with 1: nothing runs on a dead world.
await_serving() {
  local log=$1 pid=${2:-} s why=
  s=${WORLD_START_S:-$(awk -v n=$(nproc) '{f = $1 / n; print int(180 * (f < 1 ? 1 : f > 3 ? 3 : f))}' /proc/loadavg)}
  local t=$((SECONDS + s))
  until grep -aq 'broker: serving /' $log 2>/dev/null; do
    if [ -n "$pid" ] && ! kill -0 $pid 2>/dev/null; then why="the world ended before it served"; break; fi
    [ $SECONDS -lt $t ] || { why="no 'serving' within $s s"; break; }
    sleep 0.1
  done
  [ -z "$why" ] && return 0
  echo "FAIL the world serves ($log: $why)" >> $O/summary.txt
  [ -n "$pid" ] && { kill -KILL -- -$pid 2>/dev/null || kill -KILL $pid 2>/dev/null; }
  [ -n "${KP:-}" ] && kill $KP 2>/dev/null; [ -n "${PWS:-}" ] && kill $PWS 2>/dev/null; [ -n "${WBD:-}" ] && kill $WBD 2>/dev/null
  cat $O/summary.txt; exit 1
}

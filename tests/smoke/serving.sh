# serving.sh: sourced by parts that start the broker themselves. await_serving LOG [PID]: waits until LOG has «broker: serving /», bounded in seconds (WORLD_START_S, else 180 s scaled by load), ends at once when PID is gone; else FAIL in summary.txt, the session ends and the part exits 1.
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
# added PACKAGE: after its first installation, before a start that plays at once: the broadcasts so far are delivered, so AudioService has told audioserver of the
# new uid, whose sound it refuses else (AOSP's; while the world starts PACKAGE_ADDED waits behind BOOT_COMPLETED for a second)
added() { sh activity wait-for-broadcast-barrier --flush-broadcast-loopers >> $O/added.txt 2>&1 < /dev/null; }

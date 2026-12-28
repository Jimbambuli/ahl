#!/bin/bash
# sandbox-args.sh: every sandbox the scripts of broker/ make, as the arguments bwrap gets, with stand-ins for bwrap and all programs around it:
# no device tree, no desktop, no network; some seconds. For a change of the scripts that is to change nothing, or to see what one changes.
#   sandbox-args.sh compare [REV]   the working tree's against those of REV (default: HEAD); 0: the same, 1: the differences are printed
#   sandbox-args.sh show DIR        writes the working tree's to DIR: CASE/calls and CASE/files (compared), CASE/forks (processes, printed by compare;
#                                   the world's vary by a few)
# The cases: a native tree, an AppImage, a package, another architecture, a desktop that has nothing AHL could use, and a graphics driver whose devices the user names.
# Each runs broker/ahl, host.sh, device-world.sh and box.sh whole (sandbox-args/case.sh) in a sandbox of its own.
set -e
R=$(cd "$(dirname "$0")/.." && pwd -P)
CASES="native appimage package aarch64 bare gpu"

# run_case SOURCE CASE OUT [quiet]: SOURCE has broker/ and data/
run_case() {
  local d x=() y=() rc=0
  mkdir -p "$3"
  for d in lib lib64 bin sbin; do
    if [ -L /$d ]; then x+=(--symlink usr/$d /$d); elif [ -d /$d ]; then x+=(--ro-bind /$d /$d); fi
  done
  [ "$2" != gpu ] || for d in vendor0 vendor-ctl/a vendor-ctl/b video0 input/event0; do y+=(--dev-bind /dev/null /dev/$d); done
  # (device-world.sh ends every process of its pid namespace: this sandbox's, so the status says nothing, the file "end" does)
  timeout 90 bwrap --unshare-all --die-with-parent --new-session --cap-drop ALL --hostname testhost \
    --tmpfs / --ro-bind /usr /usr "${x[@]}" --ro-bind-try /etc/ld.so.cache /etc/ld.so.cache --ro-bind-try /etc/alternatives /etc/alternatives \
    --ro-bind /sys /sys --tmpfs /sys/fs/cgroup --proc /proc --dev /dev "${y[@]}" \
    --ro-bind "$1/broker" /src/broker --ro-bind "$1/data" /src/data --ro-bind "$R/tests/sandbox-args" /src/test --bind "$3" /out \
    --uid 1000 --gid 1000 --clearenv --setenv HOME /home/u --setenv PATH /usr/bin:/bin --setenv LC_ALL C \
    bash /src/test/case.sh "$2" $4 > "$3/log" 2>&1 < /dev/null || rc=$?
  [ -e "$3/end" ] || { echo "sandbox-args: $2 did not reach its end (rc $rc): $3/log" >&2; tail -5 "$3/log" >&2; return 1; }
  bash "$R/tests/sandbox-args/collect.sh" "$3"
}

# run_all SOURCE OUT
run_all() {
  local c p=() rc=0
  for c in $CASES; do
    run_case "$1" $c "$2/$c" & p+=($!)
    run_case "$1" $c "$2/$c/quiet" quiet & p+=($!)   # the processes, without those that record
  done
  for c in "${p[@]}"; do wait $c || rc=1; done
  for c in $CASES; do mv "$2/$c/quiet/forks" "$2/$c/" || rc=1; done
  return $rc
}

case $1 in
  show)
    mkdir -p "${2:?DIR}"; run_all "$R" "$(cd "$2" && pwd -P)";;
  compare)
    W=$(mktemp -d); trap 'rm -rf --one-file-system "$W"' EXIT; rc=0
    mkdir $W/src; git -C "$R" archive "${2:-HEAD}" broker data | tar -x -C $W/src
    run_all $W/src $W/old; run_all "$R" $W/new
    for c in $CASES; do
      for f in calls files; do
        diff -U2 --label "$c/$f ${2:-HEAD}" --label "$c/$f" $W/old/$c/$f $W/new/$c/$f || rc=1
      done
      n=$(join $W/old/$c/forks $W/new/$c/forks | awk '$2 != $3 { d = d " " $1 " " $2 "->" $3 } END { print d ? d : " the same" }')
      echo "$c: $(grep -c '^== .*bwrap' $W/new/$c/calls) sandboxes; processes before each:$n"
    done
    [ $rc = 0 ] && echo "the same"; exit $rc;;
  *) sed -n '2,9s/^# \{0,1\}//p' "$0" >&2; exit 2;;
esac

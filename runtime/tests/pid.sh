#!/bin/bash
# pid.sh: a process the broker remembers (broker/src/ahl/Pid.java, jni/lock_device.c) is ended, another one that has its number since is not. In a user and pid namespace of
# its own, where the next number can be said. Needs a JDK, a C compiler and user namespaces
if [ "$1" != --inside ]; then
  R=$(cd "$(dirname "$0")/.." && pwd); W=$(mktemp -d); trap 'rm -rf --one-file-system "$W"' EXIT
  J=$(dirname "$(dirname "$(readlink -f "$(command -v javac)")")")
  javac --release 11 -nowarn -h "$W" -d "$W" "$R/broker/src/ahl/Pid.java" "$R/tests/pid/PidTest.java" \
    && ${CC:-cc} -O2 -Wall -Wextra -D_GNU_SOURCE -shared -fPIC -I"$J/include" -I"$J/include/linux" -o "$W/libpid.so" "$R/broker/jni/lock_device.c" || exit 1
  unshare -Urpf --mount-proc bash "$(readlink -f "$0")" --inside "$W"; exit
fi
W=$2 bad=0
is() { if [ "$2" = "$3" ]; then echo "ok   $1"; else echo "FAIL $1: $2, not $3"; bad=1; fi; }
coproc JAVA { java -Xshare:auto -XX:TieredStopAtLevel=1 -cp "$W" ahl.PidTest "$W/libpid.so"; }
ask() { echo "$*" >&"${JAVA[1]}"; read -r -t 20 said <&"${JAVA[0]}" || said="no answer"; }
sleep 100 & A=$!
ask hold $A; is "a process is held" "$said" held
ask runs; is "it runs" "$said" runs
kill -KILL $A; wait $A 2> /dev/null
ask runs; is "it has ended" "$said" ended
for i in $(seq 200); do   # (a thread of Java's may take the number first)
  echo $((A - 1)) > /proc/sys/kernel/ns_last_pid; sleep 100 & B=$!
  [ $B != $A ] || break
  kill -KILL $B; wait $B 2> /dev/null
done
is "its number is another process' now" $B $A
ask runs; is "... which is not taken for it" "$said" ended
ask kill; is "... nor ended in its place" "$said $(kill -0 $B 2> /dev/null && echo runs || echo ended)" "done runs"
ask hold $B; ask kill; wait $B 2> /dev/null; is "that one held is ended by a kill" "$said $?" "done 137"
ask close; ask runs; is "one let go of: nothing" "$said" ended
ask kill; is "... and no signal" "$said" done
exit $bad

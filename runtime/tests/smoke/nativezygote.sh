#!/bin/bash
# Smoke test "nativezygote": an app's native zygote (zygote_next, for its services of native code alone) that never answers. ActivityManager starts all processes one after the
# other, so it keeps every app waiting: it is given 10 s, then killed, and starts anew when it is asked again.
# usage: nativezygote.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2"
P=io.github.jimbambuli.ahl.isotest H2=io.github.jimbambuli.ahl.hello
world_start; install_apks $B/isotest.apk $B/hello.apk
program() {   # the native zygotes of this world: children of the process that waits for their start
  local p up; for p in $(pgrep -u $(id -u)); do
    up=$(sed -n 's/^PPid:[[:space:]]*//p' /proc/$p/status 2> /dev/null)
    [ "$(cat /proc/${up:-0}/comm 2> /dev/null)" = zygote_next-ini ] && [ "$(cat /proc/$p/comm 2> /dev/null)" != zygote_next-ini ] && grep -qsF "/${WDIR##*/}/" /proc/$p/mountinfo && echo $p; done
}
native() { timeout 20 $T/own/bin/ahl sandbox am cmd cmd activity start-activity -S -n $P/.Main --es native $1 >> $O/native.txt 2>&1; }
native IsoN; waitfor 'System.err: ISO started IsoN ' 30; N=$(program)
echo "native zygote: $N" >> $O/drive.txt; [ -z "$N" ] || kill -STOP $N
native IsoNZ &
waitfor 'System.err: ISO asks for IsoNZ' 20; sleep 1; t0=$(date +%s%N); start hello $H2/.Main; r=$?; ms=$((($(date +%s%N) - t0) / 1000000))
[ -z "$N" ] || kill -0 $N 2> /dev/null && left=runs || left=
again=1; for i in $(seq 12); do native IsoNZ; waitfor 'System.err: ISO started IsoNZ ' 5 && { again=0; break; }; done   # (not asked for 30 s)
world_stop
chk "the native zygote ran and was stopped (pid $N)" "[ -n '$N' ]"
chk "another app opens meanwhile: after $ms ms" "[ $r = 0 ] && [ $ms -lt 15000 ]"
chk "the silent one was ended" "[ -z '$left' ]"
chk "a new one serves the app later" "[ $again = 0 ]"
world_end

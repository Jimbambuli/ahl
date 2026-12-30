#!/bin/bash
# Smoke test "sleep": the machine's sleep (logind's PrepareForSleep, deskfake.py) while two apps call the shared storage without a pause: the kernel could not freeze a
# process in such a call. logind waits until Android's display sleeps, the apps know and every process of theirs is stopped; then they go on: no ANR, no end.
# Also a display that takes its time to go off (Android's animations four times as slow): waited for; one that takes longer than logind waits: not.
# usage: sleep.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" -- "$@"
F1=io.github.jimbambuli.ahl.files F2=io.github.jimbambuli.ahl.files2 P=io.github.jimbambuli.ahl.screentest
rm -f $O/desk.ctl; mkfifo $O/desk.ctl; python3 -I $B/deskfake.py gnome $O/bus < $O/desk.ctl > $O/deskfake.log 2>&1 & DF=$!
exec 7> $O/desk.ctl; await 5 grep -q '^session ' $O/deskfake.log
export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^system //p' $O/deskfake.log) DBUS_SESSION_BUS_ADDRESS=$(sed -n 's/^session //p' $O/deskfake.log)
# procs: "NAME PID STATES-OF-ITS-THREADS" of each process of the apps and of MediaProvider below this world
procs() { python3 -I - $BW <<'E'
import os, sys
def up(p):
    try: return int(open(f"/proc/{p}/stat").read().rpartition(") ")[2].split()[1])
    except OSError: return 0
for p in filter(str.isdigit, os.listdir("/proc")):
    try:
        c = open(f"/proc/{p}/cmdline", "rb").read().split(b"\0")[0].decode(errors="replace")
        if not c.startswith(("io.github.jimbambuli.ahl.files", "io.github.jimbambuli.ahl.screentest", "com.android.providers.media.module")): continue
        s = "".join(sorted({open(f"/proc/{p}/task/{t}/stat").read().rpartition(") ")[2][0] for t in os.listdir(f"/proc/{p}/task")}))
    except OSError: continue
    q = int(p)
    while q > 1 and q != int(sys.argv[1]): q = up(q)
    if q > 1: print(c, p, s)
E
}
desk() { echo "$*" >&7; }
cnt() { applog $1 | grep -cE "$2"; }
held() { grep -c '^released sleep delay' $O/deskfake.log; }
asked() { grep -c '^call Inhibit sleep AHL .* delay' $O/deskfake.log; }
calls() { applog $1 | sed -n 's/.*FILES busy \([0-9]*\) bad 0$/\1/p' | tail -1; }
on() { [ "$(calls $F1)" -gt "$1" ] && [ "$(calls $F2)" -gt "$2" ]; }
WORLD_MAX_S=400 world_start; install_apks $B/files.apk $B/files2.apk $B/screentest.apk
await 60 grep -aq 'MediaServiceV2: Starting scan volume for external_primary' $L
start b1 $F1/.Main -S --es url busy; start b2 $F2/$F1.Main -S --es url busy; start main $P/.Main
waitfor "SCREEN resume|SCREEN first frame|SCREEN player" 30
await 60 on 100 100; sleep 2; procs | grep -v media.module | cut -d' ' -f1,2 | sort > $O/before.txt
slept=0 stopped=0 told=0 went=0; : > $O/rounds.txt
for i in 1 2 3 4 5; do
  t=$(date +%s%3N); desk sleep true; await 6 eval "[ \$(held) = $i ]" && [ $(( $(date +%s%3N) - t )) -lt 4000 ] && slept=$((slept + 1)); t=$(( $(date +%s%3N) - t ))
  [ $(cnt $P 'SCREEN broadcast android.intent.action.SCREEN_OFF') = $i ] && told=$((told + 1))
  procs > $O/held$i.txt; a=$(calls $F1) b=$(calls $F2); sleep 2
  [ $(grep -c '^io.*[0-9] T$' $O/held$i.txt) = 3 ] && ! grep -q 'media.module [0-9]* .*T' $O/held$i.txt && [ "$(calls $F1) $(calls $F2)" = "$a $b" ] && stopped=$((stopped + 1))
  desk sleep false; await 5 on $a $b && await 5 eval "[ \$(asked) = $((i + 1)) ]" && await 10 eval "[ \$(cnt $P SCREEN_ON) = $i ]" && went=$((went + 1)); echo "released after $t ms, calls $a $b" >> $O/rounds.txt; sleep 2
done
# the display's fade out, 400 ms, takes 1.6 s, then 8 s with a logind that waits 3 s
off() { local t=$(date +%s%3N); desk sleep true; await 8 eval "[ \$(held) = $1 ]"; t=$(( $(date +%s%3N) - t )); procs > $O/held$1.txt; echo "$t $(grep -a 'machine sleep: the display is' $O/broker.log | tail -1 | sed 's/.*machine sleep: //')"; }
awake() { desk sleep false; await 5 eval "[ \$(asked) = $(($1 + 1)) ]"; sleep 3; }
sh settings put global animator_duration_scale 4; sleep 1; late4=$(off 6); told4=$(cnt $P 'SCREEN broadcast android.intent.action.SCREEN_OFF')
desk delaymax 3000; awake 6; sh settings put global animator_duration_scale 20; sleep 1; late20=$(off 7); desk delaymax 5000; sh settings put global animator_duration_scale 1; awake 7
{ echo "slow: $late4 ms"; echo "too slow: $late20 ms"; } >> $O/rounds.txt
# the desktop does not say that the machine is awake
desk sleep true; await 6 eval "[ \$(held) = 8 ]"; a=$(calls $F1) b=$(calls $F2); t=$SECONDS; await 15 on $a $b && late=$((SECONDS - t)); desk sleep false; sleep 12
procs | grep -v media.module | cut -d' ' -f1,2 | sort > $O/after.txt; grep -aE 'ANR in|FATAL EXCEPTION|am_anr' $L > $O/anr.txt
# the broker's end while they are stopped
desk sleep true; await 6 eval "[ \$(held) = 9 ]"; q=$(procs | cut -d' ' -f2); k=$(pgrep -s $BW -f '^/system/bin/app_process64.*ahl.D broker' | head -1); [ -n "$k" ] || k=$(pgrep -s $BW -f '^system_server' | head -1); echo "broker $k: $q" > $O/killed.txt; [ -z "$k" ] || kill -KILL $k
gone() { for x in $q; do [ ! -d /proc/$x ] || return 1; done; }; await 20 gone && ended=yes
world_stop; exec 7>&-; kill $DF 2>/dev/null; wait $DF 2>/dev/null
chk "logind may let the machine sleep in less than 4 s, 5 times of 5 ($(sed 's/,.*//; s/released after //' $O/rounds.txt | xargs))" "[ $slept = 5 ]"
chk "... then an app has got SCREEN_OFF" "[ $told = 5 ]"
chk "... every thread of the three apps is stopped, MediaProvider runs on" "[ $stopped = 5 ]"
chk "the machine is awake: the apps' calls go on, all with their data, the display is on" "[ $went = 5 ]"
chk "a display that takes 2 s to go off: logind waits for it, the app has got SCREEN_OFF ($late4)" "[ $told4 = 6 ] && [ ${late4%% *} -gt 1500 ] && [ ${late4%% *} -lt 4500 ] && [[ '$late4' = *'display is off'* ]] && [ $(grep -c '^io.*[0-9] T$' $O/held6.txt) = 3 ]"
chk "... one that takes longer than logind waits, 3 s: the apps are stopped before that ($late20)" "[ ${late20%% *} -lt 3000 ] && [[ '$late20' = *'still on'* ]] && [ $(grep -c '^io.*[0-9] T$' $O/held7.txt) = 3 ]"
chk "no word of the wake: the apps go on after 9 s ($late s)" "[ ${late:-99} -ge 6 ] && [ ${late:-99} -le 11 ]"
chk "the processes are the same as before, no ANR, no crash" "[ -s $O/before.txt ] && cmp -s $O/before.txt $O/after.txt && [ ! -s $O/anr.txt ]"
chk "the broker ends while the apps are stopped: none stays" "grep -q '^broker [0-9]*: [0-9]' $O/killed.txt && [ '$ended' = yes ]"
world_end

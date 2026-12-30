#!/bin/bash
# Smoke test "bgdexopt": an app gets its code as on a device: verified at the install, used (its own process saves the profile), then Android rests on mains power:
# its display off because the desktop's user is away, or no app open while the user works at the desktop. JobScheduler alone starts ART Service's background dexopt, which compiles what the profile names (speed-profile). It stops when the user is back or an app opens and goes on at the next rest;
# the world, its time over, ends when the pass has.
# The desktop is deskfake.py's (logind: LockedHint), without UPower: mains power. The rests take the product's time, a minute.
# The app is installed for arm64: the dexopt of x86_64's own apps with a profile is dexopt.sh's.
# usage: bgdexopt.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $0)/world.sh; world_init "$1" "$2"
W=io.github.jimbambuli.ahl.work M=io.github.jimbambuli.ahl.mod H1=io.github.jimbambuli.ahl.hello A=io.github.jimbambuli.ahl.settings S=io.github.jimbambuli.ahl.split JOB=27873780
mkfifo $O/desk.ctl
python3 -I $B/deskfake.py gnome $O/bus < $O/desk.ctl > $O/deskfake.log 2>&1 & DF=$!
exec 7> $O/desk.ctl
await 5 grep -q '^session ' $O/deskfake.log
export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^system //p' $O/deskfake.log) DBUS_SESSION_BUS_ADDRESS=$(sed -n 's/^session //p' $O/deskfake.log)
rm -rf $O/autostart $O/share.txt; mkdir -p $O/autostart
rm -rf $O/cgroup; mkdir -p $O/cgroup; echo 100 > $O/cgroup/cpu.weight; echo default 100 > $O/cgroup/io.weight   # a stand-in for the files of the world's systemd scope
world_start --setenv AHL_AUTOSTART $O/autostart --setenv AHL_CLI ahl --setenv AHL_CGROUP $O/cgroup
share() { echo "$1 cpu $(cat $O/cgroup/cpu.weight) io $(cat $O/cgroup/io.weight)" >> $O/share.txt; }
resting() { dumpsys jobscheduler | sed -n 's/^ *mDockIdle: //p' | head -1; }
hold() { P=$(world_pids '^/apex/com.android.art/bin/artd'); kill -STOP $P; echo "artd $P" >> $O/cmd.txt; }   # the pass, so that what comes next finds it at work however fast the machine
code() { sh package art dump $1 2>/dev/null | grep -oE '\[status=[^]]*\] \[reason=[^]]*\]' | head -1; }
job() { dumpsys jobscheduler | sed -n "/^  JOB #1000\/$JOB:/,/^  JOB /p"; }
passes() { grep -acE 'ArtService: Dexopting [0-9]+ packages with reason=bg-dexopt *$' $L; }   # (not its supplementary pass)
passed() { [ $(passes) -ge $1 ]; }
stops() { grep -ac 'ArtService: Job cancelled' $L; }
stopped() { [ $(stops) -ge $1 ]; }
over() { [ $(grep -ac 'ArtService: jobExecution took to complete' $L) -ge $1 ]; }
prof() { stat -c %s $AHL_APPS/$1/prof/primary.prof 2>/dev/null; }
has_prof() { [ -n "$(prof $1)" ] && [ $(prof $1) -gt 0 ]; }
INSTALL_ARGS='--abi arm64-v8a' install_apks $B/work.apk
INSTALL_ARGS= install_apks $B/hello.apk $B/mod.apk; sh package grant $M android.permission.POST_NOTIFICATIONS >> $O/install.txt 2>&1
id=$(sh package install-create -r 2>> $O/install.txt | sed -n 's/.*\[\([0-9]*\)\].*/\1/p')
for a in split split_de split_extra; do sh package install-write -S $(stat -c %s $B/$a.apk) $id $a.apk - < $B/$a.apk >> $O/install.txt 2>&1; done
sh package install-commit $id >> $O/install.txt 2>&1
sh package compile -m speed -f $S >> $O/install.txt 2>&1   # as an earlier version of AHL installed it
{ echo "work $(code $W)"; echo "whole $(code $S)"; } > $O/code-installed.txt
dumpsys jobscheduler > $O/jobs.txt 2>&1; job > $O/job-planned.txt
# used: opened again and again, until its methods are warm and the process saves the profile by itself (ProfileSaver, 40 s at least). Once a second,
# as fast as a user may: ActivityManager ends a process whose activities start faster 200 times (rapidActivityLaunch), here before its 40 s
start work $W/.Main; T0=$SECONDS; n=1
until has_prof $W || [ $((SECONDS - T0)) -ge 150 ]; do sh activity start-activity -W -f 0x10008000 -n $W/.Main >> $O/cmd.txt 2>&1; n=$((n + 1)); sleep 1; done
echo "work $(prof $W) after $((SECONDS - T0)) s, $n times opened" > $O/prof.txt; sh package dump $W | grep -m1 primaryCpuAbi >> $O/prof.txt
job > $O/job-active.txt; echo "before the rest $(passes)" > $O/passes.txt

# the user goes: the app stays open, as it was left
echo lock true >&7; T0=$SECONDS; await 100 passed 1; echo "away: $(passes) after $((SECONDS - T0)) s" >> $O/passes.txt; hold
echo lock false >&7; T0=$SECONDS; await 20 stopped 1; echo "back: $(stops) stopped after $((SECONDS - T0)) s" >> $O/passes.txt
kill -CONT $P; await 60 over 1; { echo "back $(passes)"; job; } > $O/job-back.txt
# a transfer without a window is as an open app
timeout 60 $T/own/bin/ahl sandbox am config put $A background 120 >> $O/cmd.txt 2>&1
start mod $M/.Main --es url transfer,finish; sh activity force-stop $W >> $O/cmd.txt 2>&1; waitfor 'MOD transfer runs' 30; sleep 8; echo "transfer $(resting)" > $O/rest.txt; share transfer
waitfor 'MOD transfer done' 60; T0=$SECONDS; await 20 eval '[ "$(resting)" = true ]'; echo "no app $(resting) $(dumpsys power | sed -n 's/^ *mWakefulness=//p' | head -1)" >> $O/rest.txt; share rest
# no app open, the user at the desktop
await 100 passed 2; echo "no app: $(passes) after $((SECONDS - T0)) s" >> $O/passes.txt; hold
T0=$(date +%s%N); start hello $H1/.Main & await 20 stopped 2; echo "app opened: $(stops) stopped after $(( ($(date +%s%N) - T0) / 1000000 )) ms" >> $O/passes.txt
kill -CONT $P; wait $!; await 60 over 2; echo "app open $(resting)" >> $O/rest.txt; share open
sh activity force-stop $H1 >> $O/cmd.txt 2>&1; T0=$SECONDS   # the last app, for good: the world has 120 s, the pass is held for longer
await 100 passed 3; echo "again: $(passes) after $((SECONDS - T0)) s" >> $O/passes.txt; hold
while [ $((SECONDS - T0)) -lt 145 ]; do sleep 1; done; kill -0 $BW 2>/dev/null && echo "held past its time" > $O/end.txt
kill -CONT $P; await 60 over 3; T0=$SECONDS; await 60 eval '! kill -0 $BW 2>/dev/null'; echo "ended $((SECONDS - T0)) s after the pass" >> $O/end.txt
cp $L $O/logcat1.txt; cp $O/broker.log $O/broker1.log
WKEEP=1 world_stop
WH=$H world_start   # the next start, on the same data
start early $H1/.Main; dumpsys jobscheduler > $O/jobs2.txt 2>&1   # (an app open: no rest)
{ echo "work $(code $W)"; echo "whole $(code $S)"; } > $O/code-rested.txt
await 60 grep -aq 'broker: serving /' $O/broker.log; await 30 eval '[ -n "$(job)" ]'; job > $O/job-restart.txt
start again $W/.Main; sleep 2; p=$(world_pids "^$W\$" | head -1); grep -oE '/oat/[^ ]*base\.(odex|vdex|art)$' /proc/$p/maps | sort -u > $O/maps.txt
world_stop
exec 7>&-; kill $DF 2>/dev/null; wait $DF 2>/dev/null

chk "after the install apps without a profile are verified, not compiled ($(tr '\n' ' ' < $O/code-installed.txt))" \
  "grep -qx 'work \[status=verify\] \[reason=install\]' $O/code-installed.txt && grep -q '^whole \[status=speed\]' $O/code-installed.txt"
chk "the product's values: on mains power Android is idle a minute after it was used last, on battery AOSP's 31 ($(grep -h 'ic_dit_' $O/jobs.txt | tr -s ' \n' ' '))" \
  "grep -q 'ic_dit_inactivity_idle_stable_power_threshold_ms=60000' $O/jobs.txt && grep -q 'ic_dit_inactivity_idle_threshold_ms=1860000' $O/jobs.txt && grep -q 'ic_dit_idle_window_slop_ms=0' $O/jobs.txt"
chk "ART Service's job is AOSP's: daily, idle, charging; at the active desktop only the idleness is missing" \
  "grep -q 'PERIODIC: interval=+1d0h0m0s0ms' $O/job-planned.txt && grep -q 'Requires: charging=true batteryNotLow=true deviceIdle=true' $O/job-planned.txt && grep -q '^    Satisfied constraints: CHARGING BATTERY_NOT_LOW' $O/job-active.txt && grep -q '^    Unsatisfied constraints:.* IDLE' $O/job-active.txt && grep -qx 'before the rest 0' $O/passes.txt"
chk "the used app's process, of an app for arm64, saved its profile by itself ($(tr -s ' \n' ' ' < $O/prof.txt))" "grep -qE '^work [1-9][0-9]* after' $O/prof.txt && grep -q 'primaryCpuAbi=arm64-v8a' $O/prof.txt"
time_of() { sed -nE "s/^$1: $2 after ([0-9]+) s$/\1/p" $O/passes.txt; }   # WHAT PASSES: the s it took
within() { [ -n "$1" ] && [ $1 -ge $2 ] && [ $1 -le $3 ]; }
chk "the user is away, the app still open: a minute later JobScheduler starts the background dexopt by itself ($(tr '\n' ',' < $O/passes.txt))" "within \"\$(time_of away 1)\" 59 80"
chk "the user is back: the job stops at once and is planned again" "grep -qE '^back: 1 stopped after [0-5] s' $O/passes.txt && grep -q '^back 1\$' $O/job-back.txt && grep -q 'JOB #1000/$JOB' $O/job-back.txt"
chk "a transfer the user started, without a window, is as an open app: no rest; after it Android rests, its display on ($(tr '\n' ',' < $O/rest.txt))" "grep -qx 'transfer false' $O/rest.txt && grep -qx 'no app true Awake' $O/rest.txt"
chk "no app open for a minute, the user at the desktop: the background dexopt runs" "within \"\$(time_of 'no app' 2)\" 55 85"
chk "... an app opens: the job stops at once" "grep -qE '^app opened: 2 stopped after [0-9]{1,3} ms' $O/passes.txt && grep -qx 'app open false' $O/rest.txt"
chk "the world's share beside the desktop's programs: a tenth without an app, its own again with one ($(tr '\n' ',' < $O/share.txt))" "[ \"\$(tr '\n' , < $O/share.txt)\" = 'transfer cpu 100 io default 100,rest cpu 10 io 10,open cpu 100 io default 100,' ]"
chk "... the last app closed, a minute later it goes on" "within \"\$(time_of again 3)\" 55 85"
chk "the world's time without an app (120 s) is over: it stays for the pass and ends by itself after it ($(tr '\n' ',' < $O/end.txt))" "grep -qx 'held past its time' $O/end.txt && grep -qE '^ended [0-9] s' $O/end.txt && grep -q 'broker: nothing to do for 120 s, ends' $O/broker1.log"
n=$(( $(nproc) / 2 )); chk "dex2oat in the background uses half of the machine's processors ($n)" "grep -aE 'dex2oat64: .*--compilation-reason=bg-dexopt' $O/logcat1.txt > $O/dex2oat.txt && ! grep -avE -- ' -j$n( |\$)' $O/dex2oat.txt"
chk "... and compiles what the app's profile names ($(tr '\n' ' ' < $O/code-rested.txt))" "grep -qx 'work \[status=speed-profile\] \[reason=bg-dexopt\]' $O/code-rested.txt"
chk "... an app compiled whole keeps its code" "grep -q '^whole \[status=speed\]' $O/code-rested.txt"
chk "the next start compiles nothing and plans the job" "! grep -aq 'artd *: Running dex2oat' $L && grep -q 'JOB #1000/$JOB' $O/job-restart.txt"
chk "... the app runs the code of its profile ($(tr '\n' ' ' < $O/maps.txt))" "grep -q 'base.odex' $O/maps.txt"
chk "no dexopt failed" "! grep -aqE 'ArtService: (Fatal error|Unexpected package-level exception|Failed to dexopt)' $O/logcat1.txt $L"
world_end

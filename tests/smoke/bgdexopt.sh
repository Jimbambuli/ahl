#!/bin/bash
# Smoke test "bgdexopt": an app gets its code as on a device: verified at the install, used (its own process saves the profile), then the desktop's user is away on mains power,
# and JobScheduler alone starts ART Service's background dexopt, which compiles what the profile names (speed-profile). It stops when the user is back and goes on at the next rest.
# The desktop is deskfake.py's (logind: LockedHint), without UPower: mains power. The first rest takes the product's whole time, 5 to 6 minutes; the second is shortened by ActivityManager's idle-maintenance.
# The app is installed for arm64: the dexopt of x86_64's own apps with a profile is dexopt.sh's.
# usage: bgdexopt.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $0)/world.sh; world_init "$1" "$2"
W=io.github.jimbambuli.ahl.work S=io.github.jimbambuli.ahl.split JOB=27873780
mkfifo $O/desk.ctl
python3 -I $B/deskfake.py gnome $O/bus < $O/desk.ctl > $O/deskfake.log 2>&1 & DF=$!
exec 7> $O/desk.ctl
await 5 grep -q '^session ' $O/deskfake.log
export DBUS_SYSTEM_BUS_ADDRESS=$(sed -n 's/^system //p' $O/deskfake.log) DBUS_SESSION_BUS_ADDRESS=$(sed -n 's/^session //p' $O/deskfake.log)
world_start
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
id=$(sh package install-create -r 2>> $O/install.txt | sed -n 's/.*\[\([0-9]*\)\].*/\1/p')
for a in split split_de split_extra; do sh package install-write -S $(stat -c %s $B/$a.apk) $id $a.apk - < $B/$a.apk >> $O/install.txt 2>&1; done
sh package install-commit $id >> $O/install.txt 2>&1
sh package compile -m speed -f $S >> $O/install.txt 2>&1   # as an earlier version of AHL installed it
{ echo "work $(code $W)"; echo "whole $(code $S)"; } > $O/code-installed.txt
dumpsys jobscheduler > $O/jobs.txt 2>&1; job > $O/job-planned.txt
# used: opened again and again, until its methods are warm and the process saves the profile by itself (ProfileSaver, 40 s at least)
start work $W/.Main; T0=$SECONDS; n=1
until has_prof $W || [ $((SECONDS - T0)) -ge 150 ]; do sh activity start-activity -W -f 0x10008000 -n $W/.Main >> $O/cmd.txt 2>&1; n=$((n + 1)); done
echo "work $(prof $W) after $((SECONDS - T0)) s, $n times opened" > $O/prof.txt; sh package dump $W | grep -m1 primaryCpuAbi >> $O/prof.txt
job > $O/job-active.txt; echo "before the rest $(passes)" > $O/passes.txt

# the user goes: the app stays open, as it was left
echo lock true >&7; T0=$SECONDS; await 390 passed 1; echo "rest 1: $(passes) after $((SECONDS - T0)) s" >> $O/passes.txt
A=$(world_pids '^/apex/com.android.art/bin/artd'); kill -STOP $A; echo "artd $A" >> $O/cmd.txt   # held, so that the user's return finds the job at work however fast the machine
echo lock false >&7; T0=$SECONDS; await 20 stopped 1; echo "back: $(stops) stopped after $((SECONDS - T0)) s" >> $O/passes.txt
kill -CONT $A; await 60 over 1; { echo "back $(passes)"; job; } > $O/job-back.txt; echo "work $(code $W)" > $O/code-back.txt
await 20 eval 'dumpsys power | grep -q mWakefulness=Awake'; sleep 5   # (JobScheduler has heard of it: SCREEN_ON is a broadcast)
echo lock true >&7; T0=$SECONDS; await 20 eval 'dumpsys power | grep -q mWakefulness=Asleep'; sleep 5; sh activity idle-maintenance >> $O/cmd.txt 2>&1; await 120 passed 2; echo "rest 2: $(passes) after $((SECONDS - T0)) s" >> $O/passes.txt
await 120 over 2; sleep 2; job > $O/job-done.txt
{ echo "work $(code $W)"; echo "whole $(code $S)"; } > $O/code-rested.txt
echo lock false >&7; sleep 2
cp $L $O/logcat1.txt; cp $O/broker.log $O/broker1.log
WKEEP=1 world_stop
WH=$H world_start   # the next start, on the same data
{ echo "work $(code $W)"; echo "whole $(code $S)"; } > $O/code-restart.txt
await 60 grep -aq 'broker: serving /' $O/broker.log; await 30 eval '[ -n "$(job)" ]'; job > $O/job-restart.txt
start again $W/.Main; sleep 2; p=$(world_pids "^$W\$" | head -1); grep -oE '/oat/[^ ]*base\.(odex|vdex|art)$' /proc/$p/maps | sort -u > $O/maps.txt
world_stop
exec 7>&-; kill $DF 2>/dev/null; wait $DF 2>/dev/null

chk "after the install apps without a profile are verified, not compiled ($(tr '\n' ' ' < $O/code-installed.txt))" \
  "grep -qx 'work \[status=verify\] \[reason=install\]' $O/code-installed.txt && grep -q '^whole \[status=speed\]' $O/code-installed.txt"
chk "the product's values: on mains power Android is idle 5 minutes after its display went off, on battery AOSP's 31 ($(grep -h 'ic_dit_' $O/jobs.txt | tr -s ' \n' ' '))" \
  "grep -q 'ic_dit_inactivity_idle_stable_power_threshold_ms=300000' $O/jobs.txt && grep -q 'ic_dit_inactivity_idle_threshold_ms=1860000' $O/jobs.txt && grep -q 'ic_dit_idle_window_slop_ms=60000' $O/jobs.txt"
chk "ART Service's job is AOSP's: daily, idle, charging; at the active desktop only the idleness is missing" \
  "grep -q 'PERIODIC: interval=+1d0h0m0s0ms' $O/job-planned.txt && grep -q 'Requires: charging=true batteryNotLow=true deviceIdle=true' $O/job-planned.txt && grep -q '^    Satisfied constraints: CHARGING BATTERY_NOT_LOW' $O/job-active.txt && grep -q '^    Unsatisfied constraints:.* IDLE' $O/job-active.txt && grep -qx 'before the rest 0' $O/passes.txt"
chk "the used app's process, of an app for arm64, saved its profile by itself ($(tr -s ' \n' ' ' < $O/prof.txt))" "grep -qE '^work [1-9][0-9]* after' $O/prof.txt && grep -q 'primaryCpuAbi=arm64-v8a' $O/prof.txt"
chk "the user is away, the app still open: 5 to 6 minutes later JobScheduler starts the background dexopt by itself ($(tr '\n' ',' < $O/passes.txt))" "awk '/^rest 1: 1 / {t = \$5} END {exit !(t >= 299 && t <= 375)}' $O/passes.txt"
chk "the user is back: the job stops at once and is planned again" "grep -qE '^back: 1 stopped after [0-5] s' $O/passes.txt && grep -q '^back 1\$' $O/job-back.txt && grep -q 'JOB #1000/$JOB' $O/job-back.txt"
chk "... at the next rest it runs again" "grep -qE '^rest 2: 2 ' $O/passes.txt"
chk "... and compiles what the app's profile names ($(tr '\n' ' ' < $O/code-rested.txt))" "grep -qx 'work \[status=speed-profile\] \[reason=bg-dexopt\]' $O/code-rested.txt"
chk "... an app compiled whole keeps its code" "grep -q '^whole \[status=speed\]' $O/code-rested.txt"
chk "... done, the job waits for the next day" "grep -qE 'Run time: earliest=\+[0-9]+h' $O/job-done.txt"
chk "the next start keeps the code of all of them, compiles nothing, and plans the job" "cmp -s $O/code-rested.txt $O/code-restart.txt && ! grep -aq 'artd *: Running dex2oat' $L && grep -q 'JOB #1000/$JOB' $O/job-restart.txt"
chk "... the app runs the code of its profile ($(tr '\n' ' ' < $O/maps.txt))" "grep -q 'base.odex' $O/maps.txt"
chk "no dexopt failed" "! grep -aqE 'ArtService: (Fatal error|Unexpected package-level exception|Failed to dexopt)' $O/logcat1.txt $L"
world_end

#!/bin/bash
# Smoke test "startkilled": an app that is ended right after its activity was started, before ActivityManagerService looked at the running apps again, is not taken for one in the
# foreground any more (else what it may do "only while in use" stays allowed). WindowManager's thread, which has that look made, is held until the app has ended.
# usage: startkilled.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.dev
world_start; install_apks $B/dev.apk
U=$(sh package list packages -U $P | grep -oE 'uid:[0-9]+' | cut -d: -f2)
# yes: the clipboard may be read now, which the app is given "only while in use" (as the location is; an operation of no permission)
used() { sh appops start $P READ_CLIPBOARD >> $O/ops.txt 2>&1; local g=$(sh appops get $P READ_CLIPBOARD 2>&1); echo "$g" >> $O/ops.txt; sh appops stop $P READ_CLIPBOARD >> $O/ops.txt 2>&1
  case $g in *running*) echo yes;; *foreground*) echo no;; *) echo "?";; esac; }
since() { tail -n +$((NL + 1)) $L; }
main() { NL=$(wc -l < $L); sh activity start-activity -f 0x18000000 -n $P/.Main --es url "$1" >> $O/start.txt 2>&1; }   # COMMANDS of devtest

sh appops set $P READ_CLIPBOARD foreground > $O/ops.txt 2>&1; S0=$(used)
main 4000,finish; await 20 eval "since | grep -q 'input_focus: .Focus entering.*$P/'"; S1=$(used)
await 20 eval "since | grep -q 'wm_on_destroy_called:.*$P'"; sleep 7; S2=$(used)
# (7 s: AppOps lets an app that was in front settle for 5.) Its process is still there: the start needs no other thread. The app closes its activity and ends itself
NL=$(wc -l < $L); python3 -I $B/holdthread.py $BW android.display $L "am_uid_stopped: $U\$" > $O/hold.txt 2>&1 & HP=$!
await 5 grep -q '^held' $O/hold.txt; main finish,20,kill; wait $HP; sleep 2; S3=$(used); since > $O/held.txt
main 6000; await 20 eval "since | grep -q 'input_focus: .Focus entering.*$P/'"; S4=$(used); sh activity force-stop $P; await 10 eval "since | grep -q 'am_uid_stopped: $U\$'"; sleep 1; S5=$(used)
world_stop
chk "an access given only while in use: before its start $S0, in front $S1, in the background $S2" "[ $S0$S1$S2 = noyesno ]"
chk "the app ended after its start and before the next look at the running apps ($(tr '\n' ' ' < $O/hold.txt))" "grep -q ^released $O/hold.txt && grep -q 'wm_set_resumed_activity:.*$P/.Main' $O/held.txt && grep -q 'am_uid_stopped: $U\$' $O/held.txt"
chk "... it may not any more ($S3); in front again it may ($S4), ended by the system not ($S5)" "[ $S3$S4$S5 = noyesno ]"
world_end

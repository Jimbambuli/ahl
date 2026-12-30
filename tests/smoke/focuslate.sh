#!/bin/bash
# Smoke test "focuslate": the desktop tells an app's window active when the app has started its next one already: the word is held while that one has no window, and made up for
# when it ends without one, takes too long, or the user goes to another window meanwhile. The device world with a test desktop session (world.sh); wintest's First starts Slow at its first frame.
# usage: focuslate.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.win; Q=io.github.jimbambuli.ahl.hello
world_start; install_apks $B/win.apk $B/hello.apk
drive() { python3 -I $B/appdrive.py $O $L $O $T/own/bin/fakein "$@" >> $O/drive.txt 2>&1; }
app() { dumpsys window | grep -m1 -oE 'mFocusedApp=.*' | grep -oE '[a-z.]+/[A-Za-z.]+'; }
# go NAME ARGS: First with Slow; its log since then in NAME.txt; the tasks in A (First's) and S (Slow's). The broker's thread that reads the desktop's words is held until Slow is made, not with FREE=1
go() { local n=$1; shift; NL=$(wc -l < $L); NB=$(wc -l < $O/broker.log); rm -f $O/hold-$n.txt; HP=
  [ -n "$FREE" ] || { python3 -I $B/holdthread.py $BW desktop-tasks $L 'WINT slow created' > $O/hold-$n.txt 2>&1 & HP=$!; await 5 grep -q '^held' $O/hold-$n.txt; }; sh activity start-activity -f 0x18000000 -n $P/.First "$@" > $O/start-$n.txt 2>&1
  [ -z "$HP" ] || wait $HP; await 10 created; S=$(since | grep -a 'WINT slow created' | tail -1 | grep -oE '[0-9]+$'); A=$((S - 1)); }
since() { tail -n +$((NL + 1)) $L; }
created() { since | grep -q 'WINT slow created'; }
told() { since | grep -q "broker: focus $1\$"; }   # TASK
over() { sh activity force-stop $P > /dev/null 2>&1; sleep 1.5; }
# the broker has heard of First's window being active, and after Slow was made, before Slow's window
order() { tail -n +$((NB + 1)) $O/broker.log | awk -v a=$A -v s=$S '$0 ~ "desktop tasks: focus " a "$" && !w {f = 1} $0 ~ "desktop tasks: shown " s "$" {w = 1} END {exit !f}'; }
# how often First became Android's resumed activity in front again after Slow's start
again() { since | awk '/wm_create_activity:.*win\/\.Slow/ {c = 1} c && /wm_set_resumed_activity:.*win\/\.First/ {n++} END {print n + 0}'; }

go late --ei ms 500; await 15 told $S; sleep 1; since > $O/late.txt
N1=$(again); E1=$(app); over
FREE=1 go plain --ei after 1500 --ei ms 300; await 10 told $S; sleep 1; since > $O/plain.txt; NP=$(again); EP=$(app); over
go gone --ei ms 500 --ez end true; await 15 eval "since | grep -q 'wm_finish_activity:.*win/.Slow'"; sleep 2; since > $O/gone.txt; E2=$(app); over
# (12 s: started this early, WindowManager may show the first window only with the second one, or after 5 s: BLASTSyncEngine)
go never --ei ms 12000; await 10 told $A; sleep 1.7; E3=$(app); order; OR3=$?; since | grep -q "broker: shown $S\$"; W3=$?; since > $O/never.txt; over
start hello $Q/.Main; waitfor "HELLO window focus true" 30; drive $Q minimize:1; sleep 1   # no window of Android's active: a start beside an active one is not the user's
go user --ei ms 12000; await 10 told $A; drive $Q minimize:0; H=$(since | grep -oE 'broker: focus [0-9]+' | tail -1 | awk '{print $3}'); since | grep -q "broker: shown $S\$"; W4=$?
sleep 1.2; E4=$(app); await 15 eval "since | grep -q 'broker: shown $S\$'"; sleep 1.5; KT=$(since | grep -oE 'broker: focus [0-9]+' | tail -1 | awk '{print $3}'); E5=$(app); since > $O/user.txt; SU=$S
over; drive $Q minimize:0; sleep 1; NL=$(wc -l < $L)
# the broker's thread that judges starts is held from before the start of Slow until the broker has given its window the focus, as the desktop said
sh activity start-activity -f 0x18000000 -n $P/.Busy > $O/start-busy.txt 2>&1; await 15 eval "since | grep -q 'WINT busy created'"; sleep 1
SB=$(since | grep -a 'WINT busy created' | tail -1 | grep -oE '[0-9]+$')
python3 -I $B/holdthread.py $BW desktop-tasks-t $L 'wm_set_resumed_activity:.*win/\.Slow,setFocusedTask' > $O/hold.txt 2>&1; told $SB; LATE=$?
sleep 3; E6=$(app); KB=$(since | grep -oE 'broker: focus [0-9]+' | tail -1 | awk '{print $3}'); since > $O/busy.txt
NH=$(awk '/wm_set_resumed_activity:.*win\/\.Slow,setFocusedTask/ {f = 1} f && /wm_set_resumed_activity:.*ahl\.hello\/\.Main/ {n++} END {print n + 0}' $O/busy.txt)
over; drive $Q minimize:1; sleep 1
# an app opens a second window at its start; its first one opens maximized, as it was last, and draws later for it
sh activity start-activity -W -f 0x18000000 -n $P/.Older > $O/start-last.txt 2>&1; sleep 1; drive $P maximize:1; sleep 2; over
older() { NL=$(wc -l < $L); sh activity start-activity -f 0x18000000 -n $P/.Older "${@:2}" > $O/start-$1.txt 2>&1; await 15 eval "since | grep -q 'WINT newer created'"
  A=$(since | grep -a 'WINT older created' | tail -1 | grep -oE '[0-9]+$'); S=$(since | grep -a 'WINT newer created' | tail -1 | grep -oE '[0-9]+$')
  await 10 eval "since | grep -q 'broker: shown $A\$'"; await 10 eval "since | grep -q 'broker: shown $S\$'"; sleep 2; since > $O/$1.txt; }
line() { grep -nE "$2" $O/$1.txt | head -1 | cut -d: -f1; }
ms() { grep -E "$2" $O/$1.txt | head -1 | awk '{split($2, t, "[:.]"); print ((t[1] * 60 + t[2]) * 60 + t[3]) * 1000 + t[4]}'; }
older first --ei ms 300; S7=$S; E7=$(app); KF=$(grep -oE 'broker: focus [0-9]+' $O/first.txt | tail -1 | awk '{print $3}'); W1=$(line first "broker: shown $A\$"); W2=$(line first "broker: shown $S\$")
WAIT=$(grep -oE "task $A: waits for its restored size" $O/first.txt | head -1); over
older slow --ei ms 6000; T1=$(($(ms slow "broker: shown $S\$") - $(ms slow 'WINT newer created')))
over
# a window started behind the one the user clicked in
NL=$(wc -l < $L); sh activity start-activity -W -f 0x18000000 -n $P/.Front > $O/start-front.txt 2>&1; A=$(since | grep -a 'WINT front created' | tail -1 | grep -oE '[0-9]+$'); await 10 told $A; sleep 1
drive $P fake:at,100,200,sleep,100,btn,272,1,sleep,50,btn,272,0; await 10 eval "since | grep -q 'WINT newer created'"; S=$(since | grep -a 'WINT newer created' | tail -1 | grep -oE '[0-9]+$')
await 10 eval "since | grep -q 'broker: shown $S\$'"; SH=$?; sleep 2; since > $O/behind.txt; E8=$(app); KB2=$(grep -oE 'broker: focus [0-9]+' $O/behind.txt | tail -1 | awk '{print $3}'); AW=$(grep -c "broker: state $S.*away" $O/behind.txt)
world_stop
chk "the desktop's word for the first window comes after the next one's start, before its window (twice)" "[ $OR3 = 0 ] && [ $W4 = 1 ]"
chk "... the window before does not come over the starting one ($N1 times in front again); the new one has the focus (${E1:-none})" "[ $N1 = 0 ] && [ '$E1' = $P/.Slow ]"
chk "a window started by the active one comes to the front at once: the one before is not in front again ($NP times), the new one has the focus (${EP:-none})" "[ $NP = 0 ] && [ '$EP' = $P/.Slow ]"
chk "... the new one ends without a window: the focus is the first one's (${E2:-none})" "[ '$E2' = $P/.First ]"
chk "... the new one shows no window for 12 s: the focus is the first one's within 2 s (${E3:-none})" "[ $W3 = 1 ] && [ '$E3' = $P/.First ]"
chk "... the user goes to another window meanwhile (task ${H:-none}): the focus is there 1.2 s later (${E4:-none})" "[ '$H' != '$A' ] && [ '$E4' = $Q/.Main ]"
chk "... and in the end where the desktop's is (task ${KT:-none}: ${E5:-none})" "[ '$E5' = \"\$([ '$KT' = '$SU' ] && echo $P/.Slow || echo $Q/.Main)\" ]"
chk "an app's next start is judged after the desktop has shown its window active ($(tr '\n' ' ' < $O/hold.txt))" "grep -q ^released $O/hold.txt && [ $LATE = 0 ]"
chk "... it does not take the focus from that window (the desktop: task ${KB:-none}, Slow's ${SB:-none}): ${E6:-none}, the other window in front again $NH times" "[ -n '$SB' ] && [ '$KB' = '$SB' ] && [ '$E6' = $P/.Slow ] && [ $NH = 0 ]"
chk "an app's second window is shown after its first one, which draws later (${WAIT:-no wait})" "[ -n '$WAIT' ] && [ ${W1:-0} -gt 0 ] && [ ${W2:-0} -gt ${W1:-0} ]"
chk "... it stays in front (the desktop: task ${KF:-none}, the second one's $S7): ${E7:-none}" "[ -n '$S7' ] && [ '$KF' = '$S7' ] && [ '$E7' = $P/.Newer ]"
chk "... a first one whose app stands still for 6 s does not hold it that long ($T1 ms after its start)" "[ ${T1:-9999} -gt 0 ] && [ $T1 -le 1700 ]"
chk "a window started behind another one (setLaunchTaskBehind) is shown, not minimized, and that one stays in front (the desktop: task ${KB2:-none}, it is ${A:-none}): ${E8:-none}" "[ $SH = 0 ] && [ $AW = 0 ] && [ -n '$A' ] && [ '$KB2' = '$A' ] && [ '$E8' = $P/.Front ]"
world_end

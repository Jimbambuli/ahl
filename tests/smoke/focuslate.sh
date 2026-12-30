#!/bin/bash
# Smoke test "focuslate": the desktop tells an app's window active when the app has started its next one already: the word is held while that one has no window, and made up for
# when it ends without one, takes too long, or the user goes to another window meanwhile. The device world with a test desktop session (world.sh); wintest's First starts Slow at its first frame.
# usage: focuslate.sh TREE OUTDIR    exit 0 if all checks hold (OUTDIR/summary.txt)
. $(dirname $(readlink -f $0))/world.sh; world_init "$1" "$2" desktop -- "$@"
P=io.github.jimbambuli.ahl.win; Q=io.github.jimbambuli.ahl.hello
world_start; install_apks $B/win.apk $B/hello.apk
drive() { python3 -I $B/appdrive.py $O $L $O $T/own/bin/fakein "$@" >> $O/drive.txt 2>&1; }
app() { dumpsys window | grep -m1 -oE 'mFocusedApp=.*' | grep -oE '[a-z.]+/[A-Za-z.]+'; }
# go NAME ARGS: First with Slow; its log since then in NAME.txt; the tasks in A (First's) and S (Slow's)
go() { local n=$1; shift; NL=$(wc -l < $L); sh activity start-activity -f 0x18000000 -n $P/.First "$@" > $O/start-$n.txt 2>&1
  await 15 created; S=$(since | grep -a 'WINT slow created' | tail -1 | grep -oE '[0-9]+$'); A=$((S - 1)); }
since() { tail -n +$((NL + 1)) $L; }
created() { since | grep -q 'WINT slow created'; }
told() { since | grep -q "broker: focus $1\$"; }   # TASK
over() { sh activity force-stop $P > /dev/null 2>&1; sleep 1.5; }
# the first event is Slow's start, the second the desktop's word for First, the third Slow's window
order() { since | awk -v a=$A -v s=$S '/wm_create_activity:.*win\/\.Slow/ {c = 1} $0 ~ "broker: focus " a "$" && c && !w {f = 1} $0 ~ "broker: shown " s "$" {w = 1} END {exit !f}'; }
# how often First became Android's resumed activity in front again after Slow's start
again() { since | awk '/wm_create_activity:.*win\/\.Slow/ {c = 1} c && /wm_set_resumed_activity:.*win\/\.First/ {n++} END {print n + 0}'; }

go late --ei ms 500; await 10 told $S; sleep 1; since > $O/late.txt
order; OR1=$?; N1=$(again); E1=$(app); over
go gone --ei ms 500 --ez end true; sleep 2; since > $O/gone.txt; order; OR2=$?; E2=$(app); over
go never --ei ms 5000; await 5 told $A; sleep 1.7; E3=$(app); order; OR3=$?; since | grep -q "broker: shown $S\$"; W3=$?; sleep 5; since > $O/never.txt; over
start hello $Q/.Main; waitfor "HELLO window focus true" 30; drive $Q minimize:1; sleep 1   # no window of Android's active: a start beside an active one is not the user's
go user --ei ms 2500; await 5 told $A; drive $Q minimize:0; H=$(since | grep -oE 'broker: focus [0-9]+' | tail -1 | awk '{print $3}'); since | grep -q "broker: shown $S\$"; W4=$?
sleep 1.2; E4=$(app); sleep 2.5; KT=$(since | grep -oE 'broker: focus [0-9]+' | tail -1 | awk '{print $3}'); E5=$(app); since > $O/user.txt
world_stop
chk "the desktop's word for the first window comes after the next one's start, before its window (four times)" "[ $OR1$OR2$OR3 = 000 ] && [ $W4 = 1 ]"
chk "... the window before does not come over the starting one ($N1 times in front again); the new one has the focus (${E1:-none})" "[ $N1 = 0 ] && [ '$E1' = $P/.Slow ]"
chk "... the new one ends without a window: the focus is the first one's (${E2:-none})" "[ '$E2' = $P/.First ]"
chk "... the new one shows no window for 5 s: the focus is the first one's within 2 s (${E3:-none})" "[ $W3 = 1 ] && [ '$E3' = $P/.First ]"
chk "... the user goes to another window meanwhile (task ${H:-none}): the focus is there 1.2 s later (${E4:-none})" "[ '$H' != '$A' ] && [ '$E4' = $Q/.Main ]"
chk "... and in the end where the desktop's is (task ${KT:-none}: ${E5:-none})" "[ '$E5' = \"\$([ '$KT' = '$S' ] && echo $P/.Slow || echo $Q/.Main)\" ]"
world_end

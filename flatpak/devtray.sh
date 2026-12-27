#!/bin/bash
# devtray.sh OUTDIR SMOKEDIR ID BRANCH: (devcase.sh tray, in its session with KWin and KDE's portal) two worlds beside a tray that also says when Plasma would show
# its own icon for AHL (trayhost.py): one without a window (ahl boot), one that opens AHL Settings, whose window then closes. Each stays until the portal lists AHL as a background app; then «Quit AHL».
export LANG=en_US.UTF-8 LANGUAGE=en; unset LC_ALL LC_MESSAGES; O=$1 S=$2 ID=$3 BR=$4 TT=$1/tray.txt; rm -f $O/close-want $O/close-done $O/steps.txt $O/quit-done $O/tray.in
until_() { local n=$1; shift; for i in $(seq $((n * 10))); do "$@" && return 0; sleep 0.1; done; echo "not within $n s: $*"; return 1; }
n() { grep -c "$1" $TT; }
more() { [ $(n "$1") -gt $2 ]; }
alone() { [ "$(flatpak ps --columns=instance,application | awk -v a=$ID '$2 == a' | grep -vc "^$(cat $O/instance)")" = 0 ]; }   # no instance but the test's
until_ 60 [ -e $O/tray-want ]; rm -f $O/tray-want
mkfifo $O/tray.in; : > $TT; python3 -I $S/trayhost.py $ID $O/instance < $O/tray.in >> $TT 2>&1 & exec 5> $O/tray.in
until_ 10 grep -q '^tray' $TT; sleep 11   # the test's own instance is in the portal's list
for w in boot settings; do
  echo "phase world $w" >> $TT; i=$(n '^registered') l=$(n '^left')
  a=(boot); [ $w = boot ] || a=(--uri io.github.jimbambuli.ahl.settings)
  echo "started $(date +%s.%N)" >> $O/steps.txt
  timeout 150 flatpak run --user --branch=$BR --env=AHL_LOGS=verbose --command=ahl $ID "${a[@]}" > $O/start-$w.txt 2>&1 5>&-; echo "world $w: started rc $?" >> $O/steps.txt
  until_ 20 more '^registered' $i
  [ $w = boot ] || { sleep 6; touch $O/close-want; until_ 60 [ -e $O/close-done ]; }
  sleep 12; tail -1 <(grep '^listed' $TT) | awk '{exit !($3 > 1)}' && echo "world $w: background" >> $O/steps.txt
  e=$(n '^end'); echo menu >&5; until_ 20 more '^end' $e; echo "click Quit AHL" >&5
  until_ 60 more '^left' $l; t=$(date +%s%N)
  until_ 30 alone && echo "after $w: the last instance ended $(( ($(date +%s%N) - t) / 1000000 )) ms after the icon" >> $O/steps.txt && echo "world $w: ended" >> $O/steps.txt
  sleep 12; awk -v w="phase world $w" '/^phase world/ {o = $0 == w; a = 0} o && /^left/ {a = 1} a && /^plasma/ {if ($3 == "shown") s = $2; else if (s != "") {t += $2 - s; s = ""}} END {printf "after '$w': Plasma shows its own icon for %.1f s%s\n", t, s == "" ? "" : " and on"}' $TT >> $O/steps.txt
done
exec 5>&-; touch $O/quit-done

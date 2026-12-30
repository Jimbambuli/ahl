# start.sh: (source.sh, in a D-Bus session of its own) AHL Settings started and ended
. $IN/distribution.sh; . $IN/desktop.sh
run || bad=1; front ahl.settings; run stop; left
kill $W; exit $bad

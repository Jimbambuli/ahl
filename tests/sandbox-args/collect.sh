#!/bin/bash
# collect.sh OUT: a case's records as three files: calls, files (what the scripts made in the data directory) and forks
cd "$1" || exit 1
# (process numbers in names, which every process more would change)
plain() { sed -E 's/\bahl-[0-9]+\b/ahl-PID/g; s/(AHL-)[0-9]+(\.scope)/\1PID\2/g; s/^(box\.sh|ahl): //'; }
for f in $(ls *.[0-9]* *.out 2> /dev/null | LC_ALL=C sort -V); do case $f in *.out) echo "== ${f%.out}: said"; cat $f;; *) cat $f;; esac; done | plain > calls
plain < tree > files
{ [ ! -e forks.world ] || echo "world $(($(< forks.world) - $(wc -l < sleeps)))"; cat forks.[!w]*; } 2> /dev/null | LC_ALL=C sort > forks

#!/bin/bash
# collect.sh OUT: a case's records as three files: calls, files (what the scripts made in the data directory) and forks
cd "$1" || exit 1
# (process numbers in names, which every process more would change; what each start draws, and the number of the world's content, whose hash is another program's)
plain() { sed -E 's/\bahl-[0-9]+\b/ahl-PID/g; s/(AHL-)[0-9]+(\.scope)/\1PID\2/g; s/^(box\.sh|ahl): //; s/(AHL_WEBVIEW_ADDRESS[= ])[0-9a-f]+/\1ADDRESS/; s/^(props\.txt: .*(incremental=|\/))[0-9a-f]{16}/\1CONTENT/'; }
# (the world starts programs beside each other: those of a name by what they were started with)
for f in $(ls *.[0-9]* 2> /dev/null | grep ^world | while read -r f; do echo "${f%.*} $(plain < $f | sha256sum | cut -c1-16) $f"; done | LC_ALL=C sort | cut -d' ' -f3) \
  $(ls *.[0-9]* *.out 2> /dev/null | grep -v ^world | LC_ALL=C sort -V); do case $f in *.out) echo "== ${f%.out}: said"; cat $f;; *) cat $f;; esac; done | plain > calls
[ ! -e set ] || { echo '== world: properties set'; LC_ALL=C sort -u set; } >> calls
plain < tree > files
{ [ ! -e forks.world ] || echo "world $(($(< forks.world) - $(wc -l < sleeps)))"; cat forks.[!w]*; } 2> /dev/null | LC_ALL=C sort > forks

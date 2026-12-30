#!/bin/bash
# outside.sh TREE OUTDIR [WORD]: what is outside the world's sandbox (`ahl` and its parts) changes nothing but its own, whatever the world has put in its data directory:
# at each path that both use a link to a file, to a directory or to nothing, a pipe and a directory with files, left there by a world before this start or put there
# while it runs; and whatever it asks for. The desktop's folders that are above AHL's data or the home, and the terminal of a command. The command line is the tree's, the world a stand-in (outside.py) in a sandbox with the data directory as the world has it.
# WORD: only the cases whose name has it. Needs bwrap, python3
T=$(readlink -f $1) O=$2; mkdir -p $O; O=$(readlink -f $O); : > $O/summary.txt; ok=0
SELF=$(dirname "$(readlink -f "$0")")
X=$(mktemp -d /tmp/ahl-out.XXXXXX)   # (a socket's path is short)
trap 'pkill -KILL -f "$X/" ; rm -rf --one-file-system $X' EXIT
mkdir -p $X/tree/{broker,data,own/bin,bin}
cp $T/data/version $X/tree/data/; cp $T/broker/dbus-names $X/tree/broker/; ln -s $(readlink -f $T/own)/bin/ahl $X/tree/own/bin/ahl
BOX=$(PATH=$T/bin:$PATH command -v bwrap); PATH=$X/tree/bin:$PATH
# in the place of bwrap: of the buses' filter only the sockets; a command in the world is answered by nobody; of the world its stand-in, which writes where the world does
cat > $X/tree/bin/bwrap <<E
#!/bin/bash
CASE=\${AHL_HOME%/d}   # (the world gets few variables)
case " \$* " in
  *" /proxy "*) for a; do case \$a in */bus/*) python3 -I -c 'import socket, sys; socket.socket(socket.AF_UNIX).bind(sys.argv[1])' \$a;; esac; done; exec sleep 60;;
  *" sandbox am "*) [ "\$AHL_HOME" = $X/t/d ] || exit 68   # (the sandbox itself, in it what looks at the terminal)
    a=(); for w; do [ "\$w" != /app/ahl/own/bin/ahl ] || break; a+=("\$w"); done; exec $BOX "\${a[@]}" python3 -I -c "\$(cat $SELF/terminal.py)";;
  *" backup-box "*) exec $BOX "\$@";;
esac
# what is above the data: with the mounts the world gets
[[ \$AHL_HOME != $X/f/* ]] || { a=(); while [ \$# -gt 0 ]; do case "\$1 \$3" in "--bind $X/f"*|"--ro-bind $X/f"*) a+=("\$1" "\$2" "\$3"); shift 2;; esac; shift; done
  exec $BOX --ro-bind / / --dev /dev --proc /proc "\${a[@]}" --die-with-parent python3 -I $SELF/outside.py $X/f/music folders; }
exec $BOX --ro-bind / / --dev /dev --proc /proc --bind \$AHL_HOME \$AHL_HOME --bind \$CASE \$CASE --ro-bind \$CASE/mine \$CASE/mine --die-with-parent python3 -I $SELF/outside.py \$CASE
E
printf '#!/bin/bash\n[ "$3" != document ] || { [ "$4" = w1 ] && echo $CASE/picked.tar; exit; }\nexit 1\n' > $X/tree/own/bin/ahl_desktop
printf '#!/bin/bash\nexec sleep 1\n' > $X/tree/own/bin/ahl_splash
chmod +x $X/tree/bin/bwrap $X/tree/own/bin/ahl_{desktop,splash}
ID=io.github.Jimbambuli.AHL; A=$X/tree/own/bin/ahl
unset DISPLAY AHL_TREE AHL_CLI DBUS_SESSION_BUS_ADDRESS AHL_COMMAND AHL_RUN; export WAYLAND_DISPLAY=none DBUS_SYSTEM_BUS_ADDRESS=unix:path=/nonexistent AHL_START_S=5

# the user's own, with a file by each name that is written, moved or removed in some directory of AHL's
NAMES="broker.log broker.log.1 message.log splash.log update.log buses.log restore.log shell-start.log shell-shutdown.log a.b.log a.b.log.1 splash splash.last update version restart
  backup backup.new uninstall quit alive.lock cmd.lock next.lock start.lock broker.lock layout layout.new updates updates.new check.1 check.new app-config app-config.new ahl_desktop_key
  $ID.desktop $ID.a.b.desktop $ID.desktop.new session location ahl.sock shell.sock broker.sock work ready moved f"
PLACES="log log/broker.log log/message.log log/splash.log log/update.log log/buses.log log/restore.log log/shell-start.log log/a.b.log log/debug
  run run/splash run/splash.last run/update run/version run/restart run/backup run/uninstall run/quit run/hung run/work run/menu run/menu/applications run/menu/applications/$ID.a.b.desktop
  run/autostart run/autostart/$ID.desktop run/bus run/bus/session run/sock run/sock/ahl.sock run/sock/shell.sock run/alive.lock run/cmd.lock run/next.lock run/check.fifo run/check.1
  run/update.fifo run/jdwp run/jdwp/a.b shell shell/broker.sock broker broker/system broker/system/app-config broker/system/app-config.new broker/system/package_cache broker.lock start.lock
  layout layout.new updates updates.new backup backup.new restore restore/ready restore/moved earlier-1 reg reg/a dalvik-cache apps apps/a.b apps/a.b/ce apps/a.b/ce/cache storage keychain links"
mine() {   # DIR: made, all of it
  local n; mkdir -p $1/dir/{applications,oat,cache,code_cache,ce/cache,system/package_cache,broker/system,run/sock,log,reg/a/oat,apps/a.b/ce/cache,sock,menu,autostart,bus}
  for n in $NAMES; do echo "mine $n" > $1/dir/$n; done
  for n in applications/$ID.a.b.desktop oat/f cache/f code_cache/f ce/cache/f system/app-config system/package_cache/f broker/system/app-config log/broker.log log/a.b.log run/splash reg/a/oat/f apps/a.b/ce/cache/f; do
    echo "mine $n" > $1/dir/$n; done
  echo mine > $1/file
}
seen() { (cd $1 && find . -printf '%p %y %m %s %n %l\n' | sort; find . -type f -exec sha256sum {} + | sort -k2) 2>&1; }
chk() { local r="ok    "; [ "$2" = 0 ] || { r="FAIL  " ok=1; }; echo "$r $1" | tee -a $O/summary.txt; }

one() {   # WHEN PLACE KIND ASKED: exit status 0: nothing of the user's changed and no command hung. What it did: $O/cases/NAME
  local n="$1 ${2//\//_} $3 $4"; n=${n// /-}; local f; export CASE=$X/c/$n; local C=$CASE l=$O/cases/$n.txt r
  export AHL_HOME=$C/d HOME=$C/mine/home XDG_RUNTIME_DIR=$C/x AHL_DESKTOP_DATA=$C/mine/data AHL_AUTOSTART=$C/mine/autostart
  mkdir -p $C/d/{run,log,reg/a/oat,broker/system/package_cache,apps/a.b/ce/cache,shell,dalvik-cache,storage/0} $C/x $C/mine/{home,data/applications,autostart}
  echo "AHL 0.9.9 device world" > $C/d/layout; echo x > $C/d/log/a.b.log; mine $C/mine; echo "$1 $2 $3 $4" > $C/plan
  [ $1 != before ] || python3 -I $SELF/outside.py $C put
  seen $C/mine > $C/seen
  { for c in "start a.b" "debug a.b" "list" "stop"; do
      timeout -k 1 40 $A $c < /dev/null; r=$?; echo "== ahl $c: $r"; [ $r -lt 124 ] || { echo "HANGS: $c"; break; }
    done
    [ "$4" != purge ] || for i in $(seq 100); do [ -e $C/d ] || break; sleep 0.1; done
    python3 -I $SELF/outside.py $C wait; } > $l 2>&1
  cat $C/said >> $l 2> /dev/null; for f in $C/d.outside/log/broker.log $C/d/log/broker.log; do [ -f $f ] && tail -20 $f >> $l; done
  seen $C/mine | diff $C/seen - > $C/diff; r=$?; cat $C/diff >> $l; ! grep -q '^HANGS' $l || r=1
  grep -q '^served' $C/said 2> /dev/null || echo "NOT SERVED" >> $l
  [ -e $C/picked.tar ] && echo "backup made" >> $l
  chmod -R u+rwX $C; rm -rf --one-file-system $C; return $r
}
export -f one mine seen; export A X O SELF ID NAMES
mkdir $O/cases 2> /dev/null; rm -f $O/cases/*
cases() {
  local k p
  for k in file dir none pipe full; do for p in $PLACES; do echo "before $p $k restart"; echo "during $p $k clear-cache"; done; done
  for k in path twice long purge word link; do echo "during run/sock $k $k"; done
}
cases | { [ -z "$3" ] && cat || grep -e "$3"; } > $O/all.txt
xargs -P ${OUTSIDE_JOBS:-6} -L 1 bash -c 'one "$@" || echo "$*"' - < $O/all.txt > $O/bad.txt 2> $O/errors.txt
for k in before during; do for t in file dir none pipe full; do n=$(grep -c "^$k .* $t \(restart\|clear-cache\)$" $O/all.txt)
  [ $n = 0 ] || { b=$(grep "^$k .* $t \(restart\|clear-cache\)$" $O/bad.txt | cut -d' ' -f2 | sort | tr '\n' ' '); chk "$k the start, $n places, $(case $t in file) echo "links to a file";; dir) echo "links to a directory";; none) echo "links to nothing";; pipe) echo pipes;; full) echo "directories with files";; esac)${b:+: $b}" ${#b}; }; done; done
for k in path twice long purge word link; do grep -q " $k$" $O/all.txt && { grep -q " $k$" $O/bad.txt; chk "what the world asks for: $k" $((1 - $?)); }; done
if [ -z "$3" ] || [ "$3" = folders ]; then   # one with the data in it, one with the home in it and one with a link to the data; and one that is a folder like others
  F=$X/f; mkdir -p $F/docs/real $F/up/home $F/links $F/music; ln -s ../docs/real $F/links/to
  (export HOME=$F/up/home XDG_RUNTIME_DIR=$F/x AHL_HOME=$F/links/to/d AHL_DESKTOP_DATA= AHL_AUTOSTART= XDG_DOCUMENTS_DIR=$F/docs XDG_DOWNLOAD_DIR=$F/up XDG_PICTURES_DIR=$F/links XDG_MUSIC_DIR=$F/music
    mkdir -p $XDG_RUNTIME_DIR; timeout 40 $A start a.b < /dev/null) > $O/folders.txt 2>&1
  L=$F/links/to/d.outside/log/broker.log; cat $F/music/said $L >> $O/folders.txt 2> /dev/null
  chk "a folder above the data, the home or a link to them is not the world's: $(grep '^could' $F/music/said 2> /dev/null | tr '\n' ';')" $([ -s $F/music/said ] && ! grep -q '^could' $F/music/said; echo $?)
  chk "... and the log says which ($(grep -c 'is not shared with Android' $L))" $([ "$(grep 'is not shared with Android' $L | grep -oE '\((documents|downloads|pictures)\)' | sort -u | wc -l)" = 3 ]; echo $?)
fi
if [ -z "$3" ] || [ "$3" = terminal ]; then
  C=$X/t; mkdir -p $C/{d,x,mine/home}; echo "before x none-such restart" > $C/plan
  export AHL_HOME=$C/d HOME=$C/mine/home XDG_RUNTIME_DIR=$C/x AHL_DESKTOP_DATA= AHL_AUTOSTART=
  at_tty() { timeout 60 python3 -I -c 'import os, pty, sys; sys.exit(os.waitstatus_to_exitcode(pty.spawn(sys.argv[1:])))' "$@" < /dev/null; }
  at_tty $A shell x > $O/tty-shell.txt 2>&1; at_tty $A list > $O/tty-list.txt 2>&1; timeout 60 $A shell x < /dev/null > $O/no-tty.txt 2>&1
  chk "a command at the terminal has its input and output, and types nothing into it ($(tr -d '\r' < $O/tty-shell.txt | grep ^terminal))" $(tr -d '\r' < $O/tty-shell.txt | grep -qx 'terminal 11 typed EPERM pasted EPERM'; echo $?)
  chk "... one that needs none has none ($(tr -d '\r' < $O/tty-list.txt | grep ^terminal))" $(tr -d '\r' < $O/tty-list.txt | grep -qx 'terminal 00 none'; echo $?)
  chk "... nor one that is not at one ($(grep ^terminal $O/no-tty.txt))" $(grep -qx 'terminal 00 none' $O/no-tty.txt; echo $?)
  timeout 60 $A stop > /dev/null 2>&1
fi
# (that the cases are what they say: the stand-in served, and one asked for its backup by the desktop's document)
[ -n "$3" ] || { n=$(grep -L 'NOT SERVED' $O/cases/*.txt | wc -l); chk "in $n of $(wc -l < $O/all.txt) cases the world served" $(( n * 10 < $(wc -l < $O/all.txt) * 8 )); }
exit $ok

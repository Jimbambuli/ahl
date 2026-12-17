#!/bin/bash
# Smoke test "rpcrace": a client that goes away while it sets up its RPC session ends its session, never the broker
# (AHL 8.3 §5: the end of a session). A process connects each of its session's connections on its own (20 for its calls,
# 20 for the calls into it); killed meanwhile (ActivityManagerService ends a process that has just started), the broker's
# server finds connections of a session whose client is gone. rpcrace.py is such a client at the shell's socket, 25
# times each way: a connection for the server's calls that takes no data (the server's init on it fails for certain), and
# a process killed with its connections half set up. Each time the session ends, the broker serves the next one, and
# at the end it is the same process and runs a command (frameworks-native-0036). And a client that breaks the protocol of
# the reference counts on the server's binder (released while a oneway call on it waits for its turn, then released
# again by nothing, called, or left with the call waiting): each ended its session, not the broker (frameworks-native-0037).
# And a process that knows a session's id without being its client: its connections for that session are refused in
# both directions, the session's own process adds them (frameworks-native-0038, AHL 8.3 §5: only the session's process),
# for the server's calls no more than a direction has (16 + 4; frameworks-native-0041).
# And a session that holds a binder of one of the broker's Java services when the server ends it on the thread of a
# connection being set up (the client gone, or a connection closed before its init; also while the threads of its other
# connections end it at the same time): what a shell command that ends early does to the broker. That thread releases the Java binder, so it has to be one of the Java VM's (frameworks-native-0039).
# usage: rpcrace.sh TREE OUTDIR    natively (the part): the world as apk-starter's sandbox (world.sh), the steps in it
#        rpcrace.sh in OUTDIR      inside the world's sandbox, beside the broker (Flatpak: flatpak/devcase.sh, case rpcrace)
#        rpcrace.sh check OUTDIR   the checks, appended to OUTDIR/summary.txt; exit 0 if all hold
N=25
mode=$1

if [ "$mode" = in ]; then
  O=$2; B=/app/ahl/broker; . $B/layout.sh; ahl_layout $AHL_HOME
  exec > $O/in.txt 2>&1
  for i in $(seq 1200); do grep -q 'broker: serving /' $O/broker.log && break; sleep 0.1; done
  sh() { timeout 120 bash $B/box.sh am cmd cmd "$@"; }
  exec 9> $AHL_RUN/cmd.lock; flock -s 9   # a command's lock as box.sh am holds it: the broker stays while no app runs (ahl.DeviceLife)
  broker() { for p in /proc/[0-9]*; do case "$(readlink $p/exe)" in */system/bin/app_process64) tr '\0' ' ' < $p/cmdline 2>/dev/null | grep -q 'ahl.D broker' && echo ${p#/proc/};; esac; done | head -1; }
  sh package list packages android > $O/cmd-before.txt 2>&1
  echo "before $(broker)" > $O/race.txt
  python3 -I $(dirname $0)/rpcrace.py $AHL_RUN/sock/shell.sock $N $RPCRACE_WAYS >> $O/race.txt 2>&1   # RPCRACE_WAYS: only these ways (to show one alone)
  echo "python $?" >> $O/race.txt
  # not a check: what a further connection of a session costs at the broker (rpcrace.py dial), wall clock in ms
  python3 -I $(dirname $0)/rpcrace.py $AHL_RUN/sock/shell.sock 2 dial 19 > $O/dial.txt 2>&1
  # The pid a native service's call carries to a client outside every app sandbox: the service's pid as the broker sees it,
  # but never for a client whose own pid, in a pid namespace of its own, is that number (the client would take the call
  # for its own). Natively only: the client makes its pid namespace itself, which a Flatpak's sandbox does not allow.
  rm -f $O/callerpid.txt
  if [ ! -e /.flatpak-info ]; then G=$(pgrep -f '^/system/bin/gpuservice' | head -1); echo "gpu $G" > $O/callerpid.txt
    for p in $G $(( G + 1 )); do timeout 60 python3 -I $(dirname $0)/rpcrace.py $AHL_RUN/sock/shell.sock 1 callerpid gpu $p >> $O/callerpid.txt 2>&1; done
  fi
  sh package list packages android > $O/cmd-after.txt 2>&1
  echo "after $(broker)" >> $O/race.txt
  : > $O/in-done; exit 0
fi

if [ "$mode" = check ]; then
  O=$2; ok=0
  chk() { if eval "$2"; then echo "ok   $1" >> $O/summary.txt; else echo "FAIL $1" >> $O/summary.txt; ok=1; fi; }
  chk "the broker runs a command before the clients (cmd package)" "grep -qx 'package:android' $O/cmd-before.txt"
  chk "$N times a connection for the server's calls that takes no data: its session ended, the next one served" "[ \$(grep -c '^gone [0-9]*: session ended served\$' $O/race.txt) = $N ]"
  chk "... the server's init failed on each and ended only that connection (libbinder's log)" "[ \$(grep -ac 'RpcServer: Could not add a connection for calls to the client of a session' $O/logcat.txt) -ge $N ]"
  chk "$N times a process killed with its session's connections half set up: the next session served" "[ \$(grep -c '^killed [0-9]*: signal 9 served\$' $O/race.txt) = $N ]"
  chk "$N times a binder of the server released while a oneway call on it waits, then released by nothing: the session ended, the next one served" "[ \$(grep -c '^zero [0-9]*: session ended served\$' $O/race.txt) = $N ]"
  chk "$N times ... then called: the session ended, the next one served" "[ \$(grep -c '^unsent [0-9]*: session ended served\$' $O/race.txt) = $N ]"
  chk "$N times a binder of the server released with a oneway call on it still waiting for its turn: the session ended, the next one served" "[ \$(grep -c '^pending [0-9]*: session ended served\$' $O/race.txt) = $N ]"
  chk "... each of these was told and ended that session only (libbinder's log)" "[ \$(grep -ac 'requested decStrong for [0-9]* of 0. Terminating' $O/logcat.txt) -ge $N ] && [ \$(grep -ac 'Call on a binder the far side released' $O/logcat.txt) -ge $N ] && [ \$(grep -ac 'Binder released by the far side with 1 oneway calls waiting' $O/logcat.txt) -ge $N ]"
  chk "$N times further connections of a session, for its calls and for the server's: taken from its own process, refused from another one that knows its id; the session lives on" "[ \$(grep -c '^other [0-9]*: own process: taken taken, another process: refused refused, session alive served\$' $O/race.txt) = $N ]"
  chk "$N times 25 connections for the server's calls from the session's own process: 20 taken (16 + 4, AHL 8.3 §5), 5 refused; the session lives on" "[ \$(grep -c '^full [0-9]*: taken 20 refused 5, session alive served\$' $O/race.txt) = $N ]"
  chk "... each of those refusals told (libbinder's log)" "[ \$(grep -ac 'RpcServer: Connection for calls to the client of a session that has 20 of them refused' $O/logcat.txt) -ge $(( 5 * N )) ]"
  chk "... each refusal told (libbinder's log)" "[ \$(grep -ac 'RpcServer: Connection of pid [0-9]* for the session of pid [0-9]* refused' $O/logcat.txt) -ge $(( 2 * N )) ]"
  chk "$N times a session that holds a Java service's binder, ended on a connection for the server's calls that takes no data: the next one served" "[ \$(grep -c '^heldgone [0-9]*: session ended served\$' $O/race.txt) = $N ]"
  chk "$N times ... ended on a connection for the client's calls closed before its init: the next one served" "[ \$(grep -c '^heldclosed [0-9]*: session ended served\$' $O/race.txt) = $N ]"
  chk "$N times ... with 8 further connections for its calls, whose threads end it at the same time: the next one served" "[ \$(grep -c '^heldjoined [0-9]*: session ended served\$' $O/race.txt) = $N ]"
  if [ -e $O/callerpid.txt ]; then G=$(sed -n 's/^gpu //p' $O/callerpid.txt)
    chk "a native service's call (gpuservice, pid $G for the broker) to a client outside the app sandboxes carries the service's pid; to a client whose own pid in its pid namespace is that number, pid 0" \
      "[ -n '$G' ] && grep -qE '^callerpid: own $(( G + 1 )) caller $G uid [0-9]+\$' $O/callerpid.txt && grep -qE '^callerpid: own $G caller 0 uid [0-9]+\$' $O/callerpid.txt"
  fi
  chk "the client's rounds all went through" "grep -qx 'python 0' $O/race.txt"
  chk "the broker is the same process afterwards and runs a command" "[ -n \"\$(sed -n 's/^before //p' $O/race.txt)\" ] && [ \"\$(sed -n 's/^before //p' $O/race.txt)\" = \"\$(sed -n 's/^after //p' $O/race.txt)\" ] && grep -qx 'package:android' $O/cmd-after.txt"
  chk "no abort of the server (libbinder), no crash of the broker" "! grep -aq 'server state must already be initialized\|Fatal signal.*app_process\|>>> /system/bin/app_process64 <<<\| F libbinder' $O/logcat.txt"
  sed 's/^/info /' $O/race.txt | grep -v ' served$' >> $O/summary.txt
  sed 's/^/info /' $O/dial.txt >> $O/summary.txt
  exit $ok
fi

# natively: the world as apk-starter's sandbox (world.sh), the steps inside it beside the broker
. $(dirname $0)/world.sh; world_init "$1" "$2"
rm -f $O/in-done
WORLD_MAX_S=240 world_start --setenv AHL_WORLD_IN "bash /app/ahl/broker/rpcrace.sh in $O"
for i in $(seq 2400); do [ -e $O/in-done ] && break; kill -0 $BW 2>/dev/null || break; sleep 0.1; done
world_stop
bash $B/rpcrace.sh check $O || ok=1
world_end

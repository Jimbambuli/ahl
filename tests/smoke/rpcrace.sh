#!/bin/bash
# Smoke test "rpcrace": a client that goes away or breaks the protocol while setting up its RPC session ends its own session, never the broker.
# rpcrace.py plays it at the shell's socket: vanished connections, killed half-set-up processes, reference-count breaks on the server's binder, session-id misuse (frameworks/native rpc-client-gone-while-connecting, rpc-session-ends-within-a-command, rpc-connections-on-demand, rpc-death-notices, rpc-root-object-without-the-lock), and sessions holding a Java service binder ended on a connection thread (must be a Java VM thread).
# usage: rpcrace.sh TREE OUTDIR    natively (the part): the world as ahl's sandbox (world.sh), the steps in it
#        rpcrace.sh in OUTDIR      inside the world's sandbox, beside the broker
#        rpcrace.sh check OUTDIR   the checks, appended to OUTDIR/summary.txt; exit 0 if all hold
N=25
mode=$1

if [ "$mode" = in ]; then
  O=$2; B=/app/ahl/broker; . $B/layout.sh; ahl_layout $AHL_HOME
  exec > $O/in.txt 2>&1
  . $(dirname $(readlink -f $0))/serving.sh; await_serving $O/broker.log
  sh() { timeout 120 /app/ahl/own/bin/ahl sandbox am cmd cmd "$@"; }
  exec 9> $AHL_OUTSIDE/cmd.lock; flock -s 9   # a command's lock as ahl sandbox am holds it: the broker stays while no app runs (ahl.DeviceLife)
  broker() { for p in /proc/[0-9]*; do case "$(readlink $p/exe)" in */system/bin/app_process64) tr '\0' ' ' < $p/cmdline 2>/dev/null | grep -q 'ahl.D broker' && echo ${p#/proc/};; esac; done | head -1; }
  sh package list packages android > $O/cmd-before.txt 2>&1
  echo "before $(broker)" > $O/race.txt
  python3 -I $(dirname $0)/rpcrace.py $AHL_RUN/sock/shell.sock $N $RPCRACE_WAYS >> $O/race.txt 2>&1   # RPCRACE_WAYS: only these ways (to show one alone)
  echo "python $?" >> $O/race.txt
  # not a check: what a further connection of a session costs at the broker (rpcrace.py dial), wall clock in ms
  python3 -I $(dirname $0)/rpcrace.py $AHL_RUN/sock/shell.sock 2 dial 19 > $O/dial.txt 2>&1
  # what a native service's oneway call (its command's result) names as caller to a client outside every app sandbox: its uid and, as the kernel's binder, no pid
  rm -f $O/callerpid.txt
  G=$(pgrep -f '^/system/bin/gpuservice' | head -1); echo "gpu $G" > $O/callerpid.txt
  for p in $G $(( G + 1 )); do timeout 60 python3 -I $(dirname $0)/rpcrace.py $AHL_RUN/sock/shell.sock 1 callerpid gpu $p >> $O/callerpid.txt 2>&1; done
  # a native service's process (gpuservice's uid) adds services: a new name, then those the broker serves itself (a system service, AHL's, a stand-in, one made when first asked for)
  timeout 60 python3 -I $(dirname $0)/rpcrace.py /dev/socket/hal-gpu.sock 1 replace ahl.smoke activity ahl.audio_devices installd ahl.thread_priority > $O/replace.txt 2>&1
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
  chk "$N times a binder of the server released by nothing: ignored, its count as before; the session ended with its last release" "[ \$(grep -c '^zero [0-9]*: answered, then session ended served\$' $O/race.txt) = $N ]"
  chk "$N times a binder of the server released with a oneway call on it still waiting for its turn: the call kept it, had its turn, the session ended with it" "[ \$(grep -c '^pending [0-9]*: answered, then session ended served\$' $O/race.txt) = $N ]"
  chk "$N times a binder of the server called after its release: the session ended, the next one served" "[ \$(grep -c '^unheld [0-9]*: held answered, released, the root answered, then session ended served\$' $O/race.txt) = $N ]"
  chk "... each of those calls told (libbinder's log)" "[ \$(grep -ac 'Unknown binder address or non-local binder, not address' $O/logcat.txt) -ge $N ]"
  chk "$N times oneway calls behind one that never comes, 16 of 1 MB: the session ended, the next one served" "[ \$(grep -c '^hoard [0-9]*: session ended served\$' $O/race.txt) = $N ]"
  chk "$N times 16 of 250 descriptors: the session ended, the next one served" "[ \$(grep -c '^hoardfds [0-9]*: session ended served\$' $O/race.txt) = $N ]"
  chk "$N times further connections of a session, for its calls and for the server's: taken from its own process, refused from another one that knows its id; the session lives on" "[ \$(grep -c '^other [0-9]*: own process: taken taken, another process: refused refused, session alive served\$' $O/race.txt) = $N ]"
  chk "$N times 25 connections for the server's calls from the session's own process: 20 taken (16 + 4), 5 refused; the session lives on" "[ \$(grep -c '^full [0-9]*: taken 20 refused 5, session alive served\$' $O/race.txt) = $N ]"
  chk "... each of those refusals told (libbinder's log)" "[ \$(grep -ac 'RpcServer: Connection for calls to the client of a session that has 20 of them refused' $O/logcat.txt) -ge $(( 5 * N )) ]"
  chk "... each refusal told (libbinder's log)" "[ \$(grep -ac 'RpcServer: Connection of pid [0-9]* for the session of pid [0-9]* refused' $O/logcat.txt) -ge $(( 2 * N )) ]"
  chk "$N times a session that holds a Java service's binder, ended on a connection for the server's calls that takes no data: the next one served" "[ \$(grep -c '^heldgone [0-9]*: session ended served\$' $O/race.txt) = $N ]"
  chk "$N times ... ended on a connection for the client's calls closed before its init: the next one served" "[ \$(grep -c '^heldclosed [0-9]*: session ended served\$' $O/race.txt) = $N ]"
  chk "$N times ... with 8 further connections for its calls, whose threads end it at the same time: the next one served" "[ \$(grep -c '^heldjoined [0-9]*: session ended served\$' $O/race.txt) = $N ]"
  if [ -e $O/callerpid.txt ]; then G=$(sed -n 's/^gpu //p' $O/callerpid.txt)
    chk "a native service's oneway call (gpuservice, pid $G for the broker) to a client outside the app sandboxes: its uid, no pid, whatever the client's own pid" \
      "[ -n '$G' ] && grep -qE '^callerpid: own $(( G + 1 )) caller 0 uid [1-9][0-9]* oneway 1\$' $O/callerpid.txt && grep -qE '^callerpid: own $G caller 0 uid [1-9][0-9]* oneway 1\$' $O/callerpid.txt"
  fi
  chk "a native service's process adds a service of a new name, but replaces none of the broker's own ($(tr '\n' ',' < $O/replace.txt | cut -c1-300))" \
    "grep -qx 'replace ahl.smoke: status 0 exception 0' $O/replace.txt && [ \$(grep -cE '^replace (activity|ahl.audio_devices|installd|ahl.thread_priority): status 0 exception -1\$' $O/replace.txt) = 4 ]"
  chk "the client's rounds all went through" "grep -qx 'python 0' $O/race.txt"
  chk "the broker is the same process afterwards and runs a command" "[ -n \"\$(sed -n 's/^before //p' $O/race.txt)\" ] && [ \"\$(sed -n 's/^before //p' $O/race.txt)\" = \"\$(sed -n 's/^after //p' $O/race.txt)\" ] && grep -qx 'package:android' $O/cmd-after.txt"
  chk "no abort of the server (libbinder), no crash of the broker" "! grep -aq 'server state must already be initialized\|Fatal signal.*app_process\|>>> /system/bin/app_process64 <<<\| F libbinder' $O/logcat.txt"
  sed 's/^/info /' $O/race.txt | grep -v ' served$' >> $O/summary.txt
  sed 's/^/info /' $O/dial.txt >> $O/summary.txt
  exit $ok
fi

# natively: the world as ahl's sandbox, the steps inside it beside the broker
. $(dirname $0)/world.sh; world_init "$1" "$2"
rm -f $O/in-done
WORLD_MAX_S=240 world_start --setenv AHL_WORLD_IN "bash /app/ahl/broker/rpcrace.sh in $O"
for i in $(seq 2400); do [ -e $O/in-done ] && break; kill -0 $BW 2>/dev/null || break; sleep 0.1; done
world_stop
bash $B/rpcrace.sh check $O || ok=1
world_end

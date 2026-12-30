#!/bin/bash
# Smoke test "id": identity of an app's processes on the device world (idtest): the uid as each way of asking answers it in app and isolated processes, two processes of one app (calling uid/pid, callback, death notification), session handover by SCM_RIGHTS, a session written by another process is refused and its connection ended (frameworks/native rpc-hooks), a forked child cannot use its parent's session, the WebView renderer crashing and restarting.
# Recorded, not checked: what pidfd_getfd gives the app of the sandbox' pid 1 (ZF1).
# usage: id.sh TREE OUTDIR    exit 0 if all hold (OUTDIR/summary.txt; OUTDIR/id.txt: the app's lines)
. $(dirname $0)/world.sh; world_init "$1" "$2"
P=io.github.jimbambuli.ahl.idtest
world_start
install_apks $B/idtest.apk; U=$(uidof $P)
HN=ahl-id-host-$$   # an abstract socket of the app, to which a process outside the world (this user's, as the broker) connects
timeout 200 python3 -I -c 'import socket, sys, time; s = socket.socket(socket.AF_UNIX)
while s.connect_ex("\0" + sys.argv[1]): time.sleep(0.1)
time.sleep(190)' $HN & HP=$!
start id $P/.Main --es host $HN
# (an app in a network namespace of its own is not to be reached from outside by an abstract name: the process outside is one in that namespace)
if own_network; then kill $HP; await 30 eval 'IP=$(world_pids "^$P\$" | head -1); [ -n "$IP" ]'
  timeout 200 nsenter -t $IP -U --preserve-credentials -n python3 -I -c 'import socket, sys, time; s = socket.socket(socket.AF_UNIX)
while s.connect_ex("\0" + sys.argv[1]): time.sleep(0.1)
time.sleep(190)' $HN & HP=$!; fi
waitfor 'System.err: ID inherit main afterwards' 150 || echo "no end in 150 s" >> $O/drive.txt
kill $HP 2> /dev/null; world_stop
sed -n 's/.*System.err: \(ID .*\)/\1/p' $O/logcat.txt > $O/id.txt   # the world's logcat: also what a forked child of the app wrote
v() { sed -n "$1" $O/id.txt | head -1; }
here() { sed -n "s/.*system zygote: $P$1 uid [0-9]* seq [0-9]* forked by AOSP.s zygote as pid $2, here \([0-9]*\) ([0-9]* ms)\$/\1/p" $O/broker.log | tail -1; }   # PROCESS-SUFFIX INNER -> the pid here
MAIN=$(v 's/^ID uid app pid \([0-9]*\) .*/\1/p'); TWO=$(v 's/^ID b2 main pid .*, two: caller .*, own pid \([0-9]*\) .*/\1/p')
THREE=$(v 's/^ID thief three: caller .*, own pid \([0-9]*\) .*/\1/p'); HM=$(here '' $MAIN); H3=$(here :three $THREE)
echo "pids main $MAIN here $HM two $TWO three $THREE here $H3 uid $U" > $O/pids.txt
chk "ran to the end" "grep -q '^ID done' $O/id.txt && ! grep -q 'FAILED' $O/id.txt"
# the Android uid through Process.myUid, Os.getuid and libc; system call, file owner and /proc are the user's (named deviation)
chk "uid in the app process: Android uid for Process.myUid, Os.getuid, getuid, geteuid" "[ -n '$U' ] && grep -qE '^ID uid app pid [0-9]+ Process.myUid=$U Os.getuid=$U getuid=$U geteuid=$U ' $O/id.txt"
chk "uid in the isolated process: its own isolated uid likewise" "grep -qE '^ID iso: caller uid $U pid $MAIN, own pid [0-9]+ Process.myUid=(99[0-9]{3}) Os.getuid=\\1 getuid=\\1 geteuid=\\1 ' $O/id.txt"
# SO_PEERCRED (LocalSocket.getPeerCredentials, ZygoteConnection): only the world is the system; a peer nobody knows is not (CTS CVE_2024_34720)
chk "peer credentials: the broker reads as the system, a peer of the app as the app" "grep -qE '^ID peers .* own=$U pipe=e88 broker=1000\$' $O/id.txt"
chk "peer credentials: a socket without a peer, a process outside the world at the app's abstract socket: not the system" "grep -qE '^ID peers unconnected=-1 outside=9999 ' $O/id.txt"
chk "setresuid: EPERM for another uid, as on a device, its own granted; in the app and in its isolated process" "grep -qE '^ID uid app pid .* set-root=-1 set-own=0' $O/id.txt && grep -qE '^ID iso: .* set-root=-1 set-own=0' $O/id.txt"
chk "B2: the second process sees the app's uid and the caller's pid" "[ -n '$MAIN' ] && [ -n '$TWO' ] && [ $MAIN != $TWO ] && grep -qE '^ID b2 main pid $MAIN, two: caller uid $U pid $MAIN, own pid $TWO Process.myUid=$U ' $O/id.txt"
chk "B2: callback from the second process with its pid" "grep -q '^ID b2 callback from uid $U pid $TWO\$' $O/id.txt && grep -q '^ID b2 two: callback answered by pid $MAIN\$' $O/id.txt"
chk "B2: a descriptor to the second process" "grep -q '^ID b2 fd two: read id-fd-$MAIN\$' $O/id.txt"
chk "B2: its end: death notification, then DeadObjectException" "grep -q '^ID b2 death notification after' $O/id.txt && grep -q '^ID b2 call after its end: DeadObjectException' $O/id.txt"
chk "a session handed on (SCM_RIGHTS) ends with its connector: the holder sees the end on all" "grep -qE '^ID scm got [1-9][0-9]* descriptors from pid $TWO ' $O/id.txt && grep -qE '^ID scm after the connector.s end:.* [0-9]+=eof' $O/id.txt && ! grep -qE '^ID scm after the connector.s end:.*=open' $O/id.txt"
# a live process' session's descriptors in another process: what that one writes is refused
chk "a live session's descriptors handed on: the holder writes to them" "grep -qE '^ID thief got [1-9][0-9]* descriptors from pid $THREE ' $O/id.txt && grep -qE '^ID thief wrote from pid $MAIN: [0-9]+=1' $O/id.txt"
chk "... the broker refuses the data of a process that is not the session's (pids here: $HM, $H3) and ends the connection" "[ -n '$HM' ] && [ -n '$H3' ] && grep -aq 'RPC connection of pid $H3: data written by pid $HM refused' $O/logcat.txt && ! grep -q '^ID thief three afterwards: answered' $O/id.txt"
chk "a forked child cannot use its parent's session (EBADF as AOSP after fork), the parent's goes on" "grep -qE '^ID inherit child pid [0-9]+ java.lang.RuntimeException: Bad file descriptor' $O/id.txt && grep -qE '^ID scm child pid [0-9]+ java.lang.RuntimeException: Bad file descriptor' $O/id.txt && grep -q '^ID inherit main afterwards memstate pid ' $O/id.txt && grep -qa 'RpcSession can not be used after fork' $O/log/*.log $O/logcat.txt"
chk "WebView: the renderer crashed, a new WebView got a new one" "grep -q '^ID web renderer of page 1 gone, crashed true' $O/id.txt && grep -q '^ID web page 2 finished' $O/id.txt && [ \$(grep -cE 'system zygote: .* isolated uid 99[0-9]{3} of $P ' $O/broker.log) -ge 2 ]"
cat $O/id.txt
world_end

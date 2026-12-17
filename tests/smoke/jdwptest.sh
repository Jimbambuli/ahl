# Smoke test "jdwp" (sourced by pkg.sh): the debug way (AHL 8.3 §6.3, ahl.Jdwp): apk-starter --debug starts an app with
# android:debuggable waiting for a debugger, whose JDWP reaches it through the socket the command names (the JDWP
# handshake and two commands of a debugger, no adb, no jdb needed); an app without android:debuggable is refused and its
# sandbox has no JDWP control socket. Results in $O/summary.txt.
ok=0
chk() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1   ($2)"; ok=1; fi >> $O/summary.txt; }
rm -f $O/summary.txt
P=io.github.jimbambuli.ahl.st DP=io.github.jimbambuli.ahl.stdbg B=$T/broker BL=$AHL_HOME/log/broker.log
L=$APPSLOG/$P.log DL=$APPSLOG/$DP.log
new() { wc -l < $1 2> /dev/null || echo 0; }
since() { tail -n +$(($2 + 1)) $1 2> /dev/null; }
swait() { for i in $(seq $(($4 * 10))); do since $1 $2 | grep -qaE "$3" && return 0; sleep 0.1; done; echo "timeout: $3"; return 1; }
$CLI $B/st.apk > $O/install.txt 2>&1; swait $L 0 "ST create" 20
$CLI --install $B/st_dbg.apk >> $O/install.txt 2>&1
# --- an app without android:debuggable: refused, nothing started, no JDWP in its sandbox
r=0; $CLI --debug $P > $O/nodebug.txt 2>&1 || r=$?
chk "--debug of an app that is not debuggable: refused" '[ $r != 0 ] && grep -q "is not debuggable" $O/nodebug.txt'
U=$(sed -n "s/^package:$P uid:\([0-9]*\).*/\1/p" <($CLI shell cmd package list packages -U 2>/dev/null))
chk "... its sandbox has no JDWP control socket" '[ -n "$U" ] && [ ! -e $AHL_HOME/run/sock/$U.jdwp ] && ! grep -q "jdwp: process $P " $BL'
# --- the debuggable app: waits, its socket takes a debugger, then it runs
n=$(new $DL); r=0; timeout 60 $CLI --debug $DP > $O/debug.txt 2>&1 || r=$?
S=$(sed -n "s/^JDWP of $DP (it waits for a debugger): //p" $O/debug.txt)
chk "--debug of a debuggable app: its JDWP socket" '[ $r = 0 ] && [ -S "$S" ] && grep -q "jdwp: process $DP pid" $BL'
DU=$(sed -n "s/^package:$DP uid:\([0-9]*\).*/\1/p" <($CLI shell cmd package list packages -U 2>/dev/null))
chk "... its sandbox has the control socket, served by the broker" '[ -n "$DU" ] && [ -S $AHL_HOME/run/sock/$DU.jdwp ]'
sleep 3
chk "... it waits for the debugger" '! since $DL $n | grep -q "ST create"'
python3 -I - "$S" > $O/jdwp.txt 2>&1 <<'PY'
import socket, struct, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.settimeout(20); s.connect(sys.argv[1])
s.sendall(b"JDWP-Handshake")
h = b""
while len(h) < 14: h += s.recv(14 - len(h))
print("handshake", h.decode())
def get(k):
    b = b""
    while len(b) < k: b += s.recv(k - len(b))
    return b
def cmd(i, cs, c):   # the reply to command i; packets of the VM before it (its events: flags 0) are skipped
    s.sendall(struct.pack(">IIBBB", 11, i, 0, cs, c))
    while True:
        n, rid, flags, err = struct.unpack(">IIBH", get(11))
        d = get(n - 11)
        if flags == 0x80 and rid == i: return rid, flags, err, d
rid, flags, err, d = cmd(1, 1, 1)   # VirtualMachine.Version
ln = struct.unpack(">I", d[:4])[0]
print("version reply", rid, hex(flags), err, d[4:4 + ln].decode(errors="replace").splitlines()[0])
rid, flags, err, d = cmd(2, 1, 9)   # VirtualMachine.Resume
print("resume reply", rid, hex(flags), err)
import time; time.sleep(5); s.close()
PY
chk "... a debugger attaches over it: the JDWP handshake and VirtualMachine.Version answered by ART" 'grep -q "^handshake JDWP-Handshake" $O/jdwp.txt && grep -q "^version reply 1 0x80 0 " $O/jdwp.txt && grep -q "^resume reply 2 0x80 0" $O/jdwp.txt'
chk "... then it runs" 'swait $DL $n "ST create" 30'
chk "the debugger's socket goes with the process" '$CLI $DP -- --es cmd kill > /dev/null 2>&1; for i in $(seq 100); do [ -e "$S" ] || break; sleep 0.1; done; [ ! -e "$S" ]'
cat $O/summary.txt
[ $ok = 0 ]

#!/bin/bash
# appnet.sh [speed]: the apps' network (rust/appnet) without a world: the program, apps with the zygote's own steps (tests/appnet.c), a computer with services on localhost, on
# all addresses and at an abstract socket, and another one in its network, all in network namespaces of its own. speed: what it costs, beside the computer's own programs.
# Needs gcc, python3, unshare, ip, setpriv; built before: cargo build -p appnet --bins --examples (CARGO_TARGET_DIR)
[ -n "$APPNET_NET" ] || exec env APPNET_NET=1 unshare --map-user=1000 --map-group=1000 --keep-caps -nm --mount-proc -pf --kill-child bash "$0" "$@"
R=$(cd "$(dirname "$0")/.." && pwd -P); B=${CARGO_TARGET_DIR:-$R/rust/target}/${APPNET_BUILD:-debug}; FAILED=0
D=$(mktemp -d /tmp/ahl-appnet.XXXX); export HOME=$D XDG_RUNTIME_DIR=$D
trap 'kill $(jobs -p) $P 2> /dev/null; rm -rf --one-file-system $D' EXIT
is() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; FAILED=1; fi; }
until_there() { local i; for ((i = 0; i < 100; i++)); do grep -q "$1" $2 2> /dev/null && return; sleep 0.05; done; echo "no \"$1\" in $2"; return 1; }
[ -x $B/appnet ] && [ -x $B/examples/door ] || { echo "$B: appnet and its example door are not built"; exit 1; }
gcc -O2 -pthread -o $D/app $R/tests/appnet.c || exit 1

# the computer, and another one: v0 192.0.2.1 - v1 192.0.2.9
ip link set lo up; unshare -n sleep 1000 & LAN=$!; sleep 0.2
ip link add v0 type veth peer name v1 netns $LAN || exit 1
lan() { nsenter -t $LAN -n "$@"; }
ip addr add 192.0.2.1/24 dev v0; ip addr add 192.0.2.2/24 dev v0; ip addr add 2001:db8::1/64 dev v0 nodad; ip link set v0 up
lan ip addr add 192.0.2.9/24 dev v1; lan ip addr add 2001:db8::9/64 dev v1 nodad; lan ip link set v1 up; lan ip link set lo up
ip neigh add 192.0.2.66 lladdr 02:00:00:00:00:66 dev v0; ip route add default via 192.0.2.9
echo "0 2147483647" > /proc/sys/net/ipv4/ping_group_range 2> /dev/null
python3 -I $R/tests/appnet-services.py computer > $D/computer & lan python3 -I $R/tests/appnet-services.py lan > $D/lan &
until_there ready $D/computer && until_there ready $D/lan || exit 1

# as in the world: no capability in its user namespace, and none by an exec
plain() { exec setpriv --bounding-set -all --inh-caps -all --ambient-caps -all -- "$@"; }
program() { (plain $B/appnet $D/sock) 2>> $D/log & P=$!; disown; until_there "serves" $D/log; }
door() { (plain $B/examples/door $D/sock ${2:-10001} $1 $D/$1.sock); }   # NAME [UID[s]]
app() { local n=$1; shift; door $n $AS && (plain $D/app $D/$n.sock "$@"); }
: > $D/log; program || exit 1
app other server > $D/other 2>&1 & until_there serves $D/other || { cat $D/other $D/log; exit 1; }

if [ "$1" = speed ]; then
  cost() { awk '{print $14 + $15}' /proc/$P/stat; }
  for i in 1 2 3; do echo "computer's own: $( (plain $D/app - speed))"; c=$(cost); echo "app:            $(app speed$i speed), the program's CPU $(($(cost) - c)) ticks"; done
  grep -E 'VmRSS|VmHWM' /proc/$P/status; exit
fi

app rules rules > $D/rules 2>&1; r() { grep -qxF "$1" $D/rules; }
refused="Connection refused"
for a in "127.0.0.1 7001" "127.0.1.1 7002" "127.0.0.1 7002" "0.0.0.0 7002" "::ffff:127.0.0.1 7001" "::1 7003" "::1 7004" ":: 7003"; do is "a service of the computer: tcp $a refused" 'r "tcp $a: $refused"'; done
is "nobody there: tcp refused" 'r "tcp 127.0.0.1 7999: $refused"'
for a in "192.0.2.1 7002" "2001:db8::1 7003"; do is "a service on all addresses (Docker) at the computer's address: tcp $a" 'r "tcp $a: reached"'; done
for a in "192.0.2.9 7010" "2001:db8::9 7010"; do is "another computer: tcp $a" 'r "tcp $a: reached"'; done
is "another app at localhost, its own server too: tcp" 'r "tcp 127.0.0.1 7101: reached" && r "own server: reached"'
for h in "c 127.0.0.1" "t 127.0.0.1" "u 127.0.0.1" "m 127.0.0.1" "c ::ffff:127.0.0.1" "t ::ffff:127.0.0.1" "m ::ffff:127.0.0.1"; do is "a service of the computer: udp $h refused" 'r "udp $h 7001: $refused"'; done
is "another app at localhost: udp" 'r "udp c 127.0.0.1 7101: reached" && r "udp t 127.0.0.1 7101: reached" && r "udp m 127.0.0.1 7101: reached"'
U=$( (plain $D/app - rules) 2>&1 | sed -n "s/^udp u 192.0.2.1 7002: //p"); is "... an address of no family: as the kernel has it ($U)" 'r "udp u 192.0.2.1 7002: $U" && r "udp u 127.0.0.1 7101: $U"'
is "the computer's address and another computer: udp" 'for h in c t m; do r "udp $h 192.0.2.9 7010: reached" && r "udp $h 192.0.2.1 7002: reached" || break; done'
A=$($D/app - nothing > /dev/null; python3 -I -c 'import ctypes; print(ctypes.CDLL(None).syscall(444, None, 0, 1))'); echo "     (Landlock $A)"
if [ $A -ge 10 ]; then is "udp by sendmsg past the preloaded library: refused by the kernel" 'r "udp d 127.0.0.1 7001: Permission denied"'; else echo "     udp by sendmsg past the library: $(grep "^udp d" $D/rules)"; fi
is "the computer's abstract socket refused" 'r "abstract socket: $refused"'
is "a connection that begins with sendmsg: not supported" 'r "fast open: Operation not supported"'
is "... with a socket's option: refused" 'r "fast open connect: $refused"'
is "raw: not permitted; protocols Landlock does not know: not supported" 'r "raw: Operation not permitted" && r "mptcp: Protocol not supported" && r "sctp: Protocol not supported"'
is "/proc/net: nothing of the computer" 'for l in tcp tcp6 udp udp6 unix; do r "/proc/net/$l: 0" || break; done'
is "its list of interfaces is the computer's" 'r "interface v0 192.0.2.1" && r "interface lo 127.0.0.1"'
is "the log names what was refused, once" '[ $(grep -c "rules: refused uid 10001 a service of this computer, Tcp 127.0.0.1 7001$" $D/log) = 1 ]'

(plain $D/app - nobody) > $D/nobody.computer 2>&1; app nobody nobody > $D/nobody 2>&1
is "where nobody listens, and an address of the other family: as the kernel has it, tcp that does not wait and udp" '[ $(wc -l < $D/nobody) = 16 ] && diff $D/nobody.computer $D/nobody'
app low udp1 > $D/low 2>&1; is "... udp to a port that no app can take: refused" 'grep -qx "udp c 127.0.0.1 999: $refused" $D/low && grep -qx "udp t 127.0.0.1 999: $refused" $D/low'
is "a service of the computer, tcp that does not wait: refused as if nobody listened" 'grep -qx "does not wait: Operation now in progress, then $refused" $D/low'
app comes comes > $D/comes 2>&1 & J=$!; timeout 10 python3 -I $R/tests/appnet-services.py comes > $D/came; wait $J
is "a service of the computer that comes and goes ($(cat $D/came)): never reached, it hears of no one" 'grep -qx "tried: often" $D/comes && grep -qx "reached: 0" $D/comes && grep -qE "^listened [0-9]{3,} times, 0 came$" $D/came'

app races races > $D/races 2>&1
is "a thread changes the address meanwhile: 20000 times never at the service ($(sed -n "s/.*other app: //p" $D/races) at the other app)" 'grep -qx "race of the address: 0" $D/races && ! grep -qx "race of the address, the other app: 0" $D/races'
is "a thread puts another socket under the number: 100000 times never at the service" 'grep -qx "race of the number: 0" $D/races'
echo "     (without Landlock: $(export WITHOUT_LANDLOCK=1; app bare races 2>&1 | tail -1))"

app waits waits > $D/waits 2>&1; w() { grep -qE "^$1\$" $D/waits; }
is "connect with a limit" 'w "connect with a limit: Operation now in progress after 0\.[5-7] s"'
is "a signal ends connect" 'w "connect and a signal: Interrupted system call after 0\.3 s"'
is "shutdown ends connect" 'w "connect and shutdown: ended after 0\.3 s"'
is "shutdown ends accept" 'w "accept and shutdown: ended after 0\.3 s"'
is "connect that does not wait" 'w "connect that does not wait: Operation now in progress, then 0"'
is "10000 connections under signals" 'w "connections under signals that failed: 0"'
app many many > $D/many 2>&1; is "$(cat $D/many)" 'grep -q "failed: 0 " $D/many'
app groups groups > $D/groups 2>&1; for g in "mDNS, answered to the group" "SSDP, answered to the asker"; do is "$g" 'grep -qx "$g: reached" $D/groups'; done

app quic quic > $D/quic 2>&1; q() { grep -A1 -xF "$1" $D/quic | tail -1 | grep -qxF "... heard: $2"; }
is "as QUIC sends, by sendmsg: with ECN" 'q "quic: ECN: reached" "1 x 1200 ecn 1 from 192.0.2.1"'
is "... segments of one buffer (UDP_SEGMENT)" 'q "quic: segments: reached" "10 x 1200 ecn 1 from 192.0.2.1, 1 x 500 ecn 1 from 192.0.2.1"'
is "... from the address it names (IP_PKTINFO)" 'q "quic: from another address: reached" "1 x 100 ecn 0 from 192.0.2.2"'
is "... IPv6 with ECN; a message in two pieces" 'q "quic: IPv6, ECN: reached" "1 x 100 ecn 1 from 2001:db8::1" && q "quic: two pieces: reached" "1 x 100 ecn 0 from 192.0.2.1"'
is "... sendmmsg: 16 at once" 'q "quic: 16 at once: 16, the last of 100" "16 x 100 ecn 0 from 192.0.2.1"'
is "... sendmmsg ends before what is refused, and says why if that is the first" 'q "quic: the third to a service of the computer: 2" "2 x 100 ecn 0 from 192.0.2.1" && grep -qx "quic: the first to one: -1 $refused" $D/quic'
is "... the kernel's errors: no message, too long" 'grep -qx "quic: no message: Bad address" $D/quic && grep -qx "quic: too long: Message too long" $D/quic'
is "... $(grep "little room" $D/quic)" 'grep -q "little room, that failed: 0 " $D/quic'

# the user's choice for an app (ahl.AppNet), and who hears of a refusal
mkfifo $D/say; python3 -I $R/tests/appnet-broker.py $D/sock < $D/say > $D/heard & exec 8> $D/say; until_there ready $D/heard
AS=10500 app asks rules > /dev/null 2>&1; AS=10500 app asks rules > /dev/null 2>&1
is "the broker hears of each service an app looked for, once" '[ $(grep -cx "refused 10500 7001" $D/heard) = 1 ] && grep -qx "refused 10500 7004" $D/heard && ! grep -qE "refused 10500 (7999|7101)" $D/heard'
echo "allow 10777 10500" >&8; echo ask >&8; until_there "answer k" $D/heard; AS=10500 app may rules > $D/may 2>&1; AS=10501 app maynot rules > $D/maynot 2>&1
is "an app that may reach the computer's services does: tcp and udp" 'for l in "tcp 127.0.0.1 7001" "tcp ::1 7004" "udp c 127.0.0.1 7001" "udp t 127.0.0.1 7001" "udp m 127.0.0.1 7001"; do grep -qx "$l: reached" $D/may || break; done'
is "... not at an abstract socket, and no other app does" 'grep -qx "abstract socket: $refused" $D/may && grep -qx "tcp 127.0.0.1 7001: $refused" $D/maynot'
download() { local J i; rm -f $D/dl; mkfifo $D/dl; AS=$1 app dl download < $D/dl > $D/dl.txt 2>&1 & J=$!; exec 7> $D/dl; until_there socket $D/dl.txt; i=$(grep -c told $D/heard)
  [ -z "$2" ] || { echo "of $(sed -n 's/^socket //p' $D/dl.txt) $2" >&8; while [ $(grep -c told $D/heard) = $i ]; do sleep 0.05; done; }; echo >&7; exec 7>&-; wait $J; tail -1 $D/dl.txt; }
is "a download for an app that may: the system's packages reach the service" '[ "$(download 1053s 10500)" = "download: reached" ]'
is "... for one that may not, or for nobody: refused, and it is the app that is named" '[ "$(download 1053s 10600)" = "download: $refused" ] && [ "$(download 1053s)" = "download: $refused" ] && grep -qx "refused 10600 7001" $D/heard'
is "... an app that names another as its socket's: refused" '[ "$(download 10601 10500)" = "download: $refused" ]'
echo "allow" >&8; echo ask >&8; sleep 0.2; is "taken back: refused again" '[ "$(AS=10500 app back rules 2>&1 | head -1)" = "tcp 127.0.0.1 7001: $refused" ]'
exec 8>&-

mkfifo $D/go; app later later < $D/go > $D/later 2>&1 & J=$!; exec 9> $D/go; until_there waits $D/later
ip link add vpn0 type dummy; ip addr add 198.51.100.1/24 dev vpn0; ip link set vpn0 up; ip route add 203.0.113.0/24 dev vpn0; echo >&9; exec 9>&-; wait $J
is "an interface that comes later (VPN): its routes hold for the app" 'grep -qx "with the interface: reached" $D/later && grep -qx "address towards the internet: 198.51.100.1" $D/later'

# the door: two zygotes, then nobody; what is no listener is not taken
door twice; for i in 1 2; do is "zygote $i of a sandbox" '[ "$(plain $D/app $D/twice.sock nothing)" = lives ]'; done
is "a third finds nobody" '[ "$(plain $D/app $D/twice.sock nothing)" = "its door: Connection refused" ]'
door false; is "a descriptor that is no listener is refused, the program goes on" 'python3 -I -c "
import socket, sys
s = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET); s.connect(sys.argv[1]); assert len(s.recv(4096)) % 8 == 0
socket.send_fds(s, [b\"l\"], [0]); sys.exit(s.recv(1) != b\"\")" $D/false.sock && kill -0 $P && grep -q "false: no filter" $D/log'

# its rights: no capability, no new one, a filter that ends in EPERM
is "the program has no capability and a filter" 'grep -qx "CapEff:	0000000000000000" /proc/$P/status && grep -qx "NoNewPrivs:	1" /proc/$P/status && grep -qx "Seccomp:	2" /proc/$P/status'

mkfifo $D/end.go; app end end < $D/end.go > $D/end 2>&1 & J=$!; exec 9> $D/end.go; until_there connected $D/end; kill -KILL $P; sleep 0.2; echo >&9; exec 9>&-; wait $J
is "the program ends: no socket of the internet any more (ENOSYS), no way past it" 'grep -qx "a socket without the program: Function not implemented" $D/end'
is "... what was connected goes on, and what is no internet" 'grep -qx "a connection from before: reached" $D/end && grep -qx "a Unix socket: reached" $D/end'
is "... no new app without it" '! door late 2> /dev/null'
[ $FAILED = 0 ] || { echo; head -60 $D/heard $D/dl.txt $D/rules $D/quic $D/races $D/waits $D/later $D/end; tail -20 $D/log; }
exit $FAILED

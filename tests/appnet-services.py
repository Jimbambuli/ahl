# appnet-services.py computer|lan: what listens on the computer, and on another one in its network, for tests/appnet.sh
import selectors, socket, struct, sys
S = selectors.DefaultSelector()
def tcp(ip, port, sink=False):
    s = socket.socket(socket.AF_INET6 if ":" in ip else socket.AF_INET)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    if ":" in ip: s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1)
    s.bind((ip, port)); s.listen(512); S.register(s, selectors.EVENT_READ, "sink" if sink else "listen"); return s
def udp(ip, port, group=None, to_group=False):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind((ip, port))
    if group:
        us = socket.inet_aton("192.0.2.9")
        s.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, socket.inet_aton(group) + us); s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, us)
    S.register(s, selectors.EVENT_READ, ("udp", (group, port) if to_group else None))
if sys.argv[1] == "computer":
    tcp("127.0.0.1", 7001); tcp("0.0.0.0", 7002); tcp("::", 7003); tcp("::1", 7004); udp("127.0.0.1", 7001); udp("0.0.0.0", 7002)
    a = socket.socket(socket.AF_UNIX); a.bind("\0ahl-appnet"); a.listen(); S.register(a, selectors.EVENT_READ, "listen")
else:
    tcp("0.0.0.0", 7010); tcp("::", 7010); tcp("0.0.0.0", 7011, True); udp("0.0.0.0", 7010); udp("0.0.0.0", 5353, "224.0.0.251", True); udp("0.0.0.0", 1900, "239.255.255.250")
print("ready", flush=True)
while True:
    for k, _ in S.select():
        s, what = k.fileobj, k.data
        try:
            if what in ("listen", "sink"): S.register(s.accept()[0], selectors.EVENT_READ, "echo" if what == "listen" else "drop")
            elif what in ("echo", "drop"):
                b = s.recv(1 << 18)
                if not b: S.unregister(s); s.close()
                elif what == "echo": s.sendall(b)
            else:
                b, w = s.recvfrom(2048)
                if b[:1] != b"!": s.sendto(b"!answer", what[1] or w)
        except OSError:
            if what in ("echo", "drop"): S.unregister(s); s.close()

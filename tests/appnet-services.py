# appnet-services.py computer|lan: what listens on the computer, and on another one in its network, for tests/appnet.sh. comes: a service that listens and ends again, for 3 s
import selectors, socket, struct, sys, time
if sys.argv[1] == "comes":
    times = came = 0
    end = time.monotonic() + 3
    while time.monotonic() < end:
        s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", 7998)); s.listen(); times += 1
        s.settimeout(0.003)
        try: s.accept(); came += 1
        except TimeoutError: pass
        s.close(); time.sleep(0.001)
    print(f"listened {times} times, {came} came"); sys.exit()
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
    if port == 7012: s.setsockopt(socket.IPPROTO_IP, socket.IP_RECVTOS, 1); s.setsockopt(socket.SOL_SOCKET, socket.SO_RCVBUF, 1 << 22); S.register(s, selectors.EVENT_READ, "heard"); return
    S.register(s, selectors.EVENT_READ, ("udp", (group, port) if to_group else None))
if sys.argv[1] == "computer":
    tcp("127.0.0.1", 7001); tcp("0.0.0.0", 7002); tcp("::", 7003); tcp("::1", 7004); udp("127.0.0.1", 7001); udp("0.0.0.0", 7002)
    a = socket.socket(socket.AF_UNIX); a.bind("\0ahl-appnet"); a.listen(); S.register(a, selectors.EVENT_READ, "listen")
else:
    tcp("0.0.0.0", 7010); tcp("::", 7010); tcp("0.0.0.0", 7011, True); udp("0.0.0.0", 7010); udp("0.0.0.0", 7012); udp("0.0.0.0", 7013)
    s6 = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM); s6.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1); s6.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_RECVTCLASS, 1)
    s6.bind(("::", 7012)); S.register(s6, selectors.EVENT_READ, "heard")
    udp("0.0.0.0", 5353, "224.0.0.251", True); udp("0.0.0.0", 1900, "239.255.255.250")
HEARD = []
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
            elif what == "heard":
                b, c, _, w = s.recvmsg(65535, 256); HEARD.append("%d ecn %d from %s" % (len(b), c[0][2][0] & 3 if c else -1, w[0]))
            else:
                b, w = s.recvfrom(2048)
                if s.getsockname()[1] == 7013:   # what came since the last question: how many of each kind
                    s.sendto(", ".join("%d x %s" % (HEARD.count(h), h) for h in dict.fromkeys(HEARD)).encode()[:250], w); HEARD.clear()
                elif b[:1] != b"!": s.sendto(b"!answer", what[1] or w)
        except OSError:
            if what in ("echo", "drop"): S.unregister(s); s.close()

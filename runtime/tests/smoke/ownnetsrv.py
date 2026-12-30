"""Test tool of ownnet.sh: services of one computer. ownnetsrv.py NAME WHAT...: tcp:ADDRESS:PORT and udp:ADDRESS:PORT answer "NAME PEER" (tcp again for every line),
pump:ADDRESS:PORT sends without end, sink:ADDRESS:PORT takes all, abstract:NAME, group:GROUP:PORT:OWN-ADDRESS answers a question to the group."""
import socket, sys, threading, time
name = sys.argv[1]
def answers(c, peer):
    with c:
        try:
            c.sendall(b"%s %s\n" % (name.encode(), peer.encode()))
            while c.recv(4096): c.sendall(b"%s %s\n" % (name.encode(), peer.encode()))
        except OSError: pass
def pumps(c, _):
    b = bytes(1 << 18)
    with c:
        try:
            while True: c.sendall(b)
        except OSError: pass
def takes(c, _):
    b = bytearray(1 << 18)
    with c:
        try:
            while c.recv_into(b): pass
        except OSError: pass
def tcp(s, how):
    s.listen(512)
    while True:
        c, peer = s.accept(); print("accepted", s.getsockname(), flush=True)
        threading.Thread(target=how, args=(c, peer[0] if peer else "-"), daemon=True).start()
def udp(s, to=None):
    while True:
        b, peer = s.recvfrom(2048); print("heard", s.getsockname(), peer, flush=True)
        if b[:1] != b"!": s.sendto(b"!%s" % name.encode() if to else b"%s %s" % (name.encode(), peer[0].encode()), to or peer)
for w in sys.argv[2:]:
    kind, at, *rest = w.split(":")
    if kind == "abstract": s = socket.socket(socket.AF_UNIX); s.bind("\0" + at); t = (tcp, (s, answers))
    elif kind in ("udp", "group"):
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        if kind == "udp": s.bind((at, int(rest[0]))); t = (udp, (s,))
        else:
            s.bind(("0.0.0.0", int(rest[0]))); own = socket.inet_aton(rest[1])
            s.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, socket.inet_aton(at) + own); s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, own); t = (udp, (s, (at, int(rest[0]))))
    else:
        s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind((at, int(rest[0]))); t = (tcp, (s, {"tcp": answers, "pump": pumps, "sink": takes}[kind]))
    threading.Thread(target=t[0], args=t[1], daemon=True).start()
print("ready", flush=True)
while True: time.sleep(1000)

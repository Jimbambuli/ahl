# appnet-broker.py SOCK: the broker's end (ahl.AppNet) for tests/appnet.sh: a line of the input is what to say (allow UID..., ask, of COOKIE UID: the network's service), a line of the output what is heard
import os, selectors, socket, struct, sys
def link(): s = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET); s.settimeout(3); s.connect(sys.argv[1]); return s
c = link(); c.send(b"b"); s = selectors.DefaultSelector(); s.register(c, selectors.EVENT_READ); s.register(0, selectors.EVENT_READ); buffer = b""
print("ready", flush=True)
while True:
    for k, _ in s.select():
        if k.fileobj is c:
            m = c.recv(64)
            if not m: print("ended", flush=True); sys.exit()
            print("refused %d %d" % struct.unpack("<II", m[1:]) if m[:1] == b"r" else "answer " + m.decode(), flush=True)
            continue
        b = os.read(0, 4096)
        if not b: sys.exit()
        buffer += b
        while b"\n" in buffer:
            l, buffer = buffer.split(b"\n", 1); w, *n = l.decode().split()
            if w == "allow": c.send(b"a" + b"".join(struct.pack("<I", int(u)) for u in n))
            elif w == "ask": c.send(b"?")
            elif w == "of": g = link(); g.send(b"s" + struct.pack("<QI", int(n[0]), int(n[1]))); print("told " + g.recv(8).decode(), flush=True); g.close()

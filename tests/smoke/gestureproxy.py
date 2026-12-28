#!/usr/bin/python3 -I
"""gestureproxy.py LISTEN UPSTREAM CONTROL: a touchpad's gestures for the world in a test session (tests/smoke/gesture.sh). The
test compositors (KWin --virtual, Mutter --headless) have zwp_pointer_gestures_v1 but no touchpad and no way to make one:
this proxy stands between the bridge and the compositor (the world's WAYLAND_DISPLAY is LISTEN, a socket path; UPSTREAM the
compositor's), passes every message and descriptor both ways unchanged, and adds the events of a touchpad's gestures to the
bridge's gesture objects, as the compositor sends them for a touchpad (begin on the surface the pointer entered last).
It reads the protocol only as far as it must: the registry's binds (interface names), wl_seat.get_pointer,
zwp_pointer_gestures_v1.get_*_gesture (the client's requests) and wl_pointer.enter (the compositor's events).
Lines on the FIFO CONTROL:
  pinch begin FINGERS | pinch update DX DY SCALE ROTATION | pinch end CANCELLED
  swipe begin FINGERS | swipe update DX DY | swipe end CANCELLED
  hold begin FINGERS | hold end CANCELLED
  touch tap X Y MAJOR MINOR   (wl_touch: down, shape, frame, up, frame on the surface under the pointer; the test compositors tell no shape)
Each line it injects is printed ("sent ...", or "not bound ..." when the client has no such object or no pointer focus)."""
import array, os, select, socket, struct, sys, time

LISTEN, UPSTREAM, CONTROL = sys.argv[1:4]

def fixed(v): return int(round(float(v) * 256)) & 0xffffffff

class Conn:
    def __init__(self, client):
        self.c = client
        self.u = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.u.connect(UPSTREAM)
        self.iface = {1: "wl_display"}   # object id -> interface (the client's new ids we care about), in the order made
        self.cbuf = b""                  # client -> server bytes not yet parsed
        self.sbuf = b""                  # server -> client bytes not yet forwarded (an incomplete message)
        self.sfds = []                   # descriptors from the server not yet forwarded
        self.surface = 0                 # the surface wl_pointer entered last (0: left)
        self.serial = 0x70000000

    def new(self, oid, kind):   # (an id used again is the newest object)
        self.iface.pop(oid, None)
        self.iface[oid] = kind

    def parse_client(self):   # what the client asks for: new ids of the objects the proxy speaks for
        while len(self.cbuf) >= 8:
            obj, so = struct.unpack_from("<II", self.cbuf)
            size, op = so >> 16, so & 0xffff
            if len(self.cbuf) < size: return
            body = self.cbuf[8:size]
            kind = self.iface.get(obj)
            if kind == "wl_display" and op == 1:   # get_registry
                self.new(struct.unpack_from("<I", body)[0], "wl_registry")
            elif kind == "wl_registry" and op == 0:   # bind(name, new_id: interface string, version, id)
                n = struct.unpack_from("<I", body, 4)[0]
                name = body[8:8 + n - 1].decode()
                off = 8 + ((n + 3) & ~3)
                self.new(struct.unpack_from("<I", body, off + 4)[0], name)
            elif kind == "wl_seat" and op == 0:   # get_pointer
                self.new(struct.unpack_from("<I", body)[0], "wl_pointer")
            elif kind == "wl_seat" and op == 2:   # get_touch
                self.new(struct.unpack_from("<I", body)[0], "wl_touch")
            elif kind == "zwp_pointer_gestures_v1" and op in (0, 1, 3):
                self.new(struct.unpack_from("<I", body)[0], {0: "swipe", 1: "pinch", 3: "hold"}[op])
            elif (kind in ("swipe", "pinch", "hold") and op == 0) or (kind == "wl_pointer" and op == 1) or (kind == "wl_touch" and op == 0):   # destroy, release
                del self.iface[obj]
            self.cbuf = self.cbuf[size:]

    def from_client(self):
        data, fds = recv(self.c)
        if not data: return False
        self.cbuf += data
        self.parse_client()
        send(self.u, data, fds)
        return True

    def from_server(self):
        data, fds = recv(self.u)
        if not data: return False
        self.sbuf += data
        self.sfds += fds
        whole = 0   # forward whole messages only: the proxy's own go between them
        while len(self.sbuf) - whole >= 8:
            obj, so = struct.unpack_from("<II", self.sbuf, whole)
            size, op = so >> 16, so & 0xffff
            if len(self.sbuf) - whole < size: break
            if self.iface.get(obj) == "wl_pointer" and op == 0: self.surface = struct.unpack_from("<I", self.sbuf, whole + 12)[0]
            if self.iface.get(obj) == "wl_pointer" and op == 1: self.surface = 0
            whole += size
        if whole:
            send(self.c, self.sbuf[:whole], self.sfds)
            self.sbuf, self.sfds = self.sbuf[whole:], []
        return True

    def inject(self, words):
        kind, what = words[0], words[1]
        ids = [i for i, k in self.iface.items() if k == ("wl_touch" if kind == "touch" else kind)]
        if not ids or (what in ("begin", "tap") and self.surface == 0) or self.sbuf:
            if self.sbuf:   # (an incomplete message of the compositor's: after it)
                return False
            print("not bound " + " ".join(words), flush=True); return True
        oid, t = ids[-1], int(time.monotonic() * 1000) & 0xffffffff
        self.serial += 1
        if what == "tap":
            x, y, major, minor = (fixed(w) for w in words[2:6])
            # a frame's events in one write, as a compositor's flush: the client reports what a round brought
            for frame in (((0, struct.pack("<IIIiII", self.serial, t, self.surface, 77, x, y)), (5, struct.pack("<iII", 77, major, minor)), (3, b"")),
                          ((1, struct.pack("<IIi", self.serial + 1, t + 40, 77)), (3, b""))):
                send(self.c, b"".join(struct.pack("<II", oid, (8 + len(args)) << 16 | op) + args for op, args in frame), [])
            self.serial += 1
            print("sent " + " ".join(words), flush=True); return True
        if what == "begin": op, args = 0, struct.pack("<IIII", self.serial, t, self.surface, int(words[2]))
        elif what == "update" and kind == "pinch": op, args = 1, struct.pack("<IIIII", t, *(fixed(w) for w in words[2:6]))
        elif what == "update" and kind == "swipe": op, args = 1, struct.pack("<III", t, fixed(words[2]), fixed(words[3]))
        elif what == "end": op, args = (1 if kind == "hold" else 2), struct.pack("<IIi", self.serial, t, int(words[2]))
        else: print("bad " + " ".join(words), flush=True); return True
        send(self.c, struct.pack("<II", oid, (8 + len(args)) << 16 | op) + args, [])
        print("sent " + " ".join(words), flush=True)
        return True

def recv(s):
    fds = array.array("i")
    try:
        data, anc, _, _ = s.recvmsg(65536, socket.CMSG_SPACE(28 * fds.itemsize))
    except OSError:
        return b"", []
    for level, typ, d in anc:
        if level == socket.SOL_SOCKET and typ == socket.SCM_RIGHTS: fds.frombytes(d[:len(d) - len(d) % fds.itemsize])
    return data, list(fds)

def send(s, data, fds):
    try:
        if fds: s.sendmsg([data], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", fds))])
        else: s.sendall(data)
    except OSError:
        pass
    for fd in fds: os.close(fd)

try: os.unlink(LISTEN)
except FileNotFoundError: pass
L = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
L.bind(LISTEN); L.listen(8)
ctl = os.open(CONTROL, os.O_RDWR | os.O_NONBLOCK)   # (also its own writer: no end of file between the test's lines)
conns, pending, cline = [], [], b""
print("ready", flush=True)
while True:
    socks = [L] + [c.c for c in conns] + [c.u for c in conns]
    r, _, _ = select.select(socks + [ctl], [], [], 0.05 if pending else None)
    if L in r:
        c, _ = L.accept()
        conns.append(Conn(c))
        print("client %d" % len(conns), flush=True)
    for x in list(conns):
        ok = True
        if x.c in r: ok = x.from_client()
        if ok and x.u in r: ok = x.from_server()
        if not ok:
            x.c.close(); x.u.close(); conns.remove(x)
    if ctl in r:
        cline += os.read(ctl, 4096)
        while b"\n" in cline:
            line, cline = cline.split(b"\n", 1)
            if line.split(): pending.append(line.decode().split())
    while pending:   # into the client that bound gestures (the bridge), the last one that did
        target = [x for x in conns if any(k in ("pinch", "swipe", "hold") for k in x.iface.values())]
        if not target:
            print("not bound " + " ".join(pending.pop(0)), flush=True); continue
        if not target[-1].inject(pending[0]): break
        pending.pop(0)

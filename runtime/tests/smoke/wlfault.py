#!/usr/bin/python3 -I
"""wlfault.py LISTEN UPSTREAM CONTROL: between the world and a test compositor (tests/smoke/composer.sh), as the wrapper of a
desktop's compositor: LISTEN stays while the compositor behind it (UPSTREAM) ends and is started again; a client that comes while there
is none is let go. Everything passes both ways unchanged. A line "closelayer" on the FIFO CONTROL: the client's last layer surface is
closed, as a compositor closes it when its output goes; printed "closed ID" or "no layer". "refuse W H": from now on the compositor
cannot read dma-bufs of that size (it gets them with a format there is none of), as one whose GPU is another than the world's; "refuse 0 0": none.
"late MS": what the client sends from its next window's first ack_configure on (its first frame) comes to the compositor MS later, as to a busy one.
"keepactive": from now on a toplevel once activated is told so in every configure, as phoc leaves the windows behind activated."""
import array, os, select, socket, struct, sys, time

LISTEN, UPSTREAM, CONTROL = sys.argv[1:4]

def recv(s):
    try: data, anc, _, _ = s.recvmsg(65536, socket.CMSG_SPACE(28 * 4))
    except OSError: return b"", []
    fds = array.array("i")
    for level, typ, d in anc:
        if level == socket.SOL_SOCKET and typ == socket.SCM_RIGHTS: fds.frombytes(d[:len(d) - len(d) % 4])
    return data, list(fds)

def send(s, data, fds):
    try:
        if fds: s.sendmsg([data], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", fds))])
        else: s.sendall(data)
    except OSError: pass
    for fd in fds: os.close(fd)

class Conn:
    def __init__(self, c):
        self.c, self.u = c, socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.u.connect(UPSTREAM)
        self.kind, self.buf, self.back, self.layers, self.active = {1: "wl_display"}, bytearray(), b"", [], set()
        self.held, self.until = None, 0

    def client(self):
        global late
        data, fds = recv(self.c)
        if not data: return False
        self.buf += data
        at = 0
        while len(self.buf) - at >= 8:
            obj, so = struct.unpack_from("<II", self.buf, at)
            size, op = so >> 16, so & 0xffff
            if len(self.buf) - at < size: break
            body, kind = bytes(self.buf[at + 8:at + size]), self.kind.get(obj)
            if kind == "wl_display" and op == 1: self.kind[struct.unpack_from("<I", body)[0]] = "wl_registry"
            elif kind == "wl_registry" and op == 0:
                n = struct.unpack_from("<I", body, 4)[0]
                self.kind[struct.unpack_from("<I", body, 8 + ((n + 3) & ~3) + 4)[0]] = body[8:8 + n - 1].decode()
            elif kind == "xdg_wm_base" and op == 2: self.kind[struct.unpack_from("<I", body)[0]] = "xdg_surface"
            elif kind == "xdg_surface" and op == 1: self.kind[struct.unpack_from("<I", body)[0]] = "xdg_toplevel"
            elif kind == "xdg_surface" and op == 4 and late:
                self.until, late = time.monotonic() + late / 1000, 0; print("late", flush=True)
            elif kind in ("xdg_surface", "xdg_toplevel") and op == 0: del self.kind[obj]; self.active.discard(obj)
            elif kind == "zwlr_layer_shell_v1" and op == 0: self.layers.append(struct.unpack_from("<I", body)[0])
            elif kind == "zwp_linux_dmabuf_v1" and op == 1: self.kind[struct.unpack_from("<I", body)[0]] = "params"
            elif kind == "params" and op in (2, 3):   # create, create_immed (its new id first)
                i = 4 * (op - 2)
                if struct.unpack_from("<II", body, i) == refused:
                    struct.pack_into("<I", self.buf, at + 8 + i + 8, 0x20202020); print("refused", flush=True)
            elif kind == "params" and op == 0: del self.kind[obj]   # (its id is another object's then)
            at += size
        out = bytes(self.buf[:at])
        del self.buf[:at]
        if self.until: self.held = (out, fds)
        else: send(self.u, out, fds)
        return True

    def release(self):
        send(self.u, *self.held)
        self.held, self.until = None, 0

    def server(self):
        data, fds = recv(self.u)
        if not data: return False
        self.back += data
        whole, out = 0, b""   # whole messages, so that one of the proxy's own fits between
        while len(self.back) - whole >= 8 and len(self.back) - whole >= struct.unpack_from("<I", self.back, whole + 4)[0] >> 16:
            obj, so = struct.unpack_from("<II", self.back, whole)
            m = self.back[whole:whole + (so >> 16)]; whole += so >> 16
            if self.kind.get(obj) == "xdg_toplevel" and so & 0xffff == 0:   # configure: width, height, states (4: activated)
                n = struct.unpack_from("<I", m, 16)[0]
                if 4 in struct.unpack_from("<%dI" % (n // 4), m, 20): self.active.add(obj)
                elif keep and obj in self.active: m = struct.pack("<II", obj, len(m) + 4 << 16) + m[8:16] + struct.pack("<I", n + 4) + m[20:] + struct.pack("<I", 4)
            out += m
        send(self.c, out, fds)
        self.back = self.back[whole:]
        return True

try: os.unlink(LISTEN)
except FileNotFoundError: pass
L = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
L.bind(LISTEN); L.listen(8)
ctl = os.open(CONTROL, os.O_RDWR | os.O_NONBLOCK)
conns, refused, keep, late = [], (0, 0), False, 0
print("ready", flush=True)
while True:
    for x in conns:
        if x.held and time.monotonic() >= x.until: x.release()
    ends = [x.until - time.monotonic() for x in conns if x.held]
    r, _, _ = select.select([L, ctl] + [s for c in conns for s in ((c.u,) if c.held else (c.c, c.u))], [], [], max(0, min(ends)) if ends else None)
    if L in r:
        s, _ = L.accept()
        try: conns.append(Conn(s)); print("client", flush=True)
        except OSError: s.close()
    for x in list(conns):
        if (x.c in r and not x.client()) or (x.u in r and not x.server()):
            x.c.close(); x.u.close(); conns.remove(x)
    if ctl in r:
        w = os.read(ctl, 4096).decode().split()
        if w[0] == "refuse": refused = (int(w[1]), int(w[2])); print("refuse", *refused, flush=True); continue
        if w[0] == "late": late = int(w[1]); print("late in", late, "ms", flush=True); continue
        if w[0] == "keepactive": keep = True; print("keepactive", flush=True); continue
        x = next((x for x in reversed(conns) if x.layers), None)
        if x is None: print("no layer", flush=True); continue
        i = x.layers.pop()
        send(x.c, struct.pack("<II", i, 8 << 16 | 1), [])
        print("closed %d" % i, flush=True)

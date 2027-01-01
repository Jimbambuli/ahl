#!/usr/bin/python3 -I
"""capsproxy.py LISTEN UPSTREAM: the test compositor as one that does not minimize windows and has no window menu, as the phones' phoc
(tests/smoke/background.sh). It stands between the bridge (the world's WAYLAND_DISPLAY is LISTEN) and the compositor UPSTREAM, takes both out of
xdg_toplevel.wm_capabilities and ignores set_minimized and show_window_menu, as xdg-shell says; all else passes unchanged.
Prints "capabilities BEFORE -> AFTER" for each window and "ignored REQUEST"."""
import array, os, select, socket, struct, sys

LISTEN, UPSTREAM = sys.argv[1:3]
MENU, MINIMIZE = 1, 4
IGNORED = {4: "show_window_menu", 13: "set_minimized"}   # xdg_toplevel's requests

def recv(s):
    fds = array.array("i")
    try: data, anc, _, _ = s.recvmsg(65536, socket.CMSG_SPACE(28 * fds.itemsize))
    except OSError: return b"", []
    for level, typ, d in anc:
        if level == socket.SOL_SOCKET and typ == socket.SCM_RIGHTS: fds.frombytes(d[:len(d) - len(d) % fds.itemsize])
    return data, list(fds)

def send(s, data, fds):
    try:
        if fds: s.sendmsg([data], [(socket.SOL_SOCKET, socket.SCM_RIGHTS, array.array("i", fds))])
        elif data: s.sendall(data)
    except OSError: pass
    for fd in fds: os.close(fd)

class Conn:
    def __init__(self, client):
        self.c, self.u = client, socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.u.connect(UPSTREAM)
        self.kind = {1: "wl_display"}   # object id -> interface, of the objects on the way to an xdg_toplevel
        self.buf = {self.c: b"", self.u: b""}   # incomplete messages
        self.fds = {self.c: [], self.u: []}

    def request(self, obj, op, body):   # False: not passed on
        kind, word = self.kind.get(obj), lambda o: struct.unpack_from("<I", body, o)[0]
        if kind == "wl_display" and op == 1: self.kind[word(0)] = "wl_registry"
        elif kind == "wl_registry" and op == 0:   # bind(name, interface, version, id)
            n = word(4)
            self.kind[word(8 + (n + 3 & ~3) + 4)] = body[8:8 + n - 1].decode()
        elif kind == "xdg_wm_base" and op == 2: self.kind[word(0)] = "xdg_surface"
        elif kind == "xdg_surface" and op == 1: self.kind[word(0)] = "xdg_toplevel"
        elif kind in ("xdg_surface", "xdg_toplevel") and op == 0: del self.kind[obj]
        elif kind == "xdg_toplevel" and op in IGNORED:
            print("ignored " + IGNORED[op], flush=True)
            return False
        return True

    def event(self, obj, op, body):   # the message's arguments as passed on
        if self.kind.get(obj) != "xdg_toplevel" or op != 3: return body
        caps = struct.unpack_from("<%dI" % (struct.unpack_from("<I", body)[0] // 4), body, 4)
        left = [c for c in caps if c not in (MENU, MINIMIZE)]
        print("capabilities %s -> %s" % (list(caps), left), flush=True)
        return struct.pack("<I%dI" % len(left), 4 * len(left), *left)

    def passes(self, a, b):   # from a to b; False: a ended
        data, fds = recv(a)
        if not data: return False
        buf, out, self.fds[a] = self.buf[a] + data, b"", self.fds[a] + fds
        while len(buf) >= 8:
            obj, so = struct.unpack_from("<II", buf)
            size, op = so >> 16, so & 0xffff
            if len(buf) < size: break
            body, buf = buf[8:size], buf[size:]
            if a is self.c:
                if not self.request(obj, op, body): continue
            else: body = self.event(obj, op, body)
            out += struct.pack("<II", obj, 8 + len(body) << 16 | op) + body
        self.buf[a] = buf
        if out: send(b, out, self.fds[a]); self.fds[a] = []
        return True

L = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
L.bind(LISTEN); L.listen(8)
conns = []
print("ready", flush=True)
while True:
    r, _, _ = select.select([L] + [s for c in conns for s in (c.c, c.u)], [], [])
    if L in r: conns.append(Conn(L.accept()[0]))
    for x in list(conns):
        if (x.c in r and not x.passes(x.c, x.u)) or (x.u in r and not x.passes(x.u, x.c)):
            x.c.close(); x.u.close(); conns.remove(x)

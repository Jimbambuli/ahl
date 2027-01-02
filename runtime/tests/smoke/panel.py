#!/usr/bin/env python3
# panel.py: a panel of the desktop's (wlr-layer-shell, grey) that takes room from maximized windows, as an on-screen keyboard does; a line on stdin each: bottom N, left N (that many
# pixels), off. "done LINE" on stdout once the compositor has it; the panel goes with the end of stdin.
# panel.py LOG N SHOW HIDE: (the lines are its user's: off closes it) it is the keyboard itself, N pixels: there SHOW ms after LOG (the world's logcat) says that a text field has the input, gone HIDE ms after that one has none
import os, select, socket, struct, sys, time

s = socket.socket(socket.AF_UNIX)
s.connect(os.path.join(os.environ["XDG_RUNTIME_DIR"], os.environ["WAYLAND_DISPLAY"]))
last, buf = 1, b""


def ask(obj, op, body=b"", fds=()): socket.send_fds(s, [struct.pack("=IHH", obj, op, 8 + len(body)) + body], fds)


def new(): global last; last += 1; return last


def text(t): b = t.encode() + b"\0"; return struct.pack("=I", len(b)) + b + b"\0" * (-len(b) % 4)


def events(obj, code):   # the next event CODE of OBJ; the ones before it by the way: the globals, the errors
    global buf
    while True:
        while len(buf) >= 8:
            o, op, size = struct.unpack_from("=IHH", buf)
            if len(buf) < size: break
            body, buf = buf[8:size], buf[size:]
            if o == 1 and op == 0: sys.exit(f"panel: the compositor's error: {body[12:].decode(errors='replace')}")
            if o == registry and op == 0:
                name, n = struct.unpack_from("=II", body)
                names[body[8:8 + n - 1].decode()] = name
            if (o, op) == (obj, code): return body
        got = s.recv(65536)
        if not got: sys.exit("panel: the compositor is gone")
        buf += got


def sync(): c = new(); ask(1, 0, struct.pack("=I", c)); events(c, 0)


def bind(kind, version):
    if kind not in names: sys.exit(f"panel: {kind} not offered")
    o = new(); ask(registry, 0, struct.pack("=I", names[kind]) + text(kind) + struct.pack("=II", version, o)); return o


names, registry = {}, new()
ask(1, 1, struct.pack("=I", registry)); sync()
compositor, shm, shell = bind("wl_compositor", 4), bind("wl_shm", 1), bind("zwlr_layer_shell_v1", 1)
shown = {}   # edge -> its layer surface, wl_surface


def off():
    for layer, surface in shown.values(): ask(layer, 7); ask(surface, 0)
    shown.clear()


def show(edge, n):
    surface, layer = new(), new()
    ask(compositor, 0, struct.pack("=I", surface))
    ask(shell, 0, struct.pack("=IIII", layer, surface, 0, 2) + text("panel"))   # its output the compositor's choice, the layer top
    anchor, size = (2 | 4 | 8, (0, n)) if edge == "bottom" else (1 | 2 | 4, (n, 0))
    ask(layer, 0, struct.pack("=II", *size)); ask(layer, 1, struct.pack("=I", anchor)); ask(layer, 2, struct.pack("=i", n)); ask(surface, 6)
    serial, w, h = struct.unpack("=III", events(layer, 0))
    ask(layer, 6, struct.pack("=I", serial))
    fd = os.memfd_create("panel"); os.write(fd, b"\x80\x80\x80\xff" * (w * h))
    pool, buffer = new(), new()
    ask(shm, 0, struct.pack("=Ii", pool, w * h * 4), [fd]); os.close(fd)
    ask(pool, 0, struct.pack("=IiiiiI", buffer, 0, w, h, w * 4, 0))
    ask(surface, 1, struct.pack("=Iii", buffer, 0, 0)); ask(surface, 2, struct.pack("=iiii", 0, 0, w, h)); ask(surface, 6)
    shown[edge] = layer, surface


def keyboard(log, n, show, hide):   # the lines a keyboard gives, until the end of stdin: what it was told it does later, whatever it was told since, as a desktop does
    f, rest, wanted, todo = open(log, "rb"), b"", False, []
    f.seek(0, 2)
    while True:
        if select.select([sys.stdin], [], [], 0.01)[0]:
            l = sys.stdin.readline()
            if not l: return
            wanted = False   # (the next text field that has the input calls it again)
            yield l
        *lines, rest = (rest + f.read()).split(b"\n")
        for l in lines:
            now = True if b"wayland: text input enabled" in l else False if b"wayland: text input disabled" in l or b"wayland: text input: the focus left" in l else wanted
            if now != wanted: wanted = now; todo.append((time.monotonic() + int(show if now else hide) / 1000, now))
        while todo and time.monotonic() >= todo[0][0]: yield f"bottom {n}" if todo.pop(0)[1] else "off"


for line in keyboard(*sys.argv[1:]) if len(sys.argv) > 1 else sys.stdin:
    edge, *n = line.split()
    if edge == "off": off()
    else: show(edge, int(n[0]))
    sync(); print("done", line.strip(), flush=True)

#!/usr/bin/env python3
# wlrinput.py WxH STEPS: a pointer on a wlroots desktop (phoc) by wlr-virtual-pointer-v1, with fakein's steps: abs X Y, btn CODE 1|0, sleep MS (places on an output of WxH).
import os, socket, struct, sys, time

s = socket.socket(socket.AF_UNIX)
s.connect(os.path.join(os.environ["XDG_RUNTIME_DIR"], os.environ["WAYLAND_DISPLAY"]))


def ask(obj, op, body=b""): s.sendall(struct.pack("=IHH", obj, op, 8 + len(body)) + body)


def text(t): b = t.encode() + b"\0"; return struct.pack("=I", len(b)) + b + b"\0" * (-len(b) % 4)


def events(until):   # to the end of the wl_callback UNTIL; the globals: interface -> name
    found, buf = {}, b""
    while True:
        while len(buf) >= 8:
            obj, op, size = struct.unpack_from("=IHH", buf)
            if len(buf) < size: break
            body, buf = buf[8:size], buf[size:]
            if obj == until: return found
            if obj == 1 and op == 0: sys.exit(f"wlrinput: the compositor's error: {body[12:].decode(errors='replace')}")
            if obj == 2 and op == 0:
                name, n = struct.unpack_from("=II", body)
                found[body[8:8 + n - 1].decode()] = name
        got = s.recv(65536)
        if not got: sys.exit("wlrinput: the compositor is gone")
        buf += got


w, h = map(int, sys.argv[1].split("x"))
ask(1, 1, struct.pack("=I", 2)); ask(1, 0, struct.pack("=I", 3))   # get_registry, sync
kind = "zwlr_virtual_pointer_manager_v1"
name = events(3).get(kind) or sys.exit(f"wlrinput: {kind} not offered")
ask(2, 0, struct.pack("=I", name) + text(kind) + struct.pack("=II", 1, 4))
ask(4, 0, struct.pack("=II", 0, 5))   # create_virtual_pointer, the default seat
now = lambda: int(time.monotonic() * 1000) & 0xffffffff
a, nr = sys.argv[2:], 6


def done():
    global nr
    ask(1, 0, struct.pack("=I", nr)); events(nr); nr += 1


done()
while a:
    if a[0] == "sleep": time.sleep(int(a[1]) / 1000); a = a[2:]; continue
    x, y = int(a[1]), int(a[2])
    if a[0] == "abs": ask(5, 1, struct.pack("=IIIII", now(), x, y, w, h))
    elif a[0] == "btn": ask(5, 2, struct.pack("=III", now(), x, y))
    else: sys.exit(f"wlrinput: {a[0]}?")
    ask(5, 4); done(); a = a[3:]

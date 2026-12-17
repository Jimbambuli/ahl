#!/usr/bin/python3
"""Test game controllers via /dev/uinput (input.sh). Visible system-wide, so: clearly named, alive only while the test runs
(at most LIFETIME seconds, then destroyed even without "quit").
usage: uinput.py OUTFILE NAME:VENDOR:PRODUCT...   writes "<index> /dev/input/eventN" per device to OUTFILE, then reads stdin:
  <index> key CODE VALUE          EV_KEY + SYN_REPORT
  <index> abs CODE VALUE [...]    EV_ABS pairs + SYN_REPORT
  add NAME:VENDOR:PRODUCT         one more device (its line appended to OUTFILE)
  del <index>                     the device destroyed (unplugged)
  quit
Force feedback the devices get (FF_RUMBLE) is printed: "ff <index> strong <n> weak <n> ms <n>", "ff <index> stop".
NAME may be "vibra": a device that only vibrates (FF_RUMBLE, no keys), as a phone's; "motion": a controller's motion
sensor node (INPUT_PROP_ACCELEROMETER, the accelerometer ABS X Y Z with 4096 per g, the gyroscope ABS RX RY RZ with 1024 per
degree per second, as the kernel's hid-playstation has them).
Devices that are the desktop's, for what a reader of game controllers must leave alone; they exist only, no event is ever
written to them (the desktop's session sees them too): "keyboard" (letters, digits, function keys), "mouse" (three buttons,
REL X Y WHEEL), "media keys" (volume and player keys, a numbered button BTN_0 and ABS_VOLUME, as a keyboard's consumer
control: a joystick by its button and axis), "touchpad" (a controller's touchpad as hid-playstation has it: INPUT_PROP_POINTER
and BUTTONPAD, BTN_LEFT, BTN_TOUCH, BTN_TOOL_FINGER, two slots of ABS_MT X Y).
Each device: an Xbox-360-like layout (buttons A B X Y TL TR SELECT START MODE THUMBL THUMBR, sticks X Y RX RY
-32768..32767 fuzz 16 flat 128, triggers Z RZ 0..255, hat HAT0X HAT0Y -1..1) on BUS_USB."""
import fcntl, os, select, struct, sys, time

LIFETIME = 600
UI_SET_EVBIT, UI_SET_KEYBIT, UI_SET_RELBIT, UI_SET_ABSBIT, UI_SET_PROPBIT, INPUT_PROP_ACCELEROMETER = 0x40045564, 0x40045565, 0x40045566, 0x40045567, 0x4004556E, 6
INPUT_PROP_POINTER, INPUT_PROP_BUTTONPAD = 0, 2
UI_DEV_SETUP, UI_ABS_SETUP, UI_DEV_CREATE, UI_DEV_DESTROY = 0x405C5503, 0x401C5504, 0x5501, 0x5502
UI_GET_SYSNAME = lambda n: 0x80000000 | (n << 16) | (0x55 << 8) | 44
UI_SET_FFBIT, UI_BEGIN_FF_UPLOAD, UI_END_FF_UPLOAD, UI_BEGIN_FF_ERASE, UI_END_FF_ERASE = 0x4004556B, 0xC06855C8, 0x406855C9, 0xC00C55CA, 0x400C55CB
EV_SYN, EV_KEY, EV_REL, EV_ABS, EV_FF, EV_UINPUT, BUS_USB, FF_RUMBLE = 0, 1, 2, 3, 0x15, 0x101, 3, 0x50
KEYS = [304, 305, 307, 308, 310, 311, 314, 315, 316, 317, 318]
ABS = {0: (-32768, 32767, 16, 128), 1: (-32768, 32767, 16, 128), 3: (-32768, 32767, 16, 128), 4: (-32768, 32767, 16, 128),
       2: (0, 255, 0, 0), 5: (0, 255, 0, 0), 0x10: (-1, 1, 0, 0), 0x11: (-1, 1, 0, 0)}
# the desktop's kinds: keys, relative axes, absolute axes (min, max, fuzz, flat[, resolution])
DESKTOP = {"keyboard": (list(range(1, 89)), [], {}), "mouse": ([0x110, 0x111, 0x112], [0, 1, 8], {}),
           "media keys": ([113, 114, 115, 163, 164, 165, 0x100], [], {0x20: (0, 1023, 0, 0)}),
           "touchpad": ([0x110, 0x14a, 0x145], [], {0: (0, 1919, 0, 0), 1: (0, 1079, 0, 0), 0x2f: (0, 1, 0, 0), 0x35: (0, 1919, 0, 0),
                                                     0x36: (0, 1079, 0, 0), 0x39: (0, 65535, 0, 0)})}
def desktop(name): return next((k for k in DESKTOP if k in name), None)


def create(name, vendor, product):
    fd = os.open("/dev/uinput", os.O_RDWR | os.O_NONBLOCK)
    vibra, motion = "vibra" in name, "motion" in name
    if desktop(name):
        keys, rel, axes, ff = DESKTOP[desktop(name)] + (False,)
        if desktop(name) == "touchpad":
            for prop in (INPUT_PROP_POINTER, INPUT_PROP_BUTTONPAD): fcntl.ioctl(fd, UI_SET_PROPBIT, prop)
    elif motion:
        fcntl.ioctl(fd, UI_SET_PROPBIT, INPUT_PROP_ACCELEROMETER)
        axes = {code: (-32768, 32767, 0, 0, 4096) for code in (0, 1, 2)}   # resolution: 4096 per g
        axes.update({code: (-32768, 32767, 0, 0, 1024) for code in (3, 4, 5)})   # 1024 per degree per second
        keys, rel, ff = [], [], False
    else:
        keys, rel, axes, ff = ([], [], {}, True) if vibra else (KEYS, [], ABS, True)
    for t, on in ((EV_KEY, keys), (EV_REL, rel), (EV_ABS, axes), (EV_FF, ff)):
        if on: fcntl.ioctl(fd, UI_SET_EVBIT, t)
    if ff: fcntl.ioctl(fd, UI_SET_FFBIT, FF_RUMBLE)
    for k in keys: fcntl.ioctl(fd, UI_SET_KEYBIT, k)
    for r in rel: fcntl.ioctl(fd, UI_SET_RELBIT, r)
    for code, (lo, hi, fuzz, flat, *res) in axes.items():
        fcntl.ioctl(fd, UI_SET_ABSBIT, code)
        fcntl.ioctl(fd, UI_ABS_SETUP, struct.pack("HHiiiiii", code, 0, 0, lo, hi, fuzz, flat, res[0] if res else 0))
    fcntl.ioctl(fd, UI_DEV_SETUP, struct.pack("HHHH80sI", BUS_USB, vendor, product, 0x110, name.encode(), 16))
    fcntl.ioctl(fd, UI_DEV_CREATE)
    sysname = fcntl.ioctl(fd, UI_GET_SYSNAME(64), bytes(64)).split(b"\0")[0].decode()
    sysdir = "/sys/devices/virtual/input/" + sysname
    for _ in range(100):   # the event node and its group permissions (udev)
        ev = [e for e in os.listdir(sysdir) if e.startswith("event")] if os.path.isdir(sysdir) else []
        if ev and os.access("/dev/input/" + ev[0], os.R_OK):
            return fd, "/dev/input/" + ev[0]
        time.sleep(0.05)
    raise SystemExit("uinput: no event node for " + sysname)


effects = {}   # (fd, effect id) -> (strong, weak, ms)
def feedback(i, fd):
    """The kernel's requests on the uinput fd: effects uploaded (kept), erased, played."""
    try:
        data = os.read(fd, 24 * 16)
    except BlockingIOError:
        return
    for o in range(0, len(data), 24):
        ty, code, val = struct.unpack_from("HHi", data, o + 16)
        if ty == EV_UINPUT and code == 1:     # UI_FF_UPLOAD: request id, retval, the effect (type, id, direction, trigger 2, length, delay; union at 16), the old one
            b = bytearray(104); struct.pack_into("I", b, 0, val)
            fcntl.ioctl(fd, UI_BEGIN_FF_UPLOAD, b)
            eid, = struct.unpack_from("h", b, 8 + 2); ms, = struct.unpack_from("H", b, 8 + 10)
            effects[fd, eid] = struct.unpack_from("HH", b, 8 + 16) + (ms,)
            struct.pack_into("i", b, 4, 0)
            fcntl.ioctl(fd, UI_END_FF_UPLOAD, b)
        elif ty == EV_UINPUT and code == 2:   # UI_FF_ERASE
            b = bytearray(12); struct.pack_into("I", b, 0, val)
            fcntl.ioctl(fd, UI_BEGIN_FF_ERASE, b)
            struct.pack_into("i", b, 4, 0)
            fcntl.ioctl(fd, UI_END_FF_ERASE, b)
        elif ty == EV_FF and code < 0x60:
            print("ff %d strong %d weak %d ms %d" % ((i,) + effects[fd, code]) if val else "ff %d stop" % i, flush=True)


def emit(fd, events):
    t = time.time()
    data = b"".join(struct.pack("qqHHi", int(t), int(t % 1 * 1e6), ty, code, val) for ty, code, val in events + [(EV_SYN, 0, 0)])
    os.write(fd, data)


def main():
    out, devs, t0 = sys.argv[1], [], time.time()   # devs: (fd, node, name), fd None once destroyed
    def add(spec):
        name, vendor, product = spec.rsplit(":", 2)
        devs.append(create(name, int(vendor, 16), int(product, 16)) + (name,))
        with open(out, "a") as f:
            f.write("%d %s\n" % (len(devs) - 1, devs[-1][1]))
    def destroy(i):
        fd = devs[i][0]
        if fd is None: return
        fcntl.ioctl(fd, UI_DEV_DESTROY)
        os.close(fd)
        devs[i] = (None,) + devs[i][1:]
    try:
        open(out, "w").close()
        for spec in sys.argv[2:]:
            add(spec)
        end = time.time() + LIFETIME
        while time.time() < end:
            r, _, _ = select.select([sys.stdin] + [d[0] for d in devs if d[0] is not None], [], [], end - time.time())
            for i, d in enumerate(devs):
                if d[0] in r:
                    feedback(i, d[0])
            if not r:
                break
            if sys.stdin not in r:
                continue
            line = sys.stdin.readline()
            if not line or line.strip() == "quit":
                break
            f = line.split()
            if f[0] == "add":
                add(line.split(None, 1)[1].strip())
                continue
            if f[0] == "del":
                destroy(int(f[1]))
                continue
            fd, _, name = devs[int(f[0])]
            if fd is None or desktop(name):   # never an event of a keyboard or a mouse: the desktop's session would get it
                print("uinput: no events for device %s" % f[0], flush=True)
                continue
            v = [int(x) for x in f[2:]]
            ty = EV_KEY if f[1] == "key" else EV_ABS
            emit(fd, [(ty, v[i], v[i + 1]) for i in range(0, len(v), 2)])
    finally:
        for i in range(len(devs)):
            destroy(i)
        print("uinput: %d devices destroyed after %.1f s" % (len(devs), time.time() - t0), flush=True)


main()

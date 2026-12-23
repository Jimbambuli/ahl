#!/usr/bin/python3 -I
"""Makes the new pipes of a process hold one page (4096 bytes), as soon as they are there and while they are empty.
usage: smallpipes.py PID STOPFILE    until STOPFILE is there; a line per new pipe"""
import fcntl, os, sys

d, stop, seen, n = "/proc/%s/fd/" % sys.argv[1], sys.argv[2], set(), 0
if os.path.exists(stop): os.unlink(stop)

def link(fd):
    try: return os.readlink(d + str(fd))
    except OSError: return ""

for f in os.listdir(d): seen.add(link(f))
print("watching", flush=True)
while not os.path.exists(stop):
    if n % 200 == 0:   # a new descriptor has the lowest free number: only these are looked at (a process with many: all take ms)
        used = {int(f) for f in os.listdir(d)}
        free = [f for f in range(len(used) + 64) if f not in used][:64]
    n += 1
    for f in free:
        t = link(f)
        if not t.startswith("pipe:") or t in seen: continue
        seen.add(t)
        try: fd = os.open(d + str(f), os.O_RDONLY | os.O_NONBLOCK)
        except OSError: continue
        try:
            fcntl.fcntl(fd, fcntl.F_SETPIPE_SZ, 4096)   # EBUSY: it holds more already
            print("small", t, flush=True)
        except OSError as e: print("missed", t, e.strerror, flush=True)
        os.close(fd)

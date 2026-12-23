#!/usr/bin/python3 -I
"""Makes the new pipes of a process hold one page (4096 bytes), as soon as they are there and while they are empty.
usage: smallpipes.py PID STOPFILE    until STOPFILE is there; the last line: how many it made small"""
import fcntl, os, sys

d, stop, small = "/proc/%s/fd/" % sys.argv[1], sys.argv[2], 0
if os.path.exists(stop): os.unlink(stop)
seen = None
while not os.path.exists(stop):
    now = {}
    for n in os.listdir(d):
        try: t = os.readlink(d + n)
        except OSError: continue
        if t.startswith("pipe:"): now[t] = n
    if seen is None: print("watching", len(now), "pipes", flush=True)
    for t in now if seen is not None else ():
        if t in seen: continue
        try: fd = os.open(d + now[t], os.O_RDONLY | os.O_NONBLOCK)
        except OSError: continue
        try:
            fcntl.fcntl(fd, fcntl.F_SETPIPE_SZ, 4096)   # EBUSY: it holds more already
            small += 1
        except OSError: pass
        os.close(fd)
    seen = set(now)
print("made small while empty:", small)

#!/usr/bin/python3 -I
"""holdthread.py ANCESTOR COMM LOG PATTERN [N]: holds the thread named COMM of a process below the process ANCESTOR (a test's own world) until a new line
(N: that many) of LOG matches PATTERN, 15 s at most: what it would do meanwhile comes late, right after that line. Prints "held TID", then "released"."""
import ctypes, glob, os, re, sys, time

SEIZE, INTERRUPT, DETACH, WALL = 0x4206, 0x4207, 17, 0x40000000
ancestor, comm, log, pattern = int(sys.argv[1]), sys.argv[2], open(sys.argv[3], "rb"), re.compile(sys.argv[4].encode())
libc = ctypes.CDLL(None, use_errno=True)
libc.ptrace.argtypes = [ctypes.c_long, ctypes.c_long, ctypes.c_void_p, ctypes.c_void_p]

def below(pid):
    while pid > 1:
        if pid == ancestor: return True
        try: pid = int(open("/proc/%d/stat" % pid).read().rsplit(")", 1)[1].split()[1])
        except OSError: return False
    return False

def named(path):
    try: return open(path).read().strip() == comm
    except OSError: return False

tids = [int(p.split("/")[4]) for p in glob.glob("/proc/[0-9]*/task/[0-9]*/comm") if named(p) and below(int(p.split("/")[2]))]
if len(tids) != 1: sys.exit("holdthread: %d threads %s" % (len(tids), comm))
for request in (SEIZE, INTERRUPT):
    if libc.ptrace(request, tids[0], None, None) < 0: sys.exit("holdthread: ptrace: " + os.strerror(ctypes.get_errno()))
os.waitpid(tids[0], WALL)
print("held", tids[0], flush=True)
log.seek(0, os.SEEK_END); end = time.monotonic() + 15; rest = b""; left = int(sys.argv[5]) if len(sys.argv) > 5 else 1
while time.monotonic() < end:
    *lines, rest = (rest + log.read()).split(b"\n")
    left -= sum(bool(pattern.search(l)) for l in lines)
    if left <= 0: break
    time.sleep(0.0005)
libc.ptrace(DETACH, tids[0], None, None)
print("released", flush=True)

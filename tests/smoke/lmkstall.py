#!/usr/bin/python3
# lmkstall.py FILE: a memory stall of its own cgroup for lmkdswap.sh, run under systemd-run --user --scope (MemoryHigh 64M, MemoryMax 400M, no swap): for 2 s of each 4 it takes and gives back 1 MB steps above the high limit (80 MB), which the kernel throttles.
# That stalls /proc/pressure/memory ("some", about half the time) and wakes lmkd, taking nothing of the machine's memory beyond the cgroup limit. Ends when killed (timeout).
# lmkd ends a process only while the machine reclaims or reads file pages again it had dropped (/proc/vmstat), as in a real shortage. A cgroup's own reclaim is not counted there, its refaults are:
# with each step 1 MB of FILE (32 MB, written here) is read, whose pages the limit has pushed out.
import os, sys, time
file = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT | os.O_TRUNC, 0o600)
for i in range(32): os.write(file, os.urandom(1 << 20))
os.fsync(file)
at = 0
while True:
    held, t0 = [], time.time()
    while time.time() - t0 < 2:
        b = bytearray(1 << 20)
        for i in range(0, len(b), 4096): b[i] = 1
        held.append(b)
        if len(held) > 80: held.pop(0)
        os.pread(file, 1 << 20, at << 20); at = (at + 1) % 32
    held.clear()
    time.sleep(2)

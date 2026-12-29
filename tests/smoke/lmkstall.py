#!/usr/bin/python3
# lmkstall.py FILE: a memory stall of its own cgroup for lmkdswap.sh, run under systemd-run --user --scope (MemoryHigh 64M, MemoryMax 400M, no swap): 64 MB stay held, over them four processes take and give back 1 MB steps (40 MB each) for 2 s of each 4, which the kernel throttles from the first step on.
# Four, not one: the kernel weighs each processor's stall by how busy it is, so that one stalled process is lost beside other work on a machine with many processors.
# That stalls /proc/pressure/memory ("some") and wakes lmkd, taking nothing of the machine's memory beyond the cgroup limit. Ends when killed (timeout).
# lmkd ends a process only while the machine reclaims or reads file pages again it had dropped (/proc/vmstat), as in a real shortage. A cgroup's own reclaim is not counted there, its refaults are:
# with each step 1 MB of FILE (32 MB, written here) is read, whose pages the limit has pushed out.
import os, sys, time
file = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT | os.O_TRUNC, 0o600)
for i in range(32): os.write(file, os.urandom(1 << 20))
os.fsync(file)
at = 0
kept = bytearray(b"x") * (64 << 20)
for i in range(3):
    if os.fork() == 0: break
while True:
    held, t0 = [], time.time()
    while time.time() - t0 < 2:
        b = bytearray(1 << 20)
        for i in range(0, len(b), 4096): b[i] = 1
        held.append(b)
        if len(held) > 40: held.pop(0)
        os.pread(file, 1 << 20, at << 20); at = (at + 1) % 32
    held.clear()
    time.sleep(2)

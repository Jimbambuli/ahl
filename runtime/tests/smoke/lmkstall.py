#!/usr/bin/python3
# lmkstall.py: a memory stall of its own cgroup for lmkdswap.sh, run under systemd-run --user --scope (MemoryHigh 64M, MemoryMax 400M, no swap): for 2 s of each 4 it takes and gives back 1 MB steps above the high limit (80 MB), which the kernel throttles.
# That stalls /proc/pressure/memory ("some", about half the time) and wakes lmkd, taking nothing of the machine's memory beyond the cgroup limit. Ends when killed (timeout).
import time
while True:
    held, t0 = [], time.time()
    while time.time() - t0 < 2:
        b = bytearray(1 << 20)
        for i in range(0, len(b), 4096): b[i] = 1
        held.append(b)
        if len(held) > 80: held.pop(0)
    held.clear()
    time.sleep(2)

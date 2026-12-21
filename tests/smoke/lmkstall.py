#!/usr/bin/python3
# lmkstall.py: a memory stall of its own cgroup for tests/smoke/lmkdswap.sh, run under systemd-run --user --scope with
# MemoryHigh 64M, MemoryMax 400M and no swap: for 1 s of each 4 it keeps taking and giving back 1 MB steps above the high limit
# (80 MB), which the kernel throttles; then it gives everything back. That is a stall of the machine's memory pressure
# (/proc/pressure/memory, "some", about a quarter of the time), which wakes lmkd, and takes nothing of the machine's memory
# beyond the cgroup's limit. Ends when killed (timeout).
import time
while True:
    held, t0 = [], time.time()
    while time.time() - t0 < 1:
        b = bytearray(1 << 20)
        for i in range(0, len(b), 4096): b[i] = 1
        held.append(b)
        if len(held) > 80: held.pop(0)
    held.clear()
    time.sleep(3)

#!/usr/bin/python3
# lmkstall.py: a memory stall of its own cgroup for tests/smoke/lmkdswap.sh, run under systemd-run --user --scope with
# MemoryHigh 64M, MemoryMax 400M and no swap: it keeps taking and giving back 4 MB steps (100 MB at most), so that the kernel
# throttles it again and again. That is a stall of the machine's memory pressure (/proc/pressure/memory, "some"), which
# wakes lmkd, and takes nothing of the machine's memory beyond the cgroup's limit. Ends when killed (timeout).
import time
held = []
while True:
    b = bytearray(4 << 20)
    for i in range(0, len(b), 4096): b[i] = 1
    held.append(b)
    if len(held) > 25: held.pop(0)
    time.sleep(0.01)

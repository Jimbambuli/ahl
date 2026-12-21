#!/usr/bin/python3
# lmkstall.py: memory stalls of its own cgroup for tests/smoke/lmkdswap.sh, run under systemd-run --user --scope with
# MemoryHigh 64M, MemoryMax 400M and no swap: eight processes keep taking and giving back 2 MB steps (40 MB each at most), so
# that the kernel throttles them again and again. That is a stall of the machine's memory pressure (/proc/pressure/memory,
# "some"), which wakes lmkd, and takes nothing of the machine's memory beyond the cgroup's limit. Ends when killed (timeout).
import os, time
for _ in range(3): os.fork()   # 8 processes of 40 MB at most: 320 MB, below MemoryMax
held = []
while True:
    b = bytearray(2 << 20)
    for i in range(0, len(b), 4096): b[i] = 1
    held.append(b)
    if len(held) > 20: held.pop(0)

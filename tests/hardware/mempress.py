#!/usr/bin/python3
# mempress.py OUTDIR MAX_S FLOOR_MB [SWAP_FREE_PCT]: memory pressure of the whole machine, for tests/hardware/mempressure.sh
# and lmkdpressure.sh (a test machine only). Takes anonymous memory in steps until the machine's MemAvailable is at FLOOR_MB
# or half of its swap is used (clear of systemd-oomd's swap limit); with SWAP_FREE_PCT on past FLOOR_MB into the swap (the
# kernel swaps out its older steps) until only SWAP_FREE_PCT % of the swap is free (a machine about to run out of memory).
# Then it keeps giving back and taking its oldest step, so that every allocation has the kernel reclaim. Ends when
# OUTDIR/press-stop appears or after MAX_S
# seconds, and frees everything. The kernel's OOM killer takes this process first (oom_score_adj 1000), not the world.
# One line each half second in OUTDIR/press.txt: seconds, MemAvailable, MemFree and SwapFree in MB, the machine's memory
# pressure ("some" and "full" avg10), the MB held.
import os, sys, time
O, MAX_S, FLOOR = sys.argv[1], float(sys.argv[2]), int(sys.argv[3])
SWAP = int(sys.argv[4]) if len(sys.argv) > 4 else None
STEP = 64 << 20
open("/proc/self/oom_score_adj", "w").write("1000")
def mem():
    m = {}
    for l in open("/proc/meminfo"):
        k, v = l.split(":"); m[k] = int(v.split()[0]) // 1024
    return m
def psi():
    return " ".join(l.split()[1].split("=")[1] for l in open("/proc/pressure/memory"))
def take(n):
    b = bytearray(n)
    for i in range(0, n, 4096): b[i] = 1   # every page is this process' own
    return b
held, t0, last = [], time.time(), 0.0
log = open(O + "/press.txt", "w")
while time.time() - t0 < MAX_S and not os.path.exists(O + "/press-stop"):
    m = mem()
    if SWAP is None: grow = m["MemAvailable"] > FLOOR + (STEP >> 20) and m["SwapFree"] * 2 >= m["SwapTotal"]
    else: grow = m["SwapFree"] * 100 > m["SwapTotal"] * SWAP
    if grow: held.append(take(STEP))
    elif held: held.pop(0); held.append(take(STEP))
    else: time.sleep(0.05)
    if time.time() - last >= 0.5:
        last = time.time()
        print("%.1f avail %d free %d swapfree %d psi %s held %d" % (last - t0, m["MemAvailable"], m["MemFree"], m["SwapFree"], psi(), len(held) * (STEP >> 20)), file=log, flush=True)
held.clear()
print("%.1f end%s" % (time.time() - t0, " (stopped)" if os.path.exists(O + "/press-stop") else " (time)"), file=log, flush=True)

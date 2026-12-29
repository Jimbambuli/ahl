#!/usr/bin/python3
# lmkstall.py FILE COMMAND...: a memory stall for lmkdswap.sh, by processes of this script that COMMAND (systemd-run --user --scope) puts in a cgroup of their own (MemoryHigh 128M, MemoryMax 400M, no swap): 64 MB stay held, beside them workers take and give back 1 MB steps (160 MB together), which the kernel throttles over the first limit.
# That stalls /proc/pressure/memory ("some") and wakes lmkd, taking nothing of the machine's memory beyond the cgroup limit. Ends when killed (timeout).
# How much of the time the machine then counts as stalled goes by what else it does: the same work is nearly all of it on an idle machine (above ro.lmk.stall_limit_critical, where lmkd spares only
# whom the user sees or hears) and next to nothing on a busy one. So it is measured and held at WANTED of the time, by how long the workers work in each PERIOD. This process does it from outside the
# throttled cgroup, and ends their work by killing them: the kernel makes one over the limit sleep for up to 2 s, which nothing else ends. The next workers wait forked: over the limit a fork takes seconds.
# lmkd ends a process only while the machine reclaims or reads file pages again it had dropped (/proc/vmstat), as in a real shortage. A cgroup's own reclaim is not counted there, its refaults are:
# with each step 1 MB of FILE (written here) is read, which is larger than what the limit leaves for its pages: each was pushed out since.
import mmap, os, signal, struct, subprocess, sys, time
WANTED, PERIOD = 0.30, 0.25   # (short: a throttled worker soon reads no more, and lmkd looks every 10 to 100 ms whether pages were read again)
N, SIZE = min(12, os.cpu_count() or 1), 96   # (SIZE: FILE's, MB)
WORKS = "work"   # (COMMAND's last argument in the cgroup)
file = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT, 0o600)
control = os.open(sys.argv[1] + ".control", os.O_RDWR | os.O_CREAT, 0o600); os.ftruncate(control, 4096)
shared = mmap.mmap(control, 4096)   # words: the round whose workers may work, the round whose workers are there, their pids
GO, THERE, PIDS = 0, 1, 2
get = lambda i: struct.unpack_from("i", shared, 4 * i)[0]
def put(i, v): struct.pack_into("i", shared, 4 * i, v)

def stalled():   # seconds of "some" so far
    with open("/proc/pressure/memory") as f: return int(f.readline().rsplit("total=", 1)[1]) / 1e6

def work(n, turn):
    at, held = turn * N + n, []
    while get(GO) != turn: time.sleep(0.002)
    while True:
        b = bytearray(1 << 20)
        for i in range(0, len(b), 4096): b[i] = 1
        held.append(b)
        if len(held) > 160 // N: held.pop(0)
        os.pread(file, 1 << 20, at % SIZE << 20); at += N

if sys.argv[2] == WORKS:
    kept, turn = bytearray(b"x") * (64 << 20), 0
    while True:
        turn += 1
        for n in range(N):
            pid = os.fork()
            if pid == 0: work(n, turn)
            put(PIDS + n, pid)
        put(THERE, turn)
        for n in range(N): os.wait()
for i in range(SIZE): os.pwrite(file, os.urandom(1 << 20), i << 20)
os.fsync(file); os.posix_fadvise(file, 0, 0, os.POSIX_FADV_DONTNEED)   # (its pages are then of the cgroup that reads them)
subprocess.Popen(sys.argv[2:] + [sys.executable, "-I", os.path.abspath(__file__), sys.argv[1], WORKS])
turn, works, s, t = 0, WANTED * PERIOD, stalled(), time.monotonic()
while True:
    turn += 1
    while get(THERE) != turn: time.sleep(0.002)
    time.sleep(max(0.0, t + PERIOD - time.monotonic()))
    s1, t1 = stalled(), time.monotonic(); now = (s1 - s) / (t1 - t); s, t = s1, t1
    if turn > 1: works = min(0.9 * PERIOD, max(0.02, works * min(1.3, max(0.7, WANTED / max(now, 0.01)))))
    print("stalled %.2f of %.2f s; next: work for %.3f s" % (now, PERIOD, works), flush=True)
    put(GO, turn); time.sleep(works)
    for n in range(N): os.kill(get(PIDS + n), signal.SIGKILL)

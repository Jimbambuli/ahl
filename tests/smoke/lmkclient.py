#!/usr/bin/python3
# lmkclient.py OUTDIR: a client of the world's lmkd in ActivityManagerService's place, for tests/hardware/lmkdpressure.sh and tests/smoke/lmkdswap.sh
# (beside the broker: world.sh, AHL_WORLD_IN). Processes of its own (100 MB each) registered with the oom adj of cached
# apps (900 to 950), a previous app (700), a service (500), a perceptible (200) and a foreground app (0), and lmkd's kill
# reports. One line each half second in OUTDIR/client.txt until OUTDIR/client-stop: seconds, MemAvailable, MemFree and
# SwapFree in MB, the machine's memory pressure ("some" and "full" avg10), who is alive.
import os, select, socket, struct, sys, time
O = sys.argv[1]
ROLES = [("cached950", 950), ("cached920", 920), ("cached910", 910), ("cached900", 900), ("previous700", 700), ("service500", 500), ("perceptible200", 200), ("foreground0", 0)]
def mem():
    m = {}
    for l in open("/proc/meminfo"):
        k, v = l.split(":"); m[k] = int(v.split()[0]) // 1024
    return m
def psi():
    return " ".join(l.split()[1].split("=")[1] for l in open("/proc/pressure/memory"))
while not os.path.exists("/dev/socket/lmkd"): time.sleep(0.05)
s = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
for i in range(100):
    try: s.connect("/dev/socket/lmkd"); break
    except OSError: time.sleep(0.05)
procs = {}
for n, (name, adj) in enumerate(ROLES):
    r, w = os.pipe(); pid = os.fork()
    if pid == 0:
        b = bytearray(100 << 20)
        for i in range(0, len(b), 4096): b[i] = 1
        os.write(w, b"x")
        while True:
            time.sleep(1)
            for i in range(0, len(b), 4096 * 64): b[i] = 2   # stays in use
    os.read(r, 1); procs[pid] = (name, adj)
    s.send(struct.pack(">5i", 1, pid, 10001 + n, adj, 0))         # LMK_PROCPRIO pid uid oomadj PROC_TYPE_APP
s.send(struct.pack(">2i", 5, 0))                                   # LMK_SUBSCRIBE LMK_ASYNC_EVENT_KILL
log = open(O + "/client.txt", "w"); t0 = time.time(); alive = dict(procs)
print("0.0 registered " + " ".join("%s=%d" % (v[0], k) for k, v in procs.items()), file=log, flush=True)
while not os.path.exists(O + "/client-stop"):
    if select.select([s], [], [], 0.5)[0]:
        p = s.recv(64); f = struct.unpack(">%di" % (len(p) // 4), p)
        if len(f) < 4:   # (lmkd's other packets, or its connection closed: told, not a crash of the client)
            print("%.2f packet of %d bytes %s" % (time.time() - t0, len(p), f), file=log, flush=True)
            if not p:
                for d in os.listdir("/proc"):   # lmkd's life: what of it is left in the world
                    try:
                        if "lmkd" in open("/proc/%s/cmdline" % d).read(): print("lmkd process %s %s" % (d, [l for l in open("/proc/%s/status" % d) if l.startswith("State")]), file=log, flush=True)
                    except OSError: pass
                break
            continue
        m = mem()
        if f[0] == 6: print("%.2f LMKD-KILL %s pid %d rss %d kB; avail %d free %d swapfree %d psi %s" % (time.time() - t0, procs.get(f[1], ("?",))[0], f[1], f[3], m["MemAvailable"], m["MemFree"], m["SwapFree"], psi()), file=log, flush=True)
        continue
    for pid in list(alive):
        try:
            if os.waitpid(pid, os.WNOHANG)[0]: print("%.2f gone %s status" % (time.time() - t0, alive.pop(pid)[0]), file=log, flush=True)
        except ChildProcessError: alive.pop(pid)
    m = mem()
    print("%.1f avail %d free %d swapfree %d psi %s alive %s" % (time.time() - t0, m["MemAvailable"], m["MemFree"], m["SwapFree"], psi(), ",".join(v[0] for v in alive.values())), file=log, flush=True)
s.send(struct.pack(">3i", 4, -1000, 1001)); r = s.recv(64)        # LMK_GETKILLCNT over all adj
print("%.1f end killcount %s alive %s" % (time.time() - t0, struct.unpack(">2i", r)[1] if len(r) == 8 else "?", ",".join(v[0] for v in alive.values())), file=log, flush=True)
for pid in alive: os.kill(pid, 9)

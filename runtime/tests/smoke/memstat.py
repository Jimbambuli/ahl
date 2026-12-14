# memstat.py ROOTPID...: (measurement helper, host side; tests/smoke/zygcost.sh) the memory of every process below ROOTPID
# (the world's sandbox) as the kernel counts it (/proc/PID/smaps_rollup: PSS splits each shared page among the processes
# that map it, USS = Private_Clean + Private_Dirty), one line per process, then the sums per group. A process' group is its
# app sandbox (the pid namespace of an AOSP zygote, named by the zygote's first app process) or "world" (the broker, the
# native services, the render servers, the sandboxes' launchers). Values in kB; "-" where the kernel did not show them.
# Columns: group pid ppid threads fds rss pss pss_anon pss_file uss private_dirty name
# env MEMSTAT_MAPS=FILE: also each process' memory by mapping (/proc/PID/smaps, the same values summed per mapping name; memkinds.py
# sorts them into kinds): pid name rss pss uss private_dirty shared mappings. Without the kernel's anon_vma_name (CONFIG_ANON_VMA_NAME)
# an anonymous mapping has no name: "[anon]" for writable ones, "[anon:stack]" where a thread's stack pointer lies in it
# (/proc/PID/task/TID/syscall: the threads blocked in a system call; a running thread's stack stays "[anon]"), "[anon:low4g]"
# for a writable one below 4 GiB (ART's heap spaces, which it keeps there for its 32-bit references), "[anon:ro]" else.
# env MEMSTAT_THREADS=FILE: each process' threads by name (/proc/PID/task/TID/comm, digits as "N"): pid name count.
# env MEMSTAT_KSM=FILE: how much of the writable private anonymous memory has the same content as another page (what KSM
# could merge): the pages present and mapped by this process alone (/proc/PID/pagemap bits 63 and 56), read through
# /proc/PID/mem and compared by content over all processes; per process and in total: pages, zero pages, pages whose
# content another page has too.
import os, sys

def read(path):
    try:
        with open(path, "rb") as f: return f.read().decode("utf-8", "replace")
    except OSError: return None

procs = {}
for d in os.listdir("/proc"):
    if not d.isdigit(): continue
    st = read(f"/proc/{d}/status")
    if st is None: continue
    s = dict(l.split(":", 1) for l in st.splitlines() if ":" in l)
    cmd = (read(f"/proc/{d}/cmdline") or "").replace("\0", " ").strip() or "[" + s.get("Name", "").strip() + "]"
    try: ns = os.readlink(f"/proc/{d}/ns/pid")
    except OSError: ns = None
    # a render server's working directory names whose it is (render-server.sh: DW/venus/hal-SERVICE or app-UID)
    cwd = ""
    if "virgl_" in cmd:
        try: cwd = " cwd=" + os.path.basename(os.readlink(f"/proc/{d}/cwd"))
        except OSError: pass
    procs[int(d)] = {"ppid": int(s["PPid"]), "threads": s.get("Threads", "-").strip(), "cmd": cmd, "ns": ns, "cwd": cwd}

roots = {int(a) for a in sys.argv[1:]}
below = set()
for p in procs:
    q = p
    while q in procs and q not in roots and q > 1: q = procs[q]["ppid"]
    if q in roots: below.add(p)

def mem(p):
    r = read(f"/proc/{p}/smaps_rollup")
    if r is None: return None
    m = {}
    for l in r.splitlines()[1:]:
        k, v = l.split(":", 1)
        m[k] = int(v.split()[0])
    return m

# the zygotes (AOSP's app_process64 -Xzygote names itself zygote64) and their pid namespaces; a group is named by the first
# app process the zygote forked (its process name without :suffix), "sys" for the shared one is its first package's
zyg = {p: procs[p]["ns"] for p in below if procs[p]["cmd"].split()[0] in ("zygote64", "zygote")}
name = {}
for z, ns in zyg.items():
    kids = sorted(p for p in below if procs[p]["ppid"] == z)
    name[ns] = procs[kids[0]]["cmd"].split()[0].split(":")[0] if kids else "zygote-" + str(z)
def maps(p, out):
    r = read(f"/proc/{p}/smaps")
    if r is None: return
    sps = set()   # the stack pointers of the threads blocked in a system call
    try:
        for t in os.listdir(f"/proc/{p}/task"):
            f = (read(f"/proc/{p}/task/{t}/syscall") or "").split()
            if len(f) >= 8 and f[0] not in ("running", "-1"): sps.add(int(f[-2], 16))
    except OSError: pass
    agg = {}; cur = None; anon = []
    for l in r.splitlines():
        h = l.split(None, 5)
        if "-" in h[0] and not h[0].endswith(":"):
            lo, hi = (int(x, 16) for x in h[0].split("-"))
            n = h[5].strip() if len(h) > 5 else ""
            if not n: n = ("[anon:stack]" if any(lo <= sp < hi for sp in sps) else "[anon:low4g]" if hi <= 1 << 32 else "[anon]") \
                if "w" in h[1] else "[anon:ro]"
            if kout is not None and "w" in h[1] and h[1][3] == "p" and (n.startswith("[anon") or n in ("[heap]", "[stack]")): anon.append((lo, hi))
            cur = agg.setdefault(n, [0] * 6); cur[5] += 1
        elif cur is not None and len(h) >= 2 and h[0].endswith(":"):
            k = h[0][:-1]; v = int(h[1]) if h[1].isdigit() else 0
            if k == "Rss": cur[0] += v
            elif k == "Pss": cur[1] += v
            elif k in ("Private_Clean", "Private_Dirty"): cur[2] += v; cur[3] += v if k == "Private_Dirty" else 0
            elif k in ("Shared_Clean", "Shared_Dirty"): cur[4] += v
    for n, v in agg.items():
        if v[0]: out.write("\t".join(map(str, [p] + [n] + v)) + "\n")
    if kout is not None: ksm(p, anon)

PAGE = os.sysconf("SC_PAGE_SIZE"); ZERO = bytes(PAGE); seen = {}; ksum = [0, 0]
def ksm(p, ranges):
    import hashlib, struct
    n = z = 0; hs = []
    try:
        with open(f"/proc/{p}/pagemap", "rb", 0) as pm, open(f"/proc/{p}/mem", "rb", 0) as mem:
            for lo, hi in ranges:
                k = (hi - lo) // PAGE; pm.seek(lo // PAGE * 8); bits = struct.unpack(f"{k}Q", pm.read(k * 8))
                for i, b in enumerate(bits):
                    if not (b >> 63 & 1 and b >> 56 & 1): continue   # present, mapped by this process alone
                    try: mem.seek(lo + i * PAGE); d = mem.read(PAGE)
                    except OSError: continue
                    n += 1
                    if d == ZERO: z += 1
                    else: hs.append(hashlib.blake2b(d, digest_size=16).digest())
    except OSError: return
    for h in hs: seen[h] = seen.get(h, 0) + 1
    kout.write(f"{p}\t{n}\t{z}\n"); ksum[0] += n; ksum[1] += z

def threads(p):
    import re
    c = {}
    try:
        for t in os.listdir(f"/proc/{p}/task"):
            n = re.sub(r"[0-9]+", "N", (read(f"/proc/{p}/task/{t}/comm") or "?").strip())
            c[n] = c.get(n, 0) + 1
    except OSError: return
    for n, k in sorted(c.items(), key=lambda x: -x[1]): tout.write(f"{p}\t{n}\t{k}\n")
tout = open(os.environ["MEMSTAT_THREADS"], "w") if os.environ.get("MEMSTAT_THREADS") else None

kout = open(os.environ["MEMSTAT_KSM"], "w") if os.environ.get("MEMSTAT_KSM") else None
if kout: kout.write("pid\tpages\tzero_pages\n")

mout = open(os.environ["MEMSTAT_MAPS"], "w") if os.environ.get("MEMSTAT_MAPS") else None
if mout: mout.write("pid\tname\trss\tpss\tuss\tprivate_dirty\tshared\tmappings\n")
groups = {}
print("group\tpid\tppid\tthreads\tfds\trss\tpss\tpss_anon\tpss_file\tuss\tprivate_dirty\tname")
for p in sorted(below):
    i = procs[p]; m = mem(p)
    g = name.get(i["ns"], "world")
    try: fds = str(len(os.listdir(f"/proc/{p}/fd")))
    except OSError: fds = "-"
    v = ["-"] * 6 if m is None else [m.get("Rss", 0), m.get("Pss", 0), m.get("Pss_Anon", 0), m.get("Pss_File", 0),
                                      m.get("Private_Clean", 0) + m.get("Private_Dirty", 0), m.get("Private_Dirty", 0)]
    q = i["ppid"]
    while q in procs and q not in zyg and q > 1: q = procs[q]["ppid"]
    # app: forked by the zygote (or below such a process); sandbox: the sandbox' own launcher processes in its namespace
    role = "zygote" if p in zyg else "app" if q in zyg else "sandbox" if i["ns"] in name else "world"
    print("\t".join(map(str, [g, p, i["ppid"], i["threads"], fds] + v + [role + " " + i["cmd"][:90] + i["cwd"]])))
    if mout: maps(p, mout)
    if tout: threads(p)
    sums = groups.setdefault(g, [0] * 7)
    sums[0] += 1
    if m is not None:
        for k, x in enumerate(v): sums[1 + k] += x
print("#sum\tgroup\tprocesses\trss\tpss\tpss_anon\tpss_file\tuss\tprivate_dirty")
total = [0] * 7
for g in sorted(groups):
    print("#sum\t" + g + "\t" + "\t".join(map(str, groups[g])))
    total = [a + b for a, b in zip(total, groups[g])]
print("#sum\tTOTAL\t" + "\t".join(map(str, total)))
if kout:   # pages: the present exclusive anonymous ones; zero: of them all zero; same: non-zero pages whose content another such page has
    kout.write(f"#total\tpages {ksum[0]}\tzero {ksum[1]}\tsame {sum(c - 1 for c in seen.values())}\tpage_kb {PAGE // 1024}\n")

# memstat.py ROOTPID...: (measurement helper, host side; tests/smoke/zygcost.sh) the memory of every process below ROOTPID
# (the world's sandbox) as the kernel counts it (/proc/PID/smaps_rollup: PSS splits each shared page among the processes
# that map it, USS = Private_Clean + Private_Dirty), one line per process, then the sums per group. A process' group is its
# app sandbox (the pid namespace of an AOSP zygote, named by the zygote's first app process) or "world" (the broker, the
# native services, the render servers, the sandboxes' launchers). Values in kB; "-" where the kernel did not show them.
# Columns: group pid ppid threads fds rss pss pss_anon pss_file uss private_dirty name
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

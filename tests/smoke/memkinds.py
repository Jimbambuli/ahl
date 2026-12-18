# memkinds.py MEM.tsv MAPS.tsv: (measurement analysis, zygcost.sh) the world's memory of one step by group of processes and by
# kind of memory, as markdown tables in MB (kB/1000): PSS, USS, Private_Dirty and shared (Rss - USS).
# Groups: the broker (system_server), the system's packages (their shared sandbox and zygote), apps, native services, HALs,
# render servers, the broker's helpers (bwrap, scripts, logcat, desktop bridge), the property area.
# Kinds from the mappings' names (memstat.py MEMSTAT_MAPS). The kernel has no anon_vma_name (CONFIG_ANON_VMA_NAME), so AOSP's
# names of anonymous memory (dalvik-*, scudo:*, stack_and_tls:*) are missing; the kinds of anonymous memory are told apart by
# what the kernel shows: ART's heap spaces lie below 4 GiB (32-bit references), a thread's stack holds its stack pointer (only
# the threads blocked in a system call), the rest is malloc's heap together with ART's other anonymous memory (card table,
# bitmaps, LinearAlloc) and the libraries' own mappings.
import collections, sys

KINDS = ["Java heap", "ART other", "anonymous other (malloc etc.)", "stacks", "code native", "code Java", "graphics",
         "shared other (memfd)", "files other"]

def kind(n):
    if n == "[anon:low4g]": return "Java heap"
    if n in ("[anon]", "[heap]", "[anon:ro]"): return "anonymous other (malloc etc.)"
    if n in ("[stack]", "[anon:stack]"): return "stacks"
    if n.startswith("/memfd:"):
        m = n[7:]
        if m.startswith(("jit-", "dalvik", "art-")): return "ART other"
        if m.startswith(("vkr", "gralloc", "minigbm", "venus", "vn_", "virgl", "udmabuf")) or "buffer" in m: return "graphics"
        return "shared other (memfd)"
    if n.startswith(("/dmabuf", "/dev/dri", "/dev/udmabuf", "/dev/kgsl", "anon_inode:dmabuf", "/memfd:udmabuf")): return "graphics"
    if n.startswith("[") or n.startswith("anon_inode"): return "anonymous other (malloc etc.)"
    b = n.replace(" (deleted)", "").rsplit("/", 1)[-1]
    if b.endswith((".oat", ".odex", ".vdex", ".art", ".jar", ".apk", ".dex")): return "code Java"
    if ".so" in b or "/bin/" in n or "/bin64/" in n or b in ("linker64", "app_process64") or "/libexec/" in n: return "code native"
    return "files other"

def group(g, role, cmd, sysg):
    c = cmd.split()[0] if cmd else ""
    if "broker.dex" in cmd: return "system_server (broker)", "system_server"
    if "virgl_" in cmd: return "render servers", "virgl " + cmd.split("cwd=")[-1] if "cwd=" in cmd else "virgl"
    if "ahl_property_area" in cmd: return "property area", "ahl_property_area"
    if g != "world":
        return ("system packages" if g in sysg else "Apps"), ("zygote " + g if role == "zygote" else "bwrap " + g if role == "sandbox" else c)
    if "/bin/hw/" in cmd or "ahl_audio_hal" in cmd or "ahl_vaapi" in cmd: return "HALs", c.split("/")[-1]
    if c in ("bwrap", "bash", "/system/bin/sleep", "sleep", "/system/bin/logcat") or "ahl_desktop_bridge" in cmd or "device-world" in cmd:
        return "broker helpers", c.split("/")[-1]
    return "native services", c.split("/")[-1]

rows = [l.rstrip("\n").split("\t") for l in open(sys.argv[1]) if l[0] not in "#g" and l.count("\t") >= 11]
# the shared sandbox of the system's packages: the group of the persistent network stack or of the starter app (home)
sysg = {r[0] for r in rows if r[11].split(" ", 1)[-1].split()[0] in ("com.android.networkstack.process", "io.github.jimbambuli.ahl.settings")}
gp = {}
for r in rows:
    role, cmd = r[11].split(" ", 1) if " " in r[11] else (r[11], "")
    gp[r[1]] = group(r[0], role, cmd, sysg)
# [group][kind] = [pss, uss, pd, shared]; per process too
G = collections.defaultdict(lambda: collections.defaultdict(lambda: [0] * 4)); P = collections.defaultdict(lambda: collections.defaultdict(lambda: [0] * 4))
N = collections.Counter(gp[r[1]] for r in rows); GN = collections.Counter(gp[r[1]][0] for r in rows)
for l in open(sys.argv[2]):
    f = l.rstrip("\n").split("\t")
    if f[0] == "pid" or f[0] not in gp: continue
    rss, pss, uss, pd, sh = (int(x) for x in f[2:7]); k = kind(f[1])
    for d in (G[gp[f[0]][0]][k], P[gp[f[0]]][k], G["total"][k]):
        d[0] += pss; d[1] += uss; d[2] += pd; d[3] += sh

def table(title, D, keys, n):
    for i, what in enumerate(("PSS", "USS", "Private_Dirty")):
        print(f"\n#### {title}: {what}\n")
        print("| | n | " + " | ".join(KINDS) + " | total |"); print("|---" * (len(KINDS) + 3) + "|")
        for k in keys:
            v = [D[k][x][i] for x in KINDS]
            print(f"| {k[1] if isinstance(k, tuple) else k} | {n(k)} | " + " | ".join("%.1f" % (x / 1000) for x in v) + " | **%.1f** |" % (sum(v) / 1000))
order = sorted((g for g in G if g != "total"), key=lambda g: -sum(G[g][k][0] for k in KINDS)) + ["total"]
table("groups by kind of memory (MB)", G, order, lambda g: GN[g] if g != "total" else len(rows))
big = sorted(P, key=lambda p: -sum(P[p][k][0] for k in KINDS))
big = [p for p in big if sum(P[p][k][0] for k in KINDS) >= 8000]
table("processes from 8 MB PSS by kind of memory (MB)", P, big, lambda p: N[p])

#!/usr/bin/env python3
"""sandboxof.py PID UID: what the sandbox of an app's process gives it, as text of which two runs compare equal where they give the same: its mounts, its descriptors, its and its
zygote's rights, its namespaces with their owners' maps, its environment, the processes beside it. What two sandboxes of one app always differ in (numbers of mounts, processes and
namespaces, addresses) has a word in place of it. Read from outside; run it as the user the world runs as."""
import ctypes, fcntl, os, re, sys

pid = int(sys.argv[1]); uid = sys.argv[2]
def read(p):
    try:
        with open(p, 'rb') as f: return f.read().decode(errors='replace')
    except OSError as e: return f'({e.strerror})\n'
def link(p):
    try: return os.readlink(p)
    except OSError as e: return f'({e.strerror})'
def status(p): return dict(l.split(':', 1) for l in read(f'/proc/{p}/status').splitlines() if ':' in l)
def parent(p): return int(status(p).get('PPid', '0'))

def say(kind, lines):
    for l in lines: print(f'{kind:9} {l}')

# the mounts, in the order of their places; a mount below another at the same place too
def mounts(p):
    out = []
    for l in read(f'/proc/{p}/mountinfo').splitlines():
        a, b = l.split(' - ', 1); f = a.split(); fs, src, sup = b.split(' ', 2)
        dev = 'N' if fs in ('tmpfs', 'proc', 'devpts', 'fuse') else f[2]   # one of the sandbox' own has a number of its own
        prop = ' '.join('master' if x.startswith('master:') else x.split(':')[0] for x in f[6:])
        out.append(f'{f[4]} <- {f[3]} dev {dev} {f[5]} [{prop}] {fs} {src} {sup}')
    return sorted(out)
say('mount', mounts(pid))

def descriptors(p):
    out = []
    try: names = os.listdir(f'/proc/{p}/fd')
    except OSError as e: return [f'({e.strerror})']   # (not dumpable: its app tells, Inside)
    for n in names:
        t = re.sub(r'\[\d+\]|:\d+', '[N]', link(f'/proc/{p}/fd/{n}'))
        flags = dict(l.split(':', 1) for l in read(f'/proc/{p}/fdinfo/{n}').splitlines() if ':' in l).get('flags', '').strip()
        out.append(f'{t} flags {flags}')
    return sorted(out)

RIGHTS = 'Uid Gid Groups CapInh CapPrm CapEff CapBnd CapAmb NoNewPrivs Seccomp Seccomp_filters Umask SigIgn SigBlk'.split()
def rights(p):
    s = status(p); return [f'{k} {" ".join(s.get(k, "-").split())}' for k in RIGHTS]

libc = ctypes.CDLL(None, use_errno=True)
def owner(fd): return fcntl.ioctl(fd, 0xb701)
def spaces(p):
    out = []
    for n in ('cgroup', 'ipc', 'mnt', 'net', 'pid', 'time', 'user', 'uts'):
        same = link(f'/proc/{p}/ns/{n}') == link(f'/proc/self/ns/{n}')
        up = 0   # how many user namespaces it is below this one
        try:
            fd = os.open(f'/proc/{p}/ns/{n}', os.O_RDONLY)
            u = fd if n == 'user' else owner(fd); me = os.stat('/proc/self/ns/user').st_ino
            while os.fstat(u).st_ino != me: u = fcntl.ioctl(u, 0xb702); up += 1
        except OSError as e: up = f'({e.strerror})'
        out.append(f'{n} {"this" if same else "own"} owner {up} below')
    for m in ('uid_map', 'gid_map', 'setgroups'): out.append(f'{m} {" ".join(read(f"/proc/{p}/{m}").split())}')
    return out

zygote = parent(pid)
say('app-fd', descriptors(pid)); say('zygote-fd', descriptors(zygote))
say('app', rights(pid)); say('zygote', rights(zygote)); say('ns', spaces(pid)); say('zygote-ns', spaces(zygote))
say('limits', [' '.join(l.split()) for l in read(f'/proc/{pid}/limits').splitlines()])
say('app-env', sorted(read(f'/proc/{pid}/environ').replace('\0', '\n').split('\n'))); say('root', [link(f'/proc/{pid}/cwd')])
say('oom', [read(f'/proc/{zygote}/oom_score_adj').strip()])
# what of the files the zygote has mapped is said by paths
say('map', sorted({l.split(None, 5)[5] for l in read(f'/proc/{pid}/maps').splitlines() if len(l.split(None, 5)) > 5 and l.split(None, 5)[5].startswith('/')
                   and not re.search(r'\(deleted\)|/data/data/|/data/user', l)}))
# the directories and files that carry the mounts, and what is in /dev
def tree(p, d, deep):
    out = []
    try: names = sorted(os.listdir(f'/proc/{p}/root{d}'))
    except OSError as e: return [f'{d} ({e.strerror})']
    for n in names:
        s = os.lstat(f'/proc/{p}/root{d}/{n}'); q = f'{d}/{n}'.replace('//', '/')
        out.append(f'{q} {s.st_mode:o} owner {"own" if s.st_uid == os.getuid() else s.st_uid}')
        if deep and s.st_mode & 0o170000 == 0o040000: out += tree(p, q, deep - 1)
    return out
say('tree', [l for d, deep in (('/', 0), ('/dev', 2), ('/data', 1), ('/data/misc', 0), ('/storage', 1), ('/mnt', 0), ('/metadata', 2)) for l in tree(pid, d, deep)])
# the processes of its pid namespace, by what they are
me = link(f'/proc/{pid}/ns/pid'); names = []
for p in filter(str.isdigit, os.listdir('/proc')):
    if link(f'/proc/{p}/ns/pid') == me:
        c = read(f'/proc/{p}/cmdline').split('\0')[0].split(' ')[0]; s = status(p)
        names.append(f'{c.split("/")[-1]} {s.get("Name", "?").strip()} caps {s.get("CapEff", "?").strip()} bnd {s.get("CapBnd", "?").strip()} nnp {s.get("NoNewPrivs", "?").strip()} filters {s.get("Seccomp_filters", "?").strip()}')
say('process', sorted(names))

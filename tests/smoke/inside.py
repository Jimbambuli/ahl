#!/usr/bin/env python3
"""inside.py A B: the differences between what two processes of the same app told about themselves (tests/apps/isotest Inside; sandboxof.py for the view from outside), with what
two starts always differ in (numbers of mounts, processes and namespaces, addresses) replaced by a word. "- " only A has, "+ " only B. Lines that may differ are counted by their
reason alone. Exit 0: nothing else differs."""
import collections, re, sys

# (kind, what the line matches, why it may differ). Nothing belongs here that gives a process more than it had.
MAY = [
    ('environ', r'^AHL_(OWN|STORE_FD)(=|$)', "the zygote's own variables, not in the process' environment"),
    # one step: a sandbox made at once with bwrap's own first process; two: one that becomes the app's, whose zygote is the first process
    ('process', r'^bwrap ', "bwrap's first process: the zygote is it"),
    ('process', r'^(zygote64|zygote_next-ini) PPid=', "bwrap's first process: the zygote is it"),
    ('(zygote-)?ns', r'^net own owner \d below$', "the network of an app without INTERNET is made by its zygote, below its user namespace: no process has a right in either"),
    ('map', r'^/(dev/__properties__/)?(u:object_r:|propert)', "the properties an app of another domain has mapped are named without the directory whose place its domain's view has"),
]
def norm(kind, t, names):
    # the world's directory, the tree's, a package's and an overlay's own names
    t = re.sub(r'ahl-world\.\w+', 'WORLD', t); t = re.sub(r'\S*/(device/(apex|system|vendor|product|odm|oem|system_ext)\b)', r'TREE/\1', t); t = re.sub(r'~~[\w-]+=*', '~~X', t); t = re.sub(r'\S*/sysconfig\.xml(?= )', 'TEST/sysconfig.xml', t); t = re.sub(r'/isolated/99\d+', '/isolated/N', t)
    t = re.sub(r'(io\.github[\w.]*?)-[\w-]{16,}=*', r'\1-X', t); t = re.sub(r'(android-dynamic_\d+)-\w+', r'\1-X', t)
    if kind == 'mount' and ' - ' in t:
        a, b = t.split(' - ', 1); f = a.split(); fs, src, sup = b.split(' ', 2)
        prop = ' '.join(x.split(':')[0] for x in f[6:])
        if fs in ('tmpfs', 'proc', 'devpts', 'fuse'): f[2] = 'N'
        # (its place in the order counts only for mounts on one another at one place)
        return f'{f[4]} <- {re.sub("venus-app-[^/]*", "venus-app-N", f[3])} dev {f[2]} {f[5]} [{prop}] {fs} {src} {sup}'
    if kind == 'fd':
        t = re.sub(r'^\d+ ', '', t); return re.sub(r'\[\d+\]|:\d+', '[N]', re.sub(r'/proc/\d+/', '/proc/N/', t))
    if kind == 'ns': return re.sub(r'\[\d+\]', '[N]', t)
    if kind == 'property': t = re.sub(r'(ro\.[\w.]*(fingerprint|incremental)\]).*', r'\1', t)   # (the tree's)
    if kind == 'net': return re.sub(r':.*', '', t).strip()
    if kind == 'environ': return re.sub(r'^(AHL_STORE_FD)=.*', r'\1', t)
    if kind in ('tree', 'mount', 'app-fd', 'zygote-fd', 'map'): return re.sub(r'venus-app-[^/ ]*', 'venus-app-N', t)
    if kind == 'property': return re.sub(r'^(\[(sys\.|ahl\.|debug\.|init\.svc|ro\.boottime|persist\.|service\.|dev\.|cache_key|ro\.ahl\.|ro\.runtime)[^]]*\]).*', r'\1', t)
    return t
def load(f):
    all_ = [l.rstrip('\n').split(' ', 1) for l in open(f, errors='replace')]
    all_ = [(k[0], k[1].strip() if len(k) > 1 else '') for k in all_ if k[0]]
    # a record with nothing in it would equal any other
    own = [t for k, t in all_ if k == 'process' and t.startswith('self ')]
    if not any(k == 'app' for k, _ in all_) and not (own and re.search(r'CapEff=[0-9a-f]{16};.*Seccomp_filters=\d', own[0])): sys.exit(f'{f}: nothing told of the process itself')
    all_ = [(k, t) for k, t in all_ if not (k == 'fd' and '(e2)' in t)]   # (closed while they were counted)
    if len(all_) < 100: sys.exit(f'{f}: {len(all_)} lines')
    names = {}
    for k, t in all_:
        if k == 'process' and (m := re.match(r'(\S+) cmdline=([^; ]*)[^;]*;Name=([^;]*)', t)): names[m[1]] = m[3] if m[2].endswith('app_process64') else m[2].split('/')[-1] or '?'
    n = collections.Counter()
    for k, t in all_:
        if k != 'process' or ' cmdline=' not in t: n[k, norm(k, t, names)] += 1; continue
        # (zygote_next blocks signals for moments while it forks) a process by what it is, each field a line: its parent by what that is, its own numbers not at all
        p, rest = t.split(' ', 1); cmd, *fields = norm(k, rest, names).split(';'); who = 'self' if p == 'self' else names[p]
        n[k, f'{who} there'] += 1
        for f in fields:
            f = re.sub(r'^PPid=(\d+)', lambda m: 'PPid=' + names.get(m[1], m[1]), f)
            if not re.match(r'NStgid=|NSsid=|SigBlk=' if who == 'zygote_next' else r'NStgid=|NSsid=', f): n[k, f'{who} {f}'] += 1
    return collections.Counter({k: 1 if 'socket:[N]' in k[1] else v for k, v in n.items()})   # (how many calls to the broker are under way)
a, b = load(sys.argv[1]), load(sys.argv[2]); bad = 0
# one filter more is the one that refuses unshare(CLONE_NEWNET) and signals to the zygote; any other number counts
for k, t in list(a):
    if m := re.match(r'(.*[ _]filters[= ])(\d+)$', t) if k in ('process', 'app', 'zygote') else None:
        more = (k, m[1] + str(int(m[2]) + 1))
        if b[more] == a[k, t]: b[k, t] = b.pop(more); print(f'  {k} {m[1]}: one filter more')
reasons = collections.Counter()
for sign, only in (('-', a - b), ('+', b - a)):
    for (k, t), n in sorted(only.items()):
        why = next((w for kind, m, w in MAY if re.fullmatch(kind, k) and re.search(m, t)), None)
        if why: reasons[f'{sign} {why}'] += 1; continue
        bad += 1; print(f'{sign} {k} {t}' + (f' x{n}' if n > 1 else ''))
for why, n in reasons.items(): print(f'  may differ, {n} lines {why}')
print(f'{bad} differences, {sum(a.values())} and {sum(b.values())} lines')
sys.exit(bad != 0)

#!/usr/bin/env python3
"""standin-list.py JAVAP CLASSPATH StandIns.java system-services.txt: every method of a stand-in's interface is answered (the
line's zero: list or its class in ahl.StandIns) or named in a line "refused NAME METHOD,METHOD reason"; else the build fails.
Apps reach the stand-ins of APPS, so nothing of those is refused."""
import re, subprocess, sys

APPS = {'netstats'}


def main(javap, classpath, source, listfile):
    src = open(source, encoding='utf-8').read()
    classes = {m[1].lower(): m[0] for m in re.finditer(r'\n    static final class (\w+) extends StandIn \{.*?\n    \}\n', src, re.S)}
    standins, refused, bad = {}, {}, []
    for n, line in enumerate(open(listfile, encoding='utf-8'), 1):
        w = line.split(None, 4)
        if w[:1] == ['standin']:
            standins[w[1]] = (w[2], w[3].removeprefix('zero:').split(','))
        elif w[:1] == ['refused']:
            if len(w) < 4:
                bad.append(f'line {n}: no reason')
            refused.setdefault(w[1], set()).update(w[2].split(','))
    total = 0
    for name, (iface, zero) in standins.items():
        if zero == ['*']:
            continue
        out = subprocess.run([javap, '-p', '-cp', classpath, iface + '$Stub'], capture_output=True, text=True, check=True).stdout
        methods = set(re.findall(r'\bTRANSACTION_(\w+);', out)) - {'getInterfaceVersion', 'getInterfaceHash'}
        if not methods:
            bad.append(f'{name}: no methods found in {iface}')
        total += len(methods)
        own = classes.get(name, '')
        answered = set(zero) | {m for m in re.findall(r'(?:case |m\.equals\()"(\w+)"', own) if m in methods}
        no = refused.pop(name, set())
        if name in APPS and no:
            bad.append(f'{name}: apps reach it, but the list refuses {", ".join(sorted(no))}')
        bad += [f'{name}.{m}: neither answered nor named as refused' for m in sorted(methods - answered - no)]
        bad += [f'{name}.{m}: named as refused, but answered' for m in sorted(no & answered)]
        bad += [f'{name}.{m}: {iface} has no such method' for m in sorted((no | set(zero)) - methods)]
    bad += [f'{name}: refused, but no stand-in' for name in refused]
    for b in bad:
        print('stand-ins:', b)
    if not bad:
        print(f'stand-ins: {total} methods of {len(standins)} services answered or refused with a reason')
    return bool(bad)


if __name__ == '__main__':
    sys.exit(main(*sys.argv[1:5]))

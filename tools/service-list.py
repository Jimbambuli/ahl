#!/usr/bin/env python3
"""service-list.py SystemServer.java SystemServices.java system-services.txt: every service SystemServer starts is started by
ahl.SystemServices or named in the list with the reason why not ("absent CLASS,CLASS reason"); else the build fails."""
import re, sys


def code(path):
    s = open(path, encoding='utf-8').read()
    return re.sub(r'"(?:\\.|[^"\\\n])*"|//[^\n]*|/\*.*?\*/', lambda m: m[0] if m[0][0] == '"' else ' ', s, flags=re.S)


def simple(name):   # com.android.server.am.X$Lifecycle, X.Lifecycle -> X
    parts = [p for p in re.split(r'[.$]', name) if p[:1].isupper() and p.lower() != 'lifecycle']
    return parts[-1] if parts else None


def starts(s):
    """The services started in SystemServer's code, by their class's simple name."""
    s = re.sub(r'"\s*\+\s*"', '', s)   # a name in two parts
    const = dict(re.findall(r'String\s+(\w+)\s*=\s*"([^"]+)"', s))
    found = set()
    for arg in re.findall(r'\bstartService(?:FromJar)?\(\s*([\w.]+)', s):
        if arg == 'new' or arg[0].islower():
            continue   # new X(...) and variables: below
        found.add(simple(const[arg]) if arg in const else simple(re.sub(r'\.class$', '', arg)))
    # an object made here and added, started or called later
    found |= {simple(c) for c in re.findall(r'\bnew ([A-Z][\w.]*(?:Service|ServiceImpl|Manager|Mixer|Blocklister|Broker|Registry|Compat|CompatNative|Lifecycle))\(', s)}
    found |= {c for c in re.findall(r'\b([A-Z]\w+)\.(?:schedule|registerUpdateReceiver)\(', s)}
    found |= {c for c in re.findall(r'\b([A-Z]\w+)\.getInstance\(\)\.(?:init|start)\(', s)}
    found |= {c for c in re.findall(r'=\s*([A-Z]\w+Service)\.(?:create|main)\(', s)}
    found |= {'CrashRecoveryModule'} if 'initializeCrashrecoveryModuleService' in s else set()
    found |= {'ApexSystemServices'} if 'getApexSystemServices' in s else set()
    found |= set(re.findall(r'\bnative \w+ (start\w+)\(', s))   # startIStatsService ...
    return found - {None}


def main(server, ours, listfile):
    want = starts(code(server))
    src = code(ours)
    have = {simple(n) for n in re.findall(r'"([\w.$]+)"', src) + re.findall(r'\b((?:[a-z]\w*\.)+[A-Z][\w.]*)', src)}
    absent, bad = {}, []
    for n, line in enumerate(open(listfile, encoding='utf-8'), 1):
        w = line.split(None, 2)
        if w[:1] == ['absent']:
            if len(w) < 3:
                bad.append(f'line {n}: no reason')
            absent.update({c: n for c in w[1].split(',')})
    bad += [f'{c}: SystemServer starts it, ahl.SystemServices does not, and the list gives no reason' for c in sorted(want - have - absent.keys())]
    bad += [f'{c}: absent in line {absent[c]}, but SystemServer does not start it' for c in sorted(absent.keys() - want)]
    bad += [f'{c}: absent in line {absent[c]}, but ahl.SystemServices names it' for c in sorted(absent.keys() & have)]
    if len(want) < 150:
        bad.append(f'only {len(want)} services found in {server}: its form changed')
    for b in bad:
        print('system services:', b)
    if not bad:
        print(f'system services: {len(want)} of SystemServer, {len(want & have)} started, {len(absent)} absent with a reason')
    return bool(bad)


if __name__ == '__main__':
    sys.exit(main(*sys.argv[1:4]))

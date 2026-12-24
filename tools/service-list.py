#!/usr/bin/env python3
"""service-list.py SystemServer.java SystemServices.java system-services.txt: every service SystemServer starts is started by
ahl.SystemServices or named in the list with the reason why not ("absent CLASS,CLASS reason"), and every call it makes for
them or for its own process is made here or named with its reason ("omits CALL,CALL reason"); else the build fails."""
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


# no call for a service: values, flags, logs and statistics
NOISE = set('''Boolean ComponentName CriticalEventLog DeviceConfig EventLog EventLogTags FileUtils Flags FrameworkStatsLog Locale Looper Message
    MetricsLoggerWrapper RoSystemFeatures SdkLevel ServiceManager Slog String SystemClock SystemProperties TextUtils
    TimingsTraceAndSlog UiThread UserHandle WmProtoLogGroups ZoneInfoDb'''.split())


def calls(s):
    """The calls of SystemServer on a service it started ("method") and on a class ("Class.method")."""
    s = re.sub(r'"(?:\\.|[^"\\\n])*"', '""', s[s.index('private void run()'):])
    made = set(re.findall(r'\b(\w+)\s*=\s*(?:\([\w.]+\)\s*)?(?:new [A-Z]|mSystemServiceManager\b|[\w.]+\.(?:create|main|asInterface|getInstance|createInstance|getSystemService|getService|startService)\()', s))
    made = {v + f for v in made - {'t', 'traceLog', 'intent', 'packageFile'} for f in ('', 'F')} | {'mSystemServiceManager', 'activityThread', 'systemTheme'}
    chain = r'(?:\.getInstance\(\)|\.\w+(?=\.\w+\.))?'   # Watchdog.getInstance().m(), OemLockService.Lifecycle.m()
    found = {m for v, m in re.findall(r'\b([a-z]\w*)\.(\w+)\(', s) if v in made}
    found |= {f'{c}.{m}' for c, m in re.findall(r'\b([A-Z]\w*)' + chain + r'\.([a-z]\w*)\(', s) if c not in NOISE and m != 'getInstance'}
    return found


def main(server, ours, listfile):
    want = starts(code(server))
    src = code(ours)
    have = {simple(n) for n in re.findall(r'"([\w.$]+)"', src) + re.findall(r'\b((?:[a-z]\w*\.)+[A-Z][\w.]*)', src)}
    called = set(re.findall(r'\b([a-z]\w*)\(', src)) | set(re.findall(r'"([a-z]\w*)"', src)) | set(re.findall(r'::(\w+)', src))
    absent, omits, bad = {}, {}, []
    for n, line in enumerate(open(listfile, encoding='utf-8'), 1):
        w = line.split(None, 2)
        if w[:1] in (['absent'], ['omits']):
            if len(w) < 3:
                bad.append(f'line {n}: no reason')
            (absent if w[0] == 'absent' else omits).update({c: n for c in w[1].split(',')})
    bad += [f'{c}: SystemServer starts it, ahl.SystemServices does not, and the list gives no reason' for c in sorted(want - have - absent.keys())]
    bad += [f'{c}: absent in line {absent[c]}, but SystemServer does not start it' for c in sorted(absent.keys() - want)]
    bad += [f'{c}: absent in line {absent[c]}, but ahl.SystemServices names it' for c in sorted(absent.keys() & have)]
    ready = {v for v, m in re.findall(r'\b(\w+)\.(systemReady)\(', code(server))}   # the name alone does not tell whose is missing
    if src.count('.systemReady(') != len(ready):
        bad.append(f'systemReady: SystemServer calls it on {len(ready)} services, ahl.SystemServices on {src.count(".systemReady(")}')
    # a call of a service or class that is absent goes with it
    need = {c for c in calls(code(server)) if c.split('.')[-1] not in called and c.split('.')[0] not in absent}
    bad += [f'{c}: SystemServer calls it, ahl.SystemServices does not, and the list gives no reason' for c in sorted(need - omits.keys())]
    bad += [f'{c}: omitted in line {omits[c]}, but SystemServer does not call it or ahl.SystemServices does' for c in sorted(omits.keys() - need)]
    if len(want) < 150:
        bad.append(f'only {len(want)} services found in {server}: its form changed')
    for b in bad:
        print('system services:', b)
    if not bad:
        print(f'system services: {len(want)} of SystemServer, {len(want & have)} started, {len(absent)} absent and {len(omits)} calls omitted with a reason')
    return bool(bad)


if __name__ == '__main__':
    sys.exit(main(*sys.argv[1:4]))

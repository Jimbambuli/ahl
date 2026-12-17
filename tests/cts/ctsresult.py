#!/usr/bin/env python3
# ctsresult.py PACKAGE INSTRUMENT-OUTPUT RESULTS: the tests of one `am instrument -r` run, appended to RESULTS; prints "crashed TEST" if one
#   ended the process
# ctsresult.py summary RESULTS EXCEPTIONS: every package's state (passed: nothing failed but what is listed; red; skipped: not
#   for this device or nothing ran) with its counts, then each red class with its count and the reason it is listed for
# ctsresult.py compare RESULTS EXCEPTIONS: against the expected failures (lines: class#method REASON under [reason] heads): exit 1 for a
#   failure that is not listed or a listed one that passes; parameterized tests count under their method
import re, sys

def main():
    if sys.argv[1] == 'compare': return compare(sys.argv[2], sys.argv[3])
    if sys.argv[1] == 'summary': return summary(sys.argv[2], sys.argv[3])
    pkg, out, res = sys.argv[1:4]
    cur, started, done, finished, crashed = {}, None, [], False, None
    key = None
    for l in open(out, errors='replace'):
        l = l.rstrip('\n')
        m = re.match(r'INSTRUMENTATION_STATUS: (\w+)=(.*)', l)
        if m: key = m[1]; cur[key] = m[2]; continue
        m = re.match(r'INSTRUMENTATION_STATUS_CODE: (-?\d+)', l)
        if m:
            code = int(m[1]); name = '%s#%s' % (cur.get('class'), cur.get('test'))
            if code == 1: started = name
            elif not cur: pass   # a status of its own without a record (a test's report log), no result of a test
            elif code in (-1, -2) and cur.get('test', 'null') == 'null': done.append(('FAIL', 'loading:' + cur.get('class', ''))); started = None   # a class that does not load
            elif 'test' in cur:
                done.append(({0: 'ok', -3: 'skip', -4: 'skip'}.get(code, 'FAIL'), name)); started = None
            cur = {}; key = None; continue
        if l.startswith('INSTRUMENTATION_CODE: -1'): finished = True
        # the runner reported the crash as the test's failure (in a callback, not in the test's thread): the run ended there too
        if l.startswith('INSTRUMENTATION_RESULT: shortMsg=Process crashed') and not started and done: crashed = done[-1][1]
        if key: cur[key] += '\n' + l
    if started: done.append(('crash', started)); print('crashed', started)
    elif crashed: print('crashed', crashed)
    if not done and not finished: done.append(('FAIL', 'run'))
    with open(res, 'a') as f:
        for r, n in done: f.write('%s %s %s\n' % (r, pkg, n))

def base(n): return re.sub(r'\[.*', '', n)

WORST = {'ok': 1, 'skip': 0, 'FAIL': 2, 'crash': 3}

def listed(exc):
    known, reason = {}, None
    for l in open(exc):
        l = l.strip()
        if not l or l.startswith('#'): continue
        if l.startswith('['): reason = l; continue
        known[l.split()[0]] = reason
    return known

# the worst result of each test: (package, name) -> result; a line that is no test (install, run, module:REASON) under its package
def worst(res):
    results = {}
    for l in open(res):
        r, p, n = l.rstrip('\n').split(' ', 2)
        k = (p, base(n))
        if k not in results or WORST[r] > WORST[results[k]]: results[k] = r
    return results

def compare(res, exc):
    known = listed(exc)
    results = worst(res)
    bad = 0
    for (p, n), r in sorted(results.items(), key=lambda i: (i[0][1], i[0][0])):
        if r in ('FAIL', 'crash') and n not in known: print('FAIL', r, n if '#' in n else p + ' ' + n); bad += 1
        if r == 'ok' and n in known: print('FAIL listed, but passes:', n, known[n]); bad += 1
    count = {k: sum(1 for r in results.values() if r == k) for k in ('ok', 'skip', 'FAIL', 'crash')}
    known_failed = sum(1 for (p, n), r in results.items() if n in known and r in ('FAIL', 'crash'))
    print('cts: %d passed, %d skipped, %d known failures (%s), %d problems' % (count['ok'], count['skip'], known_failed, 'data/cts-exceptions.txt', bad))
    return 1 if bad else 0

def summary(res, exc):
    known = listed(exc)
    pkgs, red = {}, {}
    for (p, n), r in worst(res).items():
        c = pkgs.setdefault(p, {'ok': 0, 'skip': 0, 'known': 0, 'FAIL': 0, 'crash': 0, 'why': ''})
        if '#' not in n and r == 'skip': c['why'] = n; continue
        if r in ('FAIL', 'crash') and n in known: r = 'known'
        c[r] += 1
        if r in ('FAIL', 'crash', 'known'):
            d = red.setdefault((p, n.split('#')[0]), {})
            why = known.get(n) or 'not listed'
            d[why] = d.get(why, 0) + 1
    for p, c in sorted(pkgs.items()):
        state = 'red' if c['FAIL'] or c['crash'] else 'passed' if c['ok'] or c['known'] else 'skipped'
        print('%-8s %s: %d passed, %d skipped, %d known, %d failed, %d crashed%s' % (state, p, c['ok'], c['skip'], c['known'], c['FAIL'], c['crash'], c['why'] and ' (' + c['why'] + ')'))
    for (p, cl), d in sorted(red.items()):
        for why, k in sorted(d.items()): print('red      %s %s: %d %s' % (p, cl, k, why[:160]))
    states = ['red' if c['FAIL'] or c['crash'] else 'passed' if c['ok'] or c['known'] else 'skipped' for c in pkgs.values()]
    print('cts: %d packages: %d passed, %d red, %d skipped' % (len(states), states.count('passed'), states.count('red'), states.count('skipped')))
    return 0

sys.exit(main())

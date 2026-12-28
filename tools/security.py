"""The monthly look at Android's security fixes (aosp/security/README.md). Reads the network and this repository, changes neither a tree nor a patch.

security.py check                 new android-security tags and bulletins since aosp/security/STATE, and the WebView's current stable version
security.py fetch DIR [MONTH]     the fixes of the bulletin MONTH (YYYY-MM, default: the newest) and, in the projects it names or that had a fix before,
                                  what is between STATE's tags and the newest ones:
                                  DIR/MONTH.tsv (CVE, severity, versions, project, commit) and DIR/patches/PROJECT/N-COMMIT.patch as AOSP has them
security.py list [MONTH]          each CVE of the bulletins read so far (DIR of the last fetch is not needed): its patch here, or why there is none; rc 1 if one is open
security.py current               before a release (make-ahl package): rc 1 with what is missing if the fixes here or the WebView are not the newest, or if a
                                  source gives no answer
"""
import base64, contextlib, glob, html, io, json, os, re, subprocess, sys, time, urllib.error, urllib.request
import xml.etree.ElementTree as ET
from concurrent.futures import ThreadPoolExecutor

R = os.path.dirname(os.path.dirname(os.path.realpath(__file__)))
SEC = R + '/aosp/security'
GIT = 'https://android.googlesource.com/'
BUL = 'https://source.android.com/docs/security/bulletin/%s/%s-01?hl=en'
OURS = ('17', '17-qpr2')   # the versions of a bulletin's table that concern Android 17 QPR2


def get(url, tries=6):
    for i in range(tries):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, headers={'User-Agent': 'security-check'}), timeout=90) as r:
                return r.read()
        except urllib.error.HTTPError as e:
            if e.code == 404:
                return None
        except OSError:
            pass
        time.sleep(5 * (i + 1))
    sys.exit('security: no answer: ' + url)


def gitiles(path):
    d = get(GIT + path)
    return json.loads(d[4:]) if d else None   # ")]}'" first


def state():
    return dict(l.split() for l in open(SEC + '/STATE') if l.strip() and l[0] != '#')


def tags():
    """the newest android-security tag of each version STATE names"""
    r = subprocess.run(['git', 'ls-remote', '--tags', GIT + 'platform/manifest', 'android-security-*'], stdout=subprocess.PIPE, text=True)
    out = r.stdout if r.returncode == 0 and r.stdout else sys.exit('security: no answer: ' + GIT + 'platform/manifest')
    return {v: 'r%d' % max(int(x) for x in re.findall(r'android-security-%s_r(\d+)$' % re.escape(v), out, re.M)) for v in state() if v[0].isdigit()}


def bulletin(month):
    """the rows of the MONTH's table for its patch level -01: (CVE, bug, severity, versions, [commit links]), None without a bulletin.
    A month may have none, but each CVE the page names has to be in a row that was read: a page of another form would look like a month without any"""
    d = get(BUL % (month[:4], month))
    if not d:
        return None
    rows, level, read = [], '', set()
    for h, tr in re.findall(r'<h2[^>]*>(.*?)</h2>|<tr[^>]*>(.*?)</tr>', d.decode(), re.S):
        if h:
            level = re.sub('<[^>]+>', '', h)
        c = [' '.join(html.unescape(re.sub('<[^>]+>', ' ', x)).split()) for x in re.findall(r'<td[^>]*>(.*?)</td>', tr, re.S)]
        if c and re.match(month + (r'-\d\d' if len(c) == 5 else r'-(?!01)\d\d'), level.strip()):
            read.add(c[0])   # the later level's tables, of kernels and makers, have other columns
        if level.strip().startswith(month + '-01') and len(c) == 5 and c[0].startswith('CVE-'):
            rows.append((c[0], c[1], c[3], c[4], re.findall(r'https://android\.googlesource\.com/([^"]+?)/\+/([0-9a-f]{12,40})', tr)))
    lost = set(re.findall(r'CVE-\d{4}-\d+', d.decode())) - read
    if lost or 'Android Security Bulletin' not in d.decode():
        sys.exit('security: the bulletin %s is not read: %s; its page has another form than bulletin() knows' % (month, ', '.join(sorted(lost)[:5]) + ' in no row' if lost else 'no bulletin in it'))
    return rows


def ours(rows):
    return [r for r in rows if set(re.split(r',\s*', r[3])) & set(OURS)]


def next_months(month):
    y, m = map(int, month.split('-'))
    now = time.strftime('%Y-%m')
    while '%d-%02d' % (y, m) < now:
        y, m = (y, m + 1) if m < 12 else (y + 1, 1)
        yield '%d-%02d' % (y, m)


def check():
    s, t = state(), tags()
    for v, n in t.items():
        print('android-security-%s: %s%s' % (v, n, '' if n == s[v] else ', new since ' + s[v]))
    for m in next_months(s['month']):
        r = bulletin(m)
        print('bulletin %s: %s' % (m, 'not there' if r is None else '%d CVE for %s, %d of them with a commit' % (len(ours(r)), ' and '.join(OURS), sum(bool(x[4]) for x in ours(r)))))
    top, late = webview_newer()
    print('WebView: %s, %s%s' % (webview()[0], 'newer: ' + top if top else 'the newest', ', older ones that came out later: ' + ', '.join(late) if late else ''))


def webview():
    """the WebView's version, the day it came out, and later versions of older milestones whose fixes it was found to have (data/webview-sources.txt)"""
    w = next(l.split() for l in open(R + '/data/webview-sources.txt') if l.startswith('version '))
    return w[1], w[2], w[3:]


def webview_newer():
    """(the highest stable version for the WebView if it is not ours, else None; the lower ones for Android that came out after ours: a new milestone starts
    while the one before it still gets the fixes first)"""
    ours_, day, has = webview()
    num = lambda v: tuple(map(int, v.split('.')))
    found = {}
    for p in 'Webview', 'Android':
        rows = json.loads(get('https://chromiumdash.appspot.com/fetch_releases?channel=Stable&platform=%s&num=50' % p) or b'[]')
        if not rows:
            sys.exit('security: no stable versions for %s from chromiumdash.appspot.com' % p)
        for r in rows:
            d = time.strftime('%Y-%m-%d', time.gmtime(r['time'] / 1000))
            found[r['version']] = min(d, found.get(r['version'], d))
        top = max(found, key=num) if p == 'Webview' else top
    late = ['%s (%s)' % (v, d) for v, d in sorted(found.items(), key=lambda x: num(x[0])) if num(v) < num(ours_) and v not in has and d > day]
    return top if num(top) > num(ours_) else None, late


def current():
    """what a release lacks today, one line each"""
    s, t = state(), tags()
    out = ['AOSP: android-security-%s_%s is out, looked at up to %s' % (v, n, s[v]) for v, n in t.items() if n != s[v]]
    out += ['AOSP: the bulletin of %s is out, the fixes here go up to %s' % (m, s['month']) for m in next_months(s['month']) if bulletin(m) is not None]
    text = io.StringIO()
    with contextlib.redirect_stdout(text):
        table(None)
    out += ['AOSP: ' + l for l in text.getvalue().split('\n') if re.match(r'\d{4}-\d\d: open', l)]
    level = re.search(r'string_value: "(.*?)"', open(R + '/aosp/vendor/ahl/release/flag_values/cp4a/RELEASE_PLATFORM_SECURITY_PATCH.textproto').read()).group(1)
    if 'last complete month: ' + level not in text.getvalue():
        out.append('AOSP: security_patch is %s, but %s' % (level, text.getvalue().strip().split('\n')[-1]))
    top, late = webview_newer()
    out += ['WebView: %s is out, here is %s' % (top, webview()[0])] if top else []
    if late:
        print('WARNING: %s came out after our WebView %s and may have security fixes it lacks (docs/webview.md)' % (', '.join(late), webview()[0]))
    for l in out:
        print(l)
    return bool(out)


def fetch(out, month):
    s, t = state(), tags()
    month = month or list(next_months(s['month']))[-1]
    rows = bulletin(month) or sys.exit('security: no bulletin ' + month)
    os.makedirs(out, exist_ok=True)
    paths = {p.get('name'): p.get('path') or p.get('name') for p in ET.parse(R + '/aosp/manifest.xml').getroot().iter('project')}
    of = {c[:12]: r for r in rows for _, c in r[4]}
    bugs = {b: r for r in rows for b in re.findall(r'A-(\d+)', r[1])}
    done = set(re.findall(r'\b[0-9a-f]{40}\b', ''.join(open(f, errors='replace').read(8000) for f in glob.glob(SEC + '/*/*.diff'))))
    # the projects the bulletin names and those that had a fix before: asking for all of them meets the server's limit
    known = {l.split()[0] for f in glob.glob(SEC + '/*/series') for l in open(f)}
    names = sorted({p for r in rows for p, _ in r[4] if p in paths} | {n for n, p in paths.items() if p in known})
    moved = [v for v in t if t[v] != s[v]]

    def log(q):
        name, v = q
        d = gitiles('%s/+log/refs/tags/android-security-%s_%s..refs/tags/android-security-%s_%s?format=JSON&n=1000' % (name, v, s[v], v, t[v]))
        return name, [(v, c['commit'], c['message']) for c in reversed(d['log'] if d else []) if len(c['parents']) == 1 and c['commit'] not in done]

    todo = {}
    with ThreadPoolExecutor(3) as ex:
        for name, cs in ex.map(log, [(n, v) for v in moved for n in names]):
            if cs:
                todo.setdefault(name, []).extend(cs)
    with open('%s/%s.tsv' % (out, month), 'w') as f:
        for r in ours(rows):
            print(*r[:4], ' '.join(p + ':' + c for p, c in r[4]) or 'no commit', sep='\t', file=f)
    for name, cs in todo.items():
        d = '%s/patches/%s' % (out, paths[name])
        os.makedirs(d, exist_ok=True)
        for i, (v, c, m) in enumerate(cs):
            r = of.get(c[:12]) or next((bugs[b] for b in re.findall(r'\b\d{9}\b', m) if b in bugs), None)
            print(v, paths[name], c[:12], r[0] if r else '-', m.split('\n')[0][:90])
            with open('%s/%s-%03d-%s.patch' % (d, v, i, c[:12]), 'wb') as f:
                f.write(base64.b64decode(get('%s%s/+/%s%%5E%%21/?format=TEXT' % (GIT, name, c))))


def table(month):
    have = {}
    for f in sorted(glob.glob(SEC + '/*/*.diff')):
        for c in re.findall(r'^(CVE-\d{4}-\d+) \(', open(f, errors='replace').read(8000), re.M):
            have.setdefault(c, []).append(os.path.relpath(f, SEC))
    none = {l.split()[1]: l.split(None, 3)[3].strip() for l in open(SEC + '/without-a-patch.txt') if l.startswith('20')}
    months = [month] if month else ['2026-%02d' % m for m in range(1, 13)] if state()['month'] <= '2026-12' else ['2026-%02d' % m for m in range(1, 13)] + list(next_months('2026-12'))
    rc, whole, broken = 0, None, False
    for m in [x for x in months if x <= state()['month']]:
        open_ = []
        for r in ours(bulletin(m) or []):
            why = none.get(r[0], '' if r[0] in have else 'OPEN: not looked at')
            if why.startswith('OPEN'):
                open_.append(r[0])
            print(m, r[0], r[2], why or ' '.join(have[r[0]]))
        broken = broken or bool(open_)
        whole = whole if broken else m
        rc |= bool(open_)
        print('%s: %s' % (m, 'complete' if not open_ else 'open: ' + ' '.join(open_)))
    if not month:
        print('last complete month: %s-01' % whole)
    return rc


if __name__ == '__main__':
    a = sys.argv[1:]
    if a[:1] == ['check'] and len(a) == 1:
        check()
    elif a[:1] == ['fetch'] and len(a) in (2, 3):
        fetch(a[1], a[2] if len(a) == 3 else None)
    elif a == ['current']:
        sys.exit(current())
    elif a[:1] == ['list'] and len(a) < 3:
        sys.exit(table(a[1] if len(a) == 2 else None))
    else:
        sys.exit(__doc__)

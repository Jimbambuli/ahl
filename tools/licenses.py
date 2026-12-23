"""The licence texts of what AHL delivers. Every delivered file has a licence, else the build ends.

licenses.py world --aosp X --out DEVICE --map data/licenses.txt --brotli PROGRAM --manifest FILE [--manifest FILE ...]
  (components/device.sh) the Android world DEVICE from AOSP's own licence metadata: Soong's compliance-metadata.db (module, licence,
  static dependencies of every installed file) and the meta_lic of each APEX. Writes DEVICE/system/etc/NOTICE.xml.gz, which Android's
  Settings show, and DEVICE/licenses: NOTICE.txt, files.tsv, sources.tsv, the credits of the WebView.
licenses.py app APP --map licenses.txt --license GPL --readme README
  (flatpak/io.github.Jimbambuli.AHL.yml) the finished /app: APP/share/licenses/io.github.Jimbambuli.AHL, and /product/etc/NOTICE.xml.gz
  of the world for AHL Settings and the desktop side.
data/licenses.txt has what the metadata do not know.
"""
import argparse, collections, csv, fnmatch, glob, gzip, hashlib, html, os, re, shutil, sqlite3, struct, subprocess, sys, zipfile
import xml.etree.ElementTree as ET

ID, HOME = 'io.github.Jimbambuli.AHL', 'https://github.com/Jimbambuli/ahl'
SOONG = 'out/soong/.intermediates/'
PRODUCT, HOST = 'out/target/product/ahl_x86_64/', 'out/host/linux-x86/'
FREE = {'notice', 'permissive', 'unencumbered'}                                       # no more than the text itself
SHARE = {'reciprocal', 'restricted', 'restricted_if_statically_linked'}              # with the source code
errors = collections.OrderedDict()


def error(what, where=''):
    errors.setdefault(what, []).append(where)


def finish():
    for what, where in errors.items():
        w = sorted({x for x in where if x})
        print('licenses: %s%s' % (what, ': ' + ', '.join(w[:4]) + (' and %d more' % (len(w) - 4) if len(w) > 4 else '') if w else ''), file=sys.stderr)
    if errors:
        sys.exit('licenses: %d open points (data/licenses.txt)' % len(errors))


def read_map(path):
    m = {k: [] for k in ('file', 'package', 'text', 'reviewed', 'with', 'nosource')}
    with open(path) as f:
        for n, line in enumerate(f, 1):
            w = line.split('#')[0].split()
            if not w:
                continue
            if w[0] not in m or len(w) < 3:
                sys.exit('%s:%d: not understood' % (path, n))
            m[w[0]].append((w[1], w[2:]))
    return m


def mapped(rules, f):
    return next((o for g, o in rules if fnmatch.fnmatchcase(f, g)), None)


def files(top):
    for d, ds, fs in os.walk(top):
        ds.sort()
        for f in sorted(fs) + [x for x in ds if os.path.islink(os.path.join(d, x))]:
            yield os.path.relpath(os.path.join(d, f), top)


class Notices:
    """texts once each, with the parts and files they are for"""
    def __init__(self):
        self.texts, self.parts = {}, collections.defaultdict(lambda: collections.defaultdict(set))

    def add(self, part, file, data):
        text = data.decode('utf-8', 'backslashreplace').replace('\r\n', '\n').strip('\n') + '\n'
        k = hashlib.md5(text.encode()).hexdigest()
        self.texts[k] = text
        self.parts[k][part].add(file)

    def order(self):
        return sorted(self.texts, key=lambda k: min(self.parts[k]).lower())

    def xml(self, path):
        """the format of build/make/tools/sbom/gen_notice_xml.py; the text goes into Settings' page as it is, so it is escaped for HTML"""
        with open(path, 'wb') as raw, gzip.GzipFile('', 'wb', 9, raw, 0) as f:
            f.write(b'<?xml version="1.0" encoding="utf-8"?>\n<licenses>\n')
            for k in self.order():
                for part, fs in sorted(self.parts[k].items()):
                    for x in sorted(fs):
                        f.write(('<file-name contentId="%s" lib="%s">%s</file-name>\n' % (k, html.escape(part), html.escape('/' + x))).encode())
                f.write(('<file-content contentId="%s"><![CDATA[%s]]></file-content>\n\n' % (k, re.sub('[\x00-\x08\x0b\x0c\x0e-\x1f]', ' ', html.escape(self.texts[k], False)))).encode())
            f.write(b'</licenses>\n')

    def txt(self, path):
        with open(path, 'w', encoding='utf-8') as f:
            for k in self.order():
                f.write('=' * 78 + '\n' + '\n'.join(sorted(self.parts[k])) + '\n' + '-' * 78 + '\n' + self.texts[k] + '\n')


class Soong:
    """AOSP's licence metadata of the product"""
    def __init__(self, m, db):
        self.map = m
        c = sqlite3.connect('file:%s?mode=ro' % db, uri=True)
        c.row_factory = sqlite3.Row
        self.installed, self.built, self.byname, self.lic, self.kind, self.pkg = {}, {}, {}, {}, {}, {}
        for r in c.execute('select * from modules'):
            t = r['module_type']
            if t == 'license':
                self.lic[r['name']] = r
            elif t == 'license_kind':
                self.kind[r['name']] = r['lk_conditions'].split()
            elif t == 'package':
                self.pkg[r['name'][2:]] = r['pkg_default_applicable_licenses'].split()
            else:
                for f in r['installed_files'].split():
                    self.installed.setdefault(f, r)
                for f in r['built_files'].split():
                    self.built.setdefault(f, r)
                self.byname.setdefault((r['package'], r['name']), r)
        self.make = {r['installed_file']: r for r in c.execute('select * from make_metadata')}

    def module_of(self, f):
        """of a file a module was linked with: by its built files, else by its path in the intermediates (package/module/variant/...)"""
        if f in self.built:
            return self.built[f]
        w = f[len(SOONG):].split('/') if f.startswith(SOONG) else []
        for i in range(len(w) - 1, 0, -1):
            r = self.byname.get(('/'.join(w[:i]), w[i]))
            if r:
                return r
        return None

    def closure(self, module):
        """(package, module's own licences) of a module and all that is linked into it; a prebuilt file is its directory"""
        seen, todo, out = set(), [module], set()
        while todo:
            r = todo.pop()
            if (r['name'], r['variant'], r['package']) in seen:
                continue
            seen.add((r['name'], r['variant'], r['package']))
            out.add((r['package'], r['licenses']))
            for f in (r['static_dep_files'] + ' ' + r['whole_static_dep_files']).split():
                s = self.module_of(f)
                if s:
                    todo.append(s)
                elif f.startswith('out/'):
                    error('no module for a linked file', f)
                else:
                    out.add((os.path.dirname(f), ''))
        return out

    def licences(self, package, own='', where=''):
        """the licence modules of a package: the module's own, else the nearest package's; or the texts data/licenses.txt names"""
        if own:
            return own.split(), None
        p = package
        while p:
            t = dict(self.map['package']).get(p)
            if t:
                return [], t
            if self.pkg.get(p):
                return self.pkg[p], None
            p = os.path.dirname(p)
        error('no licence for ' + package, where)
        return [], None

    def texts(self, names, where=''):
        """the texts of licence modules; checks that we may hand on what is under them"""
        out = []
        for n in names:
            r, t = self.lic.get(n), dict(self.map['text']).get(n)
            if r is None:                                                             # another module type (soong_config_module_type)
                if not t:
                    error('unknown licence module ' + n, where)
                out += t or []
                continue
            t = t or r['lic_license_text'].split()
            if not t:
                error('no licence text for ' + n, where)
            out += [x for x in t if x != '-']
            self.check(n, r['lic_license_kinds'].split(), where)
        return out

    def check(self, name, kinds, where):
        bad = [k for k in kinds if set(self.kind.get(k, ['unknown'])) - FREE - SHARE]
        if bad and name not in dict(self.map['reviewed']):
            error('to be reviewed: %s (%s)' % (name, ' '.join(bad)), where)

    def share(self, names, package):
        """(directory, kind) of the licences that ask for the source: the directory the licence module is for, else (one of another project) the package"""
        for n in names:
            r = self.lic.get(n)
            for k in r['lic_license_kinds'].split() if r else []:
                if set(self.kind.get(k, [])) & SHARE or 'GPL' in k:                   # AOSP calls the GPL with the Classpath Exception permissive (libcore's OpenJDK)
                    yield r['package'] if (package + '/').startswith(r['package'] + '/') else package, k


def meta_lic(path):
    """the licence metadata files of an APEX and of all in it (build/soong/compliance/license_metadata_proto)"""
    seen, todo = set(), [path]
    while todo:
        p = todo.pop()
        if p not in seen:
            seen.add(p)
            with open(p) as f:
                todo += re.findall(r'^\s*file:\s*"([^"]+)"', f.read(), re.M)           # Go's text format has one space or two, by the build of its program
    if len(seen) < 2:
        error('an APEX without parts in its licence metadata', path)
    return seen


def webview_credits(apk, brotli):
    """the credits page of the WebView (chrome://credits): a brotli resource of its resources.pak (version 5)"""
    with zipfile.ZipFile(apk) as z:
        b = z.read(next(n for n in z.namelist() if n.startswith('assets/resources.pak')))
    at = [struct.unpack_from('<HI', b, 12 + 6 * i)[1] for i in range(struct.unpack_from('<H', b, 8)[0] + 1)]
    for a, e in zip(at, at[1:]):
        if b[a:a + 2] == b'\x1e\x9b':
            t = subprocess.run([brotli, '-dc'], input=b[a + 8:e], stdout=subprocess.PIPE, check=True).stdout
            if t.startswith(b'<!-- Generated by licenses.py'):
                return t
    error('no credits in the WebView', apk)
    return b''


def projects(manifests):
    """path -> address and revision, from repo's manifests; a later file's projects replace an earlier one's"""
    p = {}
    for d in manifests:
        r = ET.parse(d).getroot()
        remotes = {x.get('name'): x.get('fetch') for x in r.iter('remote')}
        default = next((x.attrib for x in r.iter('default')), {})
        for x in r.iter('project'):
            base = remotes[x.get('remote') or default.get('remote')]
            p[x.get('path') or x.get('name')] = (base.rstrip('/') + '/' + x.get('name'), x.get('revision') or default.get('revision'))
    return p


def world(a):
    m, out, notices, share, table = read_map(a.map), os.path.abspath(a.out), Notices(), collections.defaultdict(set), []
    prj, read = projects(a.manifest), {}
    os.chdir(a.aosp)
    s = Soong(m, 'out/soong/compliance-metadata/ahl_x86_64/compliance-metadata.db')

    def project(path):
        if (path + '/').startswith('vendor/ahl/'):
            return 'vendor/ahl'
        p = path
        while p and p not in prj:
            p = os.path.dirname(p)
        return p or path

    def take(package, own, f):
        names, texts = s.licences(package, own, f)
        for g in texts or s.texts(names, f):
            if g not in read:
                read[g] = [open(t, 'rb').read() for t in sorted(glob.glob(g))]
                if not read[g]:
                    error('no file ' + g)
            for t in read[g]:
                notices.add(project(package), f, t)
        for d, k in s.share(names, package):
            share[d].add(k)
        for o in mapped(m['with'], package) or []:
            take(o, '', f)
        return names or texts or ['-']

    L = out + '/licenses'
    shutil.rmtree(L, ignore_errors=True)
    os.makedirs(L)
    for f in files(out):
        top = f.split('/')[0]
        if top in ('test', 'licenses', 'apex') or f.startswith('.') or f == 'system/etc/NOTICE.xml.gz':
            continue                                                                  # test: not delivered; apex: the packages, unpacked
        q = HOST + f[5:] if top == 'host' else PRODUCT + f
        r, k, o = s.installed.get(q), s.make.get(q), mapped(m['file'], 'ahl/device/' + f)
        if o and o[0].startswith('module:'):
            r, o = s.byname[tuple(o[0][7:].rsplit(':', 1))], None
        if o:
            names = [n for p in o for n in take(p, '', f)]
        elif r:
            o, names = [r['package'] + ':' + r['name']], []
            for p, own in sorted(s.closure(r)):
                names += take(p, own, f)
        elif k and k['product_copy_files']:
            o = [os.path.dirname(k['product_copy_files'].split(':')[0])]
            names = take(o[0], '', f)
        elif k and k['is_platform_generated']:
            o, names = ['(made by the build)'], take('build/make', '', f)
        else:
            error('no origin', f)
            continue
        table.append((f, ' '.join(o), ' '.join(sorted(set(names)))))
        if f.endswith(('.apex', '.capex')) and '/decompressed/' not in f:
            n, parts = r['name'], set()
            built = next(x for x in r['built_files'].split() if x.endswith(('.apex', '.capex')))
            for p in meta_lic(os.path.dirname(built) + '/meta_lic'):
                x, d = s.module_of(p), os.path.dirname(p[len(SOONG):])
                while not x and not os.path.isdir(d):                                 # a module type without metadata: its directory
                    d = os.path.dirname(d)
                parts.add((x['package'], x['licenses']) if x else (d, ''))
            for p, own in sorted(parts):
                take(p, own, f)
            g = out + '/' + f
            if f.endswith('.capex'):
                g = next(out + '/system/apex/decompressed/' + x for x in os.listdir(out + '/system/apex/decompressed') if x.startswith(n + '@'))
            with zipfile.ZipFile(g) as z:
                if 'assets/NOTICE.html.gz' not in z.namelist():
                    error('no NOTICE in the APEX', f)
        if f.endswith('/webview.apk'):
            with open(L + '/webview-credits.html.gz', 'wb') as raw, gzip.GzipFile('', 'wb', 9, raw, 0) as h:
                h.write(webview_credits(out + '/' + f, a.brotli))
    finish()
    notices.xml(out + '/system/etc/NOTICE.xml.gz')
    notices.txt(L + '/NOTICE.txt')
    with open(L + '/files.tsv', 'w', newline='') as h:
        csv.writer(h, 'excel-tab', lineterminator='\n').writerows([('file', 'origin', 'licences')] + table)
    with open(L + '/sources.tsv', 'w', newline='') as h:
        w = csv.writer(h, 'excel-tab', lineterminator='\n')
        w.writerow(('directory in the AOSP tree', 'repository', 'commit', 'licences that ask for the source code'))
        for p in sorted(p for p in share if not any((p + '/').startswith(d + '/') for d, _ in m['nosource'])):
            w.writerow((p, *prj.get(project(p), (HOME, 'runtime/aosp/' + p)), ' '.join(sorted(share[p]))))
    print('licenses: %d files of the world, %d texts, %d directories with copyleft parts' % (len(table), len(notices.texts), len(share)))


def app(a):
    m, notices, dev = read_map(a.map), Notices(), a.app + '/ahl/device'
    L = a.app + '/share/licenses/' + ID
    with open(dev + '/licenses/files.tsv', newline='') as h:
        known = {r[0] for r in csv.reader(h, 'excel-tab')}
    with open(a.license, 'rb') as h:
        gpl = h.read()
    for f in files(a.app):
        if f.startswith('ahl/device/'):
            w = f[11:]
            if w not in known and not w.startswith(('apex/', 'licenses/')) and w != 'system/etc/NOTICE.xml.gz':
                error('a file of the world without a licence', w)
            continue
        if f.startswith('share/licenses/'):
            continue
        o = mapped(m['file'], f)
        if not o:
            error('no origin', f)
            continue
        for x in o:
            if x == 'ahl':
                notices.add('AHL', f, gpl)
            elif x == 'apk':                                                          # the app's own list (settings/app/build.gradle)
                with zipfile.ZipFile(a.app + '/' + f) as z:
                    if 'assets/licenses/index.tsv' not in z.namelist():
                        error('no licences in the APK', f)
                        continue
                    for r in csv.reader(z.read('assets/licenses/index.tsv').decode().splitlines(), 'excel-tab'):
                        notices.add(r[0], f, z.read('assets/licenses/' + r[1]))
            else:
                t = dict(m['text']).get(x)
                if not t:
                    error('no licence text for ' + x, f)
                for y in t or []:
                    with open(a.app + '/' + y, 'rb') as h:
                        notices.add(x, f, h.read())
    finish()
    os.makedirs(L + '/android', exist_ok=True)
    for x in os.listdir(dev + '/licenses'):
        shutil.move(dev + '/licenses/' + x, L + '/android/' + x)
    os.rmdir(dev + '/licenses')
    shutil.copy(a.license, L + '/LICENSE')
    shutil.copy(a.readme, L + '/README')
    notices.txt(L + '/NOTICE.txt')
    notices.xml(dev + '/system/product/etc/NOTICE.xml.gz')
    print('licenses: %d texts beside the world' % len(notices.texts))


def main():
    p = argparse.ArgumentParser(usage=__doc__)
    sub = p.add_subparsers(dest='what', required=True)
    w = sub.add_parser('world')
    for x in ('aosp', 'out', 'map', 'brotli'):
        w.add_argument('--' + x, required=True)
    w.add_argument('--manifest', action='append', required=True)
    v = sub.add_parser('app')
    v.add_argument('app')
    for x in ('map', 'license', 'readme'):
        v.add_argument('--' + x, required=True)
    a = p.parse_args()
    (world if a.what == 'world' else app)(a)


if __name__ == '__main__':
    main()

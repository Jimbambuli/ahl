"""make-ahl sources: the source archives beside a release, for every delivered part whose licence asks for its source code.

sources.py --aosp X --world DEVICE/licenses/sources.tsv --series DIR [--series DIR ...] --virgl DIR --virgl-commit COMMIT --virgl-patches DIR
           [--quirk PROJECT FILE ...] --repo NAME=DIR [--repo NAME=DIR ...] --webview data/webview-sources.txt --webview-apk APK --cache DIR --version V --out DIR
Writes DIR: ahl-V-source-NAME.tar.xz (android: the directories of sources.tsv, each at its pinned commit with the patches of the series in the DIRs applied, one after the other;
virglrenderer, patched; webview: the parts of Chromium named in data/webview-sources.txt, downloaded into the cache; ahl: this repository), SOURCES.txt (what is in which) and SHA256SUMS.
The contents come from git's objects, not from the work trees, and nothing of the machine or the time goes in: the same state gives the same files.
"""
import argparse, csv, hashlib, io, os, re, subprocess, sys, tarfile, tempfile, zipfile

LIMIT = 1900 << 20   # a release's file on GitHub is smaller than 2 GiB


def git(d, *a, env=None, **k):
    return subprocess.run(['git', '-C', d, *a], check=True, stdout=subprocess.PIPE, env={**os.environ, **(env or {})}, **k).stdout


class Archive:
    """a tar whose entries come in the order given, all of the epoch and of root, through xz with blocks of a fixed size (at least two threads, however many: the same bytes)"""
    def __init__(self, path):
        self.path, self.out = path, open(path + '.part', 'wb')
        self.xz = subprocess.Popen(['xz', '-6', '-T%d' % max(2, len(os.sched_getaffinity(0))), '--block-size=64MiB', '-c'], stdin=subprocess.PIPE, stdout=self.out)
        self.tar = tarfile.open(fileobj=self.xz.stdin, mode='w|', format=tarfile.PAX_FORMAT)

    def add(self, name, mode, data):
        t = tarfile.TarInfo(name)
        if mode == '120000':
            t.type, t.linkname, t.mode = tarfile.SYMTYPE, data.decode(), 0o777
            data = b''
        else:
            t.mode, t.size = 0o755 if mode == '100755' else 0o644, len(data)
        self.tar.addfile(t, io.BytesIO(data))

    def close(self):
        self.tar.close()
        self.xz.stdin.close()
        if self.xz.wait():
            sys.exit('sources: xz failed')
        self.out.close()
        os.rename(self.path + '.part', self.path)


def tree_id(files):
    """git's name of the tree that has FILES {path: (mode, data)}: the checksum of its whole content"""
    entries, dirs = [], {}
    for path, (mode, data) in files.items():
        top, _, rest = path.partition('/')
        if rest:
            dirs.setdefault(top, {})[rest] = (mode, data)
        else:
            entries.append((top.encode(), mode.encode(), hashlib.sha1(b'blob %d\0' % len(data) + data).digest()))
    entries += [(n.encode() + b'/', b'40000', bytes.fromhex(tree_id(d))) for n, d in dirs.items()]
    body = b''.join(m + b' ' + n.rstrip(b'/') + b'\0' + h for n, m, h in sorted(entries))
    return hashlib.sha1(b'tree %d\0' % len(body) + body).hexdigest()


def fetched(cache, url, commit, path, tree):
    """the files of the directory PATH ('.': all) of COMMIT, from the archive the server (Gitiles) makes, checked against the git tree TREE"""
    f = '%s/%s.tar.gz' % (cache, tree)
    if not os.path.exists(f):
        u = '%s/+archive/%s%s.tar.gz' % (url, commit, '' if path == '.' else '/' + path)
        print('sources: download ' + u, flush=True)
        subprocess.run(['curl', '-sSfL', '--retry', '3', '--speed-limit', '1000', '--speed-time', '120', '-o', f + '.part', u], check=True)
        os.rename(f + '.part', f)
    files = {}
    with tarfile.open(f) as t:
        for m in t:
            if m.issym():
                files[m.name] = ('120000', m.linkname.encode())
            elif m.isfile():
                files[m.name] = ('100755' if m.mode & 0o100 else '100644', t.extractfile(m).read())
    if tree_id(files) != tree:
        os.remove(f)
        sys.exit('sources: %s %s %s is not the git tree %s' % (url, commit, path, tree))
    return files


def project(ar, d, commit, patches, prefix, sub=''):
    """the files of COMMIT (below SUB) with PATCHES applied, in an index and an object store of their own: the project itself is only read"""
    with tempfile.TemporaryDirectory() as t:
        objects = os.path.join(d, git(d, 'rev-parse', '--git-path', 'objects').decode().strip())
        env = {'GIT_INDEX_FILE': t + '/index', 'GIT_OBJECT_DIRECTORY': t + '/objects', 'GIT_ALTERNATE_OBJECT_DIRECTORIES': os.path.realpath(objects)}
        os.mkdir(t + '/objects')
        git(d, 'read-tree', commit, env=env)
        if patches:
            git(d, 'apply', '--cached', *patches, env=env)
        entries = [e.split(b'\t', 1) for e in git(d, 'ls-files', '-s', '-z', '--', sub or '.', env=env).split(b'\0') if e]
        cat = subprocess.Popen(['git', '-C', d, 'cat-file', '--batch'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, env={**os.environ, **env})
        for head, path in sorted(entries, key=lambda e: e[1]):
            mode, blob, _ = head.decode().split()
            if mode == '160000':                                                      # a submodule: not part of the project
                continue
            cat.stdin.write(blob.encode() + b'\n')
            cat.stdin.flush()
            h = cat.stdout.readline().split()
            if h[1] != b'blob':
                sys.exit('sources: %s: %s is not there' % (d, blob))
            data = cat.stdout.read(int(h[2]))
            cat.stdout.read(1)
            ar.add(prefix + path.decode('utf-8', 'surrogateescape'), mode, data)
        cat.stdin.close()
        cat.wait()
        if not entries:
            sys.exit('sources: %s: no files in %s' % (d, sub))
        return len(entries)


def main():
    p = argparse.ArgumentParser(usage=__doc__)
    for x in ('aosp', 'world', 'virgl', 'virgl-commit', 'virgl-patches', 'webview', 'webview-apk', 'cache', 'version', 'out'):
        p.add_argument('--' + x, required=True)
    p.add_argument('--repo', action='append', required=True)
    p.add_argument('--series', action='append', required=True)
    p.add_argument('--quirk', action='append', nargs=2, default=[])   # a patch after the others of PROJECT (runtime/quirks)
    a = p.parse_args()
    os.makedirs(a.out, exist_ok=True)
    for f in os.listdir(a.out):                                                       # of an earlier run
        if re.fullmatch(r'ahl-.*-source-.*\.tar\.xz(\.part)?|SOURCES\.txt|SHA256SUMS', f):
            os.remove(os.path.join(a.out, f))
    name = lambda n: '%s/ahl-%s-source-%s.tar.xz' % (a.out, a.version, n)
    series = {}
    for d in a.series:
        with open(d + '/series') as f:
            for w in map(str.split, f):
                series.setdefault(w[0], []).append(os.path.realpath(os.path.join(d, w[1])))
    for top, f in a.quirk:
        series.setdefault(top, []).append(os.path.realpath(f))
    with open(a.world, newline='') as f:
        rows = [r for r in list(csv.reader(f, 'excel-tab'))[1:] if not (r[0] + '/').startswith('vendor/ahl/')]   # vendor/ahl: this repository
    rows = [r for r in rows if not any(r[0].startswith(q[0] + '/') for q in rows)]   # a directory of another one here
    text = ['The source code of AHL %s: of every part whose licence asks for it (GPL, LGPL, MPL, EPL, CPL, CDDL).' % a.version,
            'SHA256SUMS has the checksums. How it is all built: runtime/README.md in the archive "ahl".', '']

    n = 'android'
    text += [os.path.basename(name(n)), '  directories of AOSP, each in its path of the AOSP tree, with the security fixes (runtime/aosp/security) and AHL\'s patches (runtime/aosp/patches, runtime/quirks) applied:']
    ar = Archive(name(n))
    for path, url, commit, lic in rows:
        top = path
        while not os.path.exists(a.aosp + '/' + top + '/.git'):
            top = os.path.dirname(top) or sys.exit('sources: %s: no project of the AOSP tree' % path)
        ps = series.get(top, [])
        c = project(ar, a.aosp + '/' + top, commit, ps, n + '/' + top + '/', path[len(top) + 1:])
        text.append('  %s  %s  %s  %d files%s' % (path, url, commit, c, ', the project\'s %d patches' % len(ps) if ps else ''))
    ar.close()

    n = 'virglrenderer'
    ps = sorted(os.path.realpath(os.path.join(a.virgl_patches, x)) for x in os.listdir(a.virgl_patches) if x.endswith('.diff')) + series.get(n, [])
    ar = Archive(name(n))
    c = project(ar, a.virgl, a.virgl_commit, ps, n + '/')
    ar.close()
    url = git(a.virgl, 'remote', 'get-url', 'origin').decode().strip()
    text += ['', os.path.basename(name(n)), '  %s  %s  %d files, %d patches (runtime/components/venus, runtime/quirks) applied' % (url, a.virgl_commit, c, len(ps))]

    n = 'webview'
    with open(a.webview) as f:
        lines = [l.split() for l in f if l.strip() and l[0] != '#']
    version = lines.pop(0)[1]
    with zipfile.ZipFile(a.webview_apk) as z:
        manifest = z.read('AndroidManifest.xml')
    if version.encode() not in manifest and version.encode('utf-16-le') not in manifest:
        sys.exit('sources: the WebView is not %s: bring %s up to date' % (version, a.webview))
    text += ['', os.path.basename(name(n)), '  parts of Chromium %s, whose WebView is in AHL:' % version]
    ar = Archive(name(n))
    for to, url, commit, lic, path, tree in lines:
        files = fetched(a.cache, url, commit, path, tree)
        for p in sorted(files):
            ar.add('%s/%s/%s' % (n, to, p), *files[p])
        text.append('  %s  %s  %s %s  %d files  %s' % (to, url, commit, path, len(files), lic))
    ar.close()

    n = 'ahl'
    ar = Archive(name(n))
    text += ['', os.path.basename(name(n)), '  AHL itself with all that its build needs: recipes, patches, manifest of the AOSP projects']
    for r in a.repo:
        sub, d = r.split('=', 1)
        top, below = git(d, 'rev-parse', '--show-toplevel', '--show-prefix').decode().split('\n')[:2]
        c = project(ar, top, 'HEAD:' + below, [], n + '/' + sub + '/')
        text.append('  %s  %d files' % (sub, c))
    ar.close()

    with open(a.out + '/SOURCES.txt', 'w') as f:
        f.write('\n'.join(text) + '\n')
    with open(a.out + '/SHA256SUMS', 'w') as s:
        for f in sorted(os.listdir(a.out)):
            if f == 'SOURCES.txt' or re.fullmatch(r'ahl-.*-source-.*\.tar\.xz', f):
                h, z = hashlib.sha256(), os.path.getsize(a.out + '/' + f)
                with open(a.out + '/' + f, 'rb') as b:
                    for x in iter(lambda: b.read(1 << 20), b''):
                        h.update(x)
                s.write('%s  %s\n' % (h.hexdigest(), f))
                print('sources: %10d  %s' % (z, f))
                if z > LIMIT:
                    sys.exit('sources: %s is too large for a file of a release on GitHub' % f)


if __name__ == '__main__':
    main()

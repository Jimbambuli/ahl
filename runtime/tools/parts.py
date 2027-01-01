"""The parts the Android half is divided into for the packages of distributions (data/parts.txt).

parts.py divide DIR --map data/parts.txt --arch ARCH --out OUT --set PART=VERSION ... [--released FILE]... [--last FILE]
  DIR has the whole half as below a prefix (lib/ahl, share). The version of system is ANDROID.SECURITY-PATCH-LEVEL of its build.prop, with the number of a line "rebuild" behind it
  if there is one for that; of the others it is given (--set, or a line "version" in the map). Another content than the last release (FILE: that one's parts-ARCH.txt) has under the
  same version ends the build of a release. In development (by core's version, components/version.sh) it gets one by itself: before the version it has here if that one is not released yet,
  else behind it and before the next, by the commit's time: 17.2027.01.05-202701080943, 17.2027.01.05.1-202701080943; and the same content keeps the version it has in FILE. Of several
  FILEs (the last release's, the last build's in development that was published) each part's latest version counts. --last: what was built here last and nobody else has: its versions are kept and
  gone beyond in the same way, but one may come again with another content. Writes
    DIR/lib/ahl/parts/NAME     "NAME VERSION CONTENT" of each part; NAME: its package's
    DIR/lib/ahl/parts/needed   (in core) what this one needs: "NAME = VERSION CONTENT", or "NAME >= VERSION CONTENT" of those that are updated by themselves
    OUT/NAME.list              what tar packs: the part's files, and the directories they are in
    OUT/parts.txt              "part NAME VERSION CONTENT" and "file NAME SHA256 MODE PATH" of everything
CONTENT is a checksum of paths, modes, links and bytes, not of times or owners: the same content has the same one in every build.
"""
import argparse, collections, fnmatch, hashlib, os, re, stat, sys

CORE, SYSTEM, HERE = 'core', 'system', 'lib/ahl/parts'


def read_map(path, arch):
    rules, versions, names, rebuilds = [], {}, {}, {}
    with open(path) as f:
        for n, line in enumerate(f, 1):
            w = line.split('#')[0].split()
            if len(w) == 3 and w[0] in ('version', 'name'):
                (versions if w[0] == 'version' else names)[w[1]] = w[2]
                continue
            if len(w) == 4 and w[0] == 'rebuild':
                rebuilds[w[1], w[2]] = w[3]
                continue
            if len(w) == 3 and w[0] in ('x86_64', 'aarch64'):
                if w.pop(0) != arch:
                    continue
            if w and len(w) != 2:
                sys.exit('%s:%d: not understood' % (path, n))
            if w and w[0] not in names:
                sys.exit('%s:%d: no name of the part %s' % (path, n, w[0]))
            if w:
                rules.append((w[0], re.compile(fnmatch.translate(w[1])), '%s:%d: %s' % (path, n, w[1])))
    return rules, versions, names, rebuilds


def entries(top):
    """every file and link, and the directories with nothing in them: path, mode, content"""
    for d, ds, fs in os.walk(top):
        ds.sort()
        at = lambda x: os.path.relpath(os.path.join(d, x), top)
        if not ds and not fs:
            yield at('.'), 'd', '-'
        for x in sorted(fs + ds):
            p = os.path.join(d, x)
            m = os.lstat(p).st_mode
            if stat.S_ISLNK(m):
                yield at(x), 'l', hashlib.sha256(os.readlink(p).encode()).hexdigest()
            elif stat.S_ISREG(m):
                with open(p, 'rb') as f:
                    yield at(x), 'x' if m & 0o100 else 'f', hashlib.file_digest(f, 'sha256').hexdigest()
            elif not stat.S_ISDIR(m):
                sys.exit('parts: neither file nor link: ' + at(x))


def read_released(paths):
    """NAME -> (VERSION, CONTENT, its list), NAME -> its files, of the latest version in the lists; of the same one in several the first list's"""
    parts, files = {}, {}
    for path in paths:
        here, its = {}, collections.defaultdict(set)
        with open(path) as f:
            for line in f:
                kind, part, rest = line.rstrip('\n').split(' ', 2)
                if kind == 'part':
                    here[part] = tuple(rest.split(' ')) + (path,)
                elif kind == 'file':
                    its[part].add(rest)
        if not here:
            sys.exit('parts: %s is not a list of the parts of a release' % path)
        for part, found in here.items():
            if part not in parts or order(found[0]) > order(parts[part][0]):
                parts[part], files[part] = found, its[part]
    return parts, files


def system_version(top):
    with open(os.path.join(top, 'lib/ahl/device/system/build.prop')) as f:
        p = dict(x.rstrip('\n').split('=', 1) for x in f if '=' in x)
    return '%s.%s' % (p['ro.build.version.release'], p['ro.build.version.security_patch'].replace('-', '.'))


def order(version):
    """sorts versions as the package managers do: what has a - is before what has none, which is before what has one number more"""
    numbers, _, dev = version.partition('-')
    return [int(x) for x in numbers.split('.')] + ([-1, dev] if dev else [0])


def development(version, when, old):
    """the version of another content than OLD's in a build in development, of WHEN: VERSION is the next release's, or released"""
    for v in version, version + '.1':
        v += '-' + when.replace('.', '').replace('-', '', 1)
        if not old or order(v) > order(old):
            return v
    return old   # (another content of the very same commit)


def divide(a):
    if os.path.lexists(os.path.join(a.dir, HERE)):
        sys.exit('parts: %s is divided already' % a.dir)
    (rules, versions, names, rebuilds), fits = read_map(a.map, a.arch), set()
    system = system_version(a.dir)
    versions[SYSTEM] = '.'.join(x for x in (system, rebuilds.get((SYSTEM, system))) if x)
    versions.update(x.split('=', 1) for x in a.set)
    parts = collections.OrderedDict((r[0], []) for r in rules)
    without = []
    for path, mode, content in entries(a.dir):
        hit = [i for i, r in enumerate(rules) if r[1].match(path)]
        fits.update(hit)
        if hit:
            parts[rules[hit[-1]][0]].append((path, mode, content))
        else:
            without.append(path)
    idle = [r[2] for i, r in enumerate(rules) if i not in fits]
    for what, which in (('files of no part', without), ('lines that fit no file', idle)):
        if which:
            print('parts: %s: %s' % (what, ', '.join(which[:10])), file=sys.stderr)
    if without or idle:
        sys.exit(1)

    released, before = read_released(a.released + ([a.last] if a.last else []))
    when = re.fullmatch(r'([\d.]{10}-\d{4})-[0-9a-f]{7}(-local)?', versions[CORE])   # (none: a release)
    when = when and when[1] + (when[2] or '')
    os.makedirs(a.out, exist_ok=True)
    os.makedirs(os.path.join(a.dir, HERE))
    needed, record = [], []
    for part, found in parts.items():
        name = names[part]
        lines = ['%s %s %s' % (c, m, p) for p, m, c in sorted(found)]
        content = hashlib.sha256('\n'.join(lines).encode()).hexdigest()[:32]
        version, state, old = versions.get(part), 'new', released.get(name)
        if not version:
            sys.exit('parts: no version of ' + name)
        if part != CORE and when:
            version = old[0] if old and old[1] == content else development(version, when, old and old[0])
        if old and part != CORE:
            if old[1] == content:
                state = 'as built here last' if old[2] == a.last else 'as released'
            else:
                changed = sorted({x.split(' ', 2)[2] for x in before[name] ^ set(lines)})
                state = 'new, %d files differ from %s: %s%s' % (len(changed), old[0], ', '.join(changed[:5]), ', ...' if len(changed) > 5 else '')
                if version == old[0] and old[2] != a.last:
                    sys.exit('parts: %s %s is released with another content, it needs a new version (data/parts.txt): %s' % (name, version, state))
        record.append('part %s %s %s' % (name, version, content))
        record += ['file %s %s' % (name, x) for x in lines]
        paths = [p for p, _, _ in found]
        line = '%s %s %s\n' % (name, version, content)
        write(os.path.join(a.dir, HERE, name), line)
        paths.append(HERE + '/' + name)
        if part != CORE:
            needed.append(line.replace(' ', ' = ' if part == SYSTEM else ' >= ', 1))
        else:
            paths.append(HERE + '/needed')
        listed = set(paths)
        for p in paths:
            while p := os.path.dirname(p):
                listed.add(p)
        write(os.path.join(a.out, name + '.list'), ''.join(p + '\0' for p in sorted(listed)))
        size = sum(os.lstat(os.path.join(a.dir, p)).st_size for p, _, _ in found)
        print('parts: %-11s %-17s %5d files %5d MB  %s' % (name, version, len(found), size // 1000000, state))
    write(os.path.join(a.dir, HERE, 'needed'), ''.join(sorted(needed)))
    write(os.path.join(a.out, 'parts.txt'), '\n'.join(record) + '\n')


def write(path, text):
    with open(path, 'w') as f:
        f.write(text)


p = argparse.ArgumentParser()
p.add_argument('command', choices=['divide'])
p.add_argument('dir')
for x in ('map', 'arch', 'out'):
    p.add_argument('--' + x, required=True)
p.add_argument('--set', action='append', default=[], metavar='PART=VERSION')
p.add_argument('--released', action='append', default=[])
p.add_argument('--last')
divide(p.parse_args())

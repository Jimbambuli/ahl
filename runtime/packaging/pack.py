"""pack.py FORMAT TREE OUT NAME=VALUE...: one package of the files in TREE, which are root's in it, into the directory OUT; prints its path (a . where the version has a ~, which GitHub takes in no name of a release's file). FORMAT: deb, rpm, arch, apk.
What is in a package does not depend on the machine it is made on: no distribution's tools but rpmbuild and apk, which write their formats themselves. The values:
  name version arch (x86_64, aarch64) summary text license   the same for all; version as the format writes it, without the package's own number
  depends recommends conflicts breaks replaces               as the format writes them, one a line (arch: recommends are its optdepends; rpm: replaces are Obsoletes)
  section                                                    deb's
  time                                                       the files' time, seconds (none: each file's own)
  after removed                                              what runs as root after the installation and after the removal: files with a shell script (deb: postinst, postrm; apk: after alone)
  keep                                                       a file of the system's settings, below /
  level                                                      zstd's (default 19); apk: deflate's, 9 at most
  apk                                                        the command that runs apk, with TREE, the scripts and OUT at their places, for FORMAT apk
"""
import hashlib, gzip, io, os, shlex, stat, subprocess, sys, tarfile

WHO, URL = 'Jimbambuli <30672094+Jimbambuli@users.noreply.github.com>', 'https://github.com/Jimbambuli/ahl'
form, tree, out = sys.argv[1:4]
v = dict(a.split('=', 1) for a in sys.argv[4:])
g = lambda k: v.get(k, '')
lines = lambda k: [x for x in g(k).split('\n') if x]
name, version, level = v['name'], v['version'], g('level') or '19'
read = lambda p: open(p, 'rb').read()


def files():
    """every path below TREE, a directory before what is in it"""
    for d, ds, fs in os.walk(tree):
        ds.sort()
        for x in [x for x in ds if not os.path.islink(os.path.join(d, x))] + sorted(fs + [x for x in ds if os.path.islink(os.path.join(d, x))]):
            yield os.path.relpath(os.path.join(d, x), tree)


paths = sorted(files())
size = sum(os.lstat(os.path.join(tree, p)).st_size for p in paths if not os.path.isdir(os.path.join(tree, p)))


def member(path, as_name):
    t = tarfile.TarInfo(as_name)
    s = os.lstat(os.path.join(tree, path))
    t.mode, t.mtime, t.uname, t.gname = stat.S_IMODE(s.st_mode) & 0o755 | 0o444, int(g('time') or s.st_mtime), 'root', 'root'
    if stat.S_ISLNK(s.st_mode):
        t.type, t.linkname, t.mode = tarfile.SYMTYPE, os.readlink(os.path.join(tree, path)), 0o777
    elif stat.S_ISDIR(s.st_mode):
        t.type, t.mode = tarfile.DIRTYPE, 0o755
    else:
        t.size = s.st_size
    return t


def text(tar, as_name, data, mode=0o644):
    t = tarfile.TarInfo(as_name)
    t.size, t.mode, t.mtime, t.uname, t.gname = len(data), mode, int(g('time') or 0), 'root', 'root'
    tar.addfile(t, io.BytesIO(data))


def add_tree(tar, before):
    for p in paths:
        t = member(p, before + p)
        if t.isreg():
            with open(os.path.join(tree, p), 'rb') as f:
                tar.addfile(t, f)
        else:
            tar.addfile(t)


def packed(path, fill):
    """PATH: the tar that FILL writes, packed by zstd"""
    with open(path, 'wb') as f:
        z = subprocess.Popen(['zstd', '-q', '-T0', '-' + level, '-c'], stdin=subprocess.PIPE, stdout=f)
        with tarfile.open(fileobj=z.stdin, mode='w|', format=tarfile.GNU_FORMAT) as tar:
            fill(tar)
        z.stdin.close()
        if z.wait():
            sys.exit('pack: zstd failed')


def digests(path):
    with open(path, 'rb') as f:
        m = hashlib.file_digest(f, 'md5').hexdigest()
        f.seek(0)
        return m, hashlib.file_digest(f, 'sha256').hexdigest()


def deb():
    arch = {'x86_64': 'amd64', 'aarch64': 'arm64'}[v['arch']]
    to = '%s/%s_%s-1_%s.deb' % (out, name, version.replace('~', '.'), arch)
    fields = [('Package', name), ('Version', version + '-1'), ('Architecture', arch), ('Section', g('section') or 'utils'), ('Priority', 'optional'), ('Maintainer', WHO), ('Homepage', URL),
              ('Installed-Size', str((size + 1023) // 1024))] + [(k.title(), ', '.join(lines(k))) for k in ('depends', 'recommends', 'conflicts', 'breaks', 'replaces')]
    control = ''.join('%s: %s\n' % f for f in fields if f[1]) + 'Description: %s\n' % g('summary') + ''.join(' %s\n' % (x or '.') for x in g('text').split('\n'))
    sums = ''.join('%s  %s\n' % (digests(os.path.join(tree, p))[0], p) for p in paths if os.path.isfile(os.path.join(tree, p)) and not os.path.islink(os.path.join(tree, p)))

    def about(tar):
        text(tar, './control', control.encode())
        text(tar, './md5sums', sums.encode())
        if g('keep'):
            text(tar, './conffiles', ('%s\n' % g('keep')).encode())
        for key, script in ('after', 'postinst'), ('removed', 'postrm'):
            if g(key):
                text(tar, './' + script, b'#!/bin/sh\nset -e\n' + read(g(key)), 0o755)
    parts = [to + '.control', to + '.data']
    packed(parts[0], about)
    packed(parts[1], lambda tar: add_tree(tar, './'))
    with open(to, 'wb') as f:
        f.write(b'!<arch>\n')
        for n, p in ('debian-binary', None), ('control.tar.zst', parts[0]), ('data.tar.zst', parts[1]):
            length = os.path.getsize(p) if p else 4
            f.write(b'%-16s%-12d%-6d%-6d%-8s%-10d`\n' % (n.encode(), int(g('time') or 0), 0, 0, b'100644', length))
            if p:
                with open(p, 'rb') as part:
                    while b := part.read(1 << 22):
                        f.write(b)
                os.remove(p)
            else:
                f.write(b'2.0\n')
            f.write(b'\n' * (length % 2))
    return to


def arch():
    to = '%s/%s-%s-1-%s.pkg.tar.zst' % (out, name, version, v['arch'])
    info = [('pkgname', name), ('pkgbase', 'ahl'), ('xdata', 'pkgtype=pkg'), ('pkgver', version + '-1'), ('pkgdesc', g('summary')), ('url', URL), ('builddate', g('time') or '0'), ('packager', WHO),
            ('size', str(size)), ('arch', v['arch']), ('license', g('license'))]
    info += [(key, x) for key, k in (('replaces', 'replaces'), ('conflict', 'conflicts'), ('depend', 'depends'), ('optdepend', 'recommends')) for x in lines(k)]
    info += [('backup', g('keep').lstrip('/'))] if g('keep') else []
    info = ''.join('%s = %s\n' % x for x in info).encode()
    # what pacman -Qkk compares with
    quote = lambda p: ''.join(chr(c) if 33 <= c < 127 and chr(c) not in '\\#=' else '\\%03o' % c for c in p.encode())
    m = '#mtree\n/set type=file uid=0 gid=0 mode=644\n./.PKGINFO time=%s.0 size=%d md5digest=%s sha256digest=%s\n' % (g('time') or '0', len(info), hashlib.md5(info).hexdigest(), hashlib.sha256(info).hexdigest())
    for p in paths:
        t = member(p, p)
        m += './%s time=%d.0 mode=%o ' % (quote(p), t.mtime, t.mode)
        m += 'type=dir\n' if t.isdir() else 'type=link link=%s\n' % quote(t.linkname) if t.issym() else 'size=%d md5digest=%s sha256digest=%s\n' % ((t.size,) + digests(os.path.join(tree, p)))

    def fill(tar):
        text(tar, '.MTREE', gzip.compress(m.encode(), mtime=0))
        text(tar, '.PKGINFO', info)
        add_tree(tar, '')
    packed(to, fill)
    return to


def rpm():
    to = '%s/%s-%s-1.%s.rpm' % (out, name, version.replace('~', '.'), v['arch'])
    quote = lambda p: '"/%s"' % p.replace('%', '%%').replace('"', '\\"')
    # (the directories below AHL's own are its packages', the others the system's)
    own = [('%dir ' if os.path.isdir(os.path.join(tree, p)) and not os.path.islink(os.path.join(tree, p)) else '') + quote(p) for p in paths
           if not os.path.isdir(os.path.join(tree, p)) or os.path.islink(os.path.join(tree, p)) or 'ahl' in p.split('/') or 'io.github.Jimbambuli.AHL' in p.split('/')]
    spec = ['%global debug_package %{nil}', '%global __os_install_post %{nil}', '%global _build_id_links none', '%global _binary_payload w' + level + 'T0.zstdio', '%global source_date_epoch_from_changelog 0',
            # (libraries of AHL's own are nobody else's; those of the system are found in the programs)
            '%global __provides_exclude_from ^/usr/lib/ahl/', '%global __requires_exclude ^lib(virglrenderer|avcodec|avutil)\\\\.so', 'Name: ' + name, 'Version: ' + version, 'Release: 1', 'Summary: ' + g('summary'), 'License: ' + g('license'), 'URL: ' + URL]
    spec += ['AutoReqProv: no'] if g('links') == 'no' else []
    spec += ['%s: %s' % (key, x) for key, k in (('Requires', 'depends'), ('Recommends', 'recommends'), ('Conflicts', 'conflicts'), ('Obsoletes', 'replaces')) for x in lines(k)]
    spec += ['', '%description', g('text'), '', '%install', 'mkdir -p %{buildroot}', 'cp -a --reflink=auto %s/. %%{buildroot}/' % shlex.quote(tree), '', '%files', '%defattr(-,root,root,-)'] + own
    work = to + '.work'
    os.mkdir(work)
    with open(work + '/ahl.spec', 'w') as f:
        f.write('\n'.join(spec) + '\n')
    r = subprocess.run(['rpmbuild', '-bb', '--quiet', '--target', v['arch'], '--define', '_topdir %s/rpm' % work, '--define', '_rpmdir ' + work, '--define', '_rpmfilename ahl.rpm', '--define',
                        'use_source_date_epoch_as_buildtime 1', '--define', '_buildhost ahl', work + '/ahl.spec'], env=dict(os.environ, SOURCE_DATE_EPOCH=g('time') or '0'), capture_output=True, text=True)
    if r.returncode:
        sys.exit('pack: rpmbuild: ' + r.stderr[-3000:])
    os.rename(work + '/ahl.rpm', to)
    subprocess.run(['rm', '-rf', '--one-file-system', work], check=True)
    return to


def apk():
    to = '%s-%s-r0.%s.apk' % (name, version, v['arch'])
    c = shlex.split(g('apk')) + ['mkpkg', '--files', '/tree', '--output', '/out/' + to, '--compression', 'deflate:' + str(min(int(level), 9))]   # (Alpine's apk has no zstd)
    for k, x in ('name', name), ('version', version + '-r0'), ('arch', v['arch']), ('description', g('summary')), ('license', g('license')), ('url', URL), ('maintainer', WHO), ('origin', 'ahl'), ('build-time', g('time') or '0'):
        c += ['--info', '%s:%s' % (k, x)]
    for k in 'depends', 'replaces':
        c += ['--info', '%s:%s' % (k, ' '.join(lines(k)))] if lines(k) else []
    c += ['--script', 'post-install:/scripts/' + os.path.basename(g('after'))] if g('after') else []
    subprocess.run(c, check=True)
    return out + '/' + to


print({'deb': deb, 'rpm': rpm, 'arch': arch, 'apk': apk}[form]())

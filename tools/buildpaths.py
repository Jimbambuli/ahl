"""Nothing of the build machine in a release: its paths, its user's and its own name, also in packed files.

buildpaths.py ROOT... [--path DIR ...]
Looks for each DIR, the user's home directory, user name, full name and the host name in every file and link of ROOT, as UTF-8 and UTF-16;
at any depth inside ZIP files (APK, APEX, JAR), gzip, xz, bzip2 and zstd data and the packed sections of ELF files. An APEX' image is
read as it is: its files are also unpacked in the same world (/apex). One line per finding or unreadable file, exit 1 if there is one.
"""
import argparse, bz2, gzip, io, lzma, os, pwd, re, socket, struct, subprocess, sys, zipfile, zlib
from concurrent.futures import ProcessPoolExecutor

# names that are common words: looked for, they would be found everywhere
GENERIC = {'root', 'user', 'build', 'builder', 'runner', 'ubuntu', 'debian', 'fedora', 'localhost', 'admin', 'vagrant', 'nobody', 'host', 'linux', 'android', 'ahl'}
WORD = re.compile(rb'[A-Za-z0-9]')


def needles(paths):
    """(text, bytes, is a name) of all that is looked for"""
    u = pwd.getpwuid(os.getuid())
    dirs = {os.path.normpath(q) for p in (*paths, os.path.expanduser('~'), u.pw_dir) for q in (p, os.path.realpath(p))}
    names = {u.pw_name, u.pw_gecos.split(',')[0], socket.gethostname(), socket.gethostname().split('.')[0]} - {''}
    generic = {n for n in names if n.lower() in GENERIC or len(n) < 3}
    if generic:
        print('buildpaths: not looked for, a common word: ' + ' '.join(sorted(generic)))
    out = []
    for text, name in [(d, False) for d in sorted(dirs) if d.count('/') > 1] + [(n, True) for n in sorted(names - generic)]:
        out += [(text, text.encode(), name), (text, text.encode('utf-16-le'), name)]
    return out


def look(data, where, found):
    for text, b, name in NEEDLES:
        wide = b'\0' in b
        i = data.find(b)
        while i >= 0:
            j = i - (2 if wide else 1)
            if not WORD.match(data[i + len(b):i + len(b) + 1]) and not (name and j >= 0 and WORD.match(data[j:j + 1])):
                s = data[max(i - 60, 0):i + len(b) + 80]
                found.append((where, text, re.sub(rb'[^\x20-\x7e]+', b' ', s.replace(b'\0', b'') if wide else s).decode().strip()))
                break
            i = data.find(b, i + 1)


def packed_sections(data):
    """the packed sections of a 64-bit ELF file: .gnu_debugdata (xz) and those with SHF_COMPRESSED"""
    if data[4:6] != b'\2\1':
        return
    off, (size, num) = struct.unpack_from('<Q', data, 40)[0], struct.unpack_from('<HH', data, 58)
    for i in range(num if off else 0):
        _, kind, flags, _, o, z = struct.unpack_from('<IIQQQQ', data, off + i * size)
        if kind == 8:                                                                  # SHT_NOBITS
            continue
        if flags & 0x800:                                                              # SHF_COMPRESSED: Elf64_Chdr, 1 zlib, 2 zstd
            yield i, zlib.decompress(data[o + 24:o + z]) if data[o] == 1 else data[o + 24:o + z]
        elif data[o:o + 6] == b'\xfd7zXZ\0':
            yield i, data[o:o + z]


def scan(data, where, found):
    look(data, where, found)
    inner = []
    if data[:4] == b'PK\3\4':
        with zipfile.ZipFile(io.BytesIO(data)) as z:
            for i in z.infolist():
                look(i.filename.encode(), where + '!' + i.filename, found)
                if not i.is_dir():
                    scan(z.read(i), where + '!' + i.filename, found)
    elif data[:3] == b'\x1f\x8b\x08':
        inner = [('gz', gzip.decompress(data))]
    elif data[:6] == b'\xfd7zXZ\0':
        inner = [('xz', lzma.decompress(data))]
    elif data[:3] == b'BZh' and data[4:10] == b'1AY&SY':
        inner = [('bz2', bz2.decompress(data))]
    elif data[:4] == b'\x28\xb5\x2f\xfd':
        inner = [('zstd', subprocess.run(['zstd', '-dcq'], input=data, check=True, stdout=subprocess.PIPE).stdout)]
    elif data[:4] == b'\x7fELF':
        inner = [('section %d' % i, d) for i, d in packed_sections(data)]
    for n, d in inner:
        scan(d, where + '!' + n, found)


def file(w):
    path, rel = w
    found = []
    look(rel.encode('utf-8', 'surrogateescape'), rel, found)
    if os.path.islink(path):
        look(os.readlink(path).encode('utf-8', 'surrogateescape'), rel + ' (link)', found)
        return found
    try:
        with open(path, 'rb') as f:
            scan(f.read(), rel, found)
    except (OSError, EOFError, ValueError, RuntimeError, zipfile.BadZipFile, lzma.LZMAError, zlib.error, struct.error, subprocess.CalledProcessError) as e:
        found.append((rel, 'not readable', repr(e)))                                   # what was not looked at is no pass
    return found


def start(n):
    global NEEDLES
    NEEDLES = n


def main():
    p = argparse.ArgumentParser(usage=__doc__)
    p.add_argument('root', nargs='+')
    p.add_argument('--path', action='append', default=[])
    a = p.parse_args()
    work = []
    for r in a.root:
        if not os.path.exists(r):
            sys.exit('buildpaths: no ' + r)
        if os.path.isfile(r):
            work.append((r, os.path.basename(r)))
        for d, ds, fs in os.walk(r):
            work += [(os.path.join(d, f), os.path.relpath(os.path.join(d, f), r)) for f in fs + [x for x in ds if os.path.islink(os.path.join(d, x))]]
    with ProcessPoolExecutor(min(8, len(os.sched_getaffinity(0))), initializer=start, initargs=(needles(a.path),)) as ex:
        found = sorted(x for f in ex.map(file, sorted(work), chunksize=8) for x in f)
    for x in found:
        print('RED  %s: %s: %s' % x)
    print('buildpaths: %d files, %d findings' % (len(work), len(found)))
    sys.exit(bool(found))


if __name__ == '__main__':
    main()

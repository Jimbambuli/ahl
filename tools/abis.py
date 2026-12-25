#!/usr/bin/env python3
"""abis.py ROOT... [--arch ARCH] [--except PATTERN ...]: AHL has 64-bit code alone. No ELF file of 32 bits or of a processor other than x86_64
and arm64 (translated code; and BPF programs; --arch aarch64: than arm64) and no directory lib/x86, lib/armeabi* or lib/mips* is in ROOT, also inside APKs, APEXes and JARs at any
depth. --except: a file (relative to its ROOT) that has one on purpose; a pattern without a finding is one itself. An APEX' image
is not read: its files are also unpacked in the same world (/apex). One line per finding, exit 1 if there is one."""
import argparse, fnmatch, io, os, re, struct, sys, zipfile

MACHINES = {62: 'x86_64', 183: 'arm64', 247: 'BPF'}
LIB32 = re.compile(r'(?:^|/)lib/(?:x86|armeabi[^/]*|mips[^/]*)/')


def elf(head):
    """what is wrong with this ELF file, by its first 20 bytes"""
    if head[4] != 2:
        return 'an ELF file of 32 bits'
    m = struct.unpack('<H', head[18:20])[0]
    return None if m in MACHINES else 'an ELF file for machine %d' % m


def look(f, where):
    head = f.read(20)
    if head[:4] == b'\x7fELF':
        why = elf(head) if len(head) == 20 else 'a cut ELF file'
        if why:
            yield where, why
    elif head[:4] == b'PK\3\4':
        with zipfile.ZipFile(f if f.seekable() and isinstance(f, io.BufferedReader) else io.BytesIO(head + f.read())) as z:
            for i in z.infolist():
                n = where + '!' + i.filename
                if LIB32.search(i.filename):
                    yield n, 'a directory of 32-bit libraries'
                elif not i.is_dir():
                    with z.open(i) as g:
                        yield from look(g, n)


def main():
    p = argparse.ArgumentParser(usage=__doc__)
    p.add_argument('root', nargs='+')
    p.add_argument('--except', dest='allowed', action='append', default=[])
    p.add_argument('--arch', choices=('x86_64', 'aarch64'), default='x86_64')
    a = p.parse_args()
    if a.arch == 'aarch64':
        del MACHINES[62]
    files, found, used = 0, [], set()
    for r in a.root:
        if not os.path.isdir(r):
            sys.exit('abis: no ' + r)
        for d, _, fs in os.walk(r):
            for f in sorted(fs):
                path = os.path.join(d, f)
                rel = os.path.relpath(path, r)
                if os.path.islink(path) or not os.path.isfile(path):
                    continue
                files += 1
                try:
                    with open(path, 'rb') as g:
                        bad = [(rel, 'in a directory of 32-bit libraries')] if LIB32.search(rel) else list(look(g, rel))
                except (OSError, EOFError, ValueError, RuntimeError, NotImplementedError, zipfile.BadZipFile) as e:
                    bad = [(rel, 'not readable: %r' % e)]   # what was not looked at is no pass
                ok = [x for x in a.allowed if fnmatch.fnmatch(rel, x)]
                if bad and ok:
                    used.update(ok)
                else:
                    found += bad
    found += [(x, 'excepted, but there is no finding in it') for x in a.allowed if x not in used]
    for x in found:
        print('RED  %s: %s' % x)
    print('abis: %d files, %d findings' % (files, len(found)))
    sys.exit(bool(found))


if __name__ == '__main__':
    main()

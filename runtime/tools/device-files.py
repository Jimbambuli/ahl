#!/usr/bin/env python3
"""device-files.py PRODUCT-LIST WORLD device-modules.txt ARCH: every file AOSP's product installs (paths system/..., vendor/..., one per
line, from Ninja's query of installed-files.txt and files) is in the device world or named in the list with the reason why not
("absent PATTERN,PATTERN reason"; * matches also /); else the build fails. "only ARCH" before a line: of that architecture alone."""
import fnmatch, os, re, sys


def main(product, world, listfile, arch):
    want = {m[1] for m in re.finditer(r'(?:^|/)((?:system|vendor)/[^\s:]+)$', open(product, encoding='utf-8').read(), re.M)}
    missing = sorted(f for f in want if not os.path.lexists(os.path.join(world, f)))
    absent, bad = [], []
    for n, line in enumerate(open(listfile, encoding='utf-8'), 1):
        if line.startswith('only '):
            _, a, line = line.split(None, 2)
            if a != arch:
                continue
        w = line.split(None, 2)
        if w[:1] == ['absent']:
            if len(w) < 3:
                bad.append(f'line {n}: no reason')
            absent += [(p, n, re.compile(fnmatch.translate(p))) for p in w[1].split(',')]
    bad += [f'{f}: the product installs it, the world lacks it, and data/device-modules.txt gives no reason'
            for f in missing if not any(r.match(f) for _, _, r in absent)]
    bad += [f'{p}: absent in line {n}, but no file of the product that the world lacks' for p, n, r in absent
            if not any(r.match(f) for f in missing)]
    if len(want) < 2000:
        bad.append(f'only {len(want)} files found in {product}: its form changed')
    for b in bad:
        print('device files:', b)
    if not bad:
        print(f'device files: {len(want)} of the product, {len(missing)} absent with a reason')
    return bool(bad)


if __name__ == '__main__':
    sys.exit(main(*sys.argv[1:]))

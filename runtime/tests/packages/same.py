"""same.py parts-VERSION.txt PREFIX: every file of the parts lies below PREFIX as tools/parts.py saw it: bytes, links, and what is a program"""
import hashlib, os, sys

bad, n = [], 0
for line in open(sys.argv[1]):
    if not line.startswith('file '):
        continue
    _, name, content, mode, path = line.rstrip('\n').split(' ', 4)
    p = os.path.join(sys.argv[2], path)
    n += 1
    try:
        if mode == 'd':
            is_ = os.path.isdir(p)
        elif mode == 'l':
            is_ = hashlib.sha256(os.readlink(p).encode()).hexdigest() == content
        else:
            with open(p, 'rb') as f:
                is_ = hashlib.file_digest(f, 'sha256').hexdigest() == content
            is_ = is_ and not os.path.islink(p) and (mode != 'x' or os.access(p, os.X_OK))
    except OSError as e:
        is_ = False
    if not is_:
        bad.append(name + ': ' + path)
print('same: %d of %d files are not the same%s' % (len(bad), n, ''.join('\n  ' + b for b in bad[:20])))
sys.exit(bool(bad) or not n)

# fusec.py: part fuse's FUSE client in the kernel's role (fuse.sh), on the session the vold stand-in hands over (AHL_TEST_FUSE).
#   fusec.py serve OUTDIR   takes the kernel's end at OUTDIR/fuse.sock, sends INIT with passthrough, then serves OUTDIR/fusectl.sock
#   fusec.py ask OUTDIR CMD UID PATH [ARG]   one command, its line on stdout:
#     lookup|getattr|list|mkdir UID PATH; open UID PATH r|rw [LOWER]; create UID PATH FILE
# PATH is below the daemon's root /storage/emulated (0/DCIM/...); UID goes into each request's header, as the kernel puts the
# caller's there. Reads and writes at most 128 KiB, as a session without MAX_PAGES.
import array, fcntl, os, socket, struct, sys

O = sys.argv[2]
INIT, LOOKUP, GETATTR, MKDIR, OPEN, READ, WRITE, RELEASE, OPENDIR, RELEASEDIR, READDIRPLUS, CREATE = 26, 1, 3, 9, 14, 15, 16, 18, 27, 29, 44, 35


class Session:
    def __init__(self, k):
        self.k, self.unique = k, 1

    def call(self, op, node, body, uid):
        self.unique += 1
        self.k.sendmsg([struct.pack('<IIQQIIIHH', 40 + len(body), op, self.unique, node, uid, uid, os.getpid(), 0, 0) + body])
        while True:
            fds = array.array('i')
            d, anc, _, _ = self.k.recvmsg(1 << 18, socket.CMSG_SPACE(4))
            for lvl, typ, data in anc:
                if lvl == socket.SOL_SOCKET and typ == socket.SCM_RIGHTS: fds.frombytes(data[:4])
            ln, err, u = struct.unpack('<IiQ', d[:16])
            if u == self.unique: return err, d[16:ln], (fds[0] if fds else None)
            for f in fds: os.close(f)   # a notification (unique 0)

    def walk(self, uid, path):   # node of PATH (LOOKUP of each part, as the kernel's path walk), error, entry
        node, err, body = 1, 0, b''
        for part in [p for p in path.split('/') if p]:
            err, body, _ = self.call(LOOKUP, node, part.encode() + b'\0', uid)
            if err: return 0, err, body
            node = struct.unpack('<Q', body[:8])[0]
        return node, 0, body


def attr(body, at):   # fuse_attr at offset at: mode, size
    return struct.unpack('<I', body[at + 60:at + 64])[0], struct.unpack('<Q', body[at + 8:at + 16])[0]


def run(s, line):
    a = line.split()
    cmd, uid, path = a[0], int(a[1]), a[2]
    if cmd in ('mkdir', 'create'):
        parent, name = path.rsplit('/', 1)
        pn, err, _ = s.walk(uid, parent)
        if err: return f'{cmd} {path} err {err} (parent)'
        if cmd == 'mkdir':
            err, body, _ = s.call(MKDIR, pn, struct.pack('<II', 0o775, 0) + name.encode() + b'\0', uid)
            return f'mkdir {path} err {err}'
        data = open(a[3], 'rb').read()
        err, body, fd = s.call(CREATE, pn, struct.pack('<IIII', os.O_RDWR | os.O_CREAT | os.O_EXCL, 0o664, 0, 0) + name.encode() + b'\0', uid)
        if err: return f'create {path} err {err}'
        node = struct.unpack('<Q', body[:8])[0]
        fh = struct.unpack('<Q', body[128:136])[0]
        if fd is not None:   # passthrough: the app writes the lower file itself
            os.pwrite(fd, data, 0); mode = 'rw' if fcntl.fcntl(fd, fcntl.F_GETFL) & os.O_ACCMODE == os.O_RDWR else 'ro'; os.close(fd)
            how = f'descriptor {mode}'
        else:
            e, _, _ = s.call(WRITE, node, struct.pack('<QQIIQII', fh, 0, len(data), 0, 0, 0, 0) + data, uid); how = f'no descriptor, write err {e}'
        s.call(RELEASE, node, struct.pack('<QIIQ', fh, os.O_RDWR, 0, 0), uid)
        return f'create {path} err 0 {how}'
    node, err, body = s.walk(uid, path)
    if err: return f'{cmd} {path} err {err}'
    if cmd == 'lookup':
        m, size = attr(body, 40); return f'lookup {path} err 0 mode {m:o} size {size}'
    if cmd == 'getattr':
        err, body, _ = s.call(GETATTR, node, bytes(16), uid)
        if err: return f'getattr {path} err {err}'
        m, size = attr(body, 16); return f'getattr {path} err 0 mode {m:o} size {size}'
    if cmd == 'list':
        err, body, _ = s.call(OPENDIR, node, struct.pack('<II', os.O_RDONLY | os.O_DIRECTORY, 0), uid)
        if err: return f'list {path} err {err}'
        dh = struct.unpack('<Q', body[:8])[0]
        names, off = [], 0
        while True:
            e, body, _ = s.call(READDIRPLUS, node, struct.pack('<QQIIQII', dh, off, 16384, 0, 0, 0, 0), uid)
            if e or not body: break
            o = 0
            while o < len(body):   # fuse_direntplus: entry_out 128, then ino off namelen type name (8-aligned)
                off, namelen = struct.unpack('<QI', body[o + 136:o + 148])
                names.append(body[o + 152:o + 152 + namelen].decode()); o += (152 + namelen + 7) & ~7
        s.call(RELEASEDIR, node, struct.pack('<QIIQ', dh, 0, 0, 0), uid)
        return f'list {path} err {e} [' + ' '.join(sorted(n for n in names if n not in ('.', '..'))) + ']'
    if cmd == 'open':
        fl = os.O_RDONLY if a[3] == 'r' else os.O_RDWR
        err, body, fd = s.call(OPEN, node, struct.pack('<II', fl, 0), uid)
        if err: return f'open {path} {a[3]} err {err}'
        fh = struct.unpack('<Q', body[:8])[0]
        r = f'open {path} {a[3]} err 0'
        want = open(a[4], 'rb').read() if len(a) > 4 else b''
        if fd is not None:
            mode = 'ro' if fcntl.fcntl(fd, fcntl.F_GETFL) & os.O_ACCMODE == os.O_RDONLY else 'rw'
            same = len(a) > 4 and os.fstat(fd).st_ino == os.stat(a[4]).st_ino
            r += f' descriptor {mode} lower inode {str(same).lower()} bytes equal {str(os.pread(fd, 1 << 17, 0) == want[:1 << 17]).lower()}'
            os.close(fd)
        else: r += ' no descriptor'
        e, data, _ = s.call(READ, node, struct.pack('<QQIIQII', fh, 0, 1 << 17, 0, 0, 0, 0), uid)
        r += f' read err {e} equal {str(e == 0 and data == want[:1 << 17]).lower()}'
        s.call(RELEASE, node, struct.pack('<QIIQ', fh, fl, 0, 0), uid)
        return r
    return f'{cmd}: unknown'


def serve():
    for n in ('fuse.sock', 'fusectl.sock'):
        try: os.unlink(os.path.join(O, n))
        except FileNotFoundError: pass
    h = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); h.bind(os.path.join(O, 'fuse.sock')); h.listen(1)
    c = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); c.bind(os.path.join(O, 'fusectl.sock')); c.listen(4)
    print('fusec: waiting', flush=True)
    t, _ = h.accept()
    fds = array.array('i')
    msg, anc, _, _ = t.recvmsg(256, socket.CMSG_SPACE(4))
    for lvl, typ, data in anc:
        if typ == socket.SCM_RIGHTS: fds.frombytes(data[:4])
    t.close(); h.close()
    if not fds: print('fusec: no descriptor', flush=True); return 1
    k = socket.socket(fileno=fds[0])
    print(f'fusec: session of {msg.decode().strip()}: {k.type.name}', flush=True)
    s = Session(k)
    # INIT 7.39 as the kernel's: async reads, O_TRUNC with the open, READDIRPLUS, parallel lookups, INIT_EXT; flags2: Android's passthrough
    s.unique = 0
    err, body, _ = s.call(INIT, 0, struct.pack('<IIIII', 7, 39, 0, 1 | 1 << 3 | 1 << 13 | 1 << 18 | 1 << 30, 1 << 31) + bytes(44), 0)
    if err: print(f'fusec: INIT err {err}', flush=True); return 1
    mj, mn, _, fl = struct.unpack('<IIII', body[:16]); mw = struct.unpack('<I', body[20:24])[0]; fl2 = struct.unpack('<I', body[32:36])[0] if len(body) >= 36 else 0
    print(f'fusec: INIT err 0 daemon {mj}.{mn} flags {fl:#x} max_write {mw} passthrough {str(bool(fl2 & 1 << 31)).lower()}', flush=True)
    while True:
        q, _ = c.accept()
        line = q.makefile().readline().strip()
        if line == 'quit': q.close(); break
        try: out = run(s, line)
        except Exception as e: out = f'{line}: client {type(e).__name__}: {e}'
        print('fusec: ' + out, flush=True)
        q.sendall((out + '\n').encode()); q.close()
    k.close()
    return 0


if sys.argv[1] == 'serve': sys.exit(serve())
q = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); q.settimeout(60); q.connect(os.path.join(O, 'fusectl.sock'))
q.sendall((' '.join(sys.argv[3:]) + '\n').encode())
print(q.makefile().read().strip())

#!/usr/bin/env python3
# shmimport.py SOCKET: buffers in shared memory a client hands to a render server (vtest's VCMD_RESOURCE_IMPORT_BLOB, spoken here): only a memfd that keeps its size and can be
# mapped becomes a resource. Each refusal is an answer, after which the server still serves the client. Prints one line per case; exit 1 if one is wrong.
import fcntl, os, socket, struct, sys, tempfile

SEAL, SHRINK, GROW, WRITE = 1, 2, 4, 8
SIZE = 1 << 20
CREATE_RENDERER, BUSY_WAIT, PING, VERSION, CONTEXT_INIT, IMPORT = 8, 7, 10, 11, 17, 39

s = socket.socket(socket.AF_UNIX)
s.settimeout(20)
s.connect(sys.argv[1])

def send(cmd, data=b"", length=None): s.sendall(struct.pack("<II", len(data) // 4 if length is None else length, cmd) + data)
def get(n):
    b = b""
    while len(b) < n:
        r = s.recv(n - len(b))
        if not r: raise EOFError("the server hung up")
        b += r
    return b
def answer(): n, cmd = struct.unpack("<II", get(8)); return cmd, struct.unpack("<%dI" % n, get(4 * n))

def memfd(size, seals):
    fd = os.memfd_create("buffer", os.MFD_ALLOW_SEALING | os.MFD_CLOEXEC)
    os.ftruncate(fd, size)
    if seals: fcntl.fcntl(fd, fcntl.F_ADD_SEALS, seals)
    return fd
def file(d):
    f, name = tempfile.mkstemp(dir=d); os.unlink(name); os.ftruncate(f, SIZE)
    return f
def imported(fd, size):
    send(IMPORT, struct.pack("<II", size & 0xffffffff, size >> 32))
    socket.send_fds(s, [b"\0"], [fd])
    cmd, a = answer()
    return a[0] if cmd == IMPORT and len(a) == 1 else -1

send(CREATE_RENDERER, b"shmimport\0", 10)
send(PING); send(BUSY_WAIT, struct.pack("<II", 0, 0))
answer(); answer()
send(VERSION, struct.pack("<I", 5))
if answer()[1][0] < 5: sys.exit("the server's protocol is older than 5")
send(CONTEXT_INIT, struct.pack("<I", 4))   # Venus

good = memfd(SIZE, SHRINK | GROW | SEAL)
cases = [("sealed", good, SIZE, True), ("a part of it", good, 5000, True),
         ("not sealed", memfd(SIZE, 0), SIZE, False), ("sealed against growing only", memfd(SIZE, GROW), SIZE, False),
         ("sealed against writing", memfd(SIZE, SHRINK | WRITE), SIZE, False), ("smaller than it says", memfd(SIZE - 4096, SHRINK), SIZE, False),
         ("empty", memfd(0, SHRINK), SIZE, False), ("of size 0", good, 0, False), ("of 2^63 bytes", good, 1 << 63, False),
         ("open for reading only", os.open("/proc/self/fd/%d" % good, os.O_RDONLY), SIZE, False),
         ("a file in memory", file("/dev/shm"), SIZE, False), ("a file on the disk", file("/var/tmp"), SIZE, False),
         ("a pipe", os.pipe()[0], SIZE, False), ("sealed, after all that", memfd(SIZE, SHRINK), SIZE, True)]
bad = 0
for name, fd, size, want in cases:
    try: r = imported(fd, size)
    except (EOFError, OSError) as e: print("%s: %s" % (name, e)); sys.exit(1)
    right = (r > 0) == want and r >= 0
    bad += not right
    print("%s: %s%s" % (name, "taken" if r > 0 else "refused", "" if right else " WRONG"))
try: os.ftruncate(good, 0); print("cut while the server has it: CUT WRONG"); bad += 1
except PermissionError: print("cut while the server has it: refused")
sys.exit(1 if bad else 0)

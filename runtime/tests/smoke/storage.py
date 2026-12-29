#!/usr/bin/python3 -I
"""The shared storage's program (storage, storagemount) with a daemon of this test's own at the session's other end, as MediaProvider's (its node numbers
end with it, and an unknown one is noted: MediaProvider aborts on that), in sandboxes as AHL's. usage: storage.py DIR-OF-THE-PROGRAMS OUTDIR"""
import errno, os, resource, shutil, signal, socket, struct, subprocess, sys, threading, time
B, O = sys.argv[1:3]
SOCK = O + "/s"; LOWER = O + "/lower"; OWN = O + "/own"; PKG = "org.example.a"
bad = 0; summary = open(O + "/summary.txt", "w")
def chk(what, ok, more=""):
    global bad
    line = ("ok   " if ok else "FAIL ") + what + ("" if ok and not more else f" ({more})"); print(line, flush=True); summary.write(line + "\n"); summary.flush(); bad |= not ok

class Daemon(threading.Thread):
    """FUSE over the socket for LOWER: names with "hang" are never answered, "slow" after 1.5 s, "secret" is read changed (no descriptor) for uids in self.redact, "film" is read from the file beside it, FILM.out"""
    base = 1 << 40
    def __init__(self):
        super().__init__(daemon=True)
        self.near, self.far = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET)
        Daemon.base += 1 << 32; self.next = Daemon.base; self.path = {1: ""}; self.id = {"": 1}; self.count = {}; self.files = {}
        self.unknown = []; self.seen = []; self.opens = []; self.redact = set(); self.start()
    def attr(self, p):
        s = os.lstat(LOWER + p)
        return struct.pack("<6Q3I7I", s.st_ino, s.st_size, s.st_blocks, int(s.st_atime), int(s.st_mtime), int(s.st_ctime), s.st_atime_ns % 10**9, s.st_mtime_ns % 10**9,
                           s.st_ctime_ns % 10**9, s.st_mode, s.st_nlink, 1023, 1023, 0, 4096, 0)
    def entry(self, p):
        a = self.attr(p)
        if p not in self.id: self.next += 16; self.id[p] = self.next; self.path[self.next] = p
        i = self.id[p]; self.count[i] = self.count.get(i, 0) + 1
        return struct.pack("<4Q2I", i, 0, 2**62, 2**62, 0, 0) + a
    def forget(self, i, n):
        if i not in self.path: self.unknown.append(("forget", i)); return
        self.count[i] = self.count.get(i, 0) - n
        if self.count[i] <= 0:
            if self.count[i] < 0: self.unknown.append(("too many", i))
            p = self.path.pop(i); self.count.pop(i)
            if self.id.get(p) == i: del self.id[p]
    def reply(self, u, err=0, body=b"", fd=None):
        m = struct.pack("<IiQ", 16 + len(body), -err, u) + body
        try: socket.send_fds(self.far, [m], [fd]) if fd is not None else self.far.send(m)
        except OSError: pass
    def notify(self, code, body): self.far.send(struct.pack("<IiQ", 16 + len(body), code, 0) + body)
    def stop(self): self.far.shutdown(socket.SHUT_RDWR); self.join()
    def run(self):
        while True:
            try: m = self.far.recv(1 << 20)
            except OSError: return
            if not m: return
            _, op, u, node, uid, gid, pid, _ = struct.unpack("<IIQQIIII", m[:40]); b = m[40:]
            if op == 26: self.reply(u, 0, struct.pack("<4I2H2I2HIII", 7, 39, 131072, 1 << 30 | 1 | 1 << 13, 0, 0, 131072, 1, 0, 0, 1 << 31, 0, 0) + bytes(16)); continue
            if op == 2: self.forget(node, struct.unpack("<Q", b[:8])[0]); continue
            if node not in self.path: self.unknown.append((op, node)); self.reply(u, errno.ESTALE); continue
            try: self.do(op, u, self.path[node], uid, pid, b)
            except OSError as e: self.reply(u, e.errno)
    def do(self, op, u, p, uid, pid, b):
        text = lambda at: p + "/" + b[at:].split(b"\0")[0].decode()
        if op == 1:
            q = text(0); self.seen.append((uid, pid, q))
            if "hang" in q: return
            if "slow" in q: threading.Timer(1.5, lambda: self.reply(u, errno.ENOENT)).start(); return
            self.reply(u, 0, self.entry(q))
        elif op == 3 and p == "": self.reply(u, errno.ENOENT)   # (as MediaProvider's)
        elif op == 3: self.reply(u, 0, struct.pack("<QII", 2**62, 0, 0) + self.attr(p))
        elif op == 4:
            valid, _, fh, size, _, at, mt, _, atn, mtn, _, mode = struct.unpack("<2I6Q4I", b[:72]); f = LOWER + p
            if valid & 8: os.truncate(f, size)
            if valid & 1: os.chmod(f, mode & 0o7777)
            if valid & 0x30: s = os.stat(f); os.utime(f, ns=(at * 10**9 + atn if valid & 16 and not valid & 128 else s.st_atime_ns, mt * 10**9 + mtn if valid & 32 and not valid & 256 else time.time_ns()))
            self.reply(u, 0, struct.pack("<QII", 2**62, 0, 0) + self.attr(p))
        elif op == 9: q = text(8); os.mkdir(LOWER + q); self.reply(u, 0, self.entry(q))
        elif op in (10, 11): q = text(0); (os.unlink if op == 10 else os.rmdir)(LOWER + q); self.id.pop(q, None); self.reply(u)
        elif op in (12, 45):
            at = 8 if op == 12 else 16; to = struct.unpack("<Q", b[:8])[0]; x, y = b[at:].split(b"\0")[:2]; q, z = p + "/" + x.decode(), self.path[to] + "/" + y.decode()
            os.rename(LOWER + q, LOWER + z); self.id.pop(z, None)
            for i, w in list(self.path.items()):
                if w == q or w.startswith(q + "/"): self.id.pop(w, None); self.path[i] = z + w[len(q):]; self.id[self.path[i]] = i
            self.reply(u)
        elif op in (14, 35):
            if op == 35: fl, mode = struct.unpack("<II", b[:8]); p = text(16); fd = os.open(LOWER + p, os.O_RDWR | os.O_CREAT | fl & os.O_EXCL | fl & os.O_TRUNC, mode & 0o777)
            else: self.opens.append((uid, p)); fl = struct.unpack("<I", b[:4])[0]; fd = os.open(LOWER + p, (os.O_RDWR if fl & 3 else os.O_RDONLY) | fl & os.O_TRUNC) if "film" not in p else os.open(LOWER + p + ".out", 0)
            secret = "secret" in p and uid in self.redact; self.next += 16; fh = self.next; self.files[fh] = (fd, secret)
            self.reply(u, 0, (self.entry(p) if op == 35 else b"") + struct.pack("<QIi", fh, 2 | (0 if secret else 128), 0 if secret else fd), None if secret else fd)
        elif op == 15: fh, off, n = struct.unpack("<QQI", b[:20]); d = os.pread(self.files[fh][0], n, off); self.reply(u, 0, b"x" * len(d) if self.files[fh][1] else d)
        elif op == 17: s = os.statvfs(LOWER); self.reply(u, 0, struct.pack("<5Q3I", s.f_blocks, s.f_bfree, s.f_bavail, s.f_files, s.f_ffree, s.f_bsize, 255, s.f_frsize) + bytes(28))
        elif op in (18, 29): fd = self.files.pop(struct.unpack("<Q", b[:8])[0])[0]; os.close(fd) if fd >= 0 else None; self.reply(u)
        elif op == 25: self.reply(u)
        elif op == 27: self.next += 16; self.files[self.next] = (-1, sorted(os.listdir(LOWER + p))); self.reply(u, 0, struct.pack("<QIi", self.next, 0, 0))
        elif op == 44:
            fh, off, n = struct.unpack("<QQI", b[:20]); names = self.files[fh][1]; r = b""
            while off < len(names):
                x = names[off].encode(); size = (152 + len(x) + 7) & ~7
                if len(r) + size > n: break
                a = self.entry(p + "/" + names[off]); t = struct.unpack("<I", a[100:104])[0] >> 12; off += 1
                r += (a + struct.pack("<QQII", 1, off, len(x), t) + x).ljust(size, b"\0")
            self.reply(u, 0, r)
        elif op == 34: self.reply(u, errno.ENOSYS)
        else: self.unknown.append(("op", op)); self.reply(u, errno.ENOSYS)

def message(what, uid=0, pid=0, names=(), fd=None, conn=None):
    c = conn or socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET)
    if conn is None: c.settimeout(10); c.connect(SOCK)
    m = struct.pack("<IIi", what, uid, pid) + b"".join(x.encode() + b"\0" for x in names)
    socket.send_fds(c, [m], [fd]) if fd is not None else c.send(m)
    r = c.recv(8192); return struct.unpack("<i", r[:4])[0], r[4:].decode(), c
def session():
    d = Daemon(); e, t, c = message(1, names=["0"], fd=d.near.fileno()); d.near.close(); d.conn = c
    if e: raise SystemExit(f"session: {e} {t}")
    return d
def state(): return dict(zip((x := message(4)[1].split())[::2], map(int, x[1::2])))
def program(files=32768):   # (the world's limit, ahl world)
    p = subprocess.Popen([B + "/storage", SOCK], stderr=open(O + "/storage.log", "a"), start_new_session=True, preexec_fn=lambda: resource.setrlimit(resource.RLIMIT_NOFILE, (files, files)))
    until(10, lambda: os.path.exists(SOCK)); time.sleep(0.1); return p
def child(p): return int(open(f"/proc/{p.pid}/task/{p.pid}/children").read().split()[0])
def until(s, f):
    t = time.monotonic() + s
    while time.monotonic() < t:
        if f(): return True
        time.sleep(0.02)
    return False
n = 0
def app(cmd, uid=10101, own=True, wait=True, isolate=True, args=(), fds=(), outside=False):
    """a sandbox with the mount at /s, as an app's; the output with wait, else its Popen"""
    global n; n += 1; d = f"{O}/m{n}"; os.mkdir(d)
    a = [B + "/storagemount", SOCK, str(uid), d, *([PKG] if own else []), "--", "bwrap", "--die-with-parent", "--unshare-user", "--unshare-ipc", "--unshare-net", *(["--unshare-pid", "--proc", "/proc"] if isolate else ["--ro-bind", "/proc", "/proc"]),
         "--cap-drop", "ALL", "--ro-bind", "/usr", "/usr", "--symlink", "usr/lib64", "/lib64", "--symlink", "usr/lib", "/lib", "--symlink", "usr/bin", "/bin", "--dev", "/dev", "--bind", d, "/s"]
    if own: a += ["--bind", OWN, f"/s/0/Android/data/{PKG}", "--bind", OWN, f"/s/0/Android/obb/{PKG}"]
    if outside: a = ["bwrap", "--dev-bind", "/", "/", "--unshare-user", "--unshare-pid", "--proc", "/proc", "--die-with-parent", "--", *a]
    p = subprocess.Popen([*a, "/bin/bash" if isinstance(cmd, str) else "/usr/bin/python3", "-c", cmd if isinstance(cmd, str) else cmd[0], *args], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, stdin=subprocess.PIPE, text=True, pass_fds=fds)
    if not wait: return p
    try: return p.communicate(timeout=60)[0].strip()
    except subprocess.TimeoutExpired: p.kill(); return "TIMEOUT"
def pids(tag): return [int(x) for x in os.listdir("/proc") if x.isdigit() and tag in cmdline(x)]
def cmdline(x):
    try: return open(f"/proc/{x}/cmdline", "rb").read().split(b"\0")[0:3].__str__() if open(f"/proc/{x}/comm").read().strip() in ("stat", "cat") else ""
    except OSError: return ""

for d in ("DCIM", "Download", f"Android/data/{PKG}", "Android/data/org.example.b", "Android/obb/org.example.b", "Android/media/org.example.b", "Android/.uid-10102"): os.makedirs(f"{LOWER}/0/{d}")
os.mkdir(OWN); open(OWN + "/mine", "w").write("mine")
open(LOWER + "/0/Download/a.txt", "w").write("hello"); open(LOWER + "/0/Download/secret.jpg", "w").write("real"); open(LOWER + "/0/Download/secret2.jpg", "w").write("real")
S = program()
try:
    # before MediaProvider: the system starts sandboxes, MediaProvider's own among them
    r = app(f"cat /s/0/Android/data/{PKG}/mine /s/0/Android/obb/{PKG}/mine; umount /s 2>/dev/null && echo UNMOUNTED; ls /dev/fuse 2>/dev/null; ls -l /proc/*/fd 2>/dev/null | grep -c /dev/fuse; grep CapBnd /proc/self/status")
    chk("a sandbox starts before MediaProvider, its own directories mounted within; it cannot unmount, has no /dev/fuse and no capability", r.split() == ["minemine0", "CapBnd:", "0" * 16], r)
    t = time.monotonic(); r = app("cat /s/0/Download/a.txt"); t = time.monotonic() - t
    chk("without a session a call waits 5 s, then ENOTCONN", "not connected" in r and 4 < t < 9, f"{r[-60:]} {t:.1f} s")
    w = app("cat /s/0/Download/a.txt", wait=False); time.sleep(1); D = session()
    chk("a call that came before the session is answered by it", w.communicate(timeout=20)[0] == "hello")
    # identities
    D.seen.clear(); app("stat /s/0/Download/a.txt"); app("stat /s/0/DCIM", uid=10102, own=False)
    chk("each mount's calls have its app's uid, none another", {(x[0], x[2]) for x in D.seen if x[2].count("/") > 1 and "Android" not in x[2]} == {(10101, "/0/Download"), (10101, "/0/Download/a.txt"), (10102, "/0/DCIM")}, str(D.seen))
    r = app("cat /s/0/Download/a.txt; exec 3< /s/0/Download/a.txt; cat /proc/self/fd/3; touch /s/0/Download/a.txt && echo ok", outside=True); chk("a sandbox of another pid namespace than the program's (the shell's, started outside the world) opens files", r == "hellohellook", r)
    # files
    r = app("""set -e; cd /s/0/Download; mkdir d; echo one > d/f; echo two >> d/f; cat d/f; mv d/f d/g; truncate -s 5 d/g; cat d/g; touch -d @1700000000 d/g; stat -c %Y d/g; ls d; ln -s a l 2>/dev/null && echo LINK
        dd if=/dev/urandom of=big bs=1M count=20 status=none; cp big big2; sha256sum < big; sha256sum < big2; rm d/g big big2; rmdir d; ls; df /s > /dev/null; stat -c %U:%a . > /dev/null""").split()
    chk("files by path: made, appended, renamed, cut, dated, listed, copied (20 MB), removed", r[:5] == ["one", "two", "one", "t1700000000", "g"] and r[5] == r[7] and r[9:] == ["a.txt", "secret.jpg", "secret2.jpg"], " ".join(r))
    r = app(["""import os, mmap, ctypes
os.chdir("/s/0/Download"); f = os.open("m", os.O_CREAT | os.O_RDWR); os.write(f, b"0" * 8192); m = mmap.mmap(f, 8192); m[4096] = 65; m.flush(); print(open("m", "rb").read()[4096])
c = ctypes.CDLL(None); i = c.inotify_init(); print(c.inotify_add_watch(i, b".", 0x100) > 0); open("n", "w").close(); print(len(os.read(i, 4096)) > 0)
p = os.fork()
if p == 0: os._exit(0 if os.path.exists("a.txt") else 1)
print(os.waitpid(p, 0)[1]); print(c.syscall(257, -100, b"a.txt", 0) > 0); os.unlink("m"); os.unlink("n"); print(os.readlink("/proc/self/cwd"))"""])
    chk("mapped writing, a watch, a forked child, a direct system call, the path of a descriptor", r.split() == ["65", "True", "True", "0", "True", "/s/0/Download"], r)
    r = app(["""import os
f = [os.open(f"/s/0/Download/o{i}", os.O_CREAT | os.O_RDWR) for i in range(1000)]
[os.write(x, b"%d" % i) for i, x in enumerate(f)]; print(sum(os.pread(x, 9, 0) == b"%d" % i for i, x in enumerate(f))); [os.unlink(f"/s/0/Download/o{i}") for i in range(1000)]"""])
    chk("1000 files open at once", r == "1000", r)
    # names
    r = app(f"""cd /s/0/Android; for x in .uid-10102 .UID-10102 data/org.example.b; do [ -e $x ] && echo SEEN $x; mkdir $x/z 2>/dev/null && echo MADE; done; ls -a | grep uid; cat /s/0/Android/data/{PKG}/mine; echo; [ -e obb/org.example.b ] && echo obb
        for x in "mv /s/0/Android /s/0/M" "mv data x" "mv obb x" "mv media x" "rmdir data" "mv /s/0/DCIM data" "mv /s/0 /s/1" "mv data/{PKG} x" "rmdir obb/{PKG}"; do $x 2>&1 | grep -qE 'busy|not empty|cannot move|Permission' && echo no || echo DONE $x; done""", isolate=True)
    chk("hidden directories and another app's data do not exist; Android and what is in it for the apps is moved and removed by nobody", r.split() == ["mine", "obb"] + ["no"] * 9 and os.path.isdir(LOWER + "/0/Android/data"), r)
    # a program of the desktop writes the file below
    p = app(["""import time, sys
for x in range(2): print(open("/s/0/Download/a.txt").read(), flush=True); sys.stdin.readline()
print(open("/s/0/Download/a.txt").read(), flush=True)"""], wait=False)
    r = [p.stdout.readline().strip()]; open(LOWER + "/0/Download/a.txt", "w").write("other"); time.sleep(1.2); p.stdin.write("\n"); p.stdin.flush(); r.append(p.stdout.readline().strip())
    open(LOWER + "/0/Download/a.txt", "w").write("much longer"); time.sleep(1.2); p.stdin.write("\n"); p.stdin.flush(); r.append(p.stdout.readline().strip()); p.communicate(timeout=20)
    chk("what the desktop writes the app reads 1.2 s later, of the same length too", r == ["hello", "other", "much longer"], str(r))
    p = app(["""import os, time
f = "/s/0/Download/a.txt"; n = os.stat(f).st_size; print("x", flush=True)
for i in range(5):
    while os.stat(f).st_size == n: time.sleep(0.005)
    n = os.stat(f).st_size; print(time.time(), flush=True)"""], wait=False); p.stdout.readline(); r = []
    for i in range(5): time.sleep(0.13 * i); t = time.time(); open(LOWER + "/0/Download/a.txt", "a").write("!"); r.append(float(p.stdout.readline()) - t)
    p.communicate(timeout=20); open(LOWER + "/0/Download/a.txt", "w").write("much longer")
    chk("... an app that looks at it all the while sees the desktop's change within a second", max(r) < 1.05, " ".join(f"{x:.2f}" for x in r)); time.sleep(1.2)
    # two apps have one file open: 200 times one writes and the other, whose page cache has it, reads at once
    open(LOWER + "/0/Download/both", "w").write("0" * 10)
    w = app(["""import os, sys
f = os.open("/s/0/Download/both", os.O_RDWR)
for l in sys.stdin: os.pwrite(f, l.strip().encode(), 0); print("w", flush=True)"""], uid=10102, own=False, wait=False)
    p = app(["""import os, sys
f = os.open("/s/0/Download/both", 0)
for l in sys.stdin: print(os.pread(f, 10, 0).decode(), flush=True)"""], wait=False)
    def ask(q, l): q.stdin.write(l + "\n"); q.stdin.flush(); return q.stdout.readline().strip()
    ask(p, "r"); b = [i for i in range(200) if (ask(w, f"{i:010d}"), ask(p, "r"))[1] != f"{i:010d}"]; w.communicate(timeout=20); p.communicate(timeout=20); os.unlink(LOWER + "/0/Download/both")
    chk("what one app writes another that has the file open reads at once", not b, f"{len(b)} of 200 old")
    # what MediaProvider changes for an app
    D.redact = {10101}; p = app(["""import sys
f = "/s/0/Download/secret.jpg"
for x in range(3): print(open(f).read(), flush=True); sys.stdin.readline()"""], wait=False)
    r = [p.stdout.readline().strip()]; D.redact = set(); p.stdin.write("\n"); p.stdin.flush(); r.append(p.stdout.readline().strip()); D.redact = {10101}; p.stdin.write("\n"); p.stdin.flush(); r.append(p.stdout.readline().strip()); p.communicate("\n", timeout=20); D.redact = set()
    chk("changed content never comes from the page cache, nor the real one after a permission's end", r == ["xxxx", "real", "xxxx"], str(r))
    # what is read is another file (a converted video), longer or shorter than the one the attributes are of
    for x, y in ("film1", 9000), ("film2", 100): open(f"{LOWER}/0/Download/{x}", "wb").write(b"o" * 5000); open(f"{LOWER}/0/Download/{x}.out", "wb").write(b"c" * y)
    r = app(["""for x in "film1", "film2":
    for i in 1, 2: d = open("/s/0/Download/" + x, "rb").read(); print(len(d), len(d.strip(b"c")))"""])
    chk("a file whose content MediaProvider takes from another, of another size: read whole", r.split() == ["9000", "0"] * 2 + ["100", "0"] * 2, r)
    for x in "film1", "film2": os.unlink(f"{LOWER}/0/Download/{x}"); os.unlink(f"{LOWER}/0/Download/{x}.out")
    # MediaProvider tells of a name that is gone; another app removes, moves and writes
    for x in "g1", "g2", "g3", "g4": open(f"{LOWER}/0/Download/{x}", "w").write("first")
    q = app([f"""import os, sys
d = "/s/0/Download/"; own = "/s/0/Android/data/{PKG}/mine"; step = lambda *x: (print(*x, flush=True), sys.stdin.readline())
step(*[os.path.exists(d + x) for x in ("g1", "g2", "g3", "g4")], open(own).read()); step(os.path.exists(d + "g1"), open(own).read())
open(d + "g1", "w").write("again"); step(open(d + "g1").read()); step(os.path.exists(d + "g2"), os.path.exists(d + "g3"), os.path.exists(d + "g3b"), open(d + "g4").read(), open(own).read())
f = open(d + "g4"); step(); step(os.fstat(f.fileno()).st_size, f.read())"""], wait=False)
    def go():
        try: q.stdin.write("\n"); q.stdin.flush(); return q.stdout.readline().strip()
        except OSError: return "it has ended"
    r = [q.stdout.readline().strip()]; os.unlink(LOWER + "/0/Download/g1"); D.notify(3, struct.pack("<QII", D.id.get("/0/Download", 1), 2, 0) + b"g1\0"); time.sleep(0.1); r += [go(), go()]
    app("cd /s/0/Download; rm g2; mv g3 g3b; echo -n rather longer > g4", uid=10102, own=False); r.append(go()); go(); os.unlink(LOWER + "/0/Download/g4"); D.notify(3, struct.pack("<QII", D.id.get("/0/Download", 1), 2, 0) + b"g4\0"); time.sleep(0.1); r.append(go()); go(); q.wait(20)
    chk("a name MediaProvider tells is gone is so at once, may be made anew, and the own directories stay mounted", r[:3] == ["True True True True mine", "False mine", "again"], str(r))
    chk("... what another app removes, moves and writes shows at once", r[3:4] == ["False False True rather longer mine"], str(r))
    chk("... a file that is gone but open is read on", r[4:] == ["13 rather longer"], str(r))
    for x in "g1", "g3b": os.unlink(f"{LOWER}/0/Download/{x}")
    # nobody waits for ever
    p = app("stat /s/0/Download/hang1", wait=False); until(5, lambda: pids("hang1")); time.sleep(0.5); q = pids("hang1"); os.kill(q[-1], signal.SIGKILL); t = time.monotonic(); ok = until(5, lambda: not os.path.exists(f"/proc/{q[-1]}")); t = time.monotonic() - t
    chk("a killed process whose call MediaProvider never answers ends at once", ok and t < 1, f"{t:.2f} s"); p.kill(); p.wait()
    r = app(["""import os, signal, threading, time
signal.signal(signal.SIGUSR1, lambda *a: None); threading.Timer(0.4, lambda: os.kill(os.getpid(), signal.SIGUSR1)).start(); t = time.time()
try: os.stat("/s/0/Download/slow1")
except OSError as e: print(e.errno, time.time() - t > 1.2)"""])
    chk("a signal that does not kill does not fail a call", r == f"{errno.ENOENT} True", r)
    t = time.monotonic(); r = app("stat /s/0/Download/hang2"); t = time.monotonic() - t
    chk("a call MediaProvider never answers fails after 30 s", "Input/output error" in r and 28 < t < 34, f"{r[-50:]} {t:.0f} s")
    chk("... and what is called beside it is answered", app("cat /s/0/Download/a.txt") == "much longer")
    # the sandboxes' end
    p = app(["""import os, sys
f = [open("/s/0/Download/a.txt") for x in range(50)]; os.listdir("/s/0/DCIM"); d = os.open("/s/0/DCIM", 0); print("x", flush=True); sys.stdin.readline()"""], wait=False); p.stdout.readline(); a = state(); p.kill(); p.wait()
    ok = until(5, lambda: state()["mounts"] == 0); time.sleep(0.3); b = state()
    chk("a sandbox killed with open files: its mount, files and numbers are given back, MediaProvider's too", ok and a["files"] == 51 and b["files"] == b["nodes"] == 0 and not D.files and sum(D.count.values()) == 4, f"{a} {b} {len(D.files)} {D.count} {D.path}")
    # MediaProvider ends and starts anew
    p = app([f"""import os, sys
os.chdir("/s/0/Download"); f = open("a.txt", "r+"); g = open("secret2.jpg"); print(f.read(), flush=True); sys.stdin.readline()
f.seek(0); print(f.read(), os.fstat(f.fileno()).st_size, flush=True); f.seek(0); f.write("after"); f.flush(); print(open("/s/0/Download/a.txt").read(), open("/s/0/Android/data/{PKG}/mine").read(), flush=True); f.close(); print(sorted(os.listdir("/s/0/Download")))
print(len(os.listdir("/s/0/Android")))"""], wait=False)
    r = [p.stdout.readline().strip()]; u = list(D.unknown); D.stop(); chk("the broker learns of the session's end", D.conn.recv(10) == b""); time.sleep(0.2); D = session()
    p.stdin.write("\n"); p.stdin.flush(); r += p.communicate(timeout=20)[0].split("\n")
    chk("MediaProvider starts anew: an open file is read and written on, paths work again, the own directory is still mounted", r[:3] == ["much longer", "much longer 11", "afterlonger mine"] and "a.txt" in r[3], str(r))
    chk("... and no number of the old one reaches the new, nor an unknown one at any time", not D.unknown and not u, f"{u} {D.unknown}")
    # the system's packages: one mount, each process its uid
    tool = """import os, sys
print(os.getpid(), flush=True); sys.stdin.readline()
try: print(os.stat(sys.argv[1]).st_size >= 0, flush=True)
except OSError as e: print(e.errno, flush=True)
sys.stdin.readline()"""
    D.seen.clear(); p = app(["import os, sys\nfor f in 'one', 'two', 'three':\n    if os.fork() == 0: sys.argv[1] = '/s/0/Download/' + f; exec(" + repr("""import os, sys, time
print(os.getpid(), flush=True); time.sleep(2)
try: os.stat(sys.argv[1]); print(0)
except OSError as e: print(f"{f}={e.errno}", flush=True)
time.sleep(1); os._exit(0)""") + ")\nfor x in range(3): os.wait()"], uid="processes", own=False, wait=False, isolate=False, args=("x",))
    q = [int(p.stdout.readline()) for x in range(3)]; e = [message(3, uid=1000 + i, pid=x)[0] for i, x in enumerate(q[:2])]; r = p.communicate(timeout=20)[0].split(); s = {(x[0], x[2]) for x in D.seen}
    chk("the system's packages: a process known has its own uid, one unknown gets EACCES and nothing is asked for it", e == [0, 0] and sorted(x.split("=")[1] for x in r) == ["13", "2", "2"] and {x[0] for x in s} == {1000, 1001} and len(s) >= 2, f"{q} {e} {r} {s}")
    # a file it opened handed to a process that is not known, as to an app: read and looked at, nothing else
    handed = ["""import os, sys, socket, time
a, b = socket.socketpair(); k = os.fork()
if k == 0:
    f = socket.recv_fds(b, 1, 1)[1][0]
    def e(c):
        try: c(); return 0
        except OSError as x: return x.errno
    print(os.fstat(f).st_size > 0, len(os.read(f, 99)) > 0, e(lambda: os.fchmod(f, 0o600)), e(lambda: os.utime(f)), e(lambda: os.open(f"/proc/self/fd/{f}", os.O_RDWR)), e(lambda: os.open(f"/proc/self/fd/{f}", 0)), e(lambda: os.listdir("/s/0/Download")), flush=True); os._exit(0)
print(os.getpid(), k, flush=True); sys.stdin.readline(); socket.send_fds(a, [b"x"], [os.open("/s/0/Download/a.txt", 0)]); os.wait()"""]
    for who, want in ("unknown", "True True 13 13 13 13 13"), ("a receiver", "True True 13 13 0 0 13"):
        D.seen.clear(); D.opens.clear(); p = app(handed, uid="processes", own=False, wait=False, isolate=False); x, y = map(int, p.stdout.readline().split()); message(3, uid=1000, pid=x)
        if who != "unknown": message(5, uid=10105, pid=y)
        r = p.communicate("\n", timeout=20)[0].strip()
        chk(f"... a file handed to a process that is {who}: read and fstat, no chmod, times or listing; opened again if MediaProvider lets its own uid", r == want and (who == "unknown" or [x[0] for x in D.opens][-2:] == [10105, 10105]), f"{r} {D.opens}")
    # one app hands another a file it opened at its own mount: the other's calls have the other's right, never the first one's
    give = """import os, socket, sys
s = socket.socket(fileno=int(sys.argv[1])); f = [os.open("/s/0/Download/" + x, 0) for x in ("a.txt", "secret.jpg")]; os.close(os.open(f"/proc/self/fd/{f[0]}", os.O_RDWR)); os.utime(f[0]); print("own", flush=True)
if os.fork() == 0: os.close(os.open(f"/proc/self/fd/{f[0]}", os.O_RDWR)); print("child", flush=True); os._exit(0)
os.wait(); socket.send_fds(s, [b"x"], f); sys.stdin.readline()"""
    take = """import fcntl, os, socket, struct, sys
print(os.getpid(), flush=True); sys.stdin.readline(); f, g = socket.recv_fds(socket.socket(fileno=int(sys.argv[1])), 1, 2)[1]
def e(c):
    try: c(); return 0
    except OSError as x: return x.errno
print(len(os.read(f, 99)) > 0, os.read(g, 9).decode(), os.fstat(f).st_size > 0, e(lambda: os.fchmod(f, 0o600)), e(lambda: os.utime(f)), e(lambda: os.truncate(f"/proc/self/fd/{f}", 0)), e(lambda: os.open(f"/proc/self/fd/{f}", os.O_RDWR)), e(lambda: os.open(f"/proc/self/fd/{f}", 0)), flush=True)
print(*[str(struct.unpack("QQ", fcntl.ioctl(x, 0x801041f5, bytes(16)))).replace(" ", "") for x in (f, g)], flush=True)"""
    x = os.stat(LOWER + "/0/Download/a.txt"); x = f"({x.st_dev},{x.st_ino}) (0,0)"
    for who, want in ("unknown", "True xxxx True 13 13 13 13 13"), ("known", "True xxxx True 13 13 13 0 0"):
        a, b = socket.socketpair(); D.redact = {10101}; D.opens.clear(); p = app([give], wait=False, args=(str(a.fileno()),), fds=(a.fileno(),)); q = app([take], uid=10105, own=False, wait=False, isolate=False, args=(str(b.fileno()),), fds=(b.fileno(),))
        y = int(q.stdout.readline()); own = [p.stdout.readline().strip(), p.stdout.readline().strip()]
        if who == "known": message(5, uid=10105, pid=y)
        k = len(D.opens); r = q.communicate("\n", timeout=20)[0].strip().split("\n"); p.communicate("\n", timeout=20); D.redact = set()
        chk(f"a file one app hands another, the other {who}: read as the first reads it; no chmod, times or cut, opened again only as MediaProvider lets the other", own == ["own", "child"] and r[0] == want and {u for u, _ in D.opens[k:]} == ({10105} if who == "known" else set()), f"{own} {r} {D.opens}")
        chk("... the lower file it is, none for changed content", r[1:] == [x], f"{r} {x}")
    x = message(3, uid=1000, pid=os.getpid(), names=["7"])[0]; chk("a process whose number in its own namespace is another is refused", x == errno.ESRCH, str(x))
    p = app(["""import os, sys
print(os.getpid(), flush=True); sys.stdin.readline()
try: print(os.listdir("/s/0/Download"))
except OSError as e: print(e.errno)"""], wait=False, isolate=False); x = int(p.stdout.readline()); message(5, uid=99001, pid=x); r = p.communicate("\n", timeout=20)[0].strip()
    chk("an isolated process at its app's mount: EACCES", r == "13", r)
    gone = subprocess.Popen(["true"]); gone.wait(); x = message(3, uid=1000, pid=gone.pid)[0]; time.sleep(1.5)
    chk("a process that has ended is no longer known, its number means nobody", x == errno.ESRCH and state()["processes"] == 0, f"{x} {state()}")
    chk("nonsense is refused", message(9)[0] == errno.EINVAL and message(2)[0] == errno.EINVAL)
    # many at once
    c = [app("""cd /s/0/DCIM; m=$0; mkdir $m; for i in $(seq 40); do head -c 100000 /dev/urandom > $m/$i; done; for k in 1 2 3; do find /s/0 -type f 2>/dev/null | xargs cat 2>/dev/null | wc -c > /dev/null; for i in $(seq 40); do cp $m/$i $m/c; cmp $m/$i $m/c || echo DIFF; mv $m/c $m/d; done; done; rm -r $m; echo done""", uid=10200 + i, wait=False, own=False, args=(f"m{i}",)) for i in range(8)]
    r = [x.communicate(timeout=100)[0].strip() for x in c]; chk("eight apps at once write, list, copy, compare and remove", r == ["done"] * 8, str(r)[:300])
    chk("... and every number was known", not D.unknown, str(D.unknown[:5]))
    # the machine's sleep: the apps stop until the broker's connection ends
    load = ["""import os, signal, sys, threading, time
print("x", flush=True); f = open(f"/s/0/DCIM/n{sys.argv[1]}", "w"); n = 0
def calls():
    while True: os.stat("/s/0/Download/a.txt"); os.close(os.open("/s/0/Download/a.txt", 0))
for i in range(4): threading.Thread(target=calls, daemon=True).start()
while True:
    if os.fork() == 0: os.stat("/s/0/Download/a.txt"); os._exit(0)
    os.wait(); n += 1; f.seek(0); f.write(str(n)); f.flush()"""]
    def below(p):   # the processes of a sandbox but its outer bwrap
        r = [p.pid]
        for x in r:
            try: r += map(int, open(f"/proc/{x}/task/{x}/children").read().split())
            except OSError: pass
        return r[1:]
    def states(ps):   # of every thread
        r = set()
        for x in ps:
            try: r |= {open(f"/proc/{x}/task/{t}/stat").read().rsplit(")", 1)[1].split()[0] for t in os.listdir(f"/proc/{x}/task")}
            except OSError: pass
        return r
    count = lambda: [open(f"{LOWER}/0/DCIM/n{i}").read() for i in range(4)]
    def go_on():
        a = count(); return until(5, lambda: all(x != y for x, y in zip(a, count())))
    def hold(): t = time.monotonic(); e, text, c = message(6); return e, text, c, time.monotonic() - t
    p = [app(load, uid=10200 + i, own=False, wait=False, args=(str(i),)) for i in range(4)]; [x.stdout.readline() for x in p]
    z = app("echo x; read; sleep 99 & echo $!; wait", uid=10300, own=False, wait=False); z.stdout.readline(); z.stdin.write("\n"); z.stdin.flush(); z.stdout.readline(); time.sleep(0.5); zs = below(z)[-1]; os.kill(zs, signal.SIGSTOP)
    y = app("exec sleep 99", uid="processes", own=False, wait=False, isolate=False); time.sleep(0.5)
    r = []
    for i in range(5):
        e, text, c, t = hold(); a = count(); q = [x for k in p for x in below(k)]; time.sleep(0.5); r.append((e, t < 1.5, len(q) >= 8, states(q) - {"Z"}, a == count(), state()["calls"])); c.close(); r[-1] += (go_on(),)
    chk("four apps call without end and fork: 5 times of 5 every thread of theirs is stopped, no call is left, and they go on after", all(x == (0, True, True, {"T"}, True, 0, True) for x in r), f"{text}; {r}")
    e, text, c, t = hold(); n1 = app(load, uid=10204, own=False, wait=False, args=("4",)); ok = until(3, lambda: states(below(n1)) - {"Z"} == {"T"})
    chk("... a sandbox made meanwhile stops too; the system's packages, and the bwraps the broker started, run on", ok and "T" not in states([y.pid, *below(y), *(x.pid for x in p)]), f"{states(below(n1))}")
    e2 = message(6)[0]; c.close(); chk("... one hold at a time; what was stopped before stays so", e2 == errno.EALREADY and go_on() and states([zs]) == {"T"}, str(e2)); n1.kill(); n1.wait()
    b = subprocess.Popen([sys.executable, "-I", "-c", "import socket, struct, sys\nc = socket.socket(socket.AF_UNIX, socket.SOCK_SEQPACKET); c.connect(sys.argv[1]); c.send(struct.pack('<IIi', 6, 0, 0)); c.recv(99); print('x', flush=True); c.recv(99)", SOCK], stdout=subprocess.PIPE); b.stdout.readline()
    a = count(); time.sleep(0.5); ok = a == count(); b.kill(); b.wait(); chk("... the broker is killed meanwhile: they go on", ok and go_on())
    e, text, c, t = hold(); t = time.monotonic(); a = count(); ok = until(15, lambda: a != count()); t = time.monotonic() - t; chk("... the broker says nothing any more: they go on after 9 s", e == 0 and ok and 7 < t < 10, f"{t:.1f} s"); c.close()
    h = app("stat /s/0/Download/hang6; echo end", uid=10301, own=False, wait=False); until(5, lambda: pids("hang6")); time.sleep(0.3); e, text, c, t = hold(); c.close()
    chk("... a call MediaProvider does not answer: said after 2 s, before logind's 5 s", e == errno.EBUSY and 1.8 < t < 2.6 and go_on(), f"{e} {text} {t:.1f} s")
    for x in [*p, z, y, h]: x.kill(); x.wait()
    until(5, lambda: state()["mounts"] == 0); [os.unlink(f"{LOWER}/0/DCIM/{x}") for x in os.listdir(LOWER + "/0/DCIM") if x[0] == "n"]
    # this program ends
    p = app("exec 3< /s/0/Download/a.txt; stat /s/0/Download/hang3; stat /s/0/Download/a.txt; echo end", wait=False); until(5, lambda: pids("hang3")); time.sleep(0.3); t = time.monotonic(); os.kill(child(S), signal.SIGKILL); r = p.communicate(timeout=20)[0]; t = time.monotonic() - t
    chk("the program is killed: calls that wait and new ones fail at once", "end" in r and t < 2 and S.wait(5) == 1, f"{t:.2f} s {r}")
    S = program(); D = session(); p = app("stat /s/0/Download/hang4; stat /s/0/Download/a.txt; echo end", wait=False); until(5, lambda: pids("hang4")); time.sleep(0.3); q = pids("hang4")[-1]
    t = time.monotonic(); os.kill(child(S), signal.SIGSTOP); os.kill(q, signal.SIGKILL); ok = until(20, lambda: not os.path.exists(f"/proc/{q}")); t = time.monotonic() - t; r = p.communicate(timeout=20)[0]
    chk("the program is stopped: nobody waits longer than 10 s, a killed process ends", ok and t < 10 and "end" in r and S.wait(5) == 1, f"{t:.1f} s")
    S = program(); D = session(); os.killpg(S.pid, signal.SIGSTOP); time.sleep(1); r = app("cat /s/0/Download/a.txt"); os.killpg(S.pid, signal.SIGCONT)
    chk("its starter's group is stopped (a terminal's job): it serves on", r.startswith("afterlonger") and S.poll() is None, r)
    k = child(S); p = app("stat /s/0/Download/hang5; echo end", wait=False); until(5, lambda: pids("hang5")); os.kill(S.pid, signal.SIGKILL); r = p.communicate(timeout=20)[0]
    chk("its watcher is killed: it ends too, no call waits", "end" in r and until(5, lambda: not os.path.exists(f"/proc/{k}")))
    # one app takes what it can get: the others go on
    S = program(400); D = session(); [open(f"{LOWER}/0/DCIM/f{i}", "w").close() for i in range(300)]
    p = app(["""import os, sys, threading
n = 0; f = []
try:
    while n < 300: f.append(os.open(f"/s/0/DCIM/f{n}", 0)); n += 1
except OSError as e: print(n, e.errno, flush=True)
sys.stdin.readline(); [os.close(x) for x in f[:9]]; print(sum(os.open(f"/s/0/DCIM/f{i}", 0) > 0 for i in range(9)), flush=True); sys.stdin.readline()"""], wait=False)
    r = p.stdout.readline().split(); q = app("exec 3< /s/0/DCIM/f1 4< /s/0/DCIM/f2; cat /s/0/Download/a.txt; ls /s/0/DCIM | wc -l", uid=10102, own=False)
    p.stdin.write("\n"); p.stdin.flush(); x = p.stdout.readline().strip()
    chk("one app opens files without end: EMFILE at half of what there is, another opens and lists on; what is closed may be opened again", len(r) == 2 and 100 <= int(r[0]) <= 160 and r[1] == str(errno.EMFILE) and q.endswith("300") and "after" in q and x == "9", f"{r} {q} {x}"); p.communicate("\n", timeout=20)
    until(5, lambda: (x := state())["mounts"] == x["calls"] == 0); x = state(); chk("... all is given back", x["files"] == x["calls"] == 0, str(x))
    p = app(["""import os, threading, time
def calls(n):
    while True:
        try: os.stat(f"/s/0/Download/none{n}"); os.close(os.open("/s/0/Download/a.txt", 0))
        except OSError: pass
def hang(n):
    try: os.stat(f"/s/0/Download/hang{n}")
    except OSError: pass
threading.stack_size(65536)
for i in range(500): threading.Thread(target=hang, args=(i,), daemon=True).start()
for i in range(3):
    if os.fork() == 0: [threading.Thread(target=calls, args=(i,), daemon=True).start() for i in range(16)]; time.sleep(99)
print("x", flush=True); time.sleep(99)"""], wait=False); p.stdout.readline(); time.sleep(1)
    r = app(["""import os, time
t = []
for i in range(300): a = time.monotonic(); os.close(os.open("/s/0/Download/a.txt", 0)); t.append((time.monotonic() - a) * 1000)
print(f"{max(t):.1f} {sorted(t)[150]:.2f}")"""], uid=10102, own=False); p.kill(); p.wait()
    chk("one app calls without end from 48 threads and has 500 calls without an answer: another's opens take less than 150 ms each (longest, median ms)", len(r.split()) == 2 and float(r.split()[0]) < 150, r)
    until(5, lambda: state()["mounts"] == 0); x = state(); chk("... all is given back", x["files"] == 0 and x["mounts"] == 0, str(x)); os.killpg(S.pid, signal.SIGKILL)
    [os.unlink(f"{LOWER}/0/DCIM/f{i}") for i in range(300)]
    # descriptors that lie unread in sockets, whoever's: more than the limit of open files, and the kernel lets no more be sent
    S = program(); D = session(); a, b = socket.socketpair(socket.AF_UNIX, socket.SOCK_SEQPACKET); [socket.send_fds(a, [b"x"], [0] * 30) for i in range(3)]
    def limited(soft, hard):
        global n; n += 1; d = f"{O}/m{n}"; os.mkdir(d)
        return subprocess.Popen([B + "/storagemount", SOCK, "10101", d, "--", "bash", "-c", f"ulimit -Sn; cat {d}/0/Download/a.txt"], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, preexec_fn=lambda: resource.setrlimit(resource.RLIMIT_NOFILE, (soft, hard)))
    r = limited(40, 4096).communicate(timeout=20)[0].split(); chk("90 descriptors lie unread in a socket, a soft limit of 40: mounted all the same, the command has the limit it was given", r[:1] == ["40"] and "after" in r[-1], str(r))
    t = time.monotonic(); p = limited(40, 40); time.sleep(1.5); w = p.poll(); [socket.recv_fds(b, 9, 30) and None for i in range(2)]; r = p.communicate(timeout=20)[0].split(); chk("... a hard limit of 40: it waits until they are read", w is None and r[:1] == ["40"] and "after" in r[-1], str(r))
    [socket.send_fds(a, [b"x"], [0] * 30) for i in range(2)]; t = time.monotonic(); p = limited(40, 40); r = p.communicate(timeout=20)[0]; t = time.monotonic() - t; chk("... they stay: after 10 s it says why", p.returncode == 1 and "too many descriptors" in r and 9 < t < 12, f"{r} {t:.0f} s")
    a.close(); b.close(); until(5, lambda: state()["mounts"] == 0); os.killpg(S.pid, signal.SIGKILL)
    # no FUSE here
    os.mkdir(O + "/x"); r = subprocess.run(["bwrap", "--ro-bind", "/", "/", "--dev", "/dev", "--proc", "/proc", "--bind", O, O, "python3", "-c", "import socket,subprocess,sys,threading; l=socket.socket(1,5); l.bind(sys.argv[1]); l.listen(); print(subprocess.run(sys.argv[2:],capture_output=True,text=True))",
        O + "/l", B + "/storagemount", O + "/l", "1", O + "/x", "--", "true"], capture_output=True, text=True).stdout
    chk("a system without /dev/fuse: exit 71 and its name", "returncode=71" in r and "/dev/fuse" in r, r)
finally:
    S.kill()
    left = until(5, lambda: O not in open("/proc/mounts").read()); chk("no mount is left", left)
    if not bad: shutil.rmtree(LOWER)
sys.exit(bad)

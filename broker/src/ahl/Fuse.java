package ahl;

import android.os.ParcelFileDescriptor;
import android.os.SystemClock;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructCmsghdr;
import android.system.StructMsghdr;
import java.io.FileDescriptor;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.Iterator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.atomic.AtomicLong;

/** FUSE in the kernel's role on an emulated volume's session (AHL 8.3 §15): the caller's uid and pid in each request, the daemon decides. */
final class Fuse {
    static final int LOOKUP = 1, GETATTR = 3, SETATTR = 4, MKDIR = 9, UNLINK = 10, RMDIR = 11, RENAME = 12, OPEN = 14,
            READ = 15, STATFS = 17, RELEASE = 18, INIT = 26, OPENDIR = 27, RELEASEDIR = 29, ACCESS = 34, CREATE = 35,
            BATCH_FORGET = 42, READDIRPLUS = 44, RENAME2 = 45;
    private static final int NOTIFY_INVAL_INODE = 2, NOTIFY_INVAL_ENTRY = 3, NOTIFY_DELETE = 6;
    static final int FATTR_MODE = 1, FATTR_SIZE = 1 << 3, FATTR_ATIME = 1 << 4, FATTR_MTIME = 1 << 5, FATTR_ATIME_NOW = 1 << 7, FATTR_MTIME_NOW = 1 << 8;
    /** a READ reply must fit the socket's send buffer (R77 P1: 212992 bytes) */
    static final int MAX_READ = 128 << 10;
    private static final int DIR_CHUNK = 32 << 10;
    private static final long CALL_MS = 30_000, INIT_MS = 5_000;
    /** what the kernel's INIT 7.39 asks: async reads, O_TRUNC with the open, READDIRPLUS, parallel lookups, flags2; in it Android's passthrough */
    private static final int INIT_FLAGS = 1 | 1 << 3 | 1 << 13 | 1 << 18 | 1 << 30, INIT_FLAGS2 = 1 << 31;
    private static final int MAX_NODES = 8192;
    /** above this a copy is a file the reader opens, not memory (as the copies of RpcLoader's fdFilter) */
    static final long COPY_IN_MEMORY = 64 << 20;
    private static final int MSG_NOSIGNAL = 0x4000, MSG_TRUNC = 0x20, MSG_CMSG_CLOEXEC = 0x40000000;
    private static final int F_ADD_SEALS = 1033, SEALS = 1 | 2 | 4 | 8, MFD_ALLOW_SEALING = 2;

    /** the sessions of the emulated volumes: user -> its volume's */
    private static final Map<Integer, Fuse> SESSIONS = new ConcurrentHashMap<>();
    static Fuse of(int user) { return SESSIONS.get(user); }

    /** an errno for the caller */
    static final class Errno extends Exception {
        final int errno;
        Errno(int errno) { super(OsConstants.errnoName(errno)); this.errno = errno; }
    }

    /** who asks, as the kernel puts it in the request's header */
    static final class Caller {
        final int uid, pid;
        Caller(int uid, int pid) { this.uid = uid; this.pid = pid; }
    }

    private static final class Call {
        final int op;
        boolean done, late;
        int err;
        ByteBuffer body;
        ParcelFileDescriptor fd;
        Call(int op) { this.op = op; }
    }

    private static final class Inode {
        final long id;
        long nlookup;
        int pins, dentries;
        /** opened for writing with passthrough: written where this client does not see it, its attributes asked each time */
        boolean written;
        Stat attr;
        long attrUntil;
        final Map<String, Dentry> children = new HashMap<>();
        Inode(long id) { this.id = id; }
    }

    private static final class Dentry {
        final Inode parent;
        final String name;
        final Inode inode;
        long until;
        Dentry(Inode parent, String name, Inode inode) { this.parent = parent; this.name = name; this.inode = inode; }
    }

    /** attributes of fuse_attr */
    static final class Stat {
        long ino, size, blocks, atime, mtime, ctime;
        int atimeNsec, mtimeNsec, ctimeNsec, mode, nlink, uid, gid, rdev, blksize;
        boolean isDir() { return (mode & OsConstants.S_IFMT) == OsConstants.S_IFDIR; }
    }

    /** a directory's entry: name, d_type, attributes */
    static final class Entry {
        final String name;
        final int type;
        final Stat stat;
        Entry(String name, int type, Stat stat) { this.name = name; this.type = type; this.stat = stat; }
    }

    final String volume;
    final int user;
    private final FileDescriptor k;
    private final Object out = new Object();
    private final AtomicLong uniques = new AtomicLong();
    private final Map<Long, Call> calls = new ConcurrentHashMap<>();
    private final Call init = new Call(INIT);
    private volatile boolean dead;
    /** the daemon agreed: an open's reply carries the lower file's descriptor */
    private volatile boolean passthrough;
    private volatile boolean initialized;
    private final Inode root = new Inode(1);
    private final Map<Long, Inode> inodes = new HashMap<>();   // the cache (with this)
    private final LinkedHashMap<Dentry, Boolean> lru = new LinkedHashMap<>(64, 0.75f, true);

    /** the session on k (the kernel's end), its INIT sent; awaitInit for the daemon's answer */
    Fuse(String volume, int user, FileDescriptor k) throws ErrnoException, java.net.SocketException {
        this.volume = volume; this.user = user; this.k = k;
        inodes.put(1L, root);
        Thread t = new Thread(this::receive, "fuse " + volume);
        t.setDaemon(true);
        t.start();
        long u = uniques.incrementAndGet();
        calls.put(u, init);
        send(header(INIT, u, 0, new Caller(0, 0), 64).putInt(7).putInt(39).putInt(0).putInt(INIT_FLAGS).putInt(INIT_FLAGS2).put(new byte[44]));
        SESSIONS.put(user, this);   // mounted: a request waits for INIT's answer, as in the kernel (MediaProvider's own lstat at its start)
    }

    /** INIT's answer (within INIT_MS); every request waits for it */
    private ByteBuffer ready() throws Errno {
        ByteBuffer b;
        try { b = await(init, INIT_MS); } catch (Errno e) { throw new Errno(OsConstants.ENOTCONN); }
        synchronized (init) {
            if (b.limit() < 24 || b.getInt(0) != 7) throw new Errno(OsConstants.EPROTO);
            if (!initialized) { passthrough = (b.getInt(12) & 1 << 30) != 0 && b.limit() >= 36 && (b.getInt(32) & INIT_FLAGS2) != 0; initialized = true; }
        }
        return b;
    }

    /** the daemon's answer to INIT, for the log */
    String awaitInit() throws java.io.IOException {
        ByteBuffer b;
        try { b = ready(); } catch (Errno e) { throw new java.io.IOException("INIT: " + e.getMessage()); }
        return "MediaProvider's daemon " + b.getInt(0) + "." + b.getInt(4) + ", flags 0x" + Integer.toHexString(b.getInt(12)) + ", max_write " + b.getInt(20)
                + ", passthrough " + passthrough;
    }

    /** the session ends (unmount, reset): every call waiting fails with ENOTCONN, as after the kernel's abort */
    void close() {
        SESSIONS.remove(user, this);
        end();
        try { Os.shutdown(k, OsConstants.SHUT_RDWR); } catch (ErrnoException e) { }
        try { Os.close(k); } catch (ErrnoException e) { }
    }

    private void end() {
        dead = true;
        for (Call c : calls.values()) finish(c, -OsConstants.ENOTCONN, null, null);
        calls.clear();
        synchronized (this) { inodes.clear(); lru.clear(); root.children.clear(); }
    }

    // --- the wire

    private ByteBuffer header(int op, long unique, long node, Caller c, int body) {
        return ByteBuffer.allocate(40 + body).order(ByteOrder.LITTLE_ENDIAN).putInt(40 + body).putInt(op).putLong(unique)
                .putLong(node).putInt(c.uid).putInt(c.uid).putInt(c.pid).putInt(0);
    }

    private void send(ByteBuffer m) throws ErrnoException, java.net.SocketException {
        m.flip();
        synchronized (out) { Os.sendmsg(k, new StructMsghdr(null, new ByteBuffer[] {m}, null, 0), MSG_NOSIGNAL); }
    }

    /** one request, its reply's body (little endian); a reply's descriptor in fd[0] if fd is given, else closed */
    private ByteBuffer call(int op, long node, Caller c, byte[] body, ParcelFileDescriptor[] fd) throws Errno {
        if (!initialized) ready();
        if (dead) throw new Errno(OsConstants.ENOTCONN);
        long u = uniques.incrementAndGet();
        Call call = new Call(op);
        calls.put(u, call);
        try {
            send(header(op, u, node, c, body.length).put(body));
        } catch (ErrnoException | java.net.SocketException e) {
            calls.remove(u);
            throw new Errno(OsConstants.ENOTCONN);
        }
        ByteBuffer b;
        try { b = await(call, CALL_MS); } catch (Errno e) { closeQuietly(call.fd); throw e; }
        if (fd != null) fd[0] = call.fd;
        else closeQuietly(call.fd);
        return b;
    }

    private ByteBuffer await(Call call, long ms) throws Errno {
        synchronized (call) {
            long until = SystemClock.elapsedRealtime() + ms;
            while (!call.done) {
                long left = until - SystemClock.elapsedRealtime();
                if (left <= 0) {
                    call.late = true;   // its reply, if it comes, is undone (receive)
                    D.warn("fuse " + volume + ": no answer to request " + call.op + " within " + ms + " ms");
                    throw new Errno(OsConstants.EIO);
                }
                try { call.wait(left); } catch (InterruptedException e) { Thread.currentThread().interrupt(); throw new Errno(OsConstants.EINTR); }
            }
        }
        if (call.err != 0) throw new Errno(-call.err);
        return call.body;
    }

    private static void finish(Call c, int err, ByteBuffer body, ParcelFileDescriptor fd) {
        synchronized (c) {
            if (c.done) { closeQuietly(fd); return; }
            c.done = true; c.err = err; c.body = body; c.fd = fd;
            c.notifyAll();
        }
    }

    /** the daemon's replies and notifications, until its end of the socket closes */
    private void receive() {
        ByteBuffer b = ByteBuffer.allocateDirect(MAX_READ + 4096);   // direct: libcore copies a heap buffer's whole array
        try {
            while (!dead) {
                b.clear();
                StructMsghdr m = new StructMsghdr(null, new ByteBuffer[] {b}, null, 0);
                int n = Os.recvmsg(k, m, MSG_CMSG_CLOEXEC);
                if (n <= 0) break;   // the daemon ended
                ParcelFileDescriptor fd = null;
                if (m.msg_control != null) for (StructCmsghdr h : m.msg_control) {
                    if (h.cmsg_level != OsConstants.SOL_SOCKET || h.cmsg_type != 1) continue;   // SCM_RIGHTS
                    ByteBuffer d = ByteBuffer.wrap(h.cmsg_data).order(ByteOrder.nativeOrder());
                    while (d.remaining() >= 4) {
                        ParcelFileDescriptor f = ParcelFileDescriptor.adoptFd(d.getInt());
                        if (fd == null) fd = f; else closeQuietly(f);
                    }
                }
                b.order(ByteOrder.LITTLE_ENDIAN);
                if (n < 16 || (m.msg_flags & MSG_TRUNC) != 0 || b.getInt(0) != n) {
                    D.warn("fuse " + volume + ": a message of " + n + " bytes not understood");
                    closeQuietly(fd);
                    continue;
                }
                int err = b.getInt(4);
                long u = b.getLong(8);
                byte[] a = new byte[n - 16];
                b.position(16);
                b.get(a);
                ByteBuffer body = ByteBuffer.wrap(a).order(ByteOrder.LITTLE_ENDIAN);
                if (u == 0) { closeQuietly(fd); notified(err, body); continue; }
                Call c = calls.remove(u);
                if (c == null) { closeQuietly(fd); continue; }
                boolean late;
                synchronized (c) { late = c.late; if (!late) finish(c, err, body, fd); }
                if (late) undo(c.op, err, body, fd);
            }
        } catch (ErrnoException | java.net.SocketException e) {
            if (!dead) D.warn("fuse " + volume + ": " + e);
        }
        if (!dead) D.warn("fuse " + volume + ": the daemon's end of the session closed");
        SESSIONS.remove(user, this);
        end();
    }

    /** a reply that came after its caller gave up: what it took is given back, as the kernel does for an interrupted call */
    private void undo(int op, int err, ByteBuffer body, ParcelFileDescriptor fd) {
        closeQuietly(fd);
        if (err != 0) return;
        try {
            if ((op == LOOKUP || op == MKDIR || op == CREATE) && body.getLong(0) != 0) forget(List.of(new long[] {body.getLong(0), 1}));
            if (op == READDIRPLUS) {
                List<long[]> forgets = new ArrayList<>();
                for (int at = 0; at + 152 <= body.limit(); at += (152 + body.getInt(at + 144) + 7) & ~7) if (body.getLong(at) != 0) forgets.add(new long[] {body.getLong(at), 1});
                forget(forgets);
            }
            if (op == OPEN) callAsync(RELEASE, release(body.getLong(0), 0));
            if (op == CREATE) callAsync(RELEASE, release(body.getLong(128), 0));
            if (op == OPENDIR) callAsync(RELEASEDIR, release(body.getLong(0), 0));
        } catch (RuntimeException e) { D.warn("fuse " + volume + ": undo " + op + ": " + e); }
    }

    private void callAsync(int op, byte[] body) {
        new Thread(() -> { try { call(op, 1, new Caller(0, 0), body, null); } catch (Errno e) { } }, "fuse release").start();
    }

    private void notified(int code, ByteBuffer b) {
        List<long[]> forgets = new ArrayList<>();
        synchronized (this) {
            if (code == NOTIFY_INVAL_ENTRY && b.limit() >= 16) {
                drop(inodes.get(b.getLong(0)), name(b, 16, b.getInt(8)), forgets);
            } else if (code == NOTIFY_DELETE && b.limit() >= 24) {
                drop(inodes.get(b.getLong(0)), name(b, 24, b.getInt(16)), forgets);
            } else if (code == NOTIFY_INVAL_INODE && b.limit() >= 8) {
                Inode i = inodes.get(b.getLong(0));
                if (i != null) i.attrUntil = 0;
            }
        }
        forget(forgets);
    }

    private static String name(ByteBuffer b, int at, int len) {
        return len >= 0 && at + len <= b.limit() ? new String(b.array(), b.arrayOffset() + at, len, StandardCharsets.UTF_8) : "";
    }

    // --- the cache (the kernel's dcache): under this' lock, forgets sent after it

    private static long until(long sec, int nsec) {
        long now = SystemClock.elapsedRealtimeNanos();
        if (sec < 0 || sec >= (Long.MAX_VALUE - now) / 1_000_000_000L - 1) return Long.MAX_VALUE;   // the daemon's "forever"
        return now + sec * 1_000_000_000L + nsec;
    }

    private static boolean valid(long until) { return SystemClock.elapsedRealtimeNanos() < until; }

    /** the inode of entry e (fuse_entry_out at e's position) as parent's name, its lookup counted, pinned */
    private Inode entered(Inode parent, String name, ByteBuffer e, int at, List<long[]> forgets) {
        long id = e.getLong(at);
        Inode in = inodes.get(id);
        if (in == null) { in = new Inode(id); inodes.put(id, in); }
        in.nlookup++;
        Dentry d = parent.children.get(name);
        if (d != null && d.inode != in) { unlinkDentry(d, forgets); d = null; }
        if (d == null) {
            d = new Dentry(parent, name, in);
            parent.children.put(name, d);
            in.dentries++;
        }
        lru.put(d, Boolean.TRUE);
        d.until = until(e.getLong(at + 16), e.getInt(at + 32));
        in.attr = attr(e, at + 40);
        in.attrUntil = until(e.getLong(at + 24), e.getInt(at + 36));
        in.pins++;
        if (inodes.size() > MAX_NODES) prune(forgets);
        return in;
    }

    /** parent's entry name gone (the daemon's notification, an unlink or rename): its inode forgotten once unused */
    private void drop(Inode parent, String name, List<long[]> forgets) {
        Dentry d = parent == null ? null : parent.children.get(name);
        if (d != null) unlinkDentry(d, forgets);
    }

    private void unlinkDentry(Dentry d, List<long[]> forgets) {
        if (d.parent.children.get(d.name) == d) d.parent.children.remove(d.name);
        lru.remove(d);
        Inode in = d.inode;
        in.dentries--;
        if (in.dentries == 0) for (Dentry c : new ArrayList<>(in.children.values())) unlinkDentry(c, forgets);   // d_invalidate: the subtree
        release(in, forgets);
        release(d.parent, forgets);
    }

    /** in forgotten if nothing uses it: no entry, no child, no call */
    private void release(Inode in, List<long[]> forgets) {
        if (in == root || in.pins > 0 || in.dentries > 0 || !in.children.isEmpty() || inodes.get(in.id) != in) return;
        inodes.remove(in.id);
        if (in.nlookup > 0) forgets.add(new long[] {in.id, in.nlookup});
    }

    /** the least used leaves out, as the kernel shrinks its dcache */
    private void prune(List<long[]> forgets) {
        for (Iterator<Dentry> it = new ArrayList<>(lru.keySet()).iterator(); it.hasNext() && inodes.size() > MAX_NODES * 3 / 4; ) {
            Dentry d = it.next();
            if (d.inode.pins == 0 && d.inode.children.isEmpty() && lru.containsKey(d)) unlinkDentry(d, forgets);
        }
    }

    private void unpin(Inode in) {
        if (in == null) return;
        List<long[]> forgets = new ArrayList<>();
        synchronized (this) { in.pins--; release(in, forgets); }
        forget(forgets);
    }

    /** FORGET of each (node, lookups), in batches (no reply) */
    private void forget(List<long[]> forgets) {
        for (int i = 0; i < forgets.size() && !dead; i += 256) {
            List<long[]> part = forgets.subList(i, Math.min(forgets.size(), i + 256));
            ByteBuffer m = header(BATCH_FORGET, uniques.incrementAndGet(), 0, new Caller(0, 0), 8 + 16 * part.size()).putInt(part.size()).putInt(0);
            for (long[] f : part) m.putLong(f[0]).putLong(f[1]);
            try { send(m); } catch (ErrnoException | java.net.SocketException e) { return; }
        }
    }

    /** the inode of path (names below the daemon's root, /storage/emulated), pinned; a LOOKUP for each name not cached */
    private Inode walk(Caller c, List<String> path) throws Errno {
        Inode cur;
        synchronized (this) { cur = root; cur.pins++; }
        boolean ok = false;
        try {
            for (String name : path) {
                Inode next = null;
                synchronized (this) {
                    Dentry d = cur.children.get(name);
                    if (d != null && valid(d.until)) { lru.get(d); next = d.inode; next.pins++; }
                }
                if (next == null) next = lookup(c, cur, name);
                unpin(cur);
                cur = next;
            }
            ok = true;
            return cur;
        } finally {
            if (!ok) unpin(cur);
        }
    }

    private Inode lookup(Caller c, Inode parent, String name) throws Errno {
        List<long[]> forgets = new ArrayList<>();
        try {
            ByteBuffer e;
            try {
                e = call(LOOKUP, parent.id, c, cstr(name), null);
            } catch (Errno x) {
                if (x.errno == OsConstants.ENOENT) synchronized (this) { drop(parent, name, forgets); }
                throw x;
            }
            if (e.getLong(0) == 0) throw new Errno(OsConstants.ENOENT);   // a negative entry
            synchronized (this) { return entered(parent, name, e, 0, forgets); }
        } finally {
            forget(forgets);
        }
    }

    // --- the operations, each with the caller's identity

    Stat stat(Caller c, List<String> path) throws Errno {
        Inode in = walk(c, path);
        try {
            synchronized (this) { if (in.attr != null && valid(in.attrUntil) && !in.written) return in.attr; }
            return getattr(c, in, 0, false);
        } finally { unpin(in); }
    }

    private Stat getattr(Caller c, Inode in, long fh, boolean withFh) throws Errno {
        ByteBuffer b = call(GETATTR, in.id, c, le(16).putInt(withFh ? 1 : 0).putInt(0).putLong(fh).array(), null);
        return attrOut(in, b);
    }

    private Stat attrOut(Inode in, ByteBuffer b) {
        Stat s = attr(b, 16);
        synchronized (this) { in.attr = s; in.attrUntil = until(b.getLong(0), b.getInt(8)); }
        return s;
    }

    void access(Caller c, List<String> path, int mode) throws Errno {
        Inode in = walk(c, path);
        try {
            if (mode == OsConstants.F_OK) return;   // the lookup is the answer, as in the kernel
            try { call(ACCESS, in.id, c, le(8).putInt(mode).putInt(0).array(), null); }
            catch (Errno e) { if (e.errno != OsConstants.ENOSYS) throw e; }   // the kernel's: a daemon without access allows it
        } finally { unpin(in); }
    }

    List<Entry> list(Caller c, List<String> path) throws Errno {
        Inode dir = walk(c, path);
        try {
            long fh = call(OPENDIR, dir.id, c, le(8).putInt(OsConstants.O_RDONLY).putInt(0).array(), null).getLong(0);
            List<Entry> r = new ArrayList<>();
            try {
                for (long off = 0;;) {
                    ByteBuffer b = call(READDIRPLUS, dir.id, c, read(fh, off, DIR_CHUNK), null);
                    if (b.limit() == 0) break;
                    List<long[]> forgets = new ArrayList<>();
                    synchronized (this) {
                        for (int at = 0; at + 152 <= b.limit(); ) {   // fuse_direntplus: entry_out (128), dirent (24) and the name, 8-aligned
                            off = b.getLong(at + 136);
                            int len = b.getInt(at + 144), type = b.getInt(at + 148);
                            String name = name(b, at + 152, len);
                            Stat s = attr(b, at + 40);
                            if (b.getLong(at) != 0) {   // a lookup of the entry, as the kernel counts it
                                Inode in = entered(dir, name, b, at, forgets);
                                in.pins--;
                                release(in, forgets);
                            }
                            r.add(new Entry(name, type, s));
                            at += (152 + len + 7) & ~7;
                        }
                    }
                    forget(forgets);
                }
            } finally {
                call(RELEASEDIR, dir.id, c, release(fh, 0), null);
            }
            return r;
        } finally { unpin(dir); }
    }

    /** A real descriptor: the daemon's (passthrough), else a read-only copy over READ (it redacts); without passthrough writing is EROFS before asking, so nothing is created or truncated for nothing. */
    ParcelFileDescriptor open(Caller c, List<String> path, int flags, int mode) throws Errno {
        if (!initialized) ready();
        int acc = flags & OsConstants.O_ACCMODE;
        if (!passthrough && (acc != OsConstants.O_RDONLY || (flags & OsConstants.O_TRUNC) != 0)) throw new Errno(OsConstants.EROFS);
        if (path.isEmpty()) throw new Errno(OsConstants.EISDIR);
        Inode in = null;
        ParcelFileDescriptor[] fd = new ParcelFileDescriptor[1];
        long fh = 0;
        boolean created = false;
        try {
            if ((flags & OsConstants.O_CREAT) != 0) {   // the kernel's atomic open: a lookup, CREATE where there is nothing
                String name = path.get(path.size() - 1);
                Inode parent = walk(c, path.subList(0, path.size() - 1));
                try {
                    try { in = walk(c, path); } catch (Errno e) { if (e.errno != OsConstants.ENOENT) throw e; }
                    if (in != null && (flags & OsConstants.O_EXCL) != 0) throw new Errno(OsConstants.EEXIST);
                    if (in == null) {   // fuse_create_in; the reply: entry_out, open_out
                        byte[] n = cstr(name);
                        ByteBuffer b = call(CREATE, parent.id, c, le(16 + n.length).putInt(flags & ~OsConstants.O_NOCTTY).putInt(mode)
                                .putInt(0).putInt(0).put(n).array(), fd);
                        List<long[]> forgets = new ArrayList<>();
                        synchronized (this) { in = entered(parent, name, b, 0, forgets); }
                        forget(forgets);
                        fh = b.getLong(128);
                        created = true;
                    }
                } finally { unpin(parent); }
            }
            if (!created) {
                if (in == null) in = walk(c, path);
                synchronized (this) { if (in.attr != null && in.attr.isDir()) throw new Errno(OsConstants.EISDIR); }
                int fl = flags & ~(OsConstants.O_CREAT | OsConstants.O_EXCL | OsConstants.O_NOCTTY | OsConstants.O_CLOEXEC);
                fh = call(OPEN, in.id, c, le(8).putInt(fl).putInt(0).array(), fd).getLong(0);
            }
        } catch (Errno e) {
            closeQuietly(fd[0]);
            unpin(in);
            throw e;
        }
        return opened(c, in, fh, fd[0], flags);
    }

    /** the descriptor of an opened handle (unpins in, releases fh) */
    private ParcelFileDescriptor opened(Caller c, Inode in, long fh, ParcelFileDescriptor fd, int flags) throws Errno {
        int acc = flags & OsConstants.O_ACCMODE;
        try {
            if (fd != null && acc != OsConstants.O_RDONLY) {
                synchronized (this) { in.written = true; }
                // the daemon opens the lower file O_RDWR without O_APPEND (the kernel's file keeps them): the caller's flags again
                int want = acc | (flags & OsConstants.O_APPEND);
                if ((Os.fcntlInt(fd.getFileDescriptor(), OsConstants.F_GETFL, 0) & (OsConstants.O_ACCMODE | OsConstants.O_APPEND)) != want) {
                    int mode = (acc == OsConstants.O_WRONLY ? ParcelFileDescriptor.MODE_WRITE_ONLY : ParcelFileDescriptor.MODE_READ_WRITE)
                            | ((flags & OsConstants.O_APPEND) != 0 ? ParcelFileDescriptor.MODE_APPEND : 0);
                    return ParcelFileDescriptor.open(new java.io.File("/proc/self/fd/" + fd.getFd()), mode);
                }
            }
            if (fd != null) { ParcelFileDescriptor r = fd; fd = null; return r; }
            if (acc != OsConstants.O_RDONLY) throw new Errno(OsConstants.EROFS);
            return copy(c, in, fh);
        } catch (ErrnoException e) {
            throw new Errno(e.errno);
        } catch (java.io.IOException e) {
            throw new Errno(OsConstants.EIO);
        } finally {
            closeQuietly(fd);
            try { call(RELEASE, in.id, c, release(fh, acc), null); } catch (Errno e) { }
            unpin(in);
        }
    }

    /** the handle's content over READ (at most MAX_READ a request), sealed, read only */
    private ParcelFileDescriptor copy(Caller c, Inode in, long fh) throws Errno, java.io.IOException {
        long size = getattr(c, in, fh, true).size;
        if (size > COPY_IN_MEMORY) return copyToFile(c, in, fh);
        FileDescriptor m;
        try { m = Os.memfd_create("ahl-storage", OsConstants.MFD_CLOEXEC | MFD_ALLOW_SEALING); }
        catch (ErrnoException e) { throw new Errno(e.errno); }
        try (ParcelFileDescriptor mp = ParcelFileDescriptor.dup(m)) {
            readAll(c, in, fh, m);
            Os.fcntlInt(m, F_ADD_SEALS, SEALS);
            return ParcelFileDescriptor.open(new java.io.File("/proc/self/fd/" + mp.getFd()), ParcelFileDescriptor.MODE_READ_ONLY);
        } catch (ErrnoException e) {
            throw new Errno(e.errno);
        } finally {
            closeQuietly(m);
        }
    }

    /** a large one into a file of the copies' directory, read only by the reader's view of it, then removed */
    private ParcelFileDescriptor copyToFile(Caller c, Inode in, long fh) throws Errno, java.io.IOException {
        String dir = System.getenv("AHL_READER_COPIES");
        if (dir == null) throw new Errno(OsConstants.ENOSPC);
        java.io.File f = java.io.File.createTempFile("storage-", null, new java.io.File(dir));
        try {
            try (ParcelFileDescriptor w = ParcelFileDescriptor.open(f, ParcelFileDescriptor.MODE_WRITE_ONLY)) { readAll(c, in, fh, w.getFileDescriptor()); }
            try (ParcelFileDescriptor r = ParcelFileDescriptor.open(f, ParcelFileDescriptor.MODE_READ_ONLY)) {
                int v = Rpc.readerView(r.getFd(), f.getPath());
                if (v < 0) throw new Errno(-v);
                return ParcelFileDescriptor.adoptFd(v);
            }
        } finally {
            f.delete();
        }
    }

    private void readAll(Caller c, Inode in, long fh, FileDescriptor to) throws Errno {
        for (long off = 0;;) {
            ByteBuffer b = call(READ, in.id, c, read(fh, off, MAX_READ), null);
            if (b.limit() == 0) return;
            try {
                for (int at = 0; at < b.limit(); ) at += Os.write(to, b.array(), b.arrayOffset() + at, b.limit() - at);
            } catch (ErrnoException | java.io.InterruptedIOException e) {
                throw new Errno(e instanceof ErrnoException ? ((ErrnoException) e).errno : OsConstants.EINTR);
            }
            off += b.limit();
        }
    }

    void mkdir(Caller c, List<String> path, int mode) throws Errno {
        String name = last(path);
        Inode parent = walk(c, path.subList(0, path.size() - 1));
        try {
            ByteBuffer b = call(MKDIR, parent.id, c, le(8 + name.getBytes(StandardCharsets.UTF_8).length + 1).putInt(mode).putInt(0).put(cstr(name)).array(), null);
            List<long[]> forgets = new ArrayList<>();
            Inode in;
            synchronized (this) { in = entered(parent, name, b, 0, forgets); }
            forget(forgets);
            unpin(in);
        } finally { unpin(parent); }
    }

    /** unlink (UNLINK) or rmdir (RMDIR) */
    void remove(Caller c, List<String> path, int op) throws Errno {
        String name = last(path);
        Inode in = walk(c, path);
        try {   // the kernel's VFS before the daemon: unlink of a directory, rmdir of another file
            Stat a;
            synchronized (this) { a = in.attr; }
            if (a == null) a = getattr(c, in, 0, false);
            if (op == UNLINK && a.isDir()) throw new Errno(OsConstants.EISDIR);
            if (op == RMDIR && !a.isDir()) throw new Errno(OsConstants.ENOTDIR);
        } finally { unpin(in); }
        Inode parent = walk(c, path.subList(0, path.size() - 1));
        try {
            call(op, parent.id, c, cstr(name), null);
            List<long[]> forgets = new ArrayList<>();
            synchronized (this) { drop(parent, name, forgets); }
            forget(forgets);
        } finally { unpin(parent); }
    }

    void rename(Caller c, List<String> from, List<String> to, int flags) throws Errno {
        String a = last(from), z = last(to);
        Inode pa = walk(c, from.subList(0, from.size() - 1)), pz = null;
        try {
            pz = walk(c, to.subList(0, to.size() - 1));
            byte[] na = cstr(a), nz = cstr(z);
            if (flags == 0) call(RENAME, pa.id, c, le(8 + na.length + nz.length).putLong(pz.id).put(na).put(nz).array(), null);
            else call(RENAME2, pa.id, c, le(16 + na.length + nz.length).putLong(pz.id).putInt(flags).putInt(0).put(na).put(nz).array(), null);
            List<long[]> forgets = new ArrayList<>();
            synchronized (this) { drop(pa, a, forgets); drop(pz, z, forgets); }   // looked up anew, not moved here
            forget(forgets);
        } finally { unpin(pz); unpin(pa); }
    }

    /** SETATTR: valid of FATTR_*, size, times (seconds, nanoseconds), mode */
    Stat setattr(Caller c, List<String> path, int valid, long size, long atime, int atimeNsec, long mtime, int mtimeNsec, int mode) throws Errno {
        Inode in = walk(c, path);
        try {
            ByteBuffer b = call(SETATTR, in.id, c, le(88).putInt(valid).putInt(0).putLong(0).putLong(size).putLong(0).putLong(atime)
                    .putLong(mtime).putLong(0).putInt(atimeNsec).putInt(mtimeNsec).putInt(0).putInt(mode).putInt(0).putInt(0).putInt(0).putInt(0).array(), null);
            return attrOut(in, b);
        } finally { unpin(in); }
    }

    /** STATFS: blocks, bfree, bavail, files, ffree; bsize, namelen, frsize */
    ByteBuffer statfs(Caller c, List<String> path) throws Errno {
        Inode in = walk(c, path);
        try { return call(STATFS, in.id, c, new byte[0], null); } finally { unpin(in); }
    }

    // --- helpers

    private static String last(List<String> path) throws Errno {
        if (path.isEmpty()) throw new Errno(OsConstants.EBUSY);
        return path.get(path.size() - 1);
    }

    private static ByteBuffer le(int n) { return ByteBuffer.allocate(n).order(ByteOrder.LITTLE_ENDIAN); }

    private static byte[] cstr(String s) {
        byte[] b = s.getBytes(StandardCharsets.UTF_8);
        return java.util.Arrays.copyOf(b, b.length + 1);
    }

    /** fuse_read_in */
    private static byte[] read(long fh, long off, int size) {
        return le(40).putLong(fh).putLong(off).putInt(size).putInt(0).putLong(0).putInt(0).putInt(0).array();
    }

    /** fuse_release_in */
    private static byte[] release(long fh, int flags) {
        return le(24).putLong(fh).putInt(flags).putInt(0).putLong(0).array();
    }

    /** fuse_attr at at */
    private static Stat attr(ByteBuffer b, int at) {
        Stat s = new Stat();
        s.ino = b.getLong(at); s.size = b.getLong(at + 8); s.blocks = b.getLong(at + 16);
        s.atime = b.getLong(at + 24); s.mtime = b.getLong(at + 32); s.ctime = b.getLong(at + 40);
        s.atimeNsec = b.getInt(at + 48); s.mtimeNsec = b.getInt(at + 52); s.ctimeNsec = b.getInt(at + 56);
        s.mode = b.getInt(at + 60); s.nlink = b.getInt(at + 64); s.uid = b.getInt(at + 68); s.gid = b.getInt(at + 72);
        s.rdev = b.getInt(at + 76); s.blksize = b.getInt(at + 80);
        return s;
    }

    private static void closeQuietly(ParcelFileDescriptor f) {
        if (f != null) try { f.close(); } catch (java.io.IOException e) { }
    }

    private static void closeQuietly(FileDescriptor f) {
        if (f != null && f.valid()) try { Os.close(f); } catch (ErrnoException e) { }
    }
}

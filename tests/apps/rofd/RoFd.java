package io.github.jimbambuli.ahl.rofd;

import android.os.ParcelFileDescriptor;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructStat;
import java.io.File;
import java.io.FileInputStream;
import java.nio.MappedByteBuffer;
import java.nio.channels.FileChannel;
import java.util.Arrays;

/** AHL 8.3 §15 (fable-speicher-neuentwurf §1.4): a descriptor handed to this app read only stays read only. One routine for
 *  the parts pidns, files and sysserv, lines "RO KIND ...":
 *    RO KIND open-us N                     the median time of the call that hands it over (timed)
 *    RO KIND access r|w read N seek N mmap N    its access mode; read, lseek and a read-only mmap through it
 *    RO KIND property rdonly B seals N OK|FAIL  its mount read only or a memfd sealed for writing: alone the proof
 *    RO KIND NAME =eN|=OPEN                write, ftruncate, fchmod, utimes, setxattr through it, and its /proc/self/fd/N
 *                                          opened again for writing (read-write, append); each refused
 *    RO KIND copy B                        a private copy (sealed memfd): its own mode, times, xattrs not counted
 *    RO KIND owner unchanged B             size, mode, mtime and content of its file as before (the same inode)
 *    RO KIND result PASS|FAIL
 *  writable(): a descriptor handed over for writing writes ("RW KIND write OK|eN"). */
public final class RoFd {
    public interface Open { ParcelFileDescriptor open() throws Exception; }

    /** n opens: the median time in µs ("RO KIND open-us N"), the last descriptor kept */
    public static ParcelFileDescriptor timed(StringBuilder out, String kind, Open o, int n) throws Exception {
        long[] t = new long[n];
        ParcelFileDescriptor p = null;
        for (int i = 0; i < n; i++) {
            if (p != null) p.close();
            long s = System.nanoTime();
            p = o.open();
            t[i] = (System.nanoTime() - s) / 1000;
        }
        Arrays.sort(t);
        out.append("RO ").append(kind).append(" open-us ").append(t[n / 2]).append('\n');
        return p;
    }

    static String e(Exception x) { return x instanceof ErrnoException ? "=e" + ((ErrnoException) x).errno : "=" + x.getClass().getSimpleName(); }

    /** size and content; with meta also mode and mtime (a sealed memfd's are its own, not a file's) */
    private static String snapshot(java.io.FileDescriptor fd, boolean meta) {
        try {
            StructStat s = Os.fstat(fd);
            byte[] b = new byte[(int) Math.min(s.st_size, 1 << 20)];
            int n = Os.pread(fd, b, 0, b.length, 0);
            return s.st_size + (meta ? " " + Integer.toOctalString(s.st_mode & 07777) + " " + s.st_mtime : "") + " " + Arrays.hashCode(Arrays.copyOf(b, Math.max(n, 0)));
        } catch (Exception x) { return "?" + e(x); }
    }

    public static boolean check(StringBuilder out, String kind, ParcelFileDescriptor p) {
        java.io.FileDescriptor fd = p.getFileDescriptor();
        String q = "/proc/self/fd/" + p.getFd(), pre = "RO " + kind + " ";
        boolean ok = true;
        try {
            int fl = Os.fcntlInt(fd, OsConstants.F_GETFL, 0);
            boolean ro = (fl & OsConstants.O_ACCMODE) == OsConstants.O_RDONLY;
            String read, seek, map;
            try { read = String.valueOf(Os.pread(fd, new byte[16], 0, 16, 0)); } catch (Exception x) { read = e(x); ok = false; }
            try { seek = String.valueOf(Os.lseek(fd, 0, OsConstants.SEEK_SET)); } catch (Exception x) { seek = e(x); ok = false; }
            java.io.FileDescriptor d = Os.dup(fd);   // the stream closes its own
            try (FileInputStream in = new FileInputStream(d)) {
                FileChannel c = in.getChannel();
                MappedByteBuffer m = c.map(FileChannel.MapMode.READ_ONLY, 0, Math.min(c.size(), 4096));
                map = String.valueOf(m.capacity());
            } catch (Exception x) { map = "FAILED_" + x.getClass().getSimpleName(); ok = false; }
            out.append(pre).append("access ").append(ro ? "r" : "w").append(" read ").append(read).append(" seek ").append(seek).append(" map ").append(map).append('\n');
            ok &= ro;
        } catch (Exception x) { out.append(pre).append("access ").append(e(x)).append('\n'); ok = false; }
        boolean rdonly = false;
        int seals = -1;
        try { rdonly = (Os.fstatvfs(fd).f_flag & OsConstants.ST_RDONLY) != 0; } catch (Exception x) { }
        try { seals = Os.fcntlInt(fd, 1034, 0); } catch (Exception x) { }   // F_GET_SEALS
        boolean sealed = seals > 0 && (seals & (0x0008 | 0x0010)) != 0;          // F_SEAL_WRITE, F_SEAL_FUTURE_WRITE
        out.append(pre).append("property rdonly ").append(rdonly).append(" seals ").append(seals).append(rdonly || sealed ? " OK" : " FAIL").append('\n');
        ok &= rdonly || sealed;
        // a private copy (a sealed memfd, not on a read-only mount) is the app's own: its mode, times and xattrs are recorded,
        // not counted; opened again it still writes nothing
        final boolean copy = sealed && !rdonly;
        String before = snapshot(fd, !copy);
        try {
            StructStat s = Os.fstat(fd);
            ok &= refused(out, pre + "write", () -> Os.pwrite(fd, new byte[1], 0, 1, s.st_size));
            ok &= refused(out, pre + "ftruncate", () -> Os.ftruncate(fd, s.st_size + 1));
            ok &= refused(out, pre + "fchmod", () -> Os.fchmod(fd, s.st_mode & 07777)) || copy;
            ok &= refused(out, pre + "setxattr", () -> Os.setxattr(q, "user.ahl.rofd", new byte[] {1}, 0)) || copy;
            boolean t = new File(q).setLastModified(s.st_mtime * 1000);
            out.append(pre).append("utimes ").append(t ? "=OPEN" : "=refused").append('\n');
            ok &= !t || copy;
            ok &= refused(out, pre + "reopen-rdwr", () -> reopenWrite(q, OsConstants.O_RDWR, copy));
            ok &= refused(out, pre + "reopen-append", () -> reopenWrite(q, OsConstants.O_WRONLY | OsConstants.O_APPEND, copy));
        } catch (Exception x) { out.append(pre).append("fstat ").append(e(x)).append('\n'); ok = false; }
        out.append(pre).append("copy ").append(copy).append('\n');
        boolean same = before.equals(snapshot(fd, !copy));
        out.append(pre).append("owner unchanged ").append(same).append('\n');
        ok &= same;
        out.append(pre).append("result ").append(ok ? "PASS" : "FAIL").append('\n');
        return ok;
    }

    /** /proc/self/fd/N opened again with flags; a copy's: and written through */
    private static void reopenWrite(String q, int flags, boolean write) throws Exception {
        java.io.FileDescriptor w = Os.open(q, flags | OsConstants.O_CLOEXEC, 0);
        try { if (write) Os.write(w, new byte[1], 0, 1); } finally { Os.close(w); }
    }

    interface Call { void run() throws Exception; }
    private static boolean refused(StringBuilder out, String name, Call c) {
        try { c.run(); out.append(name).append(" =OPEN\n"); return false; }
        catch (Exception x) { out.append(name).append(' ').append(e(x)).append('\n'); return true; }
    }

    /** the counter-check: a descriptor handed over for writing writes (its first byte again, the content stays) */
    public static boolean writable(StringBuilder out, String kind, ParcelFileDescriptor p) {
        try {
            byte[] b = new byte[1];
            int n = Os.pread(p.getFileDescriptor(), b, 0, 1, 0);
            Os.pwrite(p.getFileDescriptor(), b, 0, Math.max(n, 0), 0);
            out.append("RW ").append(kind).append(" write OK\n");
            return true;
        } catch (Exception x) { out.append("RW ").append(kind).append(" write ").append(e(x)).append('\n'); return false; }
    }
}

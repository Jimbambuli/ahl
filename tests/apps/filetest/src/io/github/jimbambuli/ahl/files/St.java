package io.github.jimbambuli.ahl.files;

import android.os.ParcelFileDescriptor;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructStat;

/**
 * The shared storage by the kernel's calls (android.system.Os), whose errno tells more than java.io.File's false.
 * Commands st:OP:PATH[:ARG], lines "FILES st OP PATH ok ..." or "FILES st OP PATH err ERRNO".
 */
final class St {
    static String run(Main m, String arg) {
        String[] a = arg.split(":");
        String op = a[0], path = a.length > 1 ? a[1] : "";
        String r;
        try {
            r = "ok " + op(op, path, a);
        } catch (ErrnoException e) {
            r = "err " + e.errno;
        } catch (Exception e) {
            r = "error " + e;
        }
        return "st " + op + " " + path + " " + r;
    }

    private static ParcelFileDescriptor open(String path, int flags) throws Exception {
        java.io.FileDescriptor f = Os.open(path, flags, 0644);
        try { return ParcelFileDescriptor.dup(f); } finally { Os.close(f); }
    }

    /** as readdir: the errno of the open, which File.list does not tell */
    private static java.util.List<String> list(String path) throws ErrnoException {
        Os.close(Os.open(path, OsConstants.O_RDONLY, 0));
        String[] n = new java.io.File(path).list();
        if (n == null) throw new ErrnoException("list", OsConstants.EACCES);
        java.util.List<String> l = new java.util.ArrayList<>(java.util.Arrays.asList(n));
        java.util.Collections.sort(l);
        return l;
    }

    private static String op(String op, String path, String[] a) throws Exception {
        switch (op) {
            case "stat": {
                StructStat s = Os.stat(path);
                return "mode " + Integer.toOctalString(s.st_mode) + " size " + s.st_size + " ino " + s.st_ino;
            }
            case "access": Os.access(path, Integer.parseInt(a[2])); return "";
            case "list": return list(path).toString().replace(",", "");
            case "open": {
                long t0 = System.nanoTime();
                try (ParcelFileDescriptor p = open(path, OsConstants.O_RDONLY)) {
                    long us = (System.nanoTime() - t0) / 1000;
                    String sum = Main.sizeSha(p);
                    long rus = (System.nanoTime() - t0) / 1000;   // opened and read
                    long ino = Os.fstat(p.getFileDescriptor()).st_ino;
                    String gps = path.endsWith(".jpg") ? " gps " + Main.gps(p) : "";
                    return sum + gps + " ino " + ino + " us " + us + " read-us " + rus;
                }
            }
            case "create": case "write": {   // a new file (O_EXCL) or one truncated, written "AHL OP NAME\n", read back
                int acc = op.equals("create") ? OsConstants.O_WRONLY | OsConstants.O_CREAT | OsConstants.O_EXCL : OsConstants.O_RDWR | OsConstants.O_TRUNC;
                try (ParcelFileDescriptor p = open(path, acc)) {
                    java.io.FileDescriptor fd = p.getFileDescriptor();
                    byte[] b = ("AHL " + op + " " + path.substring(path.lastIndexOf('/') + 1) + "\n").getBytes();
                    int n = Os.write(fd, b, 0, b.length);
                    int fl = Os.fcntlInt(fd, OsConstants.F_GETFL, 0) & OsConstants.O_ACCMODE;
                    String back = fl == OsConstants.O_RDWR ? " back " + Os.pread(fd, new byte[64], 0, 64, 0) : "";
                    return "wrote " + n + back + " access " + (fl == OsConstants.O_WRONLY ? "wronly" : fl == OsConstants.O_RDWR ? "rdwr" : "rdonly") + " ino " + Os.fstat(fd).st_ino;
                }
            }
            case "mkdir": Os.mkdir(path, 0775); return "";
            case "unlink": if (OsConstants.S_ISDIR(Os.lstat(path).st_mode)) throw new ErrnoException("unlink", OsConstants.EISDIR); Os.remove(path); return "";
            case "rmdir": if (!OsConstants.S_ISDIR(Os.lstat(path).st_mode)) throw new ErrnoException("rmdir", OsConstants.ENOTDIR); Os.remove(path); return "";
            case "rename": Os.rename(path, a[2]); return "";
            case "statfs": return "blocks " + Os.statvfs(path).f_blocks;
            case "map": {   // MAP_SHARED, read only: what MediaProvider changes on the way (DIRECT_IO) has none
                try (ParcelFileDescriptor p = open(path, OsConstants.O_RDONLY)) {
                    long at = Os.mmap(0, 4096, OsConstants.PROT_READ, OsConstants.MAP_SHARED, p.getFileDescriptor(), 0);
                    Os.munmap(at, 4096);
                    return "mapped";
                }
            }
            case "many": {   // ARG files open at once
                int n = Integer.parseInt(a[2]);
                java.util.List<java.io.FileDescriptor> l = new java.util.ArrayList<>();
                byte[] b = new byte[1];
                int read = 0;
                try {
                    for (int i = 0; i < n; i++) l.add(Os.open(path, OsConstants.O_RDONLY, 0));
                    for (java.io.FileDescriptor f : l) read += Os.pread(f, b, 0, 1, 0);
                } finally { for (java.io.FileDescriptor f : l) Os.close(f); }
                return "open " + l.size() + " read " + read;
            }
            case "bench": {   // the median of 20 stats and 20 lists, in µs
                long[] s = new long[20], l = new long[20];
                for (int i = 0; i < 20; i++) {
                    long t = System.nanoTime(); Os.stat(path); s[i] = (System.nanoTime() - t) / 1000;
                    t = System.nanoTime(); list(path); l[i] = (System.nanoTime() - t) / 1000;
                }
                java.util.Arrays.sort(s); java.util.Arrays.sort(l);
                return "stat-us " + s[10] + " list-us " + l[10];
            }
            default: throw new IllegalArgumentException(op);
        }
    }
}

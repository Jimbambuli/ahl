package io.github.jimbambuli.ahl.files;

import android.os.IBinder;
import android.os.Parcel;
import android.os.ParcelFileDescriptor;
import io.github.jimbambuli.ahl.rofd.RoFd;

/**
 * The service ahl.storage (AHL 8.3 §15) as the library in an app's process will call it, without that library yet: its
 * stable AIDL's transactions by hand (aosp/vendor/ahl/storage, version 1). Commands st:OP:PATH[:ARG], lines
 * "FILES st OP PATH ok ..." or "FILES st OP PATH err ERRNO".
 */
final class St {
    static final String DESCRIPTOR = "ahl.storage.IStorage";
    static final int STAT = 1, ACCESS = 2, LIST = 3, OPEN = 4, MKDIR = 5, UNLINK = 6, RMDIR = 7, RENAME = 8, STATFS = 11;

    static IBinder service() throws ReflectiveOperationException {
        return (IBinder) Class.forName("android.os.ServiceManager").getMethod("checkService", String.class).invoke(null, "ahl.storage");
    }

    interface Args { void write(Parcel p); }
    interface Reply<T> { T read(Parcel p) throws Exception; }

    static <T> T call(int code, Args a, Reply<T> r) throws Exception {
        IBinder b = service();
        if (b == null) throw new IllegalStateException("no service");
        Parcel d = Parcel.obtain(), p = Parcel.obtain();
        try {
            d.writeInterfaceToken(DESCRIPTOR);
            a.write(d);
            b.transact(IBinder.FIRST_CALL_TRANSACTION + code - 1, d, p, 0);
            p.readException();
            return r.read(p);
        } finally { d.recycle(); p.recycle(); }
    }

    /** a Stat (structured parcelable: its size first): mode, size and ino; the reader goes on after it */
    static long[] mode(Parcel p) {
        int at = p.dataPosition(), size = p.readInt();
        long ino = p.readLong(), len = p.readLong();
        p.setDataPosition(at + 64);   // after ino, size, blocks, the three times and their nanoseconds
        int mode = p.readInt();
        p.setDataPosition(at + size);
        return new long[] {mode, len, ino};
    }

    static ParcelFileDescriptor open(String path, int flags) throws Exception {
        return call(OPEN, d -> { d.writeString(path); d.writeInt(flags); d.writeInt(0644); d.writeInt(0); },
                p -> p.readInt() != 0 ? ParcelFileDescriptor.CREATOR.createFromParcel(p) : null);
    }

    static String run(Main m, String arg) {
        String[] a = arg.split(":");
        String op = a[0], path = a.length > 1 ? a[1] : "";
        String r;
        try {
            r = "ok " + op(m, op, path, a);
        } catch (RuntimeException e) {
            r = errno(e);
        } catch (Exception e) {
            r = "error " + e;
        }
        return "st " + op + " " + path + " " + r;
    }

    /** a ServiceSpecificException (not public SDK): its code ("... (code N)"), else its message as an errno name */
    static String errno(RuntimeException e) {
        if (!e.getClass().getName().equals("android.os.ServiceSpecificException")) return "error " + e;
        java.util.regex.Matcher m = java.util.regex.Pattern.compile("\\(code (-?[0-9]+)\\)").matcher(e.toString());
        if (m.find()) return "err " + m.group(1);
        try { return "err " + android.system.OsConstants.class.getField(e.getMessage()).getInt(null); }
        catch (ReflectiveOperationException x) { return "error " + e; }
    }

    static String op(Main m, String op, String path, String[] a) throws Exception {
        switch (op) {
            case "stat": {
                long[] s = call(STAT, d -> d.writeString(path), p -> p.readInt() != 0 ? mode(p) : null);
                return "mode " + Long.toOctalString(s[0]) + " size " + s[1] + " ino " + s[2];
            }
            case "access": return call(ACCESS, d -> { d.writeString(path); d.writeInt(Integer.parseInt(a[2])); }, p -> "");
            case "list": {
                java.util.List<String> names = call(LIST, d -> d.writeString(path), p -> {
                    java.util.List<String> l = new java.util.ArrayList<>();
                    int n = p.readInt();
                    for (int i = 0; i < n; i++) {
                        if (p.readInt() == 0) continue;
                        int at = p.dataPosition(), size = p.readInt();
                        l.add(p.readString());
                        p.setDataPosition(at + size);
                    }
                    return l;
                });
                java.util.Collections.sort(names);
                return names.toString().replace(",", "");
            }
            case "open": {
                long t0 = System.nanoTime();
                ParcelFileDescriptor f = open(path, android.system.OsConstants.O_RDONLY);
                long us = (System.nanoTime() - t0) / 1000;
                try (ParcelFileDescriptor p = f) {
                    String sum = Main.sizeSha(p);
                    long rus = (System.nanoTime() - t0) / 1000;   // opened and read
                    long ino = android.system.Os.fstat(p.getFileDescriptor()).st_ino;
                    String gps = path.endsWith(".jpg") ? " gps " + Main.gps(p) : "";
                    StringBuilder ro = new StringBuilder();
                    boolean pass = RoFd.check(ro, "st", p);
                    for (String l : ro.toString().split("\n")) if (!l.isEmpty()) Main.log(l);
                    String view = ro.indexOf("property rdonly true") >= 0 ? "reader" : ro.indexOf(" copy true") >= 0 ? "copy" : "file";
                    return sum + gps + " readonly " + pass + " view " + view + " ino " + ino + " us " + us + " read-us " + rus;
                }
            }
            case "create": case "write": {   // a new file (O_EXCL) or one truncated, written "AHL OP NAME\n", read back
                int acc = op.equals("create") ? android.system.OsConstants.O_WRONLY | android.system.OsConstants.O_CREAT | android.system.OsConstants.O_EXCL
                        : android.system.OsConstants.O_RDWR | android.system.OsConstants.O_TRUNC;
                try (ParcelFileDescriptor p = open(path, acc)) {
                    java.io.FileDescriptor fd = p.getFileDescriptor();
                    byte[] b = ("AHL " + op + " " + path.substring(path.lastIndexOf('/') + 1) + "\n").getBytes();
                    int n = android.system.Os.write(fd, b, 0, b.length);
                    int fl = android.system.Os.fcntlInt(fd, android.system.OsConstants.F_GETFL, 0) & android.system.OsConstants.O_ACCMODE;
                    String back = fl == android.system.OsConstants.O_RDWR ? " back " + android.system.Os.pread(fd, new byte[64], 0, 64, 0) : "";
                    return "wrote " + n + back + " access " + (fl == android.system.OsConstants.O_WRONLY ? "wronly" : fl == android.system.OsConstants.O_RDWR ? "rdwr" : "rdonly")
                            + " ino " + android.system.Os.fstat(fd).st_ino;
                }
            }
            case "mkdir": return call(MKDIR, d -> { d.writeString(path); d.writeInt(0775); }, p -> "");
            case "unlink": return call(UNLINK, d -> d.writeString(path), p -> "");
            case "rmdir": return call(RMDIR, d -> d.writeString(path), p -> "");
            case "rename": return call(RENAME, d -> { d.writeString(path); d.writeString(a[2]); d.writeInt(0); }, p -> "");
            case "statfs": return call(STATFS, d -> d.writeString(path), p -> { p.readInt(); p.readInt(); return "blocks " + p.readLong(); });
            case "bench": {   // the median of 20 stats and 20 lists, in µs
                long[] s = new long[20], l = new long[20];
                for (int i = 0; i < 20; i++) {
                    long t = System.nanoTime(); call(STAT, d -> d.writeString(path), p -> null); s[i] = (System.nanoTime() - t) / 1000;
                    t = System.nanoTime(); call(LIST, d -> d.writeString(path), p -> null); l[i] = (System.nanoTime() - t) / 1000;
                }
                java.util.Arrays.sort(s); java.util.Arrays.sort(l);
                return "stat-us " + s[10] + " list-us " + l[10];
            }
            default: throw new IllegalArgumentException(op);
        }
    }
}

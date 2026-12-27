package ahl;

import android.os.Binder;
import android.os.ParcelFileDescriptor;
import android.os.Process;
import android.os.ServiceSpecificException;
import android.os.StrictMode;
import android.system.OsConstants;
import java.util.ArrayList;
import java.util.List;

/** The service ahl.storage: the shared storage by path; uid and pid come from the RPC session, never an argument. MediaProvider decides. */
final class Storage extends ahl.storage.IStorage.Stub {
    static final String NAME = "ahl.storage";
    private static final String ROOT = "/storage/emulated";
    private static final String MEDIA_PROVIDER = "com.android.providers.media.module";
    private volatile int mediaProviderUid = -1;

    @Override public ahl.storage.Stat stat(String path) { return run(() -> stat(fuse(path).stat(caller(0), names(path)))); }

    @Override public void access(String path, int mode) { run(() -> { fuse(path).access(caller(0), names(path), mode); return null; }); }

    @Override public ahl.storage.Entry[] list(String path) {
        return run(() -> {
            List<Fuse.Entry> es = fuse(path).list(caller(0), names(path));
            ahl.storage.Entry[] r = new ahl.storage.Entry[es.size()];
            for (int i = 0; i < r.length; i++) {
                r[i] = new ahl.storage.Entry();
                r[i].name = es.get(i).name; r[i].type = es.get(i).type; r[i].stat = stat(es.get(i).stat);
            }
            return r;
        });
    }

    @Override public ParcelFileDescriptor open(String path, int flags, int mode, int tid) {
        return run(() -> fuse(path).open(caller(tid), names(path), flags, mode));
    }

    @Override public void mkdir(String path, int mode) { run(() -> { fuse(path).mkdir(caller(0), names(path), mode); return null; }); }

    @Override public void unlink(String path) { run(() -> { fuse(path).remove(caller(0), movable(path), Fuse.UNLINK); return null; }); }

    @Override public void rmdir(String path) { run(() -> { fuse(path).remove(caller(0), movable(path), Fuse.RMDIR); return null; }); }

    @Override public void rename(String from, String to, int flags) {
        run(() -> {
            Fuse f = fuse(from);
            if (f != fuse(to)) throw new Fuse.Errno(OsConstants.EXDEV);
            f.rename(caller(0), movable(from), movable(to), flags);
            return null;
        });
    }

    @Override public void truncate(String path, long size) {
        run(() -> { fuse(path).setattr(caller(0), names(path), Fuse.FATTR_SIZE, size, 0, 0, 0, 0, 0); return null; });
    }

    // utimensat's UTIME_NOW and UTIME_OMIT as the kernel puts them into SETATTR
    private static final int UTIME_NOW = (1 << 30) - 1, UTIME_OMIT = (1 << 30) - 2;
    @Override public void utimens(String path, long atime, int atimeNsec, long mtime, int mtimeNsec) {
        run(() -> {
            int valid = 0;
            if (atimeNsec != UTIME_OMIT) valid |= Fuse.FATTR_ATIME | (atimeNsec == UTIME_NOW ? Fuse.FATTR_ATIME_NOW : 0);
            if (mtimeNsec != UTIME_OMIT) valid |= Fuse.FATTR_MTIME | (mtimeNsec == UTIME_NOW ? Fuse.FATTR_MTIME_NOW : 0);
            if (valid != 0) fuse(path).setattr(caller(0), names(path), valid, 0, atime, atimeNsec == UTIME_NOW ? 0 : atimeNsec, mtime, mtimeNsec == UTIME_NOW ? 0 : mtimeNsec, 0);
            return null;
        });
    }

    @Override public ahl.storage.StatFs statfs(String path) {
        return run(() -> {
            java.nio.ByteBuffer b = fuse(path).statfs(caller(0), names(path));
            ahl.storage.StatFs s = new ahl.storage.StatFs();
            s.blocks = b.getLong(0); s.bfree = b.getLong(8); s.bavail = b.getLong(16); s.files = b.getLong(24); s.ffree = b.getLong(32);
            s.bsize = b.getInt(40); s.namelen = b.getInt(44); s.frsize = b.getInt(48);
            return s;
        });
    }

    @Override public void chmod(String path, int mode) {
        run(() -> { fuse(path).setattr(caller(0), names(path), Fuse.FATTR_MODE, 0, 0, 0, 0, 0, mode & 07777); return null; });
    }

    @Override public int getInterfaceVersion() { return VERSION; }
    @Override public String getInterfaceHash() { return HASH; }

    private interface Op<T> { T run() throws Fuse.Errno; }

    private static <T> T run(Op<T> op) {
        // the kernel's work: the caller's StrictMode policy, which comes with the call, is not for the session's socket (NetworkOnMainThreadException)
        StrictMode.ThreadPolicy policy = StrictMode.getThreadPolicy();
        StrictMode.setThreadPolicy(StrictMode.ThreadPolicy.LAX);
        try {
            return op.run();
        } catch (Fuse.Errno e) {
            throw new ServiceSpecificException(e.errno, e.getMessage());
        } finally {
            StrictMode.setThreadPolicy(policy);
        }
    }

    /** the caller as its session names it; tid only for MediaProvider's own calls (its openWithFuse waits on that thread) */
    private Fuse.Caller caller(int tid) throws Fuse.Errno {
        int uid = Binder.getCallingUid();
        if (Process.isIsolated(uid)) throw new Fuse.Errno(OsConstants.EACCES);
        return new Fuse.Caller(uid, tid > 0 && uid == mediaProvider() ? tid : Binder.getCallingPid());
    }

    private int mediaProvider() {
        int u = mediaProviderUid;
        if (u < 0) {
            long id = Binder.clearCallingIdentity();
            try { u = mediaProviderUid = SystemServices.ctx.getPackageManager().getPackageUid(MEDIA_PROVIDER, 0); }
            catch (android.content.pm.PackageManager.NameNotFoundException e) { return -1; }
            finally { Binder.restoreCallingIdentity(id); }
        }
        return u;
    }

    private static Fuse fuse(String path) throws Fuse.Errno {
        List<String> n = names(path);
        int user;
        try { user = n.isEmpty() ? 0 : Integer.parseInt(n.get(0)); } catch (NumberFormatException e) { user = 0; }
        Fuse f = Fuse.of(user);
        if (f == null) throw new Fuse.Errno(OsConstants.ENOTCONN);
        return f;
    }

    static List<String> names(String path) throws Fuse.Errno {
        if (path == null || path.indexOf('\0') >= 0) throw new Fuse.Errno(OsConstants.EINVAL);
        if (!path.equals(ROOT) && !path.startsWith(ROOT + "/")) throw new Fuse.Errno(OsConstants.ENOENT);
        List<String> r = new ArrayList<>();
        for (String s : path.substring(ROOT.length()).split("/")) {
            if (s.isEmpty() || s.equals(".")) continue;
            if (s.equals("..")) {
                if (r.isEmpty()) throw new Fuse.Errno(OsConstants.ENOENT);   // above the volume: not this service's
                r.remove(r.size() - 1);
            } else if (s.getBytes(java.nio.charset.StandardCharsets.UTF_8).length > 255) {
                throw new Fuse.Errno(OsConstants.ENAMETOOLONG);
            } else {
                r.add(s);
            }
        }
        // an app's own directories are its sandbox's (box.sh appzygote); another app's obb is MediaProvider's to decide (installers, as /mnt/installer), its data nobody's
        if (r.size() >= 3 && r.get(1).equalsIgnoreCase("Android") && (r.get(2).startsWith(".uid-")
                || (r.size() >= 4 && r.get(2).equalsIgnoreCase("data")))) {
            throw new Fuse.Errno(OsConstants.ENOENT);
        }
        return r;
    }

    /** names() of a path to be moved, replaced or removed: EBUSY, the kernel's answer for a mount, for the volume, Android and its data, media and obb, whose names tell the apps' own directories. */
    private static List<String> movable(String path) throws Fuse.Errno {
        List<String> n = names(path);
        if (n.size() < 2 || n.get(1).equalsIgnoreCase("Android") && (n.size() == 2 || n.size() == 3 && OWN.contains(n.get(2).toLowerCase(java.util.Locale.ROOT))))
            throw new Fuse.Errno(OsConstants.EBUSY);
        return n;
    }
    private static final java.util.Set<String> OWN = java.util.Set.of("data", "media", "obb");

    private static ahl.storage.Stat stat(Fuse.Stat f) {
        ahl.storage.Stat s = new ahl.storage.Stat();
        s.ino = f.ino; s.size = f.size; s.blocks = f.blocks; s.atime = f.atime; s.mtime = f.mtime; s.ctime = f.ctime;
        s.atimeNsec = f.atimeNsec; s.mtimeNsec = f.mtimeNsec; s.ctimeNsec = f.ctimeNsec; s.mode = f.mode; s.nlink = f.nlink;
        s.uid = f.uid; s.gid = f.gid; s.rdev = f.rdev; s.blksize = f.blksize;
        return s;
    }
}

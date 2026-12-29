package ahl;

import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructStat;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;

/**
 * A directory held by its descriptor. What an app can change is walked, measured, cleared and removed only through these, one name at a time
 * without following a link: a link put into the way, also while this works, leads nowhere else (openat with O_NOFOLLOW, by /proc/self/fd/N/NAME).
 */
final class HeldDir implements AutoCloseable {
    private static final int O_PATH = 010000000;
    private static final String APPS = System.getenv("AHL_APPS");
    private static final int MAX_DEPTH = 1000;   // a descriptor each
    private final android.os.ParcelFileDescriptor fd;
    private final String self;

    private HeldDir(android.os.ParcelFileDescriptor fd) { this.fd = fd; self = "/proc/self/fd/" + fd.getFd(); }

    /** a name in a directory held */
    private static final class Place implements AutoCloseable {
        final HeldDir in;
        final String name;
        Place(HeldDir in, String name) { this.in = in; this.name = name; }
        @Override public void close() { in.close(); }
    }

    /** where d is. Its own directory is the system's, found by its path with the system's links on the way (the world's /data is one), and so is
     *  a link in its place (ahl sandbox's). A relative one leads through what the app can change: no link on that way is followed. One in an app's directory
     *  of AHL_APPS leads only further into it, whoever put it there. null: nowhere */
    private static Place place(Path d, int links) throws IOException {
        d = d.toAbsolutePath();
        HeldDir in = open(d.getParent().toString(), 0);
        if (in == null) return null;
        String name = d.getFileName().toString();
        if (!in.isLink(name)) return new Place(in, name);
        Path to;
        try { to = Path.of(Os.readlink(in.path(name))); }
        catch (ErrnoException e) { in.close(); throw new IOException(d + ": " + e.getMessage(), e); }
        if (APPS != null && d.normalize().startsWith(APPS) && (to.isAbsolute() || to.normalize().startsWith(".."))) {
            in.close();
            D.warn("a link leads out of an app's directory: left alone: " + d + " -> " + to);
            return null;
        }
        if (to.isAbsolute()) {
            in.close();
            if (links == 8) throw new IOException(d + ": too many links");
            return place(to, links + 1);
        }
        for (int i = 0; i < to.getNameCount() - 1; i++) {
            HeldDir c;
            try { c = in.dir(to.getName(i).toString()); } finally { in.close(); }
            if (c == null) return null;
            in = c;
        }
        return new Place(in, to.getFileName().toString());
    }

    /** the directory of an app that d names, itself or as ahl sandbox's link; null: there is none, or a link of the app's is in its place or on the way */
    static HeldDir at(Path d) throws IOException {
        try (Place p = place(d, 0)) { return p == null ? null : p.in.dir(p.name); }
    }

    private static HeldDir open(String path, int nofollow) throws IOException {
        java.io.FileDescriptor f = null;
        try {
            f = Os.open(path, O_PATH | nofollow | OsConstants.O_CLOEXEC, 0);
            int mode = Os.fstat(f).st_mode;
            if (OsConstants.S_ISDIR(mode)) return new HeldDir(android.os.ParcelFileDescriptor.dup(f));
            if (OsConstants.S_ISLNK(mode)) D.warn("a link is in the place of a directory: left alone: " + Os.readlink(path));
            return null;
        } catch (ErrnoException e) {
            if (e.errno == OsConstants.ENOENT || e.errno == OsConstants.ENOTDIR) return null;
            throw new IOException(path + ": " + e.getMessage(), e);
        } finally { if (f != null) try { Os.close(f); } catch (ErrnoException e) { } }
    }

    /** the directory name in this one; null: there is none, or it is a link */
    HeldDir dir(String name) throws IOException { return open(path(name), OsConstants.O_NOFOLLOW); }

    /** as dir, made if there is none */
    HeldDir make(String name) throws IOException {
        try { Os.mkdir(path(name), 0700); }
        catch (ErrnoException e) { if (e.errno != OsConstants.EEXIST) throw new IOException(name + ": " + e.getMessage(), e); }
        return dir(name);
    }

    /** the path of name in this directory, whatever happens to the directory's own */
    String path(String name) { return self + "/" + name; }

    void chmod(int mode) throws IOException {
        try { Os.chmod(self, mode); } catch (ErrnoException e) { throw new IOException(e.getMessage(), e); }
    }

    long inode() throws IOException { return stat().st_ino; }
    private StructStat stat() throws IOException {
        try { return Os.fstat(fd.getFileDescriptor()); } catch (ErrnoException e) { throw new IOException(e.getMessage(), e); }
    }

    /** the names in it; none if it cannot be read */
    String[] list() {
        String[] l = new java.io.File(self).list();
        return l == null ? new String[0] : l;
    }

    /** name with all that is in it */
    void remove(String name) throws IOException { remove(name, 0); }

    private void remove(String name, int depth) throws IOException {
        if (depth > MAX_DEPTH) throw new IOException("directories deeper than " + MAX_DEPTH);
        for (int i = 0; ; i++) try {
            try (HeldDir c = OsConstants.S_ISDIR(Os.lstat(path(name)).st_mode) ? dir(name) : null) { if (c != null) c.clear(depth + 1); }
            unlink(name);
            return;
        } catch (ErrnoException e) {
            if (e.errno == OsConstants.ENOENT) return;
            // another one is in its place meanwhile
            if (i == 100 || e.errno != OsConstants.ENOTEMPTY && e.errno != OsConstants.EEXIST) throw new IOException(name + ": " + e.getMessage(), e);
        }
    }

    /** all that is in it; installd removes as root, so a directory its owner may not read or change (an app's /data/data) is made its owner's first */
    void clear() throws IOException { clear(0); }
    private void clear(int depth) throws IOException {
        int mode = stat().st_mode & 07777;
        if ((mode & 0700) != 0700) chmod(mode | 0700);
        for (String n : list()) remove(n, depth);
        if ((mode & 0700) != 0700) chmod(mode);
    }

    private void unlink(String name) throws ErrnoException, IOException {
        try { Os.remove(path(name)); }
        catch (ErrnoException e) {
            int mode = stat().st_mode & 07777;
            if (e.errno != OsConstants.EACCES || (mode & 0300) == 0300) throw e;
            chmod(mode | 0300);
            try { Os.remove(path(name)); } finally { chmod(mode); }
        }
    }

    interface Visitor { void entry(String name, StructStat stat); }
    /** name and all that is in it */
    void walk(String name, Visitor v) { walk(name, v, 0); }
    private void walk(String name, Visitor v, int depth) {
        try {
            StructStat s = Os.lstat(path(name));
            v.entry(name, s);
            if (!OsConstants.S_ISDIR(s.st_mode) || depth > MAX_DEPTH) return;
            try (HeldDir c = dir(name)) { if (c != null) for (String x : c.list()) c.walk(x, v, depth + 1); }
        } catch (ErrnoException | IOException e) { }   // gone meanwhile
    }

    /** the bytes on disk of name and all that is in it */
    long size(String name) {
        long[] n = {0};
        walk(name, (x, s) -> n[0] += s.st_blocks * 512);
        return n[0];
    }
    /** ... of this directory and all that is in it */
    long total() throws IOException {
        long n = size();
        for (String x : list()) n += size(x);
        return n;
    }
    /** its own bytes on disk */
    long size() throws IOException { return stat().st_blocks * 512; }

    boolean isLink(String name) {
        try { return OsConstants.S_ISLNK(Os.lstat(path(name)).st_mode); } catch (ErrnoException e) { return false; }
    }

    @Override public void close() { try { fd.close(); } catch (IOException e) { } }

    /** d with all that is in it, its directory being the system's; d itself is no link followed */
    static void deleteTree(Path d) throws IOException {
        try (HeldDir p = open(d.toAbsolutePath().getParent().toString(), 0)) { if (p != null) p.remove(d.getFileName().toString()); }
    }

    /** a directory with what is in it; a link (ahl sandbox appzygote) goes with the directory it names */
    static void deleteLinked(Path d) throws IOException {
        try (Place p = place(d, 0)) { if (p != null) p.in.remove(p.name); }
        if (Files.isSymbolicLink(d)) Files.delete(d);
    }

    /** the bytes on disk of d and all that is in it */
    static long size(Path d) throws IOException {
        try (HeldDir p = open(d.toAbsolutePath().getParent().toString(), 0)) { return p == null ? 0 : p.size(d.getFileName().toString()); }
    }
}

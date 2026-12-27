package io.github.jimbambuli.ahl.files;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.database.Cursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import android.system.Os;
import android.system.OsConstants;
import java.io.File;
import java.io.FileNotFoundException;

/** Gives any app a file it opens by path itself, as a file manager's FileProvider does with the shared storage's: content://PACKAGE.give/PATH */
public class Give extends ContentProvider {
    @Override public ParcelFileDescriptor openFile(Uri u, String mode) throws FileNotFoundException { return ParcelFileDescriptor.open(new File(u.getPath()), ParcelFileDescriptor.MODE_READ_ONLY); }
    @Override public boolean onCreate() { return true; }
    @Override public String getType(Uri u) { return "application/octet-stream"; }
    @Override public Cursor query(Uri u, String[] p, String s, String[] a, String o) { return null; }
    @Override public Uri insert(Uri u, ContentValues v) { return null; }
    @Override public int delete(Uri u, String s, String[] a) { return 0; }
    @Override public int update(Uri u, ContentValues v, String s, String[] a) { return 0; }

    /** what this app has of the file the other gives: how long it took, whose view it is, its ends, and what a second open of it by /proc/self/fd/N gives */
    static String take(android.content.Context c, String from, String path) {
        final long t = System.nanoTime();
        try (ParcelFileDescriptor p = c.getContentResolver().openFileDescriptor(Uri.parse("content://" + from + ".give" + path), "r")) {
            final long ms = (System.nanoTime() - t) / 1000000, size = Os.fstat(p.getFileDescriptor()).st_size;
            byte[] a = new byte[4], b = new byte[4];
            Os.pread(p.getFileDescriptor(), a, 0, 4, 0); Os.pread(p.getFileDescriptor(), b, 0, 4, size - 4);
            return "take " + path + " ok size " + size + " ms " + ms + " rdonly " + ((Os.fstatvfs(p.getFileDescriptor()).f_flag & OsConstants.ST_RDONLY) != 0) + " seals " + seals(p)
                    + " ends " + java.util.Arrays.hashCode(a) + " " + java.util.Arrays.hashCode(b) + " read " + again(p, OsConstants.O_RDONLY) + " write " + again(p, OsConstants.O_RDWR) + " gps " + Main.gps(p);
        } catch (Exception e) { return "take " + path + " err " + e; }
    }
    private static int seals(ParcelFileDescriptor p) { try { return Os.fcntlInt(p.getFileDescriptor(), 1034, 0); } catch (Exception e) { return -1; } }   // F_GET_SEALS: a copy in memory has some
    private static String again(ParcelFileDescriptor p, int how) {
        try { Os.close(Os.open("/proc/self/fd/" + p.getFd(), how, 0)); return "ok"; } catch (android.system.ErrnoException e) { return "e" + e.errno; }
    }
}

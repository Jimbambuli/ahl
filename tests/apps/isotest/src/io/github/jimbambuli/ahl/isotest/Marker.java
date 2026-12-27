package io.github.jimbambuli.ahl.isotest;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.database.Cursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import java.io.File;
import java.io.FileNotFoundException;

/** The app's private marker file as a read only descriptor for another app: content://PKG.marker/ns-marker (NsProbe step reopen: as a FileProvider hands one out); ns-gone: a file removed meanwhile; others: Bounds. */
public class Marker extends ContentProvider {
    @Override public boolean onCreate() { return true; }
    @Override public ParcelFileDescriptor openFile(Uri uri, String mode) throws FileNotFoundException {
        if (!"r".equals(mode)) throw new FileNotFoundException("read only");
        if (uri.getPath().equals("/ns-gone")) {   // a file removed once opened: the reader has no path to it (a copy)
            File f = new File(getContext().getFilesDir(), "ns-gone");
            try (java.io.FileOutputStream o = new java.io.FileOutputStream(f)) { o.write("gone".getBytes()); }
            catch (java.io.IOException e) { throw new FileNotFoundException(e.toString()); }
            ParcelFileDescriptor p = ParcelFileDescriptor.open(f, ParcelFileDescriptor.MODE_READ_ONLY);
            f.delete();
            return p;
        }
        if (!uri.getPath().equals("/ns-marker")) try { System.loadLibrary("iso"); return Bounds.provide(getContext().getFilesDir(), uri.getPath().substring(1)); }
            catch (Exception e) { throw new FileNotFoundException(e.toString()); }
        return ParcelFileDescriptor.open(new File(getContext().getFilesDir(), "ns-marker"), ParcelFileDescriptor.MODE_READ_ONLY);
    }
    private static ParcelFileDescriptor kept;   // the provider's end of "socket"
    /** "socket": one end of a socket pair of this process, whose peer the caller asks the kernel for (NsProbe step steal). */
    private static android.os.Bundle socket() throws java.io.IOException {
        ParcelFileDescriptor[] p = ParcelFileDescriptor.createSocketPair();
        kept = p[0];
        // from here on it is as open as a process can make itself
        try { android.system.Os.prctl(4 /* PR_SET_DUMPABLE */, 1, 0, 0, 0); } catch (android.system.ErrnoException e) { System.err.println("NSP FAILED " + e); }
        System.loadLibrary("iso"); System.err.println("NSP provider dumpable " + Try.call(157, 3, 0, 0, 0, 0));
        android.os.Bundle b = new android.os.Bundle();
        b.putParcelable("socket", p[1]);
        return b;
    }
    @Override public android.os.Bundle call(String method, String arg, android.os.Bundle extras) {
        if ("socket".equals(method)) try { return socket(); } catch (java.io.IOException e) { return null; }
        try { return "hold".equals(method) ? Bounds.hold(extras) : null; } catch (android.os.RemoteException e) { return null; }
    }
    @Override public Cursor query(Uri u, String[] p, String s, String[] a, String o) { return null; }
    @Override public String getType(Uri u) { return "text/plain"; }
    @Override public Uri insert(Uri u, ContentValues v) { return null; }
    @Override public int delete(Uri u, String s, String[] a) { return 0; }
    @Override public int update(Uri u, ContentValues v, String s, String[] a) { return 0; }
}

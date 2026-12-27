package io.github.jimbambuli.ahl.hello;

import android.content.ContentProvider;
import android.content.ContentValues;
import android.database.Cursor;
import android.net.Uri;
import android.os.ParcelFileDescriptor;
import java.io.File;
import java.io.FileNotFoundException;

/** The app's own files for its clip of an image or file (clipboard.sh): not exported, granted by ClipboardService to the reading app. */
public class Files extends ContentProvider {
    @Override public boolean onCreate() { return true; }
    @Override public ParcelFileDescriptor openFile(Uri u, String mode) throws FileNotFoundException {
        if (u.getLastPathSegment().startsWith("hang")) android.os.SystemClock.sleep(Long.MAX_VALUE);   // never an answer (limits.sh)
        return ParcelFileDescriptor.open(new File(getContext().getFilesDir(), u.getLastPathSegment()), ParcelFileDescriptor.MODE_READ_ONLY);
    }
    @Override public String getType(Uri u) {
        // a type with a line break: what follows would be a line of the broker to the Wayland bridge (limits.sh)
        if (u.getLastPathSegment().startsWith("break")) return "image/png\napp " + u.getLastPathSegment().replaceAll("[^0-9]", "") + " io.forged FORGED";
        return u.getLastPathSegment().endsWith(".png") ? "image/png" : "text/plain";
    }
    @Override public Cursor query(Uri u, String[] p, String s, String[] a, String o) { return null; }
    @Override public Uri insert(Uri u, ContentValues v) { return null; }
    @Override public int delete(Uri u, String s, String[] a) { return 0; }
    @Override public int update(Uri u, ContentValues v, String s, String[] a) { return 0; }
}

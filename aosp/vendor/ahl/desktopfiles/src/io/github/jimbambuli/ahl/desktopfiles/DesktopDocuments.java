package io.github.jimbambuli.ahl.desktopfiles;

import android.database.Cursor;
import android.database.MatrixCursor;
import android.os.Bundle;
import android.os.CancellationSignal;
import android.os.IBinder;
import android.os.Parcel;
import android.os.ParcelFileDescriptor;
import android.os.RemoteException;
import android.os.ServiceManager;
import android.provider.DocumentsContract.Document;
import android.provider.DocumentsContract.Root;
import android.provider.DocumentsProvider;
import java.io.FileNotFoundException;

/**
 * The files of the desktop the broker holds for apps (document "f:N"). Who may read one, or write one the broker holds
 * writable (a file opened for editing), is the Uri grant the broker made (ContentProvider's permission check before any
 * method here); no roots, nothing to browse. Each document's
 * name, type and file come from the service ahl.app_config ("document", "open"). The desktop's clip with such documents is
 * set by this package (call "clip", for the system alone).
 * What the user picked in the desktop's file dialog (DesktopPicker): a file ("pN"), a folder ("tN:") and what is in it
 * ("tN:REL"), with the grant the picker gave; in a folder also listed, made, deleted and renamed, as in a folder of
 * AOSP's FileSystemProvider (the broker's ahl.DesktopPicks does it on the desktop's file).
 */
public final class DesktopDocuments extends DocumentsProvider {
    private static final String SERVICE = "ahl.app_config";
    private static final String[] ROOT = {Root.COLUMN_ROOT_ID, Root.COLUMN_FLAGS, Root.COLUMN_TITLE, Root.COLUMN_DOCUMENT_ID};
    private static final String[] DOCUMENT = {Document.COLUMN_DOCUMENT_ID, Document.COLUMN_DISPLAY_NAME, Document.COLUMN_MIME_TYPE,
            Document.COLUMN_SIZE, Document.COLUMN_FLAGS, Document.COLUMN_LAST_MODIFIED};

    private static Bundle broker(String method, String id, Bundle extras) throws FileNotFoundException {
        IBinder b = ServiceManager.getService(SERVICE);
        if (b == null) throw new IllegalStateException("no service " + SERVICE);
        Parcel data = Parcel.obtain(), reply = Parcel.obtain();
        try {
            data.writeString(method);
            data.writeString(id);
            data.writeBundle(extras);
            b.transact(IBinder.FIRST_CALL_TRANSACTION, data, reply, 0);
            reply.readException();
            Bundle r = reply.readBundle(DesktopDocuments.class.getClassLoader());
            if (r == null) throw new FileNotFoundException(id);
            return r;
        } catch (RemoteException e) {
            throw e.rethrowAsRuntimeException();
        } finally {
            data.recycle();
            reply.recycle();
        }
    }

    @Override public boolean onCreate() { return true; }

    /** "clip" {clip}, for the system alone (ahl.DesktopClipboard): the desktop's selection with documents of this provider as
     *  the clip, set by this package, their owner: ClipboardService gives the app that reads it this package's grant (the
     *  system's uid may issue none) */
    @Override public Bundle call(String method, String arg, Bundle extras) {
        if (!"clip".equals(method)) return super.call(method, arg, extras);
        if (android.os.Binder.getCallingUid() != android.os.Process.SYSTEM_UID) throw new SecurityException("clip: for the system only");
        android.content.ClipData clip = extras == null ? null : extras.getParcelable("clip", android.content.ClipData.class);
        if (clip == null) throw new IllegalArgumentException("clip: none");
        getContext().getSystemService(android.content.ClipboardManager.class).setPrimaryClip(clip);
        return null;
    }

    @Override public Cursor queryRoots(String[] projection) { return new MatrixCursor(projection != null ? projection : ROOT); }

    private static boolean picked(String id) { return id.startsWith("p") || id.startsWith("t"); }

    private static void add(MatrixCursor c, String id, Bundle d) {
        boolean p = picked(id);
        c.newRow().add(Document.COLUMN_DOCUMENT_ID, id).add(Document.COLUMN_DISPLAY_NAME, d.getString("name"))
                .add(Document.COLUMN_MIME_TYPE, d.getString("type")).add(Document.COLUMN_SIZE, d.getLong("size"))
                .add(Document.COLUMN_FLAGS, p ? d.getInt("flags") : d.getBoolean("writable") ? Document.FLAG_SUPPORTS_WRITE : 0)
                .add(Document.COLUMN_LAST_MODIFIED, p ? d.getLong("modified") : null);
    }

    @Override public Cursor queryDocument(String id, String[] projection) throws FileNotFoundException {
        MatrixCursor c = new MatrixCursor(projection != null ? projection : DOCUMENT);
        add(c, id, broker("document", id, null));
        return c;
    }

    @Override public Cursor queryChildDocuments(String parent, String[] projection, String sortOrder) throws FileNotFoundException {
        if (!parent.startsWith("t")) throw new FileNotFoundException(parent + " is no directory");
        MatrixCursor c = new MatrixCursor(projection != null ? projection : DOCUMENT);
        java.util.ArrayList<Bundle> rows = broker("children", parent, null).getParcelableArrayList("rows", Bundle.class);
        if (rows != null) for (Bundle r : rows) add(c, r.getString("id"), r);
        return c;
    }

    /** a folder's document (tN:REL) is the parent of what is below it */
    @Override public boolean isChildDocument(String parent, String child) {
        if (!parent.startsWith("t") || !child.startsWith("t") || parent.indexOf(':') < 0 || parent.equals(child)) return false;
        return parent.endsWith(":") ? child.startsWith(parent) && child.length() > parent.length() : child.startsWith(parent + "/");
    }

    @Override public String createDocument(String parent, String type, String name) throws FileNotFoundException {
        Bundle m = new Bundle();
        m.putString("type", type);
        m.putString("name", name);
        return broker("create", parent, m).getString("id");
    }

    @Override public void deleteDocument(String id) throws FileNotFoundException {
        broker("delete", id, null);
    }

    @Override public String renameDocument(String id, String name) throws FileNotFoundException {
        Bundle m = new Bundle();
        m.putString("name", name);
        return broker("rename", id, m).getString("id");
    }

    @Override public String getDocumentType(String id) throws FileNotFoundException { return broker("document", id, null).getString("type"); }

    /** the file in that mode: another than "r" only for a writable one (the broker refuses it otherwise) */
    @Override public ParcelFileDescriptor openDocument(String id, String mode, CancellationSignal signal) throws FileNotFoundException {
        Bundle m = new Bundle();
        m.putString("mode", mode);
        ParcelFileDescriptor f = broker("open", id, m).getParcelable("fd", ParcelFileDescriptor.class);
        if (f == null) throw new FileNotFoundException(id);
        return f;
    }
}

package io.github.jimbambuli.ahl.desktopfiles;

import android.app.Activity;
import android.content.Intent;
import android.database.Cursor;
import android.net.ConnectivityManager;
import android.net.Uri;
import android.os.Bundle;
import android.os.IBinder;
import android.os.Parcel;
import android.os.ParcelFileDescriptor;
import android.os.RemoteException;
import android.os.ServiceManager;
import android.provider.OpenableColumns;
import android.util.Log;
import java.util.ArrayList;

/**
 * "Desktop application": a link (VIEW of http, https) or a file (VIEW of a content Uri or a medium's path, SEND of one) in the desktop's
 * program for it. The intent's file is read here, with the rights this target got (the sender's Uri grant, as for any
 * other target of a chooser): without them nothing is opened. The broker hands it to the desktop's OpenURI portal
 * (ahl.app_config "desktop": OpenURI, OpenFile, where the desktop asks which program).
 * The sign-in page of a captive portal (ACTION_CAPTIVE_PORTAL_SIGN_IN, which ConnectivityService starts for the network's
 * monitor, ahl.NetworkStack): the desktop signs in, in its browser (OpenURI); this world has no CaptivePortalLogin.
 */
public final class DesktopOpen extends Activity {
    static final String TAG = "AhlDesktop";
    private static final String SERVICE = "ahl.app_config";
    /** without the punctuation of the sentence it ends */
    private static final java.util.regex.Pattern LINK = java.util.regex.Pattern.compile("https?://\\S*[^\\s.,;:!?\"'»”]");

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        try { open(getIntent()); }
        catch (RuntimeException e) { Log.w(TAG, "desktop open " + getIntent() + ": " + e); }
        finish();
    }

    private void open(Intent i) {
        boolean send = Intent.ACTION_SEND.equals(i.getAction());
        Uri u = send ? i.getParcelableExtra(Intent.EXTRA_STREAM, Uri.class) : i.getData();
        Bundle x = new Bundle();
        if (ConnectivityManager.ACTION_CAPTIVE_PORTAL_SIGN_IN.equals(i.getAction())) {
            String p = i.getStringExtra(ConnectivityManager.EXTRA_CAPTIVE_PORTAL_URL);
            u = p == null ? null : Uri.parse(p);
            Log.i(TAG, "desktop open: sign-in page of a captive portal");
        }
        if (u == null && send) {   // shared text: the first link in it, often after a title
            CharSequence t = i.getCharSequenceExtra(Intent.EXTRA_TEXT);
            java.util.regex.Matcher l = t == null ? null : LINK.matcher(t);
            if (l == null || !l.find()) { Log.w(TAG, "desktop open: nothing to open"); return; }
            u = Uri.parse(l.group());
        }
        if (u == null) { Log.w(TAG, "desktop open: no data"); return; }
        boolean path = "file".equals(u.getScheme());
        if (path && !shared(u)) { Log.w(TAG, "desktop open: not a file of the shared storage"); return; }
        if (path || "content".equals(u.getScheme())) {
            if (!file(this, u, x)) return;
            if (path) x.putString("type", i.getType());   // a resolver knows no type of a path
            Log.i(TAG, "desktop open: file " + x.getString("name"));
            call("desktop", "file", x);
        } else if ("http".equals(u.getScheme()) || "https".equals(u.getScheme())) {
            x.putString("uri", u.toString());
            Log.i(TAG, "desktop open: link " + u.getScheme());
            call("desktop", "link", x);
        } else Log.w(TAG, "desktop open: not a link or a file: " + u.getScheme());
    }

    /** a file: Uri of the shared storage, not of this package's own data */
    private static boolean shared(Uri u) {
        try { return u.getPath() != null && new java.io.File(u.getPath()).getCanonicalPath().startsWith("/storage/"); }
        catch (java.io.IOException e) { return false; }
    }

    /** the file of u, read with this activity's rights, into x: fd (read only), name, type; false if it may not be read */
    static boolean file(Activity a, Uri u, Bundle x) {
        ParcelFileDescriptor f;
        try { f = a.getContentResolver().openFileDescriptor(u, "r"); }
        catch (SecurityException | java.io.FileNotFoundException e) { Log.w(TAG, "desktop open: no access to " + u + ": " + e.getMessage()); return false; }
        if (f == null) { Log.w(TAG, "desktop open: no file " + u); return false; }
        String name = null;
        try (Cursor c = a.getContentResolver().query(u, new String[] {OpenableColumns.DISPLAY_NAME}, null, null, null)) {
            if (c != null && c.moveToFirst()) name = c.getString(0);
        } catch (RuntimeException e) { Log.w(TAG, "desktop open: name of " + u + ": " + e); }
        x.putParcelable("fd", f);
        x.putString("name", name != null ? name : u.getLastPathSegment());
        x.putString("type", a.getContentResolver().getType(u));
        return true;
    }

    /** the broker's service ahl.app_config: METHOD WHAT x */
    static void call(String method, String what, Bundle x) {
        IBinder b = ServiceManager.getService(SERVICE);
        if (b == null) throw new IllegalStateException("no service " + SERVICE);
        Parcel data = Parcel.obtain(), reply = Parcel.obtain();
        try {
            data.writeString(method);
            data.writeString(what);
            data.writeBundle(x);
            b.transact(IBinder.FIRST_CALL_TRANSACTION, data, reply, 0);
            reply.readException();
        } catch (RemoteException e) {
            throw e.rethrowAsRuntimeException();
        } finally {
            data.recycle();
            reply.recycle();
            for (String k : x.keySet()) {   // the descriptors: the broker has its own
                Object v = x.get(k);
                if (v instanceof ParcelFileDescriptor) closeQuietly((ParcelFileDescriptor) v);
                if (v instanceof ArrayList) for (Object o : (ArrayList<?>) v) if (o instanceof ParcelFileDescriptor) closeQuietly((ParcelFileDescriptor) o);
            }
        }
    }
    private static void closeQuietly(ParcelFileDescriptor f) { try { f.close(); } catch (java.io.IOException e) { } }
}

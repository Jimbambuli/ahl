package ahl;

import android.content.ContentProviderClient;
import android.net.Uri;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;

/** Files the desktop's side takes from an app's provider, which may answer late or never: asked on a thread of their own, one at a time for each provider's uid. */
final class ProviderFiles {
    private ProviderFiles() {}

    /** As long as ActivityManagerService waits for a provider to start (CONTENT_PROVIDER_PUBLISH_TIMEOUT) */
    static final int WAIT_MS = 10_000;
    /** Files of one clip or drag, as many descriptors as DesktopBridge takes at once */
    static final int MAX = 64;

    private static final Set<Integer> ASKED = ConcurrentHashMap.newKeySet();

    interface Ask<T> { T of(ContentProviderClient c) throws Exception; }

    private static final class Answer<T> {
        T value;
        Throwable error;
        boolean there, late;
    }

    /** What ask gives, null if not by the uptime end; one that comes later is closed. While a provider still owes an answer it is not asked again. */
    static <T extends AutoCloseable> T by(long end, Uri u, String what, Ask<T> ask) {
        String authority = u.getAuthority();
        android.content.pm.ProviderInfo p = authority == null ? null : SystemServices.ctx.getPackageManager().resolveContentProvider(
                authority.substring(authority.lastIndexOf('@') + 1), 0);
        if (p == null) { D.warn(what + ": " + u + ": no such provider"); return null; }
        int uid = p.applicationInfo.uid;
        if (!ASKED.add(uid)) { D.warn(what + ": " + u + ": its provider still owes an earlier file"); return null; }
        Answer<T> a = new Answer<>();
        Thread t = new Thread(() -> {
            T v = null;
            Throwable e = null;
            // unstable: an app that ends meanwhile is not started again to answer, as ContentResolver.openFileDescriptor would
            try (ContentProviderClient c = SystemServices.ctx.getContentResolver().acquireUnstableContentProviderClient(u)) {
                if (c == null) throw new java.io.FileNotFoundException("its provider does not start");
                v = ask.of(c);
            } catch (Exception | OutOfMemoryError x) { e = x; }
            ASKED.remove(uid);
            synchronized (a) {
                if (!a.late) { a.value = v; a.error = e; a.there = true; a.notifyAll(); return; }
            }
            if (v != null) try { v.close(); } catch (Exception x) { }
        }, "provider file " + uid);
        t.setDaemon(true);
        t.start();
        synchronized (a) {
            try {
                for (long left; !a.there && (left = end - android.os.SystemClock.uptimeMillis()) > 0; ) a.wait(left);
            } catch (InterruptedException e) { }
            if (!a.there) { a.late = true; D.warn(what + ": " + u + ": no answer of its provider in time: without it"); }
            else if (a.error != null) D.warn(what + ": " + u + ": " + a.error);
            return a.value;
        }
    }
}

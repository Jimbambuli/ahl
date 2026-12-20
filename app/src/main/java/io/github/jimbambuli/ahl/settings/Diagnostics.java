package io.github.jimbambuli.ahl.settings;

import android.app.ActivityManager;
import android.app.ApplicationExitInfo;
import android.content.Context;
import android.os.DropBoxManager;
import android.os.IBinder;
import android.os.ParcelFileDescriptor;

import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;

/** What the pages Performance and Troubleshooting read of the system, the way AOSP Settings reads it: the services' dumps
 *  (DUMP), the apps' start and exit records (DUMP), DropBox (READ_DROPBOX_DATA). Blocks. */
final class Diagnostics {
    private Diagnostics() {
    }

    /** A system service by its name (ServiceManager, hidden), or null. */
    static IBinder service(String name) {
        try {
            return (IBinder) Class.forName("android.os.ServiceManager").getMethod("getService", String.class).invoke(null, name);
        } catch (ReflectiveOperationException | RuntimeException e) {
            return null;
        }
    }

    /** The names of the services there are (ServiceManager.listServices, hidden). */
    static String[] services() {
        try {
            return (String[]) Class.forName("android.os.ServiceManager").getMethod("listServices").invoke(null);
        } catch (ReflectiveOperationException | RuntimeException e) {
            return new String[0];
        }
    }

    /** The service's dump with these arguments (as dumpsys NAME ARGS), "" if there is none. */
    static String dump(String name, String... args) {
        IBinder b = service(name);
        if (b == null) return "";
        ParcelFileDescriptor[] p;
        try {
            p = ParcelFileDescriptor.createPipe();
        } catch (IOException e) {
            return "";
        }
        // the service writes while this reads: a pipe holds only 64 kB
        Thread t = new Thread(() -> {
            try {
                b.dump(p[1].getFileDescriptor(), args);
            } catch (android.os.RemoteException | RuntimeException e) {
                android.util.Log.w("Diagnostics", "dump " + name + ": " + e);
            } finally {
                try {
                    p[1].close();
                } catch (IOException e) {
                    // closed
                }
            }
        }, "dump");
        t.start();
        try (InputStream in = new ParcelFileDescriptor.AutoCloseInputStream(p[0])) {
            return new String(in.readAllBytes(), StandardCharsets.UTF_8);
        } catch (IOException e) {
            return "";
        }
    }

    /** The app's crashes and hangs DropBoxManagerService keeps (data_app_crash, data_app_anr, data_app_native_crash), the
     *  newest first. */
    static List<Crash> crashes(Context c, String pkg) {
        List<Crash> l = new ArrayList<>();
        DropBoxManager db = c.getSystemService(DropBoxManager.class);
        if (db == null) return l;
        for (String tag : new String[]{"data_app_crash", "data_app_anr", "data_app_native_crash"}) {
            long t = 0;
            try {
                for (DropBoxManager.Entry e; (e = db.getNextEntry(tag, t)) != null; e.close()) {
                    t = e.getTimeMillis();
                    String s = e.getText(256 << 10);
                    if (s != null && s.contains("\nPackage: " + pkg + " v")) l.add(new Crash(tag, t, s));
                }
            } catch (SecurityException e) {
                android.util.Log.w("Diagnostics", "DropBox: " + e);   // READ_DROPBOX_DATA not granted
                return l;
            }
        }
        l.sort((a, b) -> Long.compare(b.time, a.time));
        return l;
    }

    /** An entry of DropBox: its kind (tag), time and text (the header lines, then the stack). */
    static final class Crash {
        final String tag, text;
        final long time;

        Crash(String tag, long time, String text) {
            this.tag = tag;
            this.time = time;
            this.text = text;
        }

        boolean hang() {
            return tag.endsWith("anr");
        }

        /** The line that says what happened: the exception (Java), the signal (native), the reason (hang). */
        String what() {
            String[] lines = text.split("\n");
            for (String l : lines) if (l.startsWith("Subject: ")) return l.substring(9);
            for (String l : lines) if (l.startsWith("signal ")) return l;
            int body = text.indexOf("\n\n");   // after the header: the exception
            if (body < 0) return tag;
            String b = text.substring(body + 2).trim();
            int nl = b.indexOf('\n');
            return nl < 0 ? b : b.substring(0, nl);
        }
    }

    /** The app's process exits ActivityManagerService recorded (DUMP for another app's), the newest first. */
    static List<ApplicationExitInfo> exits(Context c, String pkg) {
        try {
            return c.getSystemService(ActivityManager.class).getHistoricalProcessExitReasons(pkg, 0, 50);
        } catch (RuntimeException e) {
            return new ArrayList<>();
        }
    }

    /** The app's starts ActivityManagerService recorded, the newest first: getExternalHistoricalProcessStartReasons (a
     *  system API, DUMP), as dumpsys activity start-info reads them. */
    @SuppressWarnings("unchecked")
    static List<android.app.ApplicationStartInfo> starts(Context c, String pkg) {
        try {
            ActivityManager am = c.getSystemService(ActivityManager.class);
            return (List<android.app.ApplicationStartInfo>) am.getClass()
                    .getMethod("getExternalHistoricalProcessStartReasons", String.class, int.class).invoke(am, pkg, 20);
        } catch (ReflectiveOperationException | RuntimeException e) {
            return new ArrayList<>();
        }
    }
}

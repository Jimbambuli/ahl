package io.github.jimbambuli.ahl.settings;

import android.content.ContentResolver;
import android.net.Uri;
import android.os.Bundle;

/** The per-app settings and menu entries that Android has no place for: the system's content provider keeps them and
 *  takes them over at the app's next start (only for this app and the shell). Blocks. */
final class AppSettingsStore {
    private static final Uri PROVIDER = Uri.parse("content://io.github.jimbambuli.ahl.appconfig");
    private final ContentResolver resolver;

    AppSettingsStore(ContentResolver resolver) {
        this.resolver = resolver;
    }

    /** null: not here (an Android that has no such provider, or the app is gone). */
    AppSettings get(String pkg) {
        Bundle b = call("get", pkg, null);
        if (b == null) return null;
        return new AppSettings(b.getString("mouse") != null,
                !"0".equals(b.getString("gestures")),
                (Boolean) b.get("menu_entry"), b.getBoolean("preparing"), b.getString("bar"), b.getString("backswipe") != null,
                b.getString("backkey"), b.getString("window"), "1".equals(b.getString("fullscreen")),
                !"off".equals(b.getString("remember")), !"off".equals(b.getString("place")));
    }

    /** value null: the default. */
    void put(String pkg, String key, String value) {
        Bundle b = new Bundle();
        b.putString(key, value);
        call("put", pkg, b);
    }

    /** value null: the default; false if the runtime refused the value (the Back shortcut AOSP reserves or another has). */
    boolean set(String pkg, String key, String value) {
        Bundle b = new Bundle();
        b.putString(key, value);
        try {
            resolver.call(PROVIDER, "put", pkg, b);
            return true;
        } catch (IllegalArgumentException | SecurityException e) {
            return false;
        }
    }

    /** The Android services are kept ready, also with nothing to do (they start with the desktop session); null: not here. */
    Boolean background(String starter) {
        Bundle b = call("get", starter, null);
        return b == null ? null : (Boolean) (b.getString("background") != null);
    }

    /** AHL's entry in the desktop's autostart (the broker's, while alarms or jobs wait): entry (it stands), refused (the
     *  desktop said no), none; null: not known (an older runtime, or not here). */
    String autostart(String starter) {
        Bundle b = call("get", starter, null);
        return b == null ? null : b.getString("autostart");
    }

    /** Empties the app's cache (the broker does, the call needs the system's signature); false: not here (an older runtime). */
    boolean clearCache(String pkg) {
        try {
            resolver.call(PROVIDER, "clearcache", pkg, null);
            return true;
        } catch (IllegalArgumentException | SecurityException | UnsupportedOperationException e) {
            return false;
        }
    }

    /** The folder where AHL keeps the world's data on the desktop (the broker's AHL_HOME); null: not known (an older runtime). */
    String dataDir(String starter) {
        Bundle b = call("get", starter, null);
        return b == null ? null : b.getString("data_dir");
    }

    /** Android's screen lock (the broker's DesktopKey): "state" desktop, recover, own, none, waiting; "code" the recovery code
     *  while the desktop's keyring has it; null: not known (an older runtime, or not here). */
    Bundle desktopKey(String starter) {
        return call("desktopkey", starter, null);
    }

    /** The desktop's last values the world took: "dark" ("1", "0", empty: none yet) and "scale" (in 1/120); null: not known (an older runtime). */
    Bundle desktopDisplay(String starter) {
        return call("display", starter, null);
    }

    /** «Verbose logs»: everything logged; null: not known (an older runtime, or not here). */
    Boolean verboseLogs(String starter) {
        Bundle b = call("get", starter, null);
        return b == null || !b.containsKey("logs") ? null : (Boolean) "verbose".equals(b.getString("logs"));
    }

    void verboseLogs(String starter, boolean on) {
        put(starter, "logs", on ? "verbose" : null);
    }

    /** The splash screen while the world starts (ahl reads it before the start); null: not known (an older runtime). */
    Boolean splash(String starter) {
        Bundle b = call("get", starter, null);
        return b == null || !b.containsKey("splash") ? null : (Boolean) !"off".equals(b.getString("splash"));
    }

    void splash(String starter, boolean on) {
        put(starter, "splash", on ? null : "off");
    }

    void background(String starter, boolean on) {
        put(starter, "background", on ? "1" : null);
    }

    /** A shared folder of Android that can be the desktop's (Download, Documents, Pictures, Music, Movies). */
    static final class Folder {
        final String key;        // the starter's setting: downloads, documents, pictures, music, videos
        final boolean on;        // the desktop's folder from the next start of Android
        final String shown;      // the desktop's folder Android shows now; null: its own
        final String desktop;    // the desktop's folder at Android's start; null: none
        Folder(String key, boolean on, String shown, String desktop) { this.key = key; this.on = on; this.shown = shown; this.desktop = desktop; }
    }

    /** The folders the runtime offers (an older one only Download and Documents); null: not known (not here). */
    Folder[] folders(String starter) {
        Bundle b = call("get", starter, null);
        if (b == null || !b.containsKey("downloads")) return null;
        String[] keys = b.containsKey("videos") ? new String[] {"downloads", "documents", "pictures", "music", "videos"} : new String[] {"downloads", "documents"};
        Folder[] f = new Folder[keys.length];
        for (int i = 0; i < keys.length; i++)
            f[i] = new Folder(keys[i], b.getString(keys[i]) == null, b.getString("shown_" + keys[i]), b.getString("desktop_" + keys[i]));
        return f;
    }

    void folder(String starter, String key, boolean on) {
        put(starter, key, on ? null : "off");
    }

    /** Adds or removes the menu entry; whether there is one then (null: the desktop asks the user, or it is not known). */
    Boolean menu(String pkg, boolean on) {
        Bundle b = new Bundle();
        b.putBoolean("on", on);
        Bundle r = call("menu", pkg, b);
        return r == null ? null : (Boolean) r.get("menu_entry");
    }

    /** The self-test at the start (PZ I7): what the world runs without (sound, gpu, portal, isolated); null: not known. */
    java.util.List<String> limits(String starter) {
        Bundle r = call("selftest", starter, null);
        return r == null ? null : r.getStringArrayList("limits");
    }

    /** The service manager's services as the system lists them (an app lists only those its domain may find); null: not known. */
    String[] services(String starter) {
        Bundle r = call("selftest", starter, null);
        return r == null ? null : r.getStringArray("services");
    }

    /** The error report of the app (of the world alone: the starter's package) as the broker makes it: a zip of the
     *  recordings' format; null: none. */
    byte[] report(String pkg) {
        Bundle r = call("report", pkg, null);
        android.os.ParcelFileDescriptor fd = r == null ? null : r.getParcelable("fd", android.os.ParcelFileDescriptor.class);
        if (fd == null) return null;
        try (java.io.InputStream in = new android.os.ParcelFileDescriptor.AutoCloseInputStream(fd)) {   // a pipe: the reply has no room for it
            return in.readAllBytes();
        } catch (java.io.IOException e) {
            return null;
        }
    }

    /** The starter's file saved by the broker where the user picks it in the desktop's file dialog; the answer (what 0
     *  saved, 1 cancelled, 2 failed) goes to answer. false: not here. */
    boolean save(String starter, byte[] data, String name, String title, android.os.Messenger answer) {
        android.os.ParcelFileDescriptor[] p;
        try {
            p = android.os.ParcelFileDescriptor.createPipe();
        } catch (java.io.IOException e) {
            return false;
        }
        Thread w = new Thread(() -> {
            try (java.io.OutputStream o = new android.os.ParcelFileDescriptor.AutoCloseOutputStream(p[1])) {
                o.write(data);
            } catch (java.io.IOException e) {
                // the broker stopped reading
            }
        }, "save");
        w.start();
        Bundle b = new Bundle();
        b.putParcelable("fd", p[0]);
        b.putString("name", name);
        b.putString("title", title);
        b.putParcelable("messenger", answer);
        try {
            resolver.call(PROVIDER, "save", starter, b);
            return true;
        } catch (IllegalArgumentException | SecurityException e) {
            return false;
        } finally {
            try {
                p[0].close();
            } catch (java.io.IOException e) {
                // closed
            }
        }
    }

    /** What only the world knows of the app's performance (ahl.Performance); null: not here. */
    Bundle perf(String pkg) {
        return call("perf", pkg, null);
    }

    /** The app's log from the byte from on (from < 0: its end): "text" and the next one, "next"; null: not here. */
    Bundle log(String pkg, long from) {
        Bundle b = new Bundle();
        b.putLong("from", from);
        return call("log", pkg, b);
    }

    /** Restarts the world (clear: its caches go before); false: not here. */
    boolean restart(String starter, boolean clear) {
        Bundle b = new Bundle();
        b.putBoolean("clear", clear);
        try {
            resolver.call(PROVIDER, "restart", starter, b);
            return true;
        } catch (IllegalArgumentException | SecurityException e) {
            return false;
        }
    }

    /** The place for the location (only this app may ask); null: not here. */
    LocationState location() {
        Bundle r = call("location", "get", null);
        return r == null ? null : LocationState.from(r);
    }

    /** Changes the place: only the keys in changes (latitude+longitude, accuracy, altitude, mode; clear removes the
     *  place and sets the mode desktop). The place then; null: not here, or the broker refused a value. */
    LocationState location(Bundle changes) {
        Bundle r = call("location", "put", changes);
        return r == null ? null : LocationState.from(r);
    }

    /** Has the broker send its locations to «to» every interval ms (Message what 1: a location, 2: none now); to null: no more.
     *  false: not here. */
    boolean watchLocation(android.os.Messenger to, long interval) {
        Bundle b = new Bundle();
        if (to != null) {
            b.putParcelable("messenger", to);
            b.putLong("interval", interval);
        }
        return call("location", "watch", b) != null || to == null;
    }

    private Bundle call(String method, String pkg, Bundle args) {
        try {
            return resolver.call(PROVIDER, method, pkg, args);
        } catch (IllegalArgumentException | SecurityException e) {
            return null;
        }
    }
}

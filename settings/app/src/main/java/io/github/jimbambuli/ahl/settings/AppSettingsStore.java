package io.github.jimbambuli.ahl.settings;

import android.content.ContentResolver;
import android.database.ContentObserver;
import android.net.Uri;
import android.os.Bundle;

/** Per-app settings and menu entries Android has no place for: the system's content provider keeps them (this app and the shell only). Blocks. */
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
        return new AppSettings(b.getBoolean("mouse_touch"),
                !"0".equals(b.getString("gestures")),
                (Boolean) b.get("menu_entry"), b.getBoolean("preparing"), b.getString("bar"), b.getString("backswipe") != null,
                b.getString("backkey"), "1".equals(b.getString("fullscreen")),
                !"off".equals(b.getString("remember")), !"off".equals(b.getString("place")), window(b),
                b.getString("computer") == null ? null : (Boolean) "1".equals(b.getString("computer")));
    }

    /** All of the app's values by their key; null: not here. */
    Bundle all(String pkg) {
        return call("get", pkg, null);
    }

    /** The graphics cards the app may draw with: "ids", "names", and "world", the id of the desktop's; empty where there is no choice, null: not here. The drivers are asked: it takes a while. */
    Bundle cards(String pkg) {
        return call("cards", pkg, null);
    }

    private static AppSettings.Window window(Bundle b) {
        int[] start = b.getIntArray("start");
        return start == null ? null : new AppSettings.Window(start, b.getIntArray("least"), b.getIntArray("most"), b.getIntArray("screen"),
                b.getBoolean("sized"), b.getBoolean("placed"));
    }

    /** The size of the app's next window, in the screen's pixels. */
    void size(String pkg, int width, int height) {
        Bundle b = new Bundle();
        b.putInt("width", width);
        b.putInt("height", height);
        call("size", pkg, b);
    }

    /** Tells o each change of an app's settings, also those the system makes (a window that closes), until it is unregistered. */
    void watch(ContentObserver o) {
        resolver.registerContentObserver(PROVIDER, true, o);
    }

    void unwatch(ContentObserver o) {
        resolver.unregisterContentObserver(o);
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

    /** How long AHL goes on without an open app: seconds or BackgroundTime.ALWAYS; null: not here. */
    String background(String starter) {
        Bundle b = call("get", starter, null);
        return b == null ? null : b.getString("background");
    }

    /** AHL's desktop autostart entry: entry, refused, none; null: not known. */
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

    /** Android's screen lock (broker's DesktopKey): "state" desktop, recover, own, none, waiting; "code" the recovery code while the keyring has it; null: not known. */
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

    void background(String starter, String time) {
        put(starter, "background", time);
    }

    /** The desktop session starts AHL (then it always goes on, too); null: not known (an older runtime). */
    Boolean boot(String starter) {
        Bundle b = call("get", starter, null);
        return b == null || !b.containsKey("boot") ? null : (Boolean) "1".equals(b.getString("boot"));
    }

    void boot(String starter, boolean on) {
        put(starter, "boot", on ? "1" : "0");
    }

    /** A shared folder of Android that can be the desktop's (Download, Documents, Pictures, Music, Movies). */
    static final class Folder {
        final String key;        // the starter's setting: downloads, documents, pictures, music, videos
        final boolean on;        // the desktop's folder from the next start of Android
        final String shown;      // the desktop's folder Android shows now; null: its own
        final String desktop;    // the desktop's folder at Android's start; null: none
        final boolean refused;   // the desktop's is not shared, whatever the setting: the home or AHL's data are in it
        Folder(String key, boolean on, String shown, String desktop, boolean refused) { this.key = key; this.on = on; this.shown = shown; this.desktop = desktop; this.refused = refused; }
    }

    /** The folders the runtime offers (an older one only Download and Documents); null: not known (not here). */
    Folder[] folders(String starter) {
        Bundle b = call("get", starter, null);
        if (b == null || !b.containsKey("downloads")) return null;
        String[] keys = b.containsKey("videos") ? new String[] {"downloads", "documents", "pictures", "music", "videos"} : new String[] {"downloads", "documents"};
        Folder[] f = new Folder[keys.length];
        for (int i = 0; i < keys.length; i++)
            f[i] = new Folder(keys[i], b.getString(keys[i]) == null, b.getString("shown_" + keys[i]), b.getString("desktop_" + keys[i]), b.getBoolean("refused_" + keys[i]));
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

    /** Self-test at start: what the world runs without (sound, gpu, portal, isolated); null: not known. */
    java.util.List<String> limits(String starter) {
        Bundle r = call("selftest", starter, null);
        return r == null ? null : r.getStringArrayList("limits");
    }

    /** The service manager's services as the system lists them (an app lists only those its domain may find); null: not known. */
    String[] services(String starter) {
        Bundle r = call("selftest", starter, null);
        return r == null ? null : r.getStringArray("services");
    }

    /** The app's error report as the broker makes it (a zip); null: none. */
    byte[] report(String pkg) {
        Bundle r = call("report", pkg, null);
        android.os.ParcelFileDescriptor fd = r == null ? null : r.getParcelable("fd", android.os.ParcelFileDescriptor.class);
        if (fd == null) return null;
        try (java.io.InputStream in = new android.os.ParcelFileDescriptor.AutoCloseInputStream(fd)) {  // a pipe: the reply has no room for it
            return in.readAllBytes();
        } catch (java.io.IOException e) {
            return null;
        }
    }

    /** Has the broker save the starter's file where the user picks it; the answer (0 saved, 1 cancelled, 2 failed) goes to answer. false: not here. */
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

    /** The game's mode, changed first by the values of change unless that is null; empty: no game; null: not here. */
    Bundle game(String pkg, Bundle change) {
        return call("game", pkg, change);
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

    /** AHL's own updates: "possible", "often" (daily, weekly, monthly; null: never) and what the update program says ("state", "why", "checked" ...); null: not here. */
    Bundle updates(String starter) {
        return call("updates", starter, null);
    }

    /** what: check, load or cancel; the answer comes with updates(). */
    void updates(String starter, String what) {
        Bundle b = new Bundle();
        b.putString("do", what);
        try {
            resolver.call(PROVIDER, "updates", starter, b);
        } catch (IllegalArgumentException | IllegalStateException | SecurityException e) {
            android.util.Log.w("ahl", "updates: " + what, e);
        }
    }

    /** Why AHL runs now, a line each ("why"), and the names of the other running apps ("apps"); null: not known (an older runtime). */
    Bundle life(String starter) {
        return call("life", starter, null);
    }

    /** Ends AHL and its apps, as `ahl stop`; false: not here. */
    boolean quit(String starter) {
        try {
            resolver.call(PROVIDER, "quit", starter, null);
            return true;
        } catch (IllegalArgumentException | SecurityException e) {
            return false;
        }
    }

    /** Ends AHL and takes it off the desktop, with data the apps and their data too; false: not here. */
    boolean uninstall(String starter, boolean data) {
        Bundle b = new Bundle();
        b.putString("uninstall", data ? "purge" : "keep");
        try {
            resolver.call(PROVIDER, "quit", starter, b);
            return true;
        } catch (IllegalArgumentException | IllegalStateException | SecurityException e) {
            return false;
        }
    }

    /** AHL's icon in the desktop's system tray; null: the desktop has none (or an older runtime). */
    Boolean tray(String starter) {
        Bundle b = call("get", starter, null);
        return b == null || !b.getBoolean("tray_there") ? null : (Boolean) !"off".equals(b.getString("tray"));
    }

    void tray(String starter, boolean on) {
        put(starter, "tray", on ? null : "off");
    }

    /** Android's daily list of certificate logs from Google (Certificate Transparency); null: not known (an older runtime). */
    Boolean certificateList(String starter) {
        Bundle b = call("get", starter, null);
        return b == null || !b.containsKey("ctlist") ? null : (Boolean) !"off".equals(b.getString("ctlist"));
    }

    void certificateList(String starter, boolean on) {
        put(starter, "ctlist", on ? null : "off");
    }

    /** The computer wakes for an alarm clock; null: nothing here can wake it. */
    Boolean wake(String starter) {
        Bundle b = call("get", starter, null);
        return b == null || !b.containsKey("wake") ? null : (Boolean) "on".equals(b.getString("wake"));
    }

    void wake(String starter, boolean on) {
        put(starter, "wake", on ? "on" : "off");
    }

    /** Apps the desktop does not show are stopped, as on a device; the default is the device's. null: not here. */
    Boolean pauseHidden(String starter) {
        Bundle b = call("get", starter, null);
        return b == null || !b.containsKey("pausehidden") ? null : (Boolean) "on".equals(b.getString("pausehidden"));
    }

    void pauseHidden(String starter, boolean on) {
        put(starter, "pausehidden", on ? "on" : "off");
    }

    /** A sandbox kept ready for the next app's start; null: not here. */
    Boolean reserve(String starter) {
        Bundle b = call("get", starter, null);
        return b == null || !b.containsKey("reserve") ? null : (Boolean) "on".equals(b.getString("reserve"));
    }

    void reserve(String starter, boolean on) {
        put(starter, "reserve", on ? "on" : "off");
    }

    /** The place for the location (only this app may ask); null: not here. */
    LocationState location() {
        Bundle r = call("location", "get", null);
        return r == null ? null : LocationState.from(r);
    }

    /** Changes the place: only the keys in changes (clear removes it and sets mode desktop). The place then; null: not here, or a value refused. */
    LocationState location(Bundle changes) {
        Bundle r = call("location", "put", changes);
        return r == null ? null : LocationState.from(r);
    }

    /** Has the broker send its locations to «to» every interval ms (what 1: a location, 2: none now); to null stops. false: not here. */
    boolean watchLocation(android.os.Messenger to, long interval) {
        Bundle b = new Bundle();
        if (to != null) {
            b.putParcelable("messenger", to);
            b.putLong("interval", interval);
        }
        return call("location", "watch", b) != null || to == null;
    }

    /** Does this computer suit AHL? A head, then a line per point (CheckPage); none: not known. Blocks for seconds. */
    String[] check(String starter) {
        Bundle r = call("check", starter, null);
        String[] l = r == null ? null : r.getStringArray("lines");
        return l == null ? new String[0] : l;
    }

    /** The last backup's or restore's outcome ("what", "state", "why", "time" ...) and the data kept by restores ("earliers", "sizes"); null: not here. */
    Bundle backup(String starter) {
        return call("backup", starter, null);
    }

    /** The desktop's dialog for the backup's file: the answer (0 picked, with "path" and what the file says of itself; 1 cancelled, 2 no dialog) goes to answer. false: not here. */
    boolean backupPick(String starter, boolean restore, String name, String title, android.os.Messenger answer) {
        Bundle b = new Bundle();
        b.putString("do", "pick");
        b.putBoolean("restore", restore);
        b.putString("name", name);
        b.putString("title", title);
        b.putParcelable("messenger", answer);
        return backup(starter, b);
    }

    /** Ends AHL for the backup or the restore; it starts again by itself. */
    boolean backupStart(String starter, boolean restore, boolean data, String path) {
        Bundle b = new Bundle();
        b.putString("do", "start");
        b.putBoolean("restore", restore);
        b.putBoolean("data", data);
        b.putString("path", path);
        return backup(starter, b);
    }

    boolean backupDelete(String starter, String earlier) {
        Bundle b = new Bundle();
        b.putString("do", "delete");
        b.putString("earlier", earlier);
        return backup(starter, b);
    }

    private boolean backup(String starter, Bundle b) {
        try {
            resolver.call(PROVIDER, "backup", starter, b);
            return true;
        } catch (IllegalArgumentException | IllegalStateException | SecurityException e) {
            android.util.Log.w("ahl", "backup: " + b.getString("do"), e);
            return false;
        }
    }

    private Bundle call(String method, String pkg, Bundle args) {
        try {
            return resolver.call(PROVIDER, method, pkg, args);
        } catch (IllegalArgumentException | SecurityException e) {
            return null;
        }
    }
}

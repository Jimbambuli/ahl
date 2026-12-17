package io.github.jimbambuli.apkstarter;

import android.content.ContentResolver;
import android.net.Uri;
import android.os.Bundle;

/** The per-app settings and menu entries that Android has no place for: the system's content provider keeps them and
 *  takes them over at the app's next start (only for this app and the shell). Blocks. */
final class AppSettingsStore {
    private static final Uri PROVIDER = Uri.parse("content://io.github.jimbambuli.apkstarter.config");
    private final ContentResolver resolver;

    AppSettingsStore(ContentResolver resolver) {
        this.resolver = resolver;
    }

    /** null: not here (an Android that has no such provider, or the app is gone). */
    AppSettings get(String pkg) {
        Bundle b = call("get", pkg, null);
        if (b == null) return null;
        String sdk = b.getString("sdk");
        return new AppSettings(sdk == null ? 0 : Integer.parseInt(sdk), b.getString("mouse") != null,
                (Boolean) b.get("menu_entry"), b.getBoolean("preparing"), b.getString("bar"), b.getString("backswipe") != null,
                b.getString("backkey"));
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

    void background(String starter, boolean on) {
        put(starter, "background", on ? "1" : null);
    }

    /** Adds or removes the menu entry; whether there is one then (null: the desktop asks the user, or it is not known). */
    Boolean menu(String pkg, boolean on) {
        Bundle b = new Bundle();
        b.putBoolean("on", on);
        Bundle r = call("menu", pkg, b);
        return r == null ? null : (Boolean) r.get("menu_entry");
    }

    /** Clears the app's cache as the system's settings do (PackageManager.deleteApplicationCacheFiles serves only the
     *  platform's own apps: the system's provider does it for the starter); null: not here. */
    Boolean clearCache(String pkg) {
        Bundle r = call("clearcache", pkg, null);
        return r == null ? null : r.getBoolean("cleared");
    }

    /** The app's permission groups as PermissionController shows them on its page of the app, where the user changes them
     *  (Location, Camera …; not every group of a permission the app asks for: Files of an app for Android 11 and later is
     *  none), in its order: label -> allowed. PermissionController answers only the system (GET_RUNTIME_PERMISSIONS): the
     *  system's provider asks it for the starter. null: not here. */
    java.util.Map<String, Boolean> permissions(String pkg) {
        Bundle r = call("permissions", pkg, null);
        java.util.List<String> groups = r == null ? null : r.getStringArrayList("groups"), granted = r == null ? null : r.getStringArrayList("granted");
        if (groups == null || granted == null) return null;
        java.util.Map<String, Boolean> out = new java.util.LinkedHashMap<>();
        for (String g : groups) out.put(g, granted.contains(g));
        return out;
    }

    /** The self-test at the start (PZ I7): what the world runs without (sound, gpu, portal, isolated); null: not known. */
    java.util.List<String> limits(String starter) {
        Bundle r = call("selftest", starter, null);
        return r == null ? null : r.getStringArrayList("limits");
    }

    /** The error report (PZ I6) as the broker writes it, shown to the user before it is saved; null: none. */
    String report(String starter) {
        Bundle r = call("report", starter, null);
        android.os.ParcelFileDescriptor fd = r == null ? null : r.getParcelable("fd", android.os.ParcelFileDescriptor.class);
        if (fd == null) return null;
        try (java.io.InputStream in = new android.os.ParcelFileDescriptor.AutoCloseInputStream(fd)) {   // a pipe: the reply has no room for it
            return new String(in.readAllBytes(), java.nio.charset.StandardCharsets.UTF_8);
        } catch (java.io.IOException e) {
            return null;
        }
    }

    /** What an app that may not install by itself wants to install: package, label, version, installer; null: nothing. */
    Bundle session(int id) {
        Bundle b = new Bundle();
        b.putInt("id", id);
        return call("session", null, b);
    }

    private Bundle call(String method, String pkg, Bundle args) {
        try {
            return resolver.call(PROVIDER, method, pkg, args);
        } catch (IllegalArgumentException | SecurityException e) {
            return null;
        }
    }
}

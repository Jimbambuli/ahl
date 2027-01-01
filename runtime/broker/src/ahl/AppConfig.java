package ahl;

import android.os.Binder;
import android.os.Bundle;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.ConcurrentHashMap;

/** The starter's settings of one app and its desktop entry, kept in /data/system/app-config ("PACKAGE KEY VALUE") and taken over when the app's process starts next. */
final class AppConfig {
    static java.util.ArrayList<String> limits(android.content.pm.PackageManager pm) {
        java.util.ArrayList<String> l = new java.util.ArrayList<>();
        if (!there(System.getenv("AHL_PIPEWIRE")) && !there(System.getenv("AHL_PULSE"))) l.add("sound");
        // (the version: a card without ETC2 textures has no level)
        if (!pm.hasSystemFeature(android.content.pm.PackageManager.FEATURE_VULKAN_HARDWARE_VERSION)) l.add("gpu");
        if (android.os.SystemProperties.get("ro.ahl.isolated_protection").startsWith("reduced")) l.add("isolated");
        if (android.os.SystemProperties.get("ro.ahl.sys_view").startsWith("reduced")) l.add("apps");
        return l;
    }
    private static boolean there(String socket) { return socket != null && !socket.isEmpty() && new java.io.File(socket).exists(); }

    static final String AUTH = "io.github.jimbambuli.ahl.appconfig", STARTER = "io.github.jimbambuli.ahl.settings";
    static final String DESKTOP_FILES = "io.github.jimbambuli.ahl.desktopfiles", DOCUMENTS = "io.github.jimbambuli.ahl.desktopfiles.documents";
    private static final Path FILE = Paths.get("/data/system/app-config");
    private static Map<String, String> all;
    private static final Map<String, String> ONCE = new ConcurrentHashMap<>();

    private static synchronized Map<String, String> all() {
        if (all != null) return all;
        String s;
        try { s = Stored.read(FILE.toFile()); }
        catch (IOException e) { D.warn("broker: " + FILE + " not read: " + e); return new TreeMap<>(); }   // the next one tries again; until then nothing is written (save)
        all = new TreeMap<>();
        if (s != null) for (String l : s.split("\n")) { String[] f = l.split(" ", 3); if (f.length == 3) all.put(f[0] + " " + f[1], f[2]); }
        if (all.keySet().removeIf(k -> k.endsWith(" sdk")) | sizes(all) | all.replace(STARTER + " background", "1", "always")) save();   // ("1": an older version's switch)
        return all;
    }
    /** A phone's or tablet's screen of an older version (key window) becomes the window's size. */
    private static boolean sizes(Map<String, String> all) {
        Map<String, String> old = Map.of("phone", "412x732", "phone-land", "732x412", "tablet", "1280x800", "tablet-port", "800x1280");
        boolean any = false;
        for (String k : new java.util.ArrayList<>(all.keySet())) if (k.endsWith(" window")) {
            String size = old.get(all.remove(k));
            if (size != null) all.put(k.replace(" window", " size"), size);
            any = true;
        }
        return any;
    }
    static synchronized String get(String pkg, String key) {
        String o = ONCE.get(pkg + " " + key);
        return o != null ? o : all().get(pkg + " " + key);
    }
    static void put(String pkg, String key, String value) {
        String k = pkg + " " + key;
        synchronized (AppConfig.class) {
            if (java.util.Objects.equals(value == null ? all().remove(k) : all().put(k, value), value)) return;
            save();
        }
        changed(pkg);   // without the lock: WindowManager's threads take it under theirs
    }
    /** Tells AHL Settings' open page (its ContentObserver) that a setting of pkg (null: something of the desktop) is another one. */
    static void changed(String pkg) {
        android.content.Context ctx = SystemServices.ctx;
        if (ctx == null) return;
        long id = Binder.clearCallingIdentity();
        try { ctx.getContentResolver().notifyChange(android.net.Uri.parse("content://" + AUTH + (pkg == null ? "" : "/" + pkg)), null); }
        catch (RuntimeException e) { D.warn("app config: changed " + pkg + ": " + e); }   // (the content service is not there yet)
        finally { Binder.restoreCallingIdentity(id); }
    }
    static synchronized void forget(String pkg) { if (all().keySet().removeIf(k -> k.startsWith(pkg + " "))) save(); }
    /** The packages for which key has value. */
    static synchronized java.util.List<String> having(String key, String value) {
        java.util.List<String> r = new java.util.ArrayList<>();
        for (Map.Entry<String, String> e : all().entrySet()) if (e.getKey().endsWith(" " + key) && e.getValue().equals(value)) r.add(e.getKey().substring(0, e.getKey().indexOf(' ')));
        return r;
    }
    private static boolean inet(android.content.pm.ApplicationInfo a) {
        return SystemServices.ctx.getPackageManager().checkPermission(android.Manifest.permission.INTERNET, a.packageName) == android.content.pm.PackageManager.PERMISSION_GRANTED;
    }
    private static void save() {
        if (all == null) { D.warn("broker: " + FILE + " not written: it could not be read"); return; }
        StringBuilder sb = new StringBuilder();
        for (Map.Entry<String, String> e : all.entrySet()) sb.append(e.getKey()).append(' ').append(e.getValue()).append('\n');
        try { Stored.write(FILE.toFile(), sb.toString()); }
        catch (IOException e) { D.warn("broker: " + FILE + " not written: " + e); }
    }

    static String recording(String pkg) {
        String v = get(pkg, "debug");
        ONCE.remove(pkg + " debug");
        return v;
    }

    /** The window bar of pkg's windows: its own, else the starter's default, else the desktop's (system). */
    static String bar(String pkg) {
        String own = ownBar(pkg), all = ownBar(STARTER);
        return own != null ? own : all != null ? all : "system";
    }
    private static String ownBar(String pkg) {
        String v = get(pkg, "bar");
        return "back".equals(v) || "system".equals(v) || "nav".equals(v) ? v : null;
    }

    /** The left mouse button is a finger to pkg: the user's choice, else for a game. */
    static boolean mouseAsTouch(String pkg) {
        String own = get(pkg, "mouse");
        if (own != null) return own.equals("1");
        android.content.pm.ApplicationInfo a = info(SystemServices.ctx.getPackageManager(), pkg);
        if (a == null) return false;
        if (a.category == android.content.pm.ApplicationInfo.CATEGORY_GAME || (a.flags & android.content.pm.ApplicationInfo.FLAG_IS_GAME) != 0) return true;
        return a.category == android.content.pm.ApplicationInfo.CATEGORY_UNDEFINED && ENGINES.computeIfAbsent(a.sourceDir, d -> gameEngine(a));
    }
    private static final Map<String, Boolean> ENGINES = new ConcurrentHashMap<>();   // by the base APK's path, another one after each update
    private static final java.util.regex.Pattern ENGINE = java.util.regex.Pattern.compile("lib/[^/]+/lib(unity|UE4|Unreal|godot[^/]*|cocos2d[^/]*)\\.so");
    /** Many games do not say that they are one: an app without a category that has a game engine's library (Unity, Unreal, Godot, Cocos2d-x). */
    private static boolean gameEngine(android.content.pm.ApplicationInfo a) {
        java.util.List<String> apks = new java.util.ArrayList<>(java.util.List.of(a.sourceDir));
        if (a.splitSourceDirs != null) apks.addAll(java.util.Arrays.asList(a.splitSourceDirs));
        for (String apk : apks) {
            try (java.util.zip.ZipFile z = new java.util.zip.ZipFile(apk)) {
                if (z.stream().anyMatch(e -> ENGINE.matcher(e.getName()).matches())) return true;
            } catch (IOException e) { D.warn("broker: " + apk + ": " + e); }
        }
        return false;
    }

    static String backKey() {
        String v = get(STARTER, "backkey");
        return v == null || v.startsWith("BUTTON_") ? null : v;
    }

    private static final java.util.List<String> BACKGROUND = java.util.List.of("0", "30", "60", "120", "300", "600", "1800", "3600", "7200", "14400", "28800", "always");
    /** How long AHL goes on without an open app (ahl.DeviceLife): seconds, or always. */
    static String background() { String v = get(STARTER, "background"); return v == null ? "300" : v; }
    /** The desktop session starts AHL (ahl.Autostart). Only where AHL always goes on; an older version tied the two together, so its "always" without a choice here keeps it. */
    static boolean boot() { String v = get(STARTER, "boot"); return background().equals("always") && (v == null || v.equals("1")); }
    /** The two settings stay agreed: a start with the session means always going on, a shorter time ends it; "always" chosen now does not bring it. */
    private static void agree(Bundle x) {
        if ("1".equals(x.getString("boot"))) x.putString("background", "always");
        else if (x.containsKey("background") && !x.containsKey("boot")) x.putString("boot", !"always".equals(x.getString("background")) ? null : boot() ? "1" : "0");
    }
    private static final String CT_LISTS = "https://www.gstatic.com/android/certificate_transparency/";
    /** Android's daily list of certificate logs (Certificate Transparency), before phase 1000 and with each change: CertificateTransparencyService follows its flag at once. Off, it deletes the list too, so that Conscrypt checks nothing
     *  with an old one. The choice is kept here: Android may reset its flags after crashes. */
    static void certificateList() {
        String space = "network_security", flag = "CertificateTransparencyLogList__service_enabled";
        try {
            if ("off".equals(get(STARTER, "ctlist"))) SystemServices.call("android.provider.DeviceConfig", "setProperty", new Class<?>[] {String.class, String.class, String.class, boolean.class}, space, flag, "false", false);
            else SystemServices.call("android.provider.DeviceConfig", "deleteProperty", new Class<?>[] {String.class, String.class}, space, flag);
        } catch (Throwable e) { throw new IllegalStateException("DeviceConfig: " + e, e); }
    }
    /** ... on again, it is asked for now, as by the service's alarm: that one is inexact, and with no other such alarm it comes up to 18 hours later */
    private static void certificateListNow() {
        SystemServices.ctx.sendBroadcastAsUser(new android.content.Intent(android.os.ConfigUpdate.ACTION_UPDATE_CT_LOGS).setPackage(SystemServices.ctx.getPackageName()), android.os.UserHandle.SYSTEM);
    }
    /** ... what it had asked DownloadManager for is not tried again */
    private static void noCertificateList() {
        android.app.DownloadManager d = SystemServices.ctx.getSystemService(android.app.DownloadManager.class);
        try (android.database.Cursor c = d.query(new android.app.DownloadManager.Query())) {
            while (c != null && c.moveToNext())
                if (String.valueOf(c.getString(c.getColumnIndexOrThrow(android.app.DownloadManager.COLUMN_URI))).startsWith(CT_LISTS)) d.remove(c.getLong(c.getColumnIndexOrThrow(android.app.DownloadManager.COLUMN_ID)));
        } catch (RuntimeException e) { D.warn("broker: downloads of the list of certificate logs: " + e); }
    }

    /** The starter's «Verbose logs» for the broker (D.verbose) and the native services (ahl.logs); at the world's start also AHL_LOGS=verbose, until the setting changes. */
    static void logs(boolean start) {
        D.verbose = "verbose".equals(get(STARTER, "logs")) || start && "verbose".equals(System.getenv("AHL_LOGS"));
        android.os.SystemProperties.set("ahl.logs", D.verbose ? "verbose" : "normal");
    }

    static void check(String pkg, String key, String v) {
        boolean ok = v == null;
        if (!ok) switch (key) {
            case "mouse": ok = v.equals("0") || v.equals("1"); break;
            case "gestures": ok = v.equals("0"); break;
            case "computer": ok = v.equals("1"); break;   // may reach the computer's own services at localhost (AppNet)
            case "debug": ok = v.equals("debug") || v.equals("full"); break;
            case "size": ok = v.matches("[1-9]\\d{1,3}(\\.\\d{1,2})?x[1-9]\\d{1,3}(\\.\\d{1,2})?"); break;
            case "fullscreen": ok = v.equals("1"); break;
            case "gamemode": ok = v.matches("[234]"); break;   // GameManager's: performance, battery, custom
            case "vsync": ok = v.equals("fast"); break;
            case "card": ok = v.matches("[!-~]{1,80}") && !pkg.equals(STARTER); break;   // (an id of Cards.all)
            case "overlay": ok = v.equals("1"); break;
            case "overlayshows": ok = !v.isEmpty() && Meter.ALL.containsAll(java.util.List.of(v.split(","))); break;
            case "fps": ok = v.matches("[2-9]|[1-9]\\d"); break;
            case "remember": case "place": ok = v.equals("off"); break;
            case "menu": ok = v.equals("off"); break;
            case "bar": ok = v.equals("back") || v.equals("system") || v.equals("nav"); break;
            case "backswipe": ok = v.equals("1") && pkg.equals(STARTER); break;
            case "backkey": ok = pkg.equals(STARTER) && v.matches("((CTRL|ALT|SHIFT|META)\\+)*[A-Z][A-Z0-9_]*") && !v.contains("BUTTON_")
                    && android.view.KeyEvent.keyCodeFromString("KEYCODE_" + v.replaceAll(".*\\+", "")) != android.view.KeyEvent.KEYCODE_UNKNOWN; break;
            case "background": ok = BACKGROUND.contains(v) && pkg.equals(STARTER); break;
            case "boot": ok = v.matches("[01]") && pkg.equals(STARTER); break;
            case "downloads": case "documents": case "pictures": case "music": case "videos": case "splash": ok = v.equals("off") && pkg.equals(STARTER); break;
            case "tray": case "ctlist": ok = v.equals("off") && pkg.equals(STARTER); break;
            case "reserve": case "wake": case "pausehidden": ok = (v.equals("on") || v.equals("off")) && pkg.equals(STARTER); break;
            case "updates": ok = v.matches("daily|weekly|monthly") && pkg.equals(STARTER); break;
            case "logs": ok = v.equals("verbose") && pkg.equals(STARTER); break;
            default: ok = false;
        }
        if (!ok) throw new IllegalArgumentException(key + ": " + v);
    }

    // the calls: the provider is AhlAppConfig's (aosp/vendor/ahl/appconfig), which hands each call here with its caller's identity

    /** a file of the desktop the command line opened, kept open while the broker runs: the app reads it through the documents provider (/proc/self/fd), writable if the app may write it back */
    private static final class Doc {
        final android.os.ParcelFileDescriptor fd; final String name, type; final boolean writable;
        Doc(android.os.ParcelFileDescriptor fd, String name, String type, boolean writable) { this.fd = fd; this.name = name; this.type = type; this.writable = writable; }
    }
    private static final Map<String, Doc> DOCS = new ConcurrentHashMap<>();
    private static final java.util.concurrent.atomic.AtomicInteger DOC_IDS = new java.util.concurrent.atomic.AtomicInteger();
    private static android.os.IBinder grants;

    /** A file of the desktop opened with pkg (Shell.startFile): a document of AhlDesktopFiles' provider; action VIEW if the app views the type, else EDIT. The app may write it back where the desktop opened it for writing. */
    private static Bundle file(android.content.pm.PackageManager pm, String pkg, Bundle x) {
        android.os.ParcelFileDescriptor fd = x == null ? null : x.getParcelable("fd", android.os.ParcelFileDescriptor.class);
        String name = x == null ? null : x.getString("name");
        if (fd == null || name == null) throw new IllegalArgumentException("file: fd and name");
        String type = typeOf(name), action = null;
        for (String a : new String[] {android.content.Intent.ACTION_VIEW, android.content.Intent.ACTION_EDIT})
            if (pm.resolveActivity(new android.content.Intent(a).setDataAndType(android.provider.DocumentsContract.buildDocumentUri(DOCUMENTS, "f:0"), type).setPackage(pkg),
                    android.content.pm.PackageManager.MATCH_DEFAULT_ONLY) != null) { action = a; break; }
        if (action == null) { Bundle r = new Bundle(); r.putString("type", type); return r; }
        boolean write = writable(fd);
        android.net.Uri u = document(fd, name, write);
        android.content.pm.ApplicationInfo f = info(pm, DESKTOP_FILES);
        if (f == null) throw new IllegalStateException("no " + DESKTOP_FILES + " in the device world");
        try {
            synchronized (DOCS) {
                if (grants == null) grants = com.android.server.LocalServices.getService(com.android.server.uri.UriGrantsManagerInternal.class)
                        .newUriPermissionOwner("desktop files");
            }
            // on behalf of the provider's package: the system's own uid may not issue a grant (checkGrantUriPermissionUnlocked)
            int modes = android.content.Intent.FLAG_GRANT_READ_URI_PERMISSION | (write ? android.content.Intent.FLAG_GRANT_WRITE_URI_PERMISSION : 0);
            android.app.UriGrantsManager.getService().grantUriPermissionFromOwner(grants, f.uid, pkg, u, modes,
                    android.os.UserHandle.USER_SYSTEM, android.os.UserHandle.USER_SYSTEM);
        } catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
        Bundle r = new Bundle();
        r.putString("uri", u.toString());
        r.putString("type", type);
        r.putString("action", action);
        return r;
    }

    private static boolean writable(android.os.ParcelFileDescriptor fd) {
        try {
            for (String l : java.nio.file.Files.readAllLines(java.nio.file.Paths.get("/proc/self/fdinfo/" + fd.getFd())))
                if (l.startsWith("flags:")) return (Integer.parseInt(l.substring(6).trim(), 8) & android.system.OsConstants.O_ACCMODE) == android.system.OsConstants.O_RDWR;
        } catch (java.io.IOException | NumberFormatException e) { D.warn("broker: flags of a desktop file: " + e); }
        return false;
    }

    static String typeOf(String name) {
        int dot = name.lastIndexOf('.');
        String type = dot < 0 ? null : android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substring(dot + 1).toLowerCase(java.util.Locale.ROOT));
        return type == null ? "application/octet-stream" : type;
    }

    /** a file of the desktop as a document of AhlDesktopFiles' provider: its URI, readable only after a grant on behalf of the provider's package */
    static android.net.Uri document(android.os.ParcelFileDescriptor fd, String name) { return document(fd, name, false); }
    static android.net.Uri document(android.os.ParcelFileDescriptor fd, String name, boolean writable) {
        String id = "f:" + DOC_IDS.incrementAndGet();
        DOCS.put(id, new Doc(fd, name, typeOf(name), writable));
        return android.provider.DocumentsContract.buildDocumentUri(DOCUMENTS, id);
    }

    /** A file the desktop's drag or selection names, to read. A web page may have written the name: nothing of AHL's own data, of the system's processes or of the world's paths, and only a regular file */
    static android.os.ParcelFileDescriptor desktopFile(String path) throws java.io.IOException {
        Path p = Paths.get(path).toAbsolutePath().normalize();
        ofDesktop(p);
        java.io.FileDescriptor fd = null;
        try {
            fd = android.system.Os.open(p.toString(), android.system.OsConstants.O_RDONLY | android.system.OsConstants.O_NONBLOCK | android.system.OsConstants.O_CLOEXEC, 0);
            if (!android.system.OsConstants.S_ISREG(android.system.Os.fstat(fd).st_mode)) throw new IOException("no regular file");
            android.os.ParcelFileDescriptor r = android.os.ParcelFileDescriptor.dup(fd);
            boolean ours = true;
            // where a link led (/sdcard): the kernel's name of it, as realpath() here names the desktop's shared folders below /storage (jni/ahlpath.c)
            try { ofDesktop(Paths.get(android.system.Os.readlink("/proc/self/fd/" + r.getFd()))); ours = false; }
            finally { if (ours) r.close(); }
            return r;
        } catch (android.system.ErrnoException e) { throw new IOException(e.getMessage(), e);
        } finally { if (fd != null) try { android.system.Os.close(fd); } catch (android.system.ErrnoException e) { } }
    }

    private static void ofDesktop(Path p) throws java.io.IOException {
        String home = System.getenv("AHL_HOME"), outside = System.getenv("AHL_OUTSIDE");
        for (String no : new String[] {home, new java.io.File(home).getCanonicalPath(), outside, new java.io.File(outside).getCanonicalPath(),
                "/data", "/storage", "/mnt/user", "/proc", "/sys", "/dev"})
            if (p.startsWith(no)) throw new IOException("not a file of the desktop's");
    }

    static void forgetDocument(android.net.Uri u) {
        Doc d = DOCS.remove(android.provider.DocumentsContract.getDocumentId(u));
        if (d != null) try { d.fd.close(); } catch (java.io.IOException e) { }
    }

    static int desktopFilesUid(android.content.pm.PackageManager pm) {
        android.content.pm.ApplicationInfo f = info(pm, DESKTOP_FILES);
        return f == null ? -1 : f.uid;
    }

    private static Bundle document(String method, String id, Bundle x) {
        Doc d = id == null ? null : DOCS.get(id);
        if (d == null) return null;
        Bundle r = new Bundle();
        if (method.equals("open")) {
            String mode = x == null ? "r" : x.getString("mode", "r");
            if (!mode.equals("r") && !d.writable) throw new SecurityException(id + ": read only");
            try { r.putParcelable("fd", android.os.ParcelFileDescriptor.open(new java.io.File("/proc/self/fd/" + d.fd.getFd()), android.os.ParcelFileDescriptor.parseMode(mode))); }
            catch (java.io.FileNotFoundException e) { return null; }
        } else {
            r.putString("name", d.name);
            r.putString("type", d.type);
            r.putLong("size", d.fd.getStatSize());
            r.putBoolean("writable", d.writable);
        }
        return r;
    }

    static final class Service extends Binder {
        @Override protected boolean onTransact(int code, android.os.Parcel data, android.os.Parcel reply, int flags) throws android.os.RemoteException {
            if (code != FIRST_CALL_TRANSACTION) return super.onTransact(code, data, reply, flags);
            String method = data.readString(), pkg = data.readString();
            Bundle x = data.readBundle(Bundle.class.getClassLoader());
            Bundle r;
            try { r = call(method, pkg, x); }
            catch (IllegalArgumentException | IllegalStateException | SecurityException | UnsupportedOperationException e) { reply.writeException(e); return true; }
            reply.writeNoException();
            reply.writeBundle(r);
            return true;
        }
    }

    static Bundle call(String method, String pkg, Bundle x) {
        int uid = Binder.getCallingUid();
        android.content.pm.PackageManager pm = SystemServices.ctx.getPackageManager();
        long id = Binder.clearCallingIdentity();
        try {
            if (method.equals("document") || method.equals("open")) {
                android.content.pm.ApplicationInfo f = info(pm, DESKTOP_FILES);
                if (f == null || f.uid != uid) throw new SecurityException("uid " + uid + ": only for " + DESKTOP_FILES);
                return document(method, pkg, x);
            }
            if (method.equals("desktop")) {
                android.content.pm.ApplicationInfo f = info(pm, DESKTOP_FILES);
                if (f == null || f.uid != uid) throw new SecurityException("uid " + uid + ": only for " + DESKTOP_FILES);
                if (pkg != null && pkg.equals("screencast")) DesktopScreenCast.request(x, uid);
                else DesktopOpen.request(pkg, x, uid);
                return null;
            }
            if (method.equals("print")) {
                android.content.pm.ApplicationInfo f = info(pm, android.print.PrintManager.PRINT_SPOOLER_PACKAGE_NAME);
                if (f == null || f.uid != uid) throw new SecurityException("uid " + uid + ": only for the print spooler");
                DesktopPrint.request(pkg, x);
                return null;
            }
            if (uid != android.os.Process.SHELL_UID && !starter(uid)) throw new SecurityException("uid " + uid + ": only for the starter");
            if (method.equals("location")) return HostLocation.call(pkg, x);
            if (method.equals("display")) return DesktopState.display();
            if (method.equals("desktopkey")) return DesktopKey.state();
            android.content.pm.ApplicationInfo a = info(pm, pkg);
            if (a == null) throw new IllegalArgumentException("not installed: " + pkg);
            if (method.equals("file")) return file(pm, pkg, x);
            switch (method) {
                case "get": {
                    Bundle r = new Bundle();
                    for (String n : new String[] {"mouse", "gestures", "debug", "size", "fullscreen", "remember", "place", "menu", "vsync", "card", "overlay", "overlayshows", "bar", "background", "backswipe", "backkey", "downloads", "documents", "pictures", "music", "videos", "splash", "updates", "logs", "tray", "ctlist"}) r.putString(n, n.equals("bar") ? ownBar(pkg) : n.equals("background") ? (pkg.equals(STARTER) ? background() : null) : n.equals("backkey") ? (pkg.equals(STARTER) ? backKey() : null) : get(pkg, n));
                    r.putBoolean("mouse_touch", mouseAsTouch(pkg));   // ("mouse": the user's choice)
                    Boolean e = DesktopEntries.has(pkg);
                    if (e != null) r.putBoolean("menu_entry", e);
                    r.putString("label", a.loadLabel(pm).toString());
                    if (AppNet.on() && inet(a)) r.putString("computer", "1".equals(get(pkg, "computer")) ? "1" : "0");   // (absent: no choice to make)
                    if (pkg.equals(STARTER)) r.putString("autostart", Autostart.state());
                    if (pkg.equals(STARTER)) r.putString("boot", boot() ? "1" : "0");
                    if (pkg.equals(STARTER)) r.putBoolean("tray_there", DesktopTray.there());
                    if (pkg.equals(STARTER)) r.putString("pausehidden", HiddenApps.on() ? "on" : "off");   // (the default is the device's)
                    if (pkg.equals(STARTER)) r.putString("reserve", Reserve.on() ? "on" : "off");   // (the default is the machine's)
                    if (pkg.equals(STARTER) && DesktopAlarm.there()) r.putString("wake", DesktopAlarm.on() ? "on" : "off");   // (absent: nothing here can wake the computer)
                    if (pkg.equals(STARTER)) r.putString("data_dir", System.getenv("AHL_HOME"));
                    if (pkg.equals(STARTER)) {
                        java.util.Map<String, String> shown = DesktopFolders.shown(), desktop = DesktopFolders.desktop();
                        for (String[] f : new String[][] {{"downloads", "Download"}, {"documents", "Documents"}, {"pictures", "Pictures"}, {"music", "Music"}, {"videos", "Movies"}}) {
                            r.putString("shown_" + f[0], shown.get(f[1]));
                            r.putString("desktop_" + f[0], desktop.get(f[1]));
                            if (DesktopFolders.refused().contains(f[0])) r.putBoolean("refused_" + f[0], true);
                        }
                    }
                    r.putBoolean("preparing", false);
                    DesktopTasks.window(SystemServices.ctx, pkg, r);
                    return r;
                }
                case "put": case "once":
                    if (x == null) x = new Bundle();
                    for (String n : x.keySet()) check(pkg, n, x.getString(n));
                    if (method.equals("put") && pkg.equals(STARTER)) agree(x);
                    if (method.equals("put") && x.containsKey("backkey")) DesktopBack.shortcut(x.getString("backkey"));
                    for (String n : x.keySet()) {
                        if (method.equals("put")) put(pkg, n, x.getString(n)); else if (x.getString(n) != null) ONCE.put(pkg + " " + n, x.getString(n));
                    }
                    if (method.equals("put") && x.containsKey("size")) DesktopTasks.sizeSet(pkg);
                    if (x.containsKey("computer")) { AppNet.allowed(); return null; }   // holds at once, for the next connection
                    if (x.containsKey("logs")) { logs(false); return null; }
                    if (x.containsKey("tray")) { DesktopTray.settings(); return null; }
                    if (x.containsKey("updates")) { update("due"); return null; }
                    if (x.containsKey("ctlist")) {
                        certificateList();
                        // (the service follows its flag on a thread of its own)
                        com.android.internal.os.BackgroundThread.getHandler().postDelayed(x.getString("ctlist") != null ? AppConfig::noCertificateList : AppConfig::certificateListNow, 2_000);
                        return null;
                    }
                    if (x.containsKey("wake")) { DesktopAlarm.later(); return null; }
                    if (x.containsKey("pausehidden")) { DesktopTasks.hiddenApps(); return null; }
                    if (x.containsKey("reserve")) { Reserve.later(); return null; }
                    // the app's next window takes them
                    if (x.containsKey("fullscreen") || x.containsKey("remember") || x.containsKey("place")) {
                        if ("off".equals(x.getString("place"))) put(pkg, "session", null);
                        return null;
                    }
                    if (x.containsKey("background") || x.containsKey("boot") || x.containsKey("downloads") || x.containsKey("documents") || x.containsKey("pictures") || x.containsKey("music") || x.containsKey("videos") || x.containsKey("splash")) return null;
                    if (x.containsKey("bar") || x.containsKey("backswipe") || x.containsKey("backkey") || x.containsKey("gestures")) {
                        DesktopTasks.settingsChanged(pkg.equals(STARTER) ? null : pkg);
                        return null;
                    }
                    if (x.containsKey("vsync")) GameModes.limits(SystemServices.ctx);
                    if (x.containsKey("vsync") || x.containsKey("overlay") || x.containsKey("overlayshows")) { DesktopTasks.settingsChanged(pkg); return null; }
                    // taken over when its processes start: stopped now for the next start, otherwise when none of it is seen
                    if (method.equals("once") || !visible(pkg)) {
                        // IActivityManager.forceStopPackage: not on the broker's compile class path
                        Object am = android.app.ActivityManager.getService();
                        try { am.getClass().getMethod("forceStopPackage", String.class, int.class).invoke(am, pkg, 0); }
                        catch (ReflectiveOperationException e) { throw new IllegalStateException("forceStopPackage: " + e, e); }
                    }
                    return null;
                case "size": {   // of the app's next window, in the screen's pixels
                    if (x == null) throw new IllegalArgumentException("size: width and height");
                    String size = DesktopTasks.size(SystemServices.ctx, x.getInt("width"), x.getInt("height"));
                    check(pkg, "size", size);
                    put(pkg, "size", size);
                    DesktopTasks.sizeSet(pkg);
                    return null;
                }
                case "selftest": {
                    Bundle r = new Bundle();
                    r.putStringArrayList("limits", limits(pm));
                    r.putStringArray("services", android.os.ServiceManager.listServices());
                    return r;
                }
                case "report": {
                    byte[] text;
                    try { text = Recording.report(pkg.equals(STARTER) ? null : pkg); }
                    catch (java.io.IOException e) { throw new IllegalStateException("report: " + e, e); }
                    android.os.ParcelFileDescriptor[] p;
                    try { p = android.os.ParcelFileDescriptor.createPipe(); }
                    catch (java.io.IOException e) { throw new IllegalStateException("report: " + e, e); }
                    Thread t = new Thread(() -> {
                        try (java.io.OutputStream o = new android.os.ParcelFileDescriptor.AutoCloseOutputStream(p[1])) { o.write(text); }
                        catch (java.io.IOException e) { D.warn("app config: report: " + e); }
                    }, "report");
                    t.setDaemon(true);
                    t.start();
                    Bundle r = new Bundle();
                    r.putParcelable("fd", p[0]);
                    return r;
                }
                case "save":
                    if (!pkg.equals(STARTER)) throw new IllegalArgumentException("save " + pkg);
                    DesktopSave.save(x);
                    return null;
                case "cards":
                    return Cards.all(a);
                case "game":
                    return GameModes.call(SystemServices.ctx, pkg, x);
                case "perf":
                    return Performance.of(SystemServices.ctx, pkg);
                case "log": {
                    long from = x == null ? -1 : x.getLong("from", -1);
                    java.io.File f = D.logPath(pkg);
                    Bundle r = new Bundle();
                    try (java.io.RandomAccessFile file = new java.io.RandomAccessFile(f, "r")) {
                        long n = file.length();
                        if (from < 0) from = Math.max(0, n - (64 << 10));
                        if (from > n) from = 0;
                        byte[] b = new byte[(int) Math.min(n - from, 256 << 10)];
                        file.seek(from); file.readFully(b);
                        r.putString("text", new String(b, java.nio.charset.StandardCharsets.UTF_8));
                        r.putLong("next", from + b.length);
                    } catch (java.io.FileNotFoundException e) {
                        r.putString("text", ""); r.putLong("next", 0);
                    } catch (java.io.IOException e) { throw new IllegalStateException("log: " + e, e); }
                    return r;
                }
                case "restart": {
                    if (!pkg.equals(STARTER)) throw new IllegalArgumentException("restart " + pkg);
                    String why = x != null && x.getBoolean("clear") ? "ahl-clear-cache" : "ahl-restart";
                    D.log("app config: the world restarts (" + why + ")");
                    android.os.PowerManager power = SystemServices.ctx.getSystemService(android.os.PowerManager.class);
                    new Thread(() -> power.reboot(why), "restart").start();
                    return null;
                }
                case "check": {   // does this computer suit AHL (rust/checks): "shown", the first a head, and "lines", the same without personal data
                    if (!pkg.equals(STARTER)) throw new IllegalArgumentException("check " + pkg);
                    Bundle r = new Bundle();
                    String[] shown = ComputerCheck.lines();
                    r.putStringArray("shown", shown);
                    r.putStringArray("lines", ComputerCheck.redacted(shown));
                    return r;
                }
                case "backup":   // everything in one file, and back (rust/backup)
                    if (!pkg.equals(STARTER)) throw new IllegalArgumentException("backup " + pkg);
                    return Backup.call(x);
                case "updates": {   // AHL's own updates (rust/update); x: "do" check, load or cancel
                    if (!pkg.equals(STARTER)) throw new IllegalArgumentException("updates " + pkg);
                    String what = x == null ? null : x.getString("do");
                    if (what != null && !what.matches("check|load|cancel")) throw new IllegalArgumentException("updates " + what);
                    if (what != null && !update(what)) throw new IllegalStateException("updates: not possible");
                    Bundle r = new Bundle();
                    r.putBoolean("possible", Files.exists(Paths.get(System.getenv("AHL_OUTSIDE"), "update.fifo")));
                    r.putString("often", get(STARTER, "updates"));
                    try {
                        for (String l : Files.readAllLines(Paths.get(System.getenv("AHL_OUTSIDE"), "updates"))) {
                            int i = l.indexOf(' ');
                            if (i > 0) r.putString(l.substring(0, i), l.substring(i + 1));
                        }
                    } catch (java.io.IOException e) { }   // none yet
                    return r;
                }
                case "life": {   // why the world runs, and the other apps that would end with it
                    if (!pkg.equals(STARTER)) throw new IllegalArgumentException("life " + pkg);
                    java.util.List<DeviceLife.Reason> reasons = DeviceLife.reasons();
                    Bundle r = new Bundle();
                    r.putString("why", String.join("\n", DeviceLife.lines(reasons)));
                    r.putString("apps", DeviceLife.names(reasons, null));
                    return r;
                }
                case "quit":
                    if (!pkg.equals(STARTER)) throw new IllegalArgumentException("quit " + pkg);
                    String remove = x == null ? null : x.getString("uninstall");   // the command that started this world does it once the world ended (ahl removal)
                    if (remove != null) {
                        if (!remove.equals("keep") && !remove.equals("purge")) throw new IllegalArgumentException("uninstall " + remove);
                        try { Files.writeString(Paths.get(System.getenv("AHL_RUN"), "uninstall"), remove); }
                        catch (java.io.IOException e) { throw new IllegalStateException("uninstall: " + e, e); }
                    }
                    new Thread(() -> DeviceLife.quit("AHL Settings"), "quit").start();   // (after the answer: its sockets close)
                    return null;
                case "activation":
                    DesktopTasks.launcherToken(pkg, x == null ? null : x.getString("token"));
                    return null;
                case "menu": {
                    boolean on = x != null && x.getBoolean("on");
                    put(pkg, "menu", on ? null : "off");
                    if (!on) DesktopEntries.removed(pkg);
                    else PackageEvents.run(() -> DesktopEntries.installed(pkg, SystemServices.ctx, true));
                    Bundle r = new Bundle();
                    Boolean e = DesktopEntries.has(pkg);
                    if (e != null) r.putBoolean("menu_entry", e);
                    return r;
                }
                case "clearcache": {   // the app's cache, as Settings' storage page clears it (needs INTERNAL_DELETE_CACHE_FILES, which the system has)
                    pm.deleteApplicationCacheFiles(pkg, null);
                    return null;
                }
                default: return null;
            }
        } finally { Binder.restoreCallingIdentity(id); }
    }
    /** A request to rust/update; false: nobody takes it, as this AHL has no updates. */
    private static boolean update(String request) { return tell("update.fifo", request); }
    /** A line for a helper beside the broker's sandbox (rust/update, rust/checks), which reads outside/fifo; false: none reads it. */
    static boolean tell(String fifo, String request) {
        java.io.FileDescriptor f = null;
        try {
            f = android.system.Os.open(System.getenv("AHL_OUTSIDE") + "/" + fifo, android.system.OsConstants.O_WRONLY | android.system.OsConstants.O_NONBLOCK, 0);
            byte[] b = (request + "\n").getBytes();
            return android.system.Os.write(f, b, 0, b.length) == b.length;
        } catch (android.system.ErrnoException | java.io.InterruptedIOException e) {
            return false;
        } finally { if (f != null) try { android.system.Os.close(f); } catch (android.system.ErrnoException e) { } }
    }
    /** AHL Settings' text of that name in the system's language, formatted with args; english where the starter app has none. */
    static String text(String name, String english, Object... args) {
        try {
            android.content.res.Resources r = SystemServices.ctx.createPackageContext(STARTER, 0).createConfigurationContext(SystemServices.ctx.getResources().getConfiguration()).getResources();
            int id = r.getIdentifier(name, "string", STARTER);
            if (id != 0) return r.getString(id, args);
        } catch (android.content.pm.PackageManager.NameNotFoundException | RuntimeException e) { }
        return String.format(english, args);
    }
    /** AHL Settings' texts before the PackageManager runs, from its APK in the world's language: name and English text by turns. */
    static String[] early(String... named) {
        String[] r = new String[named.length / 2];
        for (int i = 0; i < r.length; i++) r[i] = named[2 * i + 1];
        try {
            android.content.res.AssetManager m = android.content.res.AssetManager.class.getConstructor().newInstance();
            if ((Integer) m.getClass().getMethod("addAssetPath", String.class).invoke(m, "/product/priv-app/AhlSettings/AhlSettings.apk") == 0) return r;
            android.content.res.Configuration c = new android.content.res.Configuration();
            c.setLocale(java.util.Locale.getDefault());
            android.content.res.Resources x = new android.content.res.Resources(m, new android.util.DisplayMetrics(), c);
            for (int i = 0; i < r.length; i++) {
                int id = x.getIdentifier(named[2 * i], "string", STARTER);
                if (id != 0) r[i] = x.getString(id);
            }
        } catch (ReflectiveOperationException | RuntimeException e) { D.warn("broker: AHL Settings' texts: " + e); }
        return r;
    }
    static String label(String pkg) {
        android.content.pm.PackageManager pm = SystemServices.ctx.getPackageManager();
        android.content.pm.ApplicationInfo i = info(pm, pkg);
        return i == null ? pkg : i.loadLabel(pm).toString();
    }
    /** Whether UID is AHL Settings, the world's privileged app of that name. */
    static boolean starter(int uid) {
        android.content.pm.ApplicationInfo s = info(SystemServices.ctx.getPackageManager(), STARTER);
        return s != null && s.uid == uid && s.isPrivilegedApp();
    }
    static android.content.pm.ApplicationInfo info(android.content.pm.PackageManager pm, String pkg) {
        try { return pkg == null ? null : pm.getApplicationInfo(pkg, 0); }
        catch (android.content.pm.PackageManager.NameNotFoundException e) { return null; }
    }
    private static boolean visible(String pkg) {
        java.util.List<android.app.ActivityManager.RunningAppProcessInfo> l = SystemServices.ctx.getSystemService(android.app.ActivityManager.class).getRunningAppProcesses();
        if (l != null) for (android.app.ActivityManager.RunningAppProcessInfo p : l)
            if (p.importance <= android.app.ActivityManager.RunningAppProcessInfo.IMPORTANCE_VISIBLE && p.pkgList != null && java.util.Arrays.asList(p.pkgList).contains(pkg)) return true;
        return false;
    }

}

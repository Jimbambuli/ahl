package ahl;

import android.os.Binder;
import android.os.Bundle;
import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.nio.file.StandardCopyOption;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.ConcurrentHashMap;

/**
 * What Android has no place for: the starter's settings of one app and its desktop entry. Kept in /data/system/app-config
 * ("PACKAGE KEY VALUE"), taken over when the app's process starts next:
 *   mouse  1: the left mouse button is a finger
 *   gestures  0: the mouse's shortcuts are no touch gestures (Ctrl + wheel stays the wheel; DesktopTasks), else they are
 *   debug  debug | full: every start is recorded (Recording)             size   WxH (dp): of a new window of it (DesktopTasks;
 *          the size its window had when it went, unless remember is off)
 *   window phone | phone-land | tablet | tablet-port: its window is a phone's or a tablet's screen, upright or across (a fixed
 *          size, the density of that screen; DesktopTasks.profile); not set: a window of the desktop, any size
 *   fullscreen  1: its window was fullscreen when it went, it starts so (unless remember is off)
 *   remember    off: its window's size and fullscreen are not remembered (on by default)
 *   place       off: its window's place is not remembered (on by default; only under KDE: DesktopTasks.keepsPlace)
 *   session     the desktop's session of its windows (xdg-session-management: their place); not a setting
 *   menu   off: no desktop entry is made when it is installed
 *   offered  1: its desktop entry was offered in this installation (DesktopEntries: once per installation); not a setting
 * An app removed with its data (PackageEvents) takes its keys along; uninstall -k (its data kept) keeps them.
 *   bar    the window bar: back (the world's bar with a back button), system (the desktop's decoration), nav (the desktop's and
 *          a navigation bar); not set: the starter's own setting, the default of all apps (else system, owner's decision
 *          20.12.2026; a value chosen before stays). A value kept from before
 *          (aosp, the caption of AOSP's desktop mode, an option no more) reads as not set
 *   background  1, for the starter itself: the broker stays when nothing is left to do, and starts with the desktop session
 *   logs        verbose, for the starter itself: every line in the logs (D.verbose), at once
 *   downloads, documents  off, for the starter itself: the world's own folder Download, Documents, not the desktop's
 *               (device-world.sh reads them at the start; ahl.DesktopFolders)
 *   splash      off, for the starter itself: no splash screen while the world starts (ahl reads it before the start)
 *   backswipe   1, for the starter itself: Android's back gesture at the edge of a window, a finger's or the mouse's with
 *               its primary button held, is Back (for all apps; DesktopBack)
 *   backkey     for the starter itself: the keyboard shortcut that is Back (for all apps; DesktopBack: AOSP's custom input
 *               gesture Back): a KeyEvent name without KEYCODE_, with modifiers before it (CTRL+ALT+SHIFT+META+), e.g.
 *               ALT+DPAD_LEFT. One that AOSP refuses (reserved, a system key, another gesture's) is refused here, the one
 *               before stays. The mouse's back side button is Back without a setting (AOSP's InputReader); a value of the
 *               mouse's buttons kept from before (BUTTON_BACK, BUTTON_FORWARD) reads as not set
 * The window bar, Back and the gestures act at once on the windows there are (DesktopTasks: the decoration and the
 * gestures, ahl.WindowBar: the world's bars, DesktopBack: the shortcut and the swipe).
 * For the starter app (a system app) and the shell, as a content provider of the system (call()):
 *   get PACKAGE -> the keys, "menu_entry" (boolean; not there: unknown), "preparing" (its code is being compiled), "label"
 *   (the shell cannot read the APK); for the starter "shown_downloads", "shown_documents": the desktop's folder the world
 *   shows now (not there: its own), "desktop_downloads", "desktop_documents": the desktop's folder at the world's start
 *   put PACKAGE {KEY: VALUE, null removes}    once PACKAGE {debug}: the next start only, the app is stopped
 *   menu PACKAGE {on: boolean}   makes or removes the desktop entry
 *   desktopkey -> state (desktop, recover, own, none, waiting), code: the screen lock and its recovery code (ahl.DesktopKey)
 *   selftest STARTER -> limits (list): what the world runs without, for the starter's sentence at its start (AHL 8.3 §6.3,
 *   PZ I7): sound (no PipeWire of the desktop named), gpu (no Vulkan: no GPU), portal (the desktop portal does not answer),
 *   isolated (isolated processes with reduced protection: ro.ahl.isolated_protection)
 *   report PACKAGE -> fd: the error report of the app (of the world alone: STARTER) as a zip (Recording.report), as a pipe to
 *   read (a transaction's reply has no room for it), which the starter saves where the user wants
 *   save STARTER {fd, name, title, messenger}: the file (read from fd) where the user picks it in the desktop's file dialog
 *   (DesktopSave), the answer to the messenger
 *   perf PACKAGE -> its windows' frames and its processes' memory and processor time (Performance)
 *   log PACKAGE {from} -> text, next: the app's log from the byte from on (at most 256 kB; from < 0: its last 64 kB)
 *   restart STARTER {clear} -> the world restarts (AOSP's reboot, PowerManager.reboot: the apps end as at a shutdown;
 *   device-world.sh tells ahl, which starts the world anew, the starter in it); clear: before that the world's caches go (the
 *   dalvik-cache, the apps' caches; their data stays)
 *   activation PACKAGE {token}   the desktop launcher's activation token of the next start of PACKAGE by the shell (none:
 *   no more), for its window (DesktopTasks)
 *   file PACKAGE {fd, name} -> uri, type: an open file of the desktop for PACKAGE: a document of AhlDesktopFiles' provider
 *   (DESKTOP_FILES), which PACKAGE may read (a Uri grant of the provider's owner, as UriGrantsManagerService has it)
 *   location get|put|watch {...}: the place set by hand and the world's network provider's locations (HostLocation)
 * For AhlDesktopFiles' provider only: document ID -> name, type, size;  open ID -> fd (read only); of what its picker picked
 *   (DesktopPicks: pN, tN:REL) also children, create, delete, rename
 * For AhlDesktopFiles' picker only: pick {action, multiple, mimes, title, name, folder, messenger}: the desktop's file dialog
 *   (DesktopPicks), the answer to the messenger
 * For AhlDesktopFiles' activities only: desktop link|file|mail {...}: to the desktop's portals (DesktopOpen); desktop screencast
 * {package, result}: the desktop's consent to an app's screen capture (DesktopScreenCast)
 */
final class AppConfig {
    /** selftest (above): what the world runs without */
    static java.util.ArrayList<String> limits(android.content.pm.PackageManager pm) {
        java.util.ArrayList<String> l = new java.util.ArrayList<>();
        String pw = System.getenv("AHL_PIPEWIRE");
        if (pw == null || pw.isEmpty() || !new java.io.File(pw).exists()) l.add("sound");
        if (!pm.hasSystemFeature(android.content.pm.PackageManager.FEATURE_VULKAN_HARDWARE_LEVEL)) l.add("gpu");
        if (DesktopEntries.portalSlow()) l.add("portal");
        if (android.os.SystemProperties.get("ro.ahl.isolated_protection").startsWith("reduced")) l.add("isolated");
        return l;
    }

    static final String AUTH = "io.github.jimbambuli.ahl.appconfig", STARTER = "io.github.jimbambuli.ahl.settings";
    static final String DESKTOP_FILES = "io.github.jimbambuli.ahl.desktopfiles", DOCUMENTS = "io.github.jimbambuli.ahl.desktopfiles.documents";
    private static final Path FILE = Paths.get("/data/system/app-config");
    private static Map<String, String> all;
    private static final Map<String, String> ONCE = new ConcurrentHashMap<>();   // "PACKAGE KEY" of the next start

    private static synchronized Map<String, String> all() {
        if (all != null) return all;
        all = new TreeMap<>();
        try {
            if (Files.exists(FILE)) for (String l : Files.readAllLines(FILE)) { String[] f = l.split(" ", 3); if (f.length == 3) all.put(f[0] + " " + f[1], f[2]); }
        } catch (IOException e) { D.warn("broker: " + FILE + ": " + e); }
        if (all.keySet().removeIf(k -> k.endsWith(" sdk"))) save();   // the Android version per app is no setting any more
        return all;
    }
    static synchronized String get(String pkg, String key) {
        String o = ONCE.get(pkg + " " + key);
        return o != null ? o : all().get(pkg + " " + key);
    }
    static synchronized void put(String pkg, String key, String value) {
        String k = pkg + " " + key;
        if (java.util.Objects.equals(value == null ? all().remove(k) : all().put(k, value), value)) return;
        save();
    }
    static synchronized void forget(String pkg) { if (all().keySet().removeIf(k -> k.startsWith(pkg + " "))) save(); }
    private static void save() {
        StringBuilder sb = new StringBuilder();
        for (Map.Entry<String, String> e : all.entrySet()) sb.append(e.getKey()).append(' ').append(e.getValue()).append('\n');
        try {
            Path t = Paths.get(FILE + ".tmp");
            Files.createDirectories(FILE.getParent());
            Files.write(t, sb.toString().getBytes(StandardCharsets.UTF_8));
            Files.move(t, FILE, StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        } catch (IOException e) { D.warn("broker: " + FILE + " not written: " + e); }
    }

    /** For a new recording of its start (ahl.Recording): debug | full, null: none. */
    static String recording(String pkg) {
        String v = get(pkg, "debug");
        ONCE.remove(pkg + " debug");
        return v;
    }

    /** The window bar of pkg's windows: its own, else the starter's (the default of all apps), else the desktop's (system). */
    static String bar(String pkg) {
        String own = ownBar(pkg), all = ownBar(STARTER);
        return own != null ? own : all != null ? all : "system";
    }
    /** pkg's own window bar, null: none (or one kept from before that is no option any more) */
    private static String ownBar(String pkg) {
        String v = get(pkg, "bar");
        return "back".equals(v) || "system".equals(v) || "nav".equals(v) ? v : null;
    }

    /** The starter's keyboard shortcut for Back, null: none (or the mouse's button of before, no setting any more). */
    static String backKey() {
        String v = get(STARTER, "backkey");
        return v == null || v.startsWith("BUTTON_") ? null : v;
    }

    /** Android services are kept ready: asked for often (DeviceLife), the map is in memory. */
    static boolean background() { return get(STARTER, "background") != null; }
    /** The starter's «Verbose logs» for the broker (D.verbose) and the native services (ahl.logs: ahl_property_area); at the
     *  world's start also AHL_LOGS=verbose (the tests'), until the setting changes. */
    static void logs(boolean start) {
        D.verbose = "verbose".equals(get(STARTER, "logs")) || start && "verbose".equals(System.getenv("AHL_LOGS"));
        android.os.SystemProperties.set("ahl.logs", D.verbose ? "verbose" : "normal");
    }

    static void check(String pkg, String key, String v) {
        boolean ok = v == null;
        if (!ok) switch (key) {
            case "mouse": ok = v.equals("1"); break;
            case "gestures": ok = v.equals("0"); break;
            case "debug": ok = v.equals("debug") || v.equals("full"); break;
            case "size": ok = v.matches("[1-9]\\d{1,3}x[1-9]\\d{1,3}"); break;
            case "window": ok = v.equals("phone") || v.equals("phone-land") || v.equals("tablet") || v.equals("tablet-port"); break;
            case "fullscreen": ok = v.equals("1"); break;
            case "remember": case "place": ok = v.equals("off"); break;
            case "menu": ok = v.equals("off"); break;
            case "bar": ok = v.equals("back") || v.equals("system") || v.equals("nav"); break;
            case "backswipe": ok = v.equals("1") && pkg.equals(STARTER); break;
            case "backkey": ok = pkg.equals(STARTER) && v.matches("((CTRL|ALT|SHIFT|META)\\+)*[A-Z][A-Z0-9_]*") && !v.contains("BUTTON_")
                    && android.view.KeyEvent.keyCodeFromString("KEYCODE_" + v.replaceAll(".*\\+", "")) != android.view.KeyEvent.KEYCODE_UNKNOWN; break;
            case "background": ok = v.equals("1") && pkg.equals(STARTER); break;
            case "downloads": case "documents": case "splash": ok = v.equals("off") && pkg.equals(STARTER); break;
            case "logs": ok = v.equals("verbose") && pkg.equals(STARTER); break;
            default: ok = false;
        }
        if (!ok) throw new IllegalArgumentException(key + ": " + v);
    }

    // ---- the calls: the provider is the system package AhlAppConfig's (aosp/vendor/ahl/appconfig), which hands each call
    // here with its caller's identity; the packages are the PackageManager's. AhlDesktopFiles' provider calls directly.

    /** a file of the desktop the command line opened: kept open while the broker runs, the app reads it through the
     *  documents provider (a new open file each time: /proc/self/fd); writable: an app with the grant may write it back */
    private static final class Doc {
        final android.os.ParcelFileDescriptor fd; final String name, type; final boolean writable;
        Doc(android.os.ParcelFileDescriptor fd, String name, String type, boolean writable) { this.fd = fd; this.name = name; this.type = type; this.writable = writable; }
    }
    private static final Map<String, Doc> DOCS = new ConcurrentHashMap<>();
    private static final java.util.concurrent.atomic.AtomicInteger DOC_IDS = new java.util.concurrent.atomic.AtomicInteger();
    private static android.os.IBinder grants;   // the owner of the grants of these files (UriGrantsManagerInternal)

    /** A file of the desktop opened with pkg (Shell.startFile): a document of AhlDesktopFiles' provider, and the action as a
     *  file manager starts the app with it: VIEW if it views the type, else EDIT. The app may read it, and write it
     *  back too (as Android's Files app does with VIEW), where the desktop let the command line open it for writing. */
    private static Bundle file(android.content.pm.PackageManager pm, String pkg, Bundle x) {
        android.os.ParcelFileDescriptor fd = x == null ? null : x.getParcelable("fd", android.os.ParcelFileDescriptor.class);
        String name = x == null ? null : x.getString("name");
        if (fd == null || name == null) throw new IllegalArgumentException("file: fd and name");
        String type = typeOf(name), action = null;
        for (String a : new String[] {android.content.Intent.ACTION_VIEW, android.content.Intent.ACTION_EDIT})
            if (pm.resolveActivity(new android.content.Intent(a).setDataAndType(android.provider.DocumentsContract.buildDocumentUri(DOCUMENTS, "f:0"), type).setPackage(pkg),
                    android.content.pm.PackageManager.MATCH_DEFAULT_ONLY) != null) { action = a; break; }
        if (action == null) { Bundle r = new Bundle(); r.putString("type", type); return r; }   // no uri: it takes no file of the type
        boolean write = writable(fd);   // as DocumentsUI: the app may write it back where the desktop gave the file for writing, VIEW or EDIT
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

    /** the command line opened it for reading and writing (its flags in /proc/self/fdinfo, octal) */
    private static boolean writable(android.os.ParcelFileDescriptor fd) {
        try {
            for (String l : java.nio.file.Files.readAllLines(java.nio.file.Paths.get("/proc/self/fdinfo/" + fd.getFd())))
                if (l.startsWith("flags:")) return (Integer.parseInt(l.substring(6).trim(), 8) & android.system.OsConstants.O_ACCMODE) == android.system.OsConstants.O_RDWR;
        } catch (java.io.IOException | NumberFormatException e) { D.warn("broker: flags of a desktop file: " + e); }
        return false;
    }

    /** a file's MIME type by its name's extension (application/octet-stream: none known) */
    static String typeOf(String name) {
        int dot = name.lastIndexOf('.');
        String type = dot < 0 ? null : android.webkit.MimeTypeMap.getSingleton().getMimeTypeFromExtension(name.substring(dot + 1).toLowerCase(java.util.Locale.ROOT));
        return type == null ? "application/octet-stream" : type;
    }

    /** a file of the desktop, open, as a document of AhlDesktopFiles' provider (kept open while the broker runs): its URI,
     *  which nobody may read before a grant on behalf of the provider's package (desktopFilesUid) */
    static android.net.Uri document(android.os.ParcelFileDescriptor fd, String name) { return document(fd, name, false); }
    static android.net.Uri document(android.os.ParcelFileDescriptor fd, String name, boolean writable) {
        String id = "f:" + DOC_IDS.incrementAndGet();
        DOCS.put(id, new Doc(fd, name, typeOf(name), writable));
        return android.provider.DocumentsContract.buildDocumentUri(DOCUMENTS, id);
    }

    /** a document of document() no more (the desktop's clip it was made for is replaced): its file closed */
    static void forgetDocument(android.net.Uri u) {
        Doc d = DOCS.remove(android.provider.DocumentsContract.getDocumentId(u));
        if (d != null) try { d.fd.close(); } catch (java.io.IOException e) { }
    }

    /** the uid of AhlDesktopFiles' package, whose provider's documents (document) it grants; -1: none in the world */
    static int desktopFilesUid(android.content.pm.PackageManager pm) {
        android.content.pm.ApplicationInfo f = info(pm, DESKTOP_FILES);
        return f == null ? -1 : f.uid;
    }

    /** document and open (x: the mode, "r" by default; another only for a writable one): for the provider's package only */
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

    /** ahl.app_config: method, argument and extras in; the result Bundle or the exception out. */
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
            if (method.equals("document") || method.equals("open") || method.equals("children") || method.equals("create")
                    || method.equals("delete") || method.equals("rename") || method.equals("pick")) {
                android.content.pm.ApplicationInfo f = info(pm, DESKTOP_FILES);
                if (f == null || f.uid != uid) throw new SecurityException("uid " + uid + ": only for " + DESKTOP_FILES);
                if (method.equals("pick")) { DesktopPicks.pick(x, uid); return null; }   // its picker: the desktop's file dialog
                if (DesktopPicks.ours(pkg)) return DesktopPicks.call(method, pkg, x);
                if (!method.equals("document") && !method.equals("open")) throw new UnsupportedOperationException(method + " " + pkg);
                return document(method, pkg, x);
            }
            if (method.equals("desktop")) {   // AhlDesktopFiles' activities: the desktop programs as targets (DesktopOpen)
                android.content.pm.ApplicationInfo f = info(pm, DESKTOP_FILES);
                if (f == null || f.uid != uid) throw new SecurityException("uid " + uid + ": only for " + DESKTOP_FILES);
                if (pkg != null && pkg.equals("screencast")) DesktopScreenCast.request(x, uid);   // its consent dialog (DesktopScreenCast)
                else DesktopOpen.request(pkg, x, uid);
                return null;
            }
            if (uid != android.os.Process.SHELL_UID) {
                android.content.pm.ApplicationInfo s = info(pm, STARTER);
                if (s == null || s.uid != uid || !s.isPrivilegedApp()) throw new SecurityException("uid " + uid + ": only for the starter");
            }
            if (method.equals("location")) return HostLocation.call(pkg, x);   // the location page and the network provider (HostLocation)
            if (method.equals("display")) return DesktopState.display();   // the page Display: the desktop's last dark theme and scale
            if (method.equals("desktopkey")) return DesktopKey.state();   // the page Privacy: the screen lock, its recovery code
            android.content.pm.ApplicationInfo a = info(pm, pkg);
            if (a == null) throw new IllegalArgumentException("not installed: " + pkg);
            if (method.equals("file")) return file(pm, pkg, x);
            switch (method) {
                case "get": {
                    Bundle r = new Bundle();
                    for (String n : new String[] {"mouse", "gestures", "debug", "size", "window", "fullscreen", "remember", "place", "menu", "bar", "background", "backswipe", "backkey", "downloads", "documents", "splash", "logs"}) r.putString(n, n.equals("bar") ? ownBar(pkg) : n.equals("backkey") ? (pkg.equals(STARTER) ? backKey() : null) : get(pkg, n));
                    Boolean e = DesktopEntries.has(pkg);
                    if (e != null) r.putBoolean("menu_entry", e);
                    r.putString("label", a.loadLabel(pm).toString());
                    if (pkg.equals(STARTER)) r.putString("autostart", Autostart.state());   // AHL Settings' pages Privacy, Desktop integration
                    if (pkg.equals(STARTER)) r.putString("data_dir", System.getenv("AHL_HOME"));   // AHL Settings' page Storage: where the data lies
                    if (pkg.equals(STARTER)) {   // the page Desktop integration
                        java.util.Map<String, String> shown = DesktopFolders.shown(), desktop = DesktopFolders.desktop();
                        r.putString("shown_downloads", shown.get("Download"));
                        r.putString("shown_documents", shown.get("Documents"));
                        r.putString("desktop_downloads", desktop.get("Download"));
                        r.putString("desktop_documents", desktop.get("Documents"));
                    }
                    r.putBoolean("preparing", false);   // no compilation at install here (pm.dexopt.install=skip)
                    return r;
                }
                case "put": case "once":
                    if (x == null) x = new Bundle();
                    for (String n : x.keySet()) check(pkg, n, x.getString(n));
                    if (method.equals("put") && x.containsKey("backkey")) DesktopBack.shortcut(x.getString("backkey"));   // AOSP's answer first
                    for (String n : x.keySet()) {
                        if (method.equals("put")) put(pkg, n, x.getString(n)); else if (x.getString(n) != null) ONCE.put(pkg + " " + n, x.getString(n));
                    }
                    if (x.containsKey("logs")) { logs(false); return null; }   // at once
                    // the app's next window takes them; "remember off" forgets what is remembered
                    if (x.containsKey("window") || x.containsKey("fullscreen") || x.containsKey("remember") || x.containsKey("place")) {
                        if ("off".equals(x.getString("remember"))) { put(pkg, "size", null); put(pkg, "fullscreen", null); }
                        if ("off".equals(x.getString("place"))) put(pkg, "session", null);
                        return null;
                    }
                    if (x.containsKey("background") || x.containsKey("downloads") || x.containsKey("documents") || x.containsKey("splash")) return null;   // the world's, from its next start
                    // the desktop's side of the windows: told to the bridge at once, nothing of the app's processes changes
                    if (x.containsKey("bar") || x.containsKey("backswipe") || x.containsKey("backkey") || x.containsKey("gestures")) {
                        DesktopTasks.settingsChanged(pkg.equals(STARTER) ? null : pkg);
                        return null;
                    }
                    // taken over when its processes start: for the next start it is stopped now, otherwise when none of it is seen
                    if (method.equals("once") || !visible(pkg)) {
                        // IActivityManager.forceStopPackage: not on the broker's compile class path
                        Object am = android.app.ActivityManager.getService();
                        try { am.getClass().getMethod("forceStopPackage", String.class, int.class).invoke(am, pkg, 0); }
                        catch (ReflectiveOperationException e) { throw new IllegalStateException("forceStopPackage: " + e, e); }
                    }
                    return null;
                case "selftest": {
                    Bundle r = new Bundle();
                    r.putStringArrayList("limits", limits(pm));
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
                case "save":   // the starter's file (its error report) where the user picks it on the desktop
                    if (!pkg.equals(STARTER)) throw new IllegalArgumentException("save " + pkg);
                    DesktopSave.save(x);
                    return null;
                case "perf":
                    return Performance.of(SystemServices.ctx, pkg);
                case "log": {
                    long from = x == null ? -1 : x.getLong("from", -1);
                    java.io.File f = D.logPath(pkg);
                    Bundle r = new Bundle();
                    try (java.io.RandomAccessFile file = new java.io.RandomAccessFile(f, "r")) {
                        long n = file.length();
                        if (from < 0) from = Math.max(0, n - (64 << 10));
                        if (from > n) from = 0;   // rotated (D.logFile): the new file from its start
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
                    new Thread(() -> power.reboot(why), "restart").start();   // ShutdownThread waits for its end: the answer goes first
                    return null;
                }
                case "activation":
                    DesktopTasks.launcherToken(pkg, x == null ? null : x.getString("token"));
                    return null;
                case "menu": {
                    boolean on = x != null && x.getBoolean("on");
                    put(pkg, "menu", on ? null : "off");
                    if (!on) DesktopEntries.removed(pkg);
                    else PackageEvents.run(() -> DesktopEntries.installed(pkg, SystemServices.ctx, true));   // its thread has a Looper
                    Bundle r = new Bundle();
                    Boolean e = DesktopEntries.has(pkg);
                    if (e != null) r.putBoolean("menu_entry", e);
                    return r;
                }
                case "clearcache": {   // the page Storage: the app's cache, as Settings' storage page clears it (the call needs the signature permission INTERNAL_DELETE_CACHE_FILES, which the system has)
                    pm.deleteApplicationCacheFiles(pkg, null);
                    return null;
                }
                default: return null;
            }
        } finally { Binder.restoreCallingIdentity(id); }
    }
    private static android.content.pm.ApplicationInfo info(android.content.pm.PackageManager pm, String pkg) {
        try { return pkg == null ? null : pm.getApplicationInfo(pkg, 0); }
        catch (android.content.pm.PackageManager.NameNotFoundException e) { return null; }
    }
    /** a process of the package that the user sees */
    private static boolean visible(String pkg) {
        java.util.List<android.app.ActivityManager.RunningAppProcessInfo> l = SystemServices.ctx.getSystemService(android.app.ActivityManager.class).getRunningAppProcesses();
        if (l != null) for (android.app.ActivityManager.RunningAppProcessInfo p : l)
            if (p.importance <= android.app.ActivityManager.RunningAppProcessInfo.IMPORTANCE_VISIBLE && p.pkgList != null && java.util.Arrays.asList(p.pkgList).contains(pkg)) return true;
        return false;
    }

}

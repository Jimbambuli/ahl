package ahl;

import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.content.res.Configuration;
import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.drawable.Drawable;
import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.Locale;

/**
 * Desktop entries of installed apps (the launcher's job on Android; here the desktop's menu is the launcher): on
 * install DATA/applications/io.github.Jimbambuli.ApkStarter.PACKAGE.desktop and its icon in DATA/icons/hicolor
 * (256x256 PNG drawn from the app's icon, adaptive icons with their mask), removed on uninstall. DATA is
 * AHL_DESKTOP_DATA (the desktop's XDG_DATA_HOME, bound into the broker's sandbox by box.sh); without it nothing is
 * written. The entry starts the app with the command line (AHL_CLI, else apk-starter on PATH): "start PACKAGE".
 * StartupWMClass is the xdg_toplevel app_id of the app's windows (the package, in a Flatpak PREFIX + package), so the desktop groups the windows with it.
 * MimeType: the link schemes its activities take (VIEW + BROWSABLE, exported); the link comes with %u. In a Flatpak
 * (AHL_DESKTOP_DATA=portal) the DynamicLauncher portal asks the user and writes the entry. The user can have none (AppConfig "menu";
 * the portal's dialog cancelled is the same). The entry is offered once per installation (AppConfig "offered"), as a desktop
 * asks once: not again after the dialog ended without one or the entry was removed on the desktop; an offer that did not reach
 * the portal (none there, or known not to answer) is made at the next start (missing). The starter's switch makes it at any time.
 * The portal's calls are made one at a time; one that ran into its timeout marks the portal as not answering (portalSlow), and
 * until it answers again only GetDesktopEntry asks it (in the background).
 * Name follows the desktop's language (desktopLocale): Name from the app's default resources, Name[ll] from the first desktop language's.
 */
final class DesktopEntries {
    static final String PRODUCT = "io.github.Jimbambuli.ApkStarter", PREFIX = PRODUCT + ".";

    static final boolean PORTAL = "portal".equals(System.getenv("AHL_DESKTOP_DATA"));
    static final String ITF = "org.freedesktop.portal.DynamicLauncher";
    static File data() { String d = System.getenv("AHL_DESKTOP_DATA"); return d == null || !d.startsWith("/") ? null : new File(d); }
    static File entry(File data, String pkg) { return new File(data, "applications/" + PREFIX + pkg + ".desktop"); }
    static File icon(File data, String pkg) { return new File(data, "icons/hicolor/256x256/apps/" + PREFIX + pkg + ".png"); }

    /** Exec argument quoting of the Desktop Entry spec (reserved characters in double quotes, % doubled). */
    static String quote(String a) {
        if (a.matches("[A-Za-z0-9_./=:+-]+")) return a.replace("%", "%%");
        return "\"" + a.replaceAll("([\"`$\\\\])", "\\\\$1").replace("\\", "\\\\").replace("%", "%%") + "\"";
    }
    /** A value on one line (the spec's escapes for newline and backslash). */
    static String value(CharSequence s) { return s.toString().replace("\\", "\\\\").replace("\n", " ").replace("\r", " ").strip(); }

    /** A package of the PackageManager (PackageManagerInternal.getPackage: its parsed activities). asked: the user's switch
     *  (AppConfig "menu" on), else the offer of an installation or update. */
    static void installed(String pkg, Context sys, boolean asked) {
        com.android.server.pm.pkg.AndroidPackage p = com.android.server.LocalServices.getService(android.content.pm.PackageManagerInternal.class).getPackage(pkg);
        if (p == null) return;
        java.util.List<android.content.IntentFilter> f = new java.util.ArrayList<>();
        for (com.android.internal.pm.pkg.component.ParsedActivity a : p.getActivities())
            if (a.isExported()) for (com.android.internal.pm.pkg.component.ParsedIntentInfo i : a.getIntents()) f.add(i.getIntentFilter());
        installed(pkg, sys, f, asked);
    }
    /** filters: the intent filters of its exported activities */
    private static void installed(String pkg, Context sys, java.util.List<android.content.IntentFilter> filters, boolean asked) {
        File data = data();
        if (data == null && !PORTAL || AppConfig.get(pkg, "menu") != null) return;
        if (!launchable(pkg, sys)) {
            D.log("broker: " + pkg + " has no launcher activity: no desktop entry");   // as a launcher shows it
            if (offered(pkg) && Boolean.TRUE.equals(has(pkg))) removed(pkg);   // an update without one: its entry goes
            return;
        }
        Boolean has = has(pkg);
        if (!asked && PORTAL && Boolean.TRUE.equals(has)) return;   // an update: no dialog again, the entry stays
        if (!asked && offered(pkg) && !Boolean.TRUE.equals(has)) return;   // once per installation
        try {
            Context ctx = sys.createPackageContext(pkg, 0);
            ApplicationInfo ai = ctx.getApplicationInfo();
            Configuration c = new Configuration(ctx.getResources().getConfiguration());
            c.setLocale(Locale.ROOT);
            CharSequence name = label(ctx.createConfigurationContext(c), ai, pkg);
            Locale desk = desktopLocale();
            CharSequence local = null;
            if (desk != null) { c.setLocale(desk); local = label(ctx.createConfigurationContext(c), ai, pkg); }
            // the icon: 256 px, as the launcher draws it (adaptive icons: foreground on background in the system mask)
            Drawable d = ai.loadIcon(ctx.getPackageManager());
            String links = links(filters) + fileTypes(filters);   // the desktop gives a link or a file (file:// Uri, Shell.startFile) with %u
            write(data, pkg, pkg, name, local, desk, d, (links.isEmpty() ? "start " : "--uri %u ") + quote(pkg), links);
            AppConfig.put(pkg, "offered", "1");
        } catch (Throwable e) {
            D.log("broker: desktop entry of " + pkg + " not written: " + (e.getCause() != null ? e.getCause() : e));
            if (e instanceof Dbus.Error && slow((Dbus.Error) e)) AppConfig.put(pkg, "offered", "1");   // it reached the portal, which hung on it
        }
    }

    /** Its entry was offered in this installation (AppConfig "offered", gone with the package). */
    static boolean offered(String pkg) { return AppConfig.get(pkg, "offered") != null; }

    /** It has an activity a launcher shows (MAIN, LAUNCHER). */
    static boolean launchable(String pkg, Context sys) {
        return !sys.getPackageManager().queryIntentActivities(new android.content.Intent(android.content.Intent.ACTION_MAIN)
                .addCategory(android.content.Intent.CATEGORY_LAUNCHER).setPackage(pkg), 0).isEmpty();
    }

    /** The entry KEY (PREFIX + KEY + ".desktop") of package pkg: name (local: in the desktop's language desk), icon d, the
     *  command line's arguments args, the link and file types mime; through the portal in a Flatpak. */
    private static void write(File data, String key, String pkg, CharSequence name, CharSequence local, Locale desk, Drawable d, String args, String mime)
            throws java.io.IOException, Dbus.Error {
        java.io.ByteArrayOutputStream png = new java.io.ByteArrayOutputStream();
        if (d != null) {
            Bitmap b = Bitmap.createBitmap(256, 256, Bitmap.Config.ARGB_8888);
            d.setBounds(0, 0, 256, 256);
            d.draw(new Canvas(b));
            b.compress(Bitmap.CompressFormat.PNG, 100, png);
        }
        String cli = System.getenv("AHL_CLI");
        StringBuilder e = new StringBuilder("[Desktop Entry]\nType=Application\n");
        e.append("Name=").append(value(name)).append('\n');
        if (local != null && !local.toString().equals(name.toString()))
            e.append("Name[").append(desk.getLanguage()).append("]=").append(value(local)).append('\n');
        e.append("Exec=").append(quote(PORTAL || cli == null || cli.isEmpty() ? "apk-starter" : cli)).append(' ').append(args).append('\n');
        if (!mime.isEmpty()) e.append("MimeType=").append(mime).append('\n');
        if (d != null && !PORTAL) e.append("Icon=").append(PREFIX).append(key).append('\n');
        e.append("Terminal=false\nStartupNotify=true\nCategories=Utility;\nStartupWMClass=").append(PORTAL ? PREFIX + pkg : pkg).append('\n');
        e.append("X-ApkStarter-Package=").append(pkg).append('\n');
        if (PORTAL) { portal(key, name(local, name), png.toByteArray(), e.toString()); return; }
        File ic = icon(data, key);
        ic.getParentFile().mkdirs();
        if (d != null) {
            File i = new File(ic.getPath() + ".tmp");
            try (FileOutputStream o = new FileOutputStream(i)) { png.writeTo(o); }
            Files.move(i.toPath(), ic.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        }
        File f = entry(data, key), t = new File(f.getPath() + ".tmp");
        f.getParentFile().mkdirs();
        Files.write(t.toPath(), e.toString().getBytes(StandardCharsets.UTF_8));
        Files.move(t.toPath(), f.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        D.log("broker: desktop entry " + f + " (" + value(name) + (local != null ? " / " + value(local) : "") + ")");
    }

    static String name(CharSequence local, CharSequence name) { return value(local != null ? local : name); }

    /** x-scheme-handler types of the app's links; not what is no link of a desktop (files, Android's own). */
    static final java.util.Set<String> NO_LINKS = java.util.Set.of("file", "content", "package", "javascript", "data", "about", "blob", "intent", "android-app", "market");
    static String links(java.util.List<android.content.IntentFilter> filters) {
        java.util.Set<String> s = new java.util.TreeSet<>();
        for (android.content.IntentFilter i : filters) {
            if (!i.hasAction(android.content.Intent.ACTION_VIEW) || !i.hasCategory(android.content.Intent.CATEGORY_BROWSABLE)) continue;
            for (int n = 0; n < i.countDataSchemes(); n++) s.add(i.getDataScheme(n).toLowerCase(Locale.ROOT));
        }
        StringBuilder b = new StringBuilder();
        for (String x : s) if (x.matches("[a-z][a-z0-9+.-]*") && !NO_LINKS.contains(x)) b.append("x-scheme-handler/").append(x).append(';');
        return b.toString();
    }

    /** The file types its activities open (VIEW) or take as a share (SEND, SEND_MULTIPLE): exported, DEFAULT, with a type
     *  and no scheme or content/file; wildcard types as "image/*", never every type. */
    static String fileTypes(java.util.List<android.content.IntentFilter> filters) {
        java.util.Set<String> s = new java.util.TreeSet<>();
        for (android.content.IntentFilter i : filters) {
            if (!(i.hasAction(android.content.Intent.ACTION_VIEW) || i.hasAction(android.content.Intent.ACTION_SEND) || i.hasAction(android.content.Intent.ACTION_SEND_MULTIPLE))
                    || !i.hasCategory(android.content.Intent.CATEGORY_DEFAULT) || i.countDataTypes() == 0) continue;
            boolean files = i.countDataSchemes() == 0;
            for (int n = 0; n < i.countDataSchemes(); n++) files |= i.getDataScheme(n).equals("content") || i.getDataScheme(n).equals("file");
            if (!files) continue;
            for (int n = 0; n < i.countDataTypes(); n++) {
                String t = i.getDataType(n).toLowerCase(Locale.ROOT);
                if (!t.contains("/")) t += "/*";   // IntentFilter keeps "image/*" as "image"
                if (!t.equals("*/*") && t.matches("[a-z0-9.+-]+/[a-z0-9.+*-]+")) s.add(t);
            }
        }
        StringBuilder b = new StringBuilder();
        for (String x : s) b.append(x).append(';');
        return b.toString();
    }

    /** The installed apps (not the system's) with a launcher activity, without an entry and without the user's no (AppConfig
     *  "menu") whose entry was not offered in their installation (no portal then, or one known not to answer): offered now.
     *  Asked only where the entries can be told (the portal answered, or natively the file). */
    static void missing(Context sys) {
        for (android.content.pm.ApplicationInfo a : sys.getPackageManager().getInstalledApplications(0)) {
            String pkg = a.packageName;
            if ((a.flags & ApplicationInfo.FLAG_SYSTEM) == 0 && AppConfig.get(pkg, "menu") == null && !offered(pkg)
                    && launchable(pkg, sys) && Boolean.FALSE.equals(has(pkg))) {
                D.log("broker: " + pkg + " has no desktop entry: offered");
                installed(pkg, sys, false);
            }
        }
    }

    /** The portal's dialog (name editable, as every menu entry of a Flatpak app); what it decides comes later. */
    private static void portal(String pkg, String name, byte[] png, String entry) throws Dbus.Error {
        Dbus bus = bus();
        java.util.Map<String, Object> o = new java.util.HashMap<>();
        o.put("launcher_type", new Dbus.Var("u", 1L)); o.put("editable_name", true); o.put("editable_icon", false);
        try {
            call("PrepareInstall", () -> Portal.request(bus, ITF, "PrepareInstall", "ssva{sv}", new Object[] {"", name, new Dbus.Var("(sv)", new Object[] {"bytes", new Dbus.Var("ay", png)})}, o, (r, m) -> {
                if (r == 0 && m.get("token") != null) {
                    call("Install", () -> bus.call(Portal.NAME, Portal.PATH, ITF, "Install", "sssa{sv}", m.get("token"), PREFIX + pkg + ".desktop", entry, new java.util.HashMap<>()));
                    ENTRIES.put(pkg, true); DesktopTasks.retell(pkg);
                }
                else if (r == 1) AppConfig.put(pkg, "menu", "off");   // the user said no: as the starter's switch "menu" off
                D.log("broker: desktop entry of " + pkg + ": portal response " + r);
            }));
        } catch (Dbus.Error e) { closed(e); throw e; }
    }

    private static Dbus bus;
    /** The connection of all DynamicLauncher calls, kept open: xdg-desktop-portal up to 1.22.1 deadlocks when a peer of the
     *  session bus disconnects while it checks a PrepareInstall's icon (its main thread's on_peer_disconnect waits for the
     *  request lock the checking thread holds, which waits for the main thread's context; upstream issue 2133, fixed after
     *  1.22.1). A connection of its own per call ended right before the next call was such a disconnect. */
    private static synchronized Dbus bus() throws Dbus.Error {
        if (bus == null) bus = Dbus.session();
        return bus;
    }
    /** a call that found the connection closed: the next one opens a new one */
    private static synchronized void closed(Dbus.Error e) {
        if (bus != null && (e.name.contains("Disconnected") || String.valueOf(e.getMessage()).contains("is closed"))) { bus.close(); bus = null; }
    }

    interface Call { void run() throws Dbus.Error; }
    private static final Object CALLS = new Object();
    /** A call of the portal's DynamicLauncher: one at a time; not made while the portal is known not to answer (only
     *  GetDesktopEntry asks it then); one that runs into its timeout marks it so. */
    private static void call(String method, Call c) throws Dbus.Error {
        synchronized (CALLS) {
            if (portalSlow && !method.equals("GetDesktopEntry"))
                throw new Dbus.Error("org.freedesktop.DBus.Error.NoServer", method + " not called: the desktop portal does not answer");
            try { c.run(); }
            catch (Dbus.Error e) {
                if (slow(e)) {
                    if (!portalSlow) D.log("broker: desktop portal does not answer (" + method + ": " + e.getMessage() + "): not called again until it answers");
                    portalSlow = true;
                }
                throw e;
            }
        }
    }
    /** a call's timeout (GDBus: NoReply, or its own "Timeout was reached") */
    static boolean slow(Dbus.Error e) {
        return e.name.contains("NoReply") || e.name.contains("Timeout") || String.valueOf(e.getMessage()).contains("Timeout was reached");
    }

    /** The portal's answers on the entries (GetDesktopEntry, and what Install and Uninstall did), kept: the settings
     *  provider asks at each "get", and a portal whose backend does not answer costs the D-Bus timeout (10 s) per call. */
    private static final java.util.Map<String, Boolean> ENTRIES = new java.util.concurrent.ConcurrentHashMap<>();
    /** Its last question ran into the timeout: nobody waits for it until it answers again (asked in the background). */
    private static volatile boolean portalSlow;
    static boolean portalSlow() { return portalSlow; }   // the self-test (AppConfig "selftest")
    private static final java.util.Map<String, java.util.concurrent.CompletableFuture<Boolean>> ASKING = new java.util.concurrent.ConcurrentHashMap<>();
    private static final java.util.concurrent.ExecutorService ASK = java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "desktop-entries"); t.setDaemon(true); return t;
    });
    static final long WAIT_MS = 1000;   // a portal that answers does so in milliseconds

    /** Whether there is one; null: cannot be told here (or not yet: the portal has not answered). Through the portal: what
     *  it said last, asked again in the background; without an answer so far, waited for at most WAIT_MS, and not at all
     *  while it is known not to answer. */
    static Boolean has(String pkg) {
        File data = data();
        if (data != null) return entry(data, pkg).exists();
        if (!PORTAL) return null;
        java.util.concurrent.CompletableFuture<Boolean> f = ASKING.computeIfAbsent(pkg, p -> {   // one question per entry at a time
            java.util.concurrent.CompletableFuture<Boolean> n = new java.util.concurrent.CompletableFuture<>();
            ASK.execute(() -> { ASKING.remove(p); n.complete(ask(p)); });
            return n;
        });
        Boolean known = ENTRIES.get(pkg);
        if (known != null || portalSlow) return known;
        try { return f.get(WAIT_MS, java.util.concurrent.TimeUnit.MILLISECONDS); }
        catch (java.util.concurrent.TimeoutException | java.util.concurrent.ExecutionException | InterruptedException e) { return ENTRIES.get(pkg); }
    }

    /** GetDesktopEntry; the answer kept (null: no such portal, nothing kept) */
    private static Boolean ask(String pkg) {
        try {
            Dbus bus = bus();
            try { call("GetDesktopEntry", () -> bus.call(Portal.NAME, Portal.PATH, ITF, "GetDesktopEntry", "s", PREFIX + pkg + ".desktop")); return known(pkg, true); }
            catch (Dbus.Error e) {
                closed(e);
                if (e.name.contains("ServiceUnknown") || e.name.contains("UnknownMethod") || e.name.contains("UnknownInterface")) { portalSlow = false; return null; }
                if (slow(e)) return ENTRIES.get(pkg);
                return known(pkg, false);
            }
        } catch (Dbus.Error e) { return null; }
    }
    private static Boolean known(String pkg, boolean b) {
        if (portalSlow) D.log("broker: desktop portal answers again");
        portalSlow = false; ENTRIES.put(pkg, b); return b;
    }

    static CharSequence label(Context res, ApplicationInfo ai, String pkg) {
        if (ai.labelRes != 0) try { return res.getResources().getText(ai.labelRes); } catch (RuntimeException e) { /* below */ }
        return ai.nonLocalizedLabel != null ? ai.nonLocalizedLabel : pkg;
    }

    /** The desktop's first language (LANGUAGE's first entry where LC_ALL, LC_MESSAGES or LANG name a locale, else that
     *  locale), null for C/POSIX. */
    static Locale desktopLocale() {
        String base = null;
        for (String n : new String[] {"LC_ALL", "LC_MESSAGES", "LANG"}) { String e = System.getenv(n); if (e != null && !e.isEmpty()) { base = posixTag(e); break; } }
        if (base == null) return null;
        String lang = System.getenv("LANGUAGE");
        if (lang != null) for (String l : lang.split(":")) { String t = posixTag(l); if (t != null) return Locale.forLanguageTag(t); }
        return Locale.forLanguageTag(base);
    }
    private static String posixTag(String v) {
        if (v == null) return null;
        v = v.replaceAll("[.@].*", "");
        if (v.isEmpty() || v.equals("C") || v.equals("POSIX")) return null;
        return v.replace('_', '-');
    }

    static void removed(String pkg) {
        File data = data();
        if (PORTAL) try {
            Dbus bus = bus();
            call("Uninstall", () -> bus.call(Portal.NAME, Portal.PATH, ITF, "Uninstall", "sa{sv}", PREFIX + pkg + ".desktop", new java.util.HashMap<>()));
            ENTRIES.put(pkg, false); D.log("broker: desktop entry of " + pkg + " removed");
        } catch (Dbus.Error e) { closed(e); D.log("broker: desktop entry of " + pkg + " not removed: " + e); }
        if (data == null) return;
        boolean a = entry(data, pkg).delete(), b = icon(data, pkg).delete();
        if (a || b) D.log("broker: desktop entry of " + pkg + " removed");
    }
}

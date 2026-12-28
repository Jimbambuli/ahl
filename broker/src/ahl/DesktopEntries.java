package ahl;

import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.content.res.Configuration;
import android.graphics.Bitmap;
import java.io.File;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.StandardCopyOption;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;

/** Desktop entries of installed apps (the desktop's menu is the launcher): on install DATA/applications/io.github.Jimbambuli.AHL.PACKAGE.desktop and a 256x256 PNG icon in DATA/icons/hicolor, removed on uninstall. DATA is AHL_DESKTOP_DATA (bound into the broker's sandbox by ahl sandbox); without it nothing is written. */
final class DesktopEntries {
    static final String PRODUCT = "io.github.Jimbambuli.AHL", PREFIX = PRODUCT + ".";

    static File data() { String d = System.getenv("AHL_DESKTOP_DATA"); return d == null || !d.startsWith("/") ? null : new File(d); }
    static File entry(File data, String pkg) { return new File(data, "applications/" + PREFIX + pkg + ".desktop"); }
    static File icon(File data, String pkg) { return new File(data, "icons/hicolor/256x256/apps/" + PREFIX + pkg + ".png"); }

    static String quote(String a) {
        if (a.matches("[A-Za-z0-9_./=:+-]+")) return a.replace("%", "%%");
        return "\"" + a.replaceAll("([\"`$\\\\])", "\\\\$1").replace("\\", "\\\\").replace("%", "%%") + "\"";
    }
    static String value(CharSequence s) { return s.toString().replaceAll("\\p{Cc}", " ").replace("\\", "\\\\").strip(); }

    /** The text of an entry with these lines; a line is one line: IllegalArgumentException for a control character in it. */
    static String text(List<String> lines) {
        StringBuilder b = new StringBuilder("[Desktop Entry]\n");
        for (String l : lines) {
            if (l.chars().anyMatch(Character::isISOControl)) throw new IllegalArgumentException("control character in a desktop entry's " + l.replaceAll("(?s)[^A-Za-z0-9-].*", ""));
            b.append(l).append('\n');
        }
        return b.toString();
    }

    /** asked: the user's switch (AppConfig "menu" on), else the offer of an installation or update. */
    static void installed(String pkg, Context sys, boolean asked) {
        com.android.server.pm.pkg.AndroidPackage p = com.android.server.LocalServices.getService(android.content.pm.PackageManagerInternal.class).getPackage(pkg);
        if (p == null) return;
        java.util.List<android.content.IntentFilter> f = new java.util.ArrayList<>();
        for (com.android.internal.pm.pkg.component.ParsedActivity a : p.getActivities())
            if (a.isExported()) for (com.android.internal.pm.pkg.component.ParsedIntentInfo i : a.getIntents()) f.add(i.getIntentFilter());
        installed(pkg, sys, f, asked);
    }
    private static void installed(String pkg, Context sys, java.util.List<android.content.IntentFilter> filters, boolean asked) {
        File data = data();
        if (data == null || AppConfig.get(pkg, "menu") != null) return;
        if (!launchable(pkg, sys)) {
            D.log("broker: " + pkg + " has no launcher activity: no desktop entry");
            if (offered(pkg) && Boolean.TRUE.equals(has(pkg))) removed(pkg);
            return;
        }
        Boolean has = has(pkg);
        if (!asked && offered(pkg) && !Boolean.TRUE.equals(has)) return;
        try {
            Context ctx = sys.createPackageContext(pkg, 0);
            ApplicationInfo ai = ctx.getApplicationInfo();
            Configuration c = new Configuration(ctx.getResources().getConfiguration());
            c.setLocale(Locale.ROOT);
            CharSequence name = label(ctx.createConfigurationContext(c), ai, pkg);
            Locale desk = desktopLocale();
            CharSequence local = null;
            if (desk != null) { c.setLocale(desk); local = label(ctx.createConfigurationContext(c), ai, pkg); }
            // the icon: 256 px as the launcher draws it (adaptive icons: foreground on background in the system mask)
            Bitmap d = Icons.bitmap(ai, ctx.getPackageManager(), 256);
            // the desktop gives a link or a file (Shell.startFile) with %u
            String links = links(filters) + ((ai.flags & ApplicationInfo.FLAG_SYSTEM) != 0 ? "" : fileTypes(filters));
            write(data, pkg, pkg, name, local, desk, d, (links.isEmpty() ? "start " : "--uri %u ") + quote(pkg), links);
            AppConfig.put(pkg, "offered", "1");
        } catch (Throwable e) {
            D.warn("broker: desktop entry of " + pkg + " not written: " + (e.getCause() != null ? e.getCause() : e));
        }
    }

    /** For the desktop: the file URI of a link to the app's entry, null without one. A copy of it is a link again, and a desktop that moves what is dropped on it takes the link, not the menu's entry. It stays: links to it may be on the desktop. */
    static String link(String pkg) {
        if (!Boolean.TRUE.equals(has(pkg))) return null;
        java.nio.file.Path l = java.nio.file.Paths.get(System.getenv("AHL_HOME"), "links", PREFIX + pkg + ".desktop");
        try {
            Files.createDirectories(l.getParent());
            Files.deleteIfExists(l);
            Files.createSymbolicLink(l, entry(data(), pkg).toPath());
            return android.net.Uri.fromFile(l.toFile()).toString();
        } catch (java.io.IOException e) {
            D.warn("broker: link to the desktop entry of " + pkg + ": " + e);
            return null;
        }
    }
    static boolean offered(String pkg) { return AppConfig.get(pkg, "offered") != null; }

    static boolean launchable(String pkg, Context sys) {
        return !sys.getPackageManager().queryIntentActivities(new android.content.Intent(android.content.Intent.ACTION_MAIN)
                .addCategory(android.content.Intent.CATEGORY_LAUNCHER).setPackage(pkg),
                android.content.pm.PackageManager.MATCH_DIRECT_BOOT_AWARE | android.content.pm.PackageManager.MATCH_DIRECT_BOOT_UNAWARE).isEmpty();   // (also before the user is unlocked)
    }

    private static void write(File data, String key, String pkg, CharSequence name, CharSequence local, Locale desk, Bitmap icon, String args, String mime)
            throws java.io.IOException {
        java.io.ByteArrayOutputStream png = new java.io.ByteArrayOutputStream();
        if (icon != null) icon.compress(Bitmap.CompressFormat.PNG, 100, png);
        String cli = System.getenv("AHL_CLI");
        List<String> e = new ArrayList<>(List.of("Type=Application", "Name=" + value(name)));
        if (local != null && !local.toString().equals(name.toString())) e.add("Name[" + desk.getLanguage() + "]=" + value(local));
        e.add("Exec=" + quote(cli == null || cli.isEmpty() ? "ahl" : cli) + " " + args);
        if (!mime.isEmpty()) e.add("MimeType=" + mime);
        if (icon != null) e.add("Icon=" + PREFIX + key);
        e.addAll(List.of("Terminal=false", "StartupNotify=true", "Categories=Utility;", "StartupWMClass=" + pkg, "X-AHL-Package=" + pkg));
        String text = text(e);
        File ic = icon(data, key);
        ic.getParentFile().mkdirs();
        if (icon != null) {
            File i = new File(ic.getPath() + ".tmp");
            try (FileOutputStream o = new FileOutputStream(i)) { png.writeTo(o); }
            Files.move(i.toPath(), ic.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
            iconsChanged(data);
        }
        File f = entry(data, key), t = new File(f.getPath() + ".tmp");
        f.getParentFile().mkdirs();
        Files.write(t.toPath(), text.getBytes(StandardCharsets.UTF_8));
        Files.move(t.toPath(), f.toPath(), StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE);
        D.log("broker: desktop entry " + f + " (" + value(name) + (local != null ? " / " + value(local) : "") + ")");
        mimeCache(data);
    }

    /** The desktops' icon caches, as xdg-icon-resource does it: hicolor's icon-theme.cache is valid while it is newer than hicolor itself, not than the directory the icon is in; KDE's programs are told. */
    private static void iconsChanged(File data) {
        File theme = new File(data, "icons/hicolor");
        if (!theme.setLastModified(System.currentTimeMillis())) D.warn("broker: " + theme + " not touched: icons may be missing until the desktop reads them again");
        if (new File(theme, "icon-theme.cache").exists()) tool("gtk-update-icon-cache", "-q", "-t", "-f", theme.getPath());
        try {
            Dbus bus = Dbus.session();
            try {
                bus.emit("/KIconLoader", "org.kde.KIconLoader", "iconChanged", "i", 0);
                bus.call("org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus", "GetId", "");   // (answered once the signal is through: closed before, it would be lost)
            } finally { bus.close(); }
        } catch (Dbus.Error e) { D.log("broker: no session bus to tell the new icon: " + e.getMessage()); }
    }

    /** The desktop's MIME cache of DATA/applications (mimeinfo.cache, which GLib reads instead of the entries' MimeType): without it the desktops that read the entries (KDE) still have the types. */
    private static void mimeCache(File data) { tool("update-desktop-database", "-q", new File(data, "applications").getPath()); }

    private static void tool(String... cmd) {
        try {
            ProcessBuilder pb = new ProcessBuilder(cmd).redirectErrorStream(true).redirectOutput(ProcessBuilder.Redirect.to(new File("/dev/null")));
            pb.environment().remove("LD_PRELOAD");
            pb.environment().remove("LD_LIBRARY_PATH");
            int r = pb.start().waitFor();
            if (r != 0) D.warn("broker: " + String.join(" ", cmd) + ": exit " + r);
        } catch (java.io.IOException e) { D.log("broker: no " + cmd[0] + ": the desktop's cache not updated");
        } catch (InterruptedException e) { Thread.currentThread().interrupt(); }
    }

    // pinned shortcuts: the starter is the default launcher (role HOME), so each shortcut it pinned gets an entry that starts it through LauncherApps (`shortcut PACKAGE ID`), gone when unpinned

    private static final java.nio.file.Path SHORTCUTS = java.nio.file.Paths.get("/data/system/shortcut_entries");

    static void shortcuts(Context sys) {
        com.android.server.LocalServices.getService(android.content.pm.ShortcutServiceInternal.class).addListener((pkg, user) -> {
            if (user == 0) ASK.execute(() -> shortcutsOf(pkg));
        });
        // ShortcutService answers once user 0 is unlocked
        sys.registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(Context c, android.content.Intent i) { ASK.execute(DesktopEntries::renewShortcuts); }
        }, new android.content.IntentFilter(android.content.Intent.ACTION_BOOT_COMPLETED));
    }

    private static final String HEX = "x([0-9a-f]{2})+";
    /** A shortcut's id as its entry has it: hex-coded unless it has only desktop file id characters (and does not look coded) */
    static String shortcutArg(String id) {
        if (id.matches("[A-Za-z0-9_-]+") && !id.matches(HEX)) return id;
        return "x" + com.android.internal.util.HexDump.toHexString(id.getBytes(StandardCharsets.UTF_8), false);
    }
    static String shortcutId(String arg) {
        return arg.matches(HEX) ? new String(com.android.internal.util.HexDump.hexStringToByteArray(arg.substring(1)), StandardCharsets.UTF_8) : arg;
    }
    /** The key of the entry of shortcut id of pkg: PACKAGE.shortcut.ARG */
    static String shortcutKey(String pkg, String id) { return pkg + ".shortcut." + shortcutArg(id); }

    /** At the world's start: an entry whose command is not the one written today is written again. */
    private static synchronized void renewShortcuts() {
        java.util.Set<String> stale = new java.util.LinkedHashSet<>(), pkgs = new java.util.LinkedHashSet<>();
        try {
            if (data() == null || !Files.exists(SHORTCUTS)) return;
            List<String> keys = Files.readAllLines(SHORTCUTS);
            for (String k : keys) {
                int i = k.lastIndexOf(".shortcut.");
                if (i < 0) continue;
                String pkg = k.substring(0, i), text = text(k);
                if (text == null || starts(text, pkg, k.substring(i + 10))) continue;
                removed(k);
                stale.add(k); pkgs.add(pkg);
            }
            if (stale.isEmpty()) return;
            keys.removeAll(stale);
            Files.write(SHORTCUTS, keys);
        } catch (java.io.IOException e) { D.warn("broker: " + SHORTCUTS + ": " + e); return; }
        D.log("broker: desktop entries of shortcuts written again: " + stale);
        for (String p : pkgs) shortcutsOf(p);
    }
    /** Whether the entry has one command, the start of shortcut arg of pkg. */
    static boolean starts(String text, String pkg, String arg) {
        List<String> exec = text.lines().filter(l -> l.strip().startsWith("Exec")).collect(java.util.stream.Collectors.toList());
        return exec.size() == 1 && exec.get(0).endsWith(" shortcut " + pkg + " " + arg);
    }
    /** The entry as the desktop has it, null: none. */
    private static String text(String key) throws java.io.IOException {
        File f = entry(data(), key);
        return f.exists() ? Files.readString(f.toPath()) : null;
    }

    private static synchronized void shortcutsOf(String pkg) {
        File data = data();
        if (data == null) return;
        android.content.pm.ShortcutServiceInternal s = com.android.server.LocalServices.getService(android.content.pm.ShortcutServiceInternal.class);
        android.content.ComponentName home = com.android.server.LocalServices.getService(android.content.pm.PackageManagerInternal.class)
                .getDefaultHomeActivity(0);
        java.util.Set<String> keys = new java.util.LinkedHashSet<>(), now = new java.util.LinkedHashSet<>();
        try { if (Files.exists(SHORTCUTS)) keys.addAll(Files.readAllLines(SHORTCUTS)); }
        catch (java.io.IOException e) { D.warn("broker: " + SHORTCUTS + ": " + e); }
        Context sys = SystemServices.ctx;
        if (home != null) {
            String launcher = home.getPackageName();
            int luid;
            try { luid = sys.getPackageManager().getPackageUid(launcher, 0); }
            catch (android.content.pm.PackageManager.NameNotFoundException e) { return; }
            for (android.content.pm.ShortcutInfo si : s.getShortcuts(0, launcher, 0, pkg, null, null, null, null,
                    android.content.pm.LauncherApps.ShortcutQuery.FLAG_MATCH_PINNED, 0, android.os.Process.myPid(), luid)) {
                if (!si.isEnabled()) continue;
                String key = shortcutKey(pkg, si.getId());
                now.add(key);
                if (!keys.contains(key) && shortcut(pkg, si.getId(), si.getShortLabel(), shortcutIcon(s, launcher, pkg, si.getId()))) keys.add(key);
            }
        }
        for (java.util.Iterator<String> i = keys.iterator(); i.hasNext(); ) {
            String k = i.next();
            if (k.startsWith(pkg + ".shortcut.") && !now.contains(k)) { removed(k); i.remove(); }
        }
        try { Files.createDirectories(SHORTCUTS.getParent()); Files.write(SHORTCUTS, keys); }
        catch (java.io.IOException e) { D.warn("broker: " + SHORTCUTS + ": " + e); }
    }

    private static boolean shortcut(String pkg, String id, CharSequence label, Bitmap icon) {
        try {
            Bitmap d = icon != null ? icon : Icons.bitmap(pkg, SystemServices.ctx, 256);
            write(data(), shortcutKey(pkg, id), pkg, label, null, null, d, "shortcut " + pkg + " " + shortcutArg(id), "");
            return true;
        } catch (Throwable e) {
            D.warn("broker: desktop entry of shortcut " + pkg + "/" + id + " not written: " + (e.getCause() != null ? e.getCause() : e));
            return false;
        }
    }

    private static Bitmap shortcutIcon(android.content.pm.ShortcutServiceInternal s, String launcher, String pkg, String id) {
        try {
            int res = s.getShortcutIconResId(0, launcher, pkg, id, 0);
            if (res != 0) return Icons.bitmap(android.graphics.drawable.Icon.createWithResource(pkg, res), SystemServices.ctx, 256);
            try (android.os.ParcelFileDescriptor fd = s.getShortcutIconFd(0, launcher, pkg, id, 0)) {
                return fd == null ? null : Icons.bitmap(android.graphics.ImageDecoder.createSource(() -> new android.content.res.AssetFileDescriptor(fd, 0, -1)), "shortcut " + pkg + "/" + id, 256);
            }
        } catch (Exception e) {
            D.warn("broker: icon of shortcut " + pkg + "/" + id + ": " + e);
            return null;
        }
    }

    static String desktopName(Context sys, String pkg) {
        try {
            Context ctx = sys.createPackageContext(pkg, 0);
            Configuration c = new Configuration(ctx.getResources().getConfiguration());
            c.setLocale(Locale.ROOT);
            CharSequence name = label(ctx.createConfigurationContext(c), ctx.getApplicationInfo(), pkg), local = null;
            Locale desk = desktopLocale();
            if (desk != null) { c.setLocale(desk); local = label(ctx.createConfigurationContext(c), ctx.getApplicationInfo(), pkg); }
            return name(local, name);
        } catch (Exception e) { return null; }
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

    /** The file types its activities open (VIEW) or edit (EDIT): exported, DEFAULT, with a type and no scheme or content/file. A wildcard ("image/*") becomes the types of that kind Android knows (GLib takes no wildcard); never a catch-all. */
    static String fileTypes(java.util.List<android.content.IntentFilter> filters) {
        java.util.Set<String> s = new java.util.TreeSet<>();
        for (android.content.IntentFilter i : filters) {
            if (!(i.hasAction(android.content.Intent.ACTION_VIEW) || i.hasAction(android.content.Intent.ACTION_EDIT))
                    || !i.hasCategory(android.content.Intent.CATEGORY_DEFAULT) || i.countDataTypes() == 0) continue;
            boolean files = i.countDataSchemes() == 0;
            for (int n = 0; n < i.countDataSchemes(); n++) files |= i.getDataScheme(n).equals("content") || i.getDataScheme(n).equals("file");
            if (!files) continue;
            for (int n = 0; n < i.countDataTypes(); n++) {
                String t = i.getDataType(n).toLowerCase(Locale.ROOT);
                if (t.endsWith("/*")) t = t.substring(0, t.length() - 2);
                if (t.equals("*") || t.startsWith("*/")) continue;
                if (t.contains("/")) s.add(t);
                else for (String m : libcore.content.type.MimeMap.getDefault().mimeTypes()) if (m.startsWith(t + "/")) s.add(m);
            }
        }
        s.remove("application/octet-stream");
        s.removeIf(t -> !t.matches("[a-z0-9.+-]+/[a-z0-9.+-]+"));
        StringBuilder b = new StringBuilder();
        for (String x : s) b.append(x).append(';');
        return b.toString();
    }

    /** Installed apps (not the system's) with a launcher activity, no entry and no user's no ("menu"), whose entry was not offered in their installation: offered now, only where the entries can be told. */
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

    private static final java.util.concurrent.ExecutorService ASK = java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "desktop-entries"); t.setDaemon(true); return t;
    });
    /** Whether there is one; null: cannot be told. */
    static Boolean has(String pkg) {
        File data = data();
        return data == null ? null : entry(data, pkg).exists();
    }

    static CharSequence label(Context res, ApplicationInfo ai, String pkg) {
        if (ai.labelRes != 0) try { return res.getResources().getText(ai.labelRes); } catch (RuntimeException e) { }
        return ai.nonLocalizedLabel != null ? ai.nonLocalizedLabel : pkg;
    }

    /** The desktop's first language (LANGUAGE's first entry where LC_ALL, LC_MESSAGES or LANG name a locale, else that locale), null for C/POSIX. */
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
        if (data == null) return;
        boolean a = entry(data, pkg).delete(), b = icon(data, pkg).delete();
        if (a || b) D.log("broker: desktop entry of " + pkg + " removed");
        if (a) mimeCache(data);
        if (b) iconsChanged(data);
    }
}

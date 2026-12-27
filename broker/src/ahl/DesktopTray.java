package ahl;

import android.app.ActivityOptions;
import android.app.usage.UsageStats;
import android.app.usage.UsageStatsManager;
import android.content.Context;
import android.content.Intent;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Set;

/** AHL in the desktop's system tray while the world runs: a StatusNotifierItem whose menu (com.canonical.dbusmenu) is read when the desktop opens it. A desktop without a tray (no org.kde.StatusNotifierWatcher) gets nothing; one that comes later gets it then. The icon is there from the broker's first moments to its last, its menu without function while AHL starts and ends: Plasma shows an icon of its own for a Flatpak that has neither a window nor an item. The icon is no reason to stay (DeviceLife). */
final class DesktopTray {
    private static final String WATCHER = "org.kde.StatusNotifierWatcher", WATCHER_PATH = "/StatusNotifierWatcher",
            ITEM = "org.kde.StatusNotifierItem", ITEM_PATH = "/StatusNotifierItem", MENU = "com.canonical.dbusmenu", MENU_PATH = "/MenuBar";
    private static final String ITEM_XML = "<node><interface name='" + ITEM + "'>"
            + "<property name='Category' type='s' access='read'/><property name='Id' type='s' access='read'/><property name='Title' type='s' access='read'/>"
            + "<property name='Status' type='s' access='read'/><property name='WindowId' type='i' access='read'/><property name='IconName' type='s' access='read'/>"
            + "<property name='IconThemePath' type='s' access='read'/><property name='ItemIsMenu' type='b' access='read'/><property name='Menu' type='o' access='read'/>"
            + "<property name='ToolTip' type='(sa(iiay)ss)' access='read'/><signal name='NewTitle'/><signal name='NewToolTip'/>"
            + "<method name='ContextMenu'><arg type='i' direction='in'/><arg type='i' direction='in'/></method>"
            + "<method name='Activate'><arg type='i' direction='in'/><arg type='i' direction='in'/></method>"
            + "<method name='SecondaryActivate'><arg type='i' direction='in'/><arg type='i' direction='in'/></method>"
            + "<method name='Scroll'><arg type='i' direction='in'/><arg type='s' direction='in'/></method>"
            + "<method name='ProvideXdgActivationToken'><arg type='s' direction='in'/></method>"
            + "</interface></node>";
    private static final String MENU_XML = "<node><interface name='" + MENU + "'>"
            + "<property name='Version' type='u' access='read'/><property name='TextDirection' type='s' access='read'/>"
            + "<property name='Status' type='s' access='read'/><property name='IconThemePath' type='as' access='read'/>"
            + "<method name='GetLayout'><arg type='i' direction='in'/><arg type='i' direction='in'/><arg type='as' direction='in'/><arg type='u' direction='out'/><arg type='(ia{sv}av)' direction='out'/></method>"
            + "<method name='GetGroupProperties'><arg type='ai' direction='in'/><arg type='as' direction='in'/><arg type='a(ia{sv})' direction='out'/></method>"
            + "<method name='GetProperty'><arg type='i' direction='in'/><arg type='s' direction='in'/><arg type='v' direction='out'/></method>"
            + "<method name='Event'><arg type='i' direction='in'/><arg type='s' direction='in'/><arg type='v' direction='in'/><arg type='u' direction='in'/></method>"
            + "<method name='EventGroup'><arg type='a(isvu)' direction='in'/><arg type='ai' direction='out'/></method>"
            + "<method name='AboutToShow'><arg type='i' direction='in'/><arg type='b' direction='out'/></method>"
            + "<method name='AboutToShowGroup'><arg type='ai' direction='in'/><arg type='ai' direction='out'/><arg type='ai' direction='out'/></method>"
            + "<signal name='LayoutUpdated'><arg type='u'/><arg type='i'/></signal>"
            + "</interface></node>";
    private static final int RECENT = 6;
    private static final long RECENT_MS = 30L * 24 * 3600 * 1000;

    private static Context ctx;
    // all below on the D-Bus thread (Dbus.EXEC)
    private static Dbus bus;    // to the watcher, open while the world runs
    private static Dbus item;   // the item's own: closed, the item is gone from the tray
    private static volatile boolean watcher, host, ending;
    private static String only = "AHL is starting", end = "AHL is ending", quit = "Quit AHL";   // only: all the menu says while AHL starts and ends

    /** An entry of the menu; its number stays the same as long as the broker runs (NUMBERS). */
    private static final class Entry {
        final int id; final String label; final Runnable action; final List<Entry> below = new ArrayList<>();
        Entry(String key, String label, Runnable action) {
            id = NUMBERS.computeIfAbsent(key, k -> NUMBERS.size() + 1);
            this.label = label; this.action = action;
        }
        Map<String, Object> properties() {
            Map<String, Object> p = new HashMap<>();
            if (label == null) { p.put("type", "separator"); return p; }
            p.put("label", label.replace("_", "__"));   // (a single one marks the access key)
            if (!below.isEmpty()) p.put("children-display", "submenu");
            else if (action == null) p.put("enabled", false);
            return p;
        }
        Object[] layout(int depth) {
            List<Object> l = new ArrayList<>();
            if (depth != 0) for (Entry e : below) l.add(new Dbus.Var("(ia{sv}av)", e.layout(depth - 1)));
            return new Object[] {id, this == menu ? Map.of("children-display", "submenu") : properties(), l};
        }
        String text() {
            StringBuilder b = new StringBuilder().append(id).append(' ').append(label).append(action != null).append('(');
            for (Entry e : below) b.append(e.text()).append(',');
            return b.append(')').toString();
        }
    }
    private static final Map<String, Integer> NUMBERS = new HashMap<>();
    static { NUMBERS.put("menu", 0); }
    private static Entry menu;
    private static int revision;
    private static String token;   // the desktop's activation token of the click under way

    /** The broker starts: the icon before Android's services */
    static void early() { Dbus.EXEC.execute(() -> {
        String[] t = AppConfig.early("tray_starting", only, "tray_ending", end, "quit", quit);
        only = t[0]; end = t[1]; quit = t[2];
        connect();
    }); }
    /** Android's services are there: the menu works. */
    static void start(Context c) { Dbus.EXEC.execute(() -> {
        ctx = c;
        if (!ending) changed(null);
    }); }
    private static void connect() {
        try {
            bus = Dbus.session();
            bus.subscribe(WATCHER, WATCHER_PATH, WATCHER, "StatusNotifierHostRegistered", (p, i, m, a) -> host());
            bus.subscribe(WATCHER, WATCHER_PATH, WATCHER, "StatusNotifierHostUnregistered", (p, i, m, a) -> host());
            bus.watch(WATCHER, false, present -> {
                watcher = present;
                host();
                show();
            });
        } catch (Dbus.Error e) { D.log("broker: tray: no session bus: " + e.getMessage()); }
    }

    /** Whether the desktop has a tray that shows items. */
    static boolean there() { return watcher && host; }

    /** The switch in AHL Settings has changed. */
    static void settings() { Dbus.EXEC.execute(DesktopTray::show); }

    /** The world ends: the icon stays until the process is gone, and is not registered anew. */
    static void end() {
        ending = true;
        Dbus.EXEC.execute(() -> changed(end));
    }
    private static void changed(String now) {
        only = now;
        if (item == null) { headline = null; return; }
        told(now != null ? now : DeviceLife.headline(DeviceLife.reasons()));
        menu = null;
        item.emit(MENU_PATH, MENU, "LayoutUpdated", "ui", ++revision, 0);
    }

    private static void host() {
        try { host = watcher && Boolean.TRUE.equals(bus.get(WATCHER, WATCHER_PATH, WATCHER, "IsStatusNotifierHostRegistered")); }
        catch (Dbus.Error e) { host = false; D.log("broker: tray: " + e.getMessage()); }
    }

    /** The item is registered with the watcher there is now, or gone (switched off). */
    private static void show() {
        if (ending) return;
        if (AppConfig.get(AppConfig.STARTER, "tray") != null) {
            if (item == null) return;
            item.close();
            item = null;
            D.log("broker: tray: the icon is gone");
            return;
        }
        if (!watcher) return;
        try {
            if (item == null) {
                Dbus b = Dbus.session();
                try {
                    b.export(ITEM_PATH, ITEM_XML, DesktopTray::item);
                    b.export(MENU_PATH, MENU_XML, DesktopTray::menu);
                } catch (Dbus.Error e) { b.close(); throw e; }
                item = b;
            }
            item.call(WATCHER, WATCHER_PATH, WATCHER, "RegisterStatusNotifierItem", "s", ITEM_PATH);
            D.log("broker: tray: the icon is registered");
        } catch (Dbus.Error e) { D.warn("broker: tray: not registered: " + e.getMessage()); }
    }

    private static Object[] properties(Map<String, Object> all, String method, Object[] a) throws Dbus.Error {
        if (method.equals("GetAll")) return new Object[] {"a{sv}", all};
        if (method.equals("Get") && all.containsKey((String) a[1])) return new Object[] {"v", all.get((String) a[1])};
        throw new Dbus.Error("org.freedesktop.DBus.Error.InvalidArgs", "no writable property " + a[1]);
    }

    private static Object[] item(String path, String itf, String method, Object[] a) throws Dbus.Error {
        if (itf.equals(Dbus.PROPS)) {
            Map<String, Object> p = new HashMap<>();
            p.put("Category", "ApplicationStatus");
            p.put("Id", DesktopEntries.PRODUCT);
            String now = headline();
            p.put("Title", now);
            p.put("ToolTip", new Dbus.Var("(sa(iiay)ss)", new Object[] {"", List.of(), now, ""}));
            p.put("Status", "Active");
            p.put("WindowId", new Dbus.Var("i", 0));
            p.put("IconName", DesktopEntries.PRODUCT + "-symbolic");
            String icons = System.getenv("AHL_ICONS");   // (a Flatpak's are the desktop's own)
            p.put("IconThemePath", icons == null ? "" : icons);
            p.put("ItemIsMenu", true);
            p.put("Menu", new Dbus.Var("o", MENU_PATH));
            return properties(p, method, a);
        }
        if (method.equals("ProvideXdgActivationToken")) token = (String) a[0];
        return new Object[] {""};
    }

    private static Object[] menu(String path, String itf, String method, Object[] a) throws Dbus.Error {
        if (itf.equals(Dbus.PROPS)) {
            Map<String, Object> p = new HashMap<>();
            p.put("Version", new Dbus.Var("u", 3));
            p.put("TextDirection", ctx != null && ctx.getResources().getConfiguration().getLayoutDirection() == android.view.View.LAYOUT_DIRECTION_RTL ? "rtl" : "ltr");
            p.put("Status", "normal");
            p.put("IconThemePath", new Dbus.Var("as", List.of()));
            return properties(p, method, a);
        }
        switch (method) {
            case "GetLayout": {
                int id = number(a[0]);
                if (menu == null) read();
                return new Object[] {"u(ia{sv}av)", revision, find(id).layout(number(a[1]))};
            }
            case "GetGroupProperties": {
                List<Object> ids = list(a[0]), l = new ArrayList<>();
                if (menu == null) read();
                if (ids.isEmpty()) for (Entry e : all(menu, new ArrayList<>())) ids.add(e.id);
                for (Object id : ids) for (Entry e : all(menu, new ArrayList<>())) if (e.id == number(id)) l.add(new Object[] {e.id, e.properties()});
                return new Object[] {"a(ia{sv})", l};
            }
            case "GetProperty": {
                Object v = find(number(a[0])).properties().get((String) a[1]);
                if (v == null) throw new Dbus.Error("org.freedesktop.DBus.Error.InvalidArgs", "no property " + a[1]);
                return new Object[] {"v", v};
            }
            case "AboutToShow": return new Object[] {"b", number(a[0]) == 0 && read()};
            case "AboutToShowGroup": {
                List<Object> updated = new ArrayList<>(), unknown = new ArrayList<>();
                for (Object id : list(a[0])) if (number(id) == 0 && read()) updated.add(0);
                return new Object[] {"aiai", updated, unknown};
            }
            case "Event": event(number(a[0]), (String) a[1]); return new Object[] {""};
            case "EventGroup": {
                for (Object e : list(a[0])) event(number(((Object[]) e)[0]), (String) ((Object[]) e)[1]);
                return new Object[] {"ai", List.of()};
            }
            default: throw new Dbus.Error("org.freedesktop.DBus.Error.UnknownMethod", method);
        }
    }
    private static int number(Object o) { return ((Number) o).intValue(); }
    @SuppressWarnings("unchecked") private static List<Object> list(Object o) { return new ArrayList<>((List<Object>) o); }
    private static List<Entry> all(Entry e, List<Entry> to) {
        to.add(e);
        for (Entry b : e.below) all(b, to);
        return to;
    }
    private static Entry find(int id) throws Dbus.Error {
        if (menu == null) read();
        for (Entry e : all(menu, new ArrayList<>())) if (e.id == id) return e;
        throw new Dbus.Error("org.freedesktop.DBus.Error.InvalidArgs", "no entry " + id);
    }

    private static void event(int id, String what) throws Dbus.Error {
        if (!what.equals("clicked")) return;
        Entry e = find(id);
        if (e.action == null) return;
        D.log("broker: tray: " + e.label);
        try { e.action.run(); } finally { token = null; }
    }

    private static String headline;   // as last told
    private static String headline() {
        if (headline == null) headline = only != null ? only : DeviceLife.headline(DeviceLife.reasons());
        return headline;
    }
    /** What keeps the world has been looked at (DeviceLife): the desktop hears of it when it reads otherwise than before. */
    static void state(List<DeviceLife.Reason> reasons) {
        Dbus.EXEC.execute(() -> {
            if (item == null || only != null || !told(DeviceLife.headline(reasons))) return;
            menu = null;
            item.emit(MENU_PATH, MENU, "LayoutUpdated", "ui", ++revision, 0);
        });
    }
    private static boolean told(String now) {
        if (now.equals(headline)) return false;
        headline = now;
        item.emit(ITEM_PATH, ITEM, "NewTitle", "");
        item.emit(ITEM_PATH, ITEM, "NewToolTip", "");
        return true;
    }

    /** The menu as it is now; true if it is another one than before. */
    private static boolean read() {
        Entry m = new Entry("menu", "AHL", null);
        if (only != null) {
            m.below.add(new Entry("head", only, null));
            m.below.add(new Entry("line 2", null, null));
            m.below.add(new Entry("quit", quit, null));
            return taken(m);
        }
        List<DeviceLife.Reason> reasons = DeviceLife.reasons();
        String now = DeviceLife.headline(reasons);
        told(now);
        m.below.add(new Entry("head", now, null));
        Set<String> open = new HashSet<>();
        List<DeviceLife.Reason> rest = new ArrayList<>();
        for (DeviceLife.Reason r : reasons) {
            if (!r.kind.equals("open")) { rest.add(r); continue; }
            open.add(r.pkg);
            if (!r.pkg.equals(AppConfig.STARTER)) m.below.add(new Entry("open " + r.pkg, AppConfig.label(r.pkg), () -> DesktopTasks.bring(r.task, token)));
        }
        int n = 0;
        for (String l : DeviceLife.why(rest)) if (!now.endsWith(l)) m.below.add(new Entry("why " + n++, l, null));
        m.below.add(new Entry("line 1", null, null));
        Entry recent = new Entry("recent", AppConfig.text("tray_recent", "Recently used"), null);
        for (String pkg : recent(open)) recent.below.add(new Entry("app " + pkg, AppConfig.label(pkg), () -> launch(pkg)));
        if (!recent.below.isEmpty()) m.below.add(recent);
        m.below.add(new Entry("settings", AppConfig.text("tray_settings", "Open AHL Settings"), () -> launch(AppConfig.STARTER)));
        m.below.add(new Entry("line 2", null, null));
        m.below.add(new Entry("quit", AppConfig.text("quit", "Quit AHL"), () -> DeviceLife.quit("the tray")));
        return taken(m);
    }
    private static boolean taken(Entry m) {
        boolean other = menu == null || !menu.text().equals(m.text());
        menu = m;
        if (other) revision++;
        return other;
    }

    /** The apps used last that are not open, the last one first (UsageStatsManager). */
    private static List<String> recent(Set<String> open) {
        long now = System.currentTimeMillis();
        Map<String, Long> used = new LinkedHashMap<>();
        for (UsageStats s : ctx.getSystemService(UsageStatsManager.class).queryUsageStats(UsageStatsManager.INTERVAL_BEST, now - RECENT_MS, now))
            if (s.getLastTimeVisible() > 0) used.merge(s.getPackageName(), s.getLastTimeVisible(), Math::max);
        List<Map.Entry<String, Long>> l = new ArrayList<>(used.entrySet());
        l.sort((x, y) -> Long.compare(y.getValue(), x.getValue()));
        List<String> r = new ArrayList<>();
        for (Map.Entry<String, Long> e : l) {
            if (r.size() == RECENT) break;
            String pkg = e.getKey();
            if (!open.contains(pkg) && !pkg.equals(AppConfig.STARTER) && ctx.getPackageManager().getLaunchIntentForPackage(pkg) != null) r.add(pkg);
        }
        return r;
    }

    /** Started as from the desktop's menu; its window may take the focus with the click's token (DesktopTasks). */
    private static void launch(String pkg) {
        Intent i = ctx.getPackageManager().getLaunchIntentForPackage(pkg);
        if (i == null) return;
        ActivityOptions o = ActivityOptions.makeBasic();
        o.setSplashScreenStyle(android.window.SplashScreen.SPLASH_SCREEN_STYLE_SOLID_COLOR);
        DesktopTasks.clickToken(token);
        try { ctx.startActivityAsUser(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK), o.toBundle(), android.os.UserHandle.SYSTEM); }
        catch (RuntimeException e) { D.warn("broker: tray: " + pkg + " not started: " + e); }
        finally { DesktopTasks.clickToken(null); }
    }
}

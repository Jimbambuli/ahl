package ahl;

import android.graphics.Paint;
import android.graphics.Rect;
import android.graphics.Typeface;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;

/**
 * The look of the desktop's own title bars, for the world's window bars (WindowBar; AHL 8.3 §13 stage 5 "desktop style", its
 * part for the bars brought forward): read from the Settings portal (org.freedesktop.portal.Settings ReadAll, SettingChanged
 * from then on), only reading, on the session bus that every sandbox may talk to the portal on (Flatpak's D-Bus proxy lets a
 * sandbox talk to org.freedesktop.portal.*: no right of the manifest). As GTK and Qt programs take it in a sandbox:
 * <ul>
 * <li>KDE (the portal's kde backend gives out kdeglobals, org.kde.kdeglobals.GROUP): KWin's Breeze title bar. Its colors are
 *     the color scheme's Colors:Header, active and [Inactive] (without them [WM] active/inactiveBackground and -Foreground);
 *     with Plasma's "accent color on the title bar" ([General] accentActiveTitlebar) the active one is the accent
 *     ([General] AccentColor, else the portal's accent-color). Breeze keeps the title and the symbols in the active color on
 *     an inactive window, only the bar takes the inactive background (measured on KCalc in round W2c). The title font
 *     ([WM] activeFont, else [General] font; Plasma's default Noto Sans 10), regular, centered. Its size as Breeze computes
 *     it (Decoration::bordersFor, KDecoration's settings): the grid unit is the ink height of "M" in the title font (made
 *     even), the small spacing a quarter of it (at least 2), a button two grid units, the bar max(font height, button) and
 *     four small spacings, the buttons two small spacings apart, the outer ones two small spacings and 1 from the edges.
 *     Its buttons are Breeze's drawn symbols (WindowBar), hovered a circle of the title color with the symbol in the bar's
 *     color, close a red circle (#ff98a2, measured).</li>
 * <li>GNOME, and any desktop whose Settings portal is GTK's (org.gnome.desktop.interface): libadwaita's header bar (its
 *     style sheet, 1.10, measured on a libadwaita window under Mutter in round W2c): 47 px high, flat; light #fafafb with
 *     the text rgb(0 0 6 / 80 %), dark #222226 with white; unfocused the same background, its contents at half opacity;
 *     window buttons 34 px, a 24 px circle of the text color at 10 % (15 % hovered, 30 % pressed), 3 px apart, 7 px from
 *     the edges; Back a flat button of 32 px with corners of 6 px; the title bold in font-name (default Adwaita Sans 11).
 *     Dark or light: the portal's color-scheme (1 dark). libadwaita's header bar has no accent color.</li>
 * <li>The window buttons' order: org.gnome.desktop.wm.preferences button-layout ("appmenu:minimize,maximize,close"), as GTK 4
 *     reads it on Wayland (gdksettings-wayland.c); under KDE kde-gtk-config writes KWin's order (kwinrc) there and the
 *     portal's gtk backend gives it out. Without it the desktop's default: KDE ":minimize,maximize,close", GNOME
 *     "appmenu:close".</li>
 * </ul>
 * Fonts: the broker has Android's fonts, not the desktop's (the device world has no view of the host's fonts and no
 * fontconfig): a family Android has is taken, else Android's sans-serif at the desktop's size and weight. A named deviation.
 * Without a portal or with none of these namespaces: no desktop style, WindowBar keeps WMShell's themed header.
 * Sizes are in the desktop's logical pixels, which are the world's dp (DesktopTasks: the density is the desktop's scale).
 */
final class DesktopLook {
    private DesktopLook() {}

    static final String SETTINGS = "org.freedesktop.portal.Settings", APPEARANCE = "org.freedesktop.appearance",
            GNOME = "org.gnome.desktop.interface", GNOME_WM = "org.gnome.desktop.wm.preferences", KDE = "org.kde.kdeglobals.";

    /** One look of the bars; kind "" is none of the desktop's (WMShell's themed header). */
    static final class Look {
        String kind = "";
        boolean dark;
        int bg, fg, bg2, fg2;              // active bar and text, inactive bar and text (ARGB)
        float height, button, spacing, edge, back, titleSize;   // dp
        Typeface font = Typeface.DEFAULT;
        String family = "sans-serif", layout = "";
        boolean bold;
        int closeHot;                      // KDE: the close button's hovered circle

        @Override public String toString() {
            if (kind.isEmpty()) return "none (WMShell's themed header)";
            return String.format("%s %s, bar %.0f dp, buttons %.0f dp %.0f apart %.0f from the edges, Back %.0f dp, title %s %.1f dp%s,"
                    + " colors #%08x on #%08x, inactive #%08x on #%08x, buttons %s", kind, dark ? "dark" : "light", height, button, spacing, edge,
                    back, family, titleSize, bold ? " bold" : "", fg, bg, fg2, bg2, layout);
        }
    }

    private static final Map<String, Map<String, Object>> ALL = new TreeMap<>();
    private static Look current = new Look();
    private static String why;   // what changed since the look was made last (null: nothing)
    private static Runnable changed;
    private static Dbus bus;   // (kept: its signals)

    /** The look as the portal gives it now; made when it is asked for (its fonts: Android's are ready by then, not at the
     *  broker's start) */
    static synchronized Look current() {
        if (why == null) return current;
        Look l;
        try { l = look(ALL); }
        catch (RuntimeException e) {   // (Android's fonts not ready: asked again next time)
            D.log("desktop look: not made yet (" + e.getMessage() + ")");
            return current;
        }
        if (!l.toString().equals(current.toString())) D.log("desktop look (" + why + "): " + l);
        current = l;
        why = null;
        return l;
    }

    /** Reads the portal once (a thread of its own: it waits for the desktop bridge) and follows its changes; changed runs on a change. */
    static synchronized void start(Runnable onChange) {
        if (changed != null) return;
        changed = onChange;
        Thread t = new Thread(DesktopLook::read, "desktop-look");
        t.setDaemon(true);
        t.start();
    }

    @SuppressWarnings("unchecked")
    private static void read() {
        try {
            Dbus b = Dbus.session();
            b.subscribe(Portal.NAME, Portal.PATH, SETTINGS, "SettingChanged", (p, i, m, a) -> set((String) a[0], (String) a[1], a[2]));
            Map<Object, Object> all = (Map<Object, Object>) b.call(Portal.NAME, Portal.PATH, SETTINGS, "ReadAll", "as",
                    List.of(APPEARANCE, GNOME, GNOME_WM, KDE + "*"))[0];
            synchronized (DesktopLook.class) {
                bus = b;
                for (Map.Entry<Object, Object> n : all.entrySet())
                    for (Map.Entry<Object, Object> k : ((Map<Object, Object>) n.getValue()).entrySet())
                        ALL.computeIfAbsent((String) n.getKey(), x -> new TreeMap<>()).put((String) k.getKey(), k.getValue());
            }
            make("read");
        } catch (Dbus.Error | RuntimeException e) {
            D.log("desktop look: no Settings portal (" + e.getMessage() + "): " + current);
        }
    }

    private static void set(String ns, String key, Object v) {
        if (!ns.equals(APPEARANCE) && !ns.equals(GNOME) && !ns.equals(GNOME_WM) && !ns.startsWith(KDE)) return;
        synchronized (DesktopLook.class) { ALL.computeIfAbsent(ns, x -> new TreeMap<>()).put(key, v); }
        make("changed " + ns + " " + key);
    }

    /** what the portal gave changed: the look is made again when it is asked for next, its users hear it */
    private static void make(String what) {
        synchronized (DesktopLook.class) { why = why == null ? what : why + ", " + what; }
        Runnable r = changed;
        if (r != null) r.run();
    }

    private static Look look(Map<String, Map<String, Object>> all) {
        Map<String, Object> app = ns(all, APPEARANCE), gnome = ns(all, GNOME), general = ns(all, KDE + "General"), wm = ns(all, KDE + "WM"),
                header = ns(all, KDE + "Colors:Header"), inactive = ns(all, KDE + "Colors:Header][Inactive");
        boolean kde = all.keySet().stream().anyMatch(n -> n.startsWith(KDE));
        int scheme = app.get("color-scheme") instanceof Number ? ((Number) app.get("color-scheme")).intValue() : 0;
        Integer accent = app.get("accent-color") instanceof Object[] ? accent((Object[]) app.get("accent-color")) : null;
        String layout = str(ns(all, GNOME_WM).get("button-layout"), null);
        Look l = new Look();
        if (kde) {
            Integer bg = rgb(header.get("BackgroundNormal")), fg = rgb(header.get("ForegroundNormal"));
            Integer bg2 = rgb(inactive.get("BackgroundNormal")), fg2 = rgb(inactive.get("ForegroundNormal"));
            if (bg == null || fg == null) { bg = rgb(wm.get("activeBackground")); fg = rgb(wm.get("activeForeground")); bg2 = fg2 = null; }
            if (bg2 == null || fg2 == null) { bg2 = rgb(wm.get("inactiveBackground")); fg2 = rgb(wm.get("inactiveForeground")); }
            if (bg == null || fg == null) return l;   // no title bar colors: none of KDE's look
            Integer kAccent = rgb(general.get("AccentColor"));
            if ("true".equals(general.get("accentActiveTitlebar")) && (kAccent != null || accent != null)) {
                bg = kAccent != null ? kAccent : accent;
                fg = luminance(bg) > 0.5 ? 0xff000000 : 0xffffffff;
            }
            l.kind = "kde";
            l.bg = bg; l.fg = fg; l.bg2 = bg2 != null ? bg2 : bg; l.fg2 = fg;
            l.dark = luminance(bg) < 0.5;
            String font = str(wm.get("activeFont"), str(general.get("font"), "Noto Sans,10"));
            float pt = points(font);
            l.family = font.split(",")[0];
            l.titleSize = (pt > 0 ? pt : 10f) * 96f / 72f;
            l.bold = false;
            l.font = typeface(l.family, false);
            Paint p = new Paint();
            p.setTypeface(l.font);
            p.setTextSize(l.titleSize);
            Rect m = new Rect();
            p.getTextBounds("M", 0, 1, m);
            int grid = m.height();
            if (grid % 2 != 0) grid++;
            int small = Math.max(2, grid / 4);
            Paint.FontMetrics fm = p.getFontMetrics();
            int fontHeight = Math.round(-fm.ascent) + Math.round(fm.descent), button = grid * 2;
            l.height = Math.max(fontHeight, button) + 4 * small;
            l.button = l.back = button;
            l.spacing = 2 * small;
            l.edge = 2 * small + 1;
            l.closeHot = 0xffff98a2;
            l.layout = layout != null ? layout : ":minimize,maximize,close";
        } else if (!gnome.isEmpty()) {
            l.kind = "gnome";
            l.dark = scheme == 1;
            l.bg = l.bg2 = l.dark ? 0xff222226 : 0xfffafafb;
            l.fg = l.dark ? 0xffffffff : 0xcc000006;
            l.fg2 = l.dark ? 0x80ffffff : 0x66000006;
            l.height = 47; l.button = 34; l.spacing = 3; l.edge = 7; l.back = 32;
            String font = str(gnome.get("font-name"), "Adwaita Sans 11");
            int sp = font.lastIndexOf(' ');
            l.family = sp > 0 ? font.substring(0, sp) : font;
            float pt;
            try { pt = Float.parseFloat(font.substring(sp + 1)); } catch (NumberFormatException | StringIndexOutOfBoundsException e) { pt = 11f; }
            l.titleSize = pt * 96f / 72f;
            l.bold = true;
            l.font = typeface(l.family, true);
            l.layout = layout != null ? layout : "appmenu:close";
        }
        return l;
    }

    /** Android's family of that name if it has one (fonts.xml), else sans-serif; the weight as asked. */
    private static Typeface typeface(String family, boolean bold) {
        Typeface t = Typeface.create(family.toLowerCase(java.util.Locale.ROOT), Typeface.NORMAL);
        if (t == null || t.equals(Typeface.DEFAULT)) t = Typeface.SANS_SERIF;
        return Typeface.create(t, bold ? 700 : 400, false);
    }

    private static Map<String, Object> ns(Map<String, Map<String, Object>> all, String n) { Map<String, Object> m = all.get(n); return m != null ? m : Map.of(); }
    private static String str(Object v, String def) { return v instanceof String && !((String) v).isEmpty() ? (String) v : def; }
    /** QFont::toString "family,pointSize,...": the point size, -1 if none */
    private static float points(String font) {
        String[] f = font.split(",");
        try { return f.length > 1 ? Float.parseFloat(f[1]) : -1f; } catch (NumberFormatException e) { return -1f; }
    }
    /** a KDE color "r,g,b" or "r,g,b,a": ARGB, null if none */
    static Integer rgb(Object v) {
        if (!(v instanceof String)) return null;
        String[] p = ((String) v).split(",");
        try {
            int a = p.length > 3 ? Integer.parseInt(p[3].trim()) : 255;
            return p.length >= 3 ? a << 24 | Integer.parseInt(p[0].trim()) << 16 | Integer.parseInt(p[1].trim()) << 8 | Integer.parseInt(p[2].trim()) : null;
        } catch (NumberFormatException e) { return null; }
    }
    /** accent-color (ddd), each 0..1; out of range: none (the portal's specification) */
    private static Integer accent(Object[] v) {
        int c = 0xff;
        for (int i = 0; i < 3; i++) {
            double d = v.length > i && v[i] instanceof Number ? ((Number) v[i]).doubleValue() : -1;
            if (d < 0 || d > 1) return null;
            c = c << 8 | (int) Math.round(d * 255);
        }
        return c;
    }
    private static double luminance(int c) { return (0.299 * ((c >> 16) & 255) + 0.587 * ((c >> 8) & 255) + 0.114 * (c & 255)) / 255; }
}

package ahl;

import android.graphics.Paint;
import android.graphics.Rect;
import android.graphics.Typeface;
import android.graphics.fonts.Font;
import android.graphics.fonts.FontFamily;
import java.io.File;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;

/**
 * The look of the desktop's own title bars, for the world's window bars (WindowBar; AHL 8.3 §13 stage 5 "desktop style", its
 * part for the bars brought forward): read from the Settings portal (org.freedesktop.portal.Settings ReadAll, again on each
 * SettingChanged: KDE's portal tells only some keys of a change of the color scheme, color-scheme, accent-color and [General]
 * ColorScheme, not the colors of kdeglobals that change with them, measured with xdg-desktop-portal-kde 6.8.4), only reading,
 * on the session bus that every sandbox may talk to the portal on (Flatpak's D-Bus proxy lets a sandbox talk to
 * org.freedesktop.portal.*: no right of the manifest). As GTK and Qt programs take it in a sandbox:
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
 *     style sheet, 1.10, measured on a libadwaita window under Mutter in round W2c): 46 px high as a window's title bar
 *     (min-height of window > headerbar.titlebar and of toolbarview > .top-bar headerbar; an AdwHeaderBar there is 46 px at
 *     any title font up to 20 pt, measured in round SF1), flat; light #fafafb with
 *     the text rgb(0 0 6 / 80 %), dark #222226 with white; unfocused the same background, its contents at half opacity;
 *     window buttons 34 px, a 24 px circle of the text color at 10 % (15 % hovered, 30 % pressed), 3 px apart, 7 px from
 *     the edges; Back a flat button of 32 px with corners of 6 px; the title bold in font-name (default Adwaita Sans 11).
 *     Dark or light: the portal's color-scheme (1 dark). libadwaita's header bar has no accent color.</li>
 * <li>The window buttons' order: org.gnome.desktop.wm.preferences button-layout ("appmenu:minimize,maximize,close"), as GTK 4
 *     reads it on Wayland (gdksettings-wayland.c); under KDE kde-gtk-config writes KWin's order (kwinrc) there and the
 *     portal's gtk backend gives it out. Without it the desktop's default: KDE ":minimize,maximize,close", GNOME
 *     "appmenu:close".</li>
 * </ul>
 * The title's font is the desktop's: its family, size and weight as the portal names it (KDE: QFont's string, its weight;
 * GNOME: font-name, the weight libadwaita's title has), resolved as the desktop resolves it, by fontconfig (fc-match, a host
 * program of the broker's sandbox, as the desktop's toolkits match a font: its aliases, the closest family when the named one
 * is not installed), and loaded from that file into this process alone, which draws the bars (WindowBar: this system
 * process' views); Android's font list (SystemFonts, FontManagerService) stays the device's. The host's fonts are in the
 * broker's sandbox already: in a Flatpak as Flatpak gives them to every sandbox (read only at /run/host/fonts,
 * /run/host/local-fonts and /run/host/user-fonts, the runtime's fontconfig configuration names them), natively in the
 * host's /usr and the user's home (ahl's world_sandbox; fontconfig with the desktop user's home, AHL_DESKTOP_HOME,
 * for the user's fonts and configuration). Without fontconfig or the file: Android's sans-serif at that size and weight.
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
        String family = "sans-serif", layout = "", fontFile;   // fontFile: the desktop's font file, null: Android's sans-serif
        boolean bold;
        int closeHot;                      // KDE: the close button's hovered circle

        @Override public String toString() {
            if (kind.isEmpty()) return "none (WMShell's themed header)";
            return String.format("%s %s, bar %.0f dp, buttons %.0f dp %.0f apart %.0f from the edges, Back %.0f dp, title %s %.1f dp%s (%s),"
                    + " colors #%08x on #%08x, inactive #%08x on #%08x, buttons %s", kind, dark ? "dark" : "light", height, button, spacing, edge,
                    back, family, titleSize, bold ? " bold" : "", fontFile != null ? fontFile : "Android's sans-serif", fg, bg, fg2, bg2, layout);
        }
    }

    private static final Map<String, Map<String, Object>> ALL = new TreeMap<>();
    private static Look current = new Look();
    private static String why;   // what changed since the look was made last (null: nothing)
    private static Runnable changed;
    private static Dbus bus;   // (kept: its signals)
    private static String told;   // the keys the portal told changed since the last read (null: none)
    private static boolean queued;   // a read is to come
    private static final java.util.concurrent.ExecutorService READ = java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "desktop-look");   // one read at a time, in the order of the signals; it waits for the desktop bridge
        t.setDaemon(true);
        return t;
    });

    /** The look as the portal gives it now; made when it is asked for (its fonts: Android's are ready by then, not at the
     *  broker's start) */
    static synchronized Look current() {
        if (why == null) return current;
        Look l;
        try { l = look(ALL); }
        catch (RuntimeException e) {   // (Android's fonts not ready: asked again next time)
            D.warn("desktop look: not made yet (" + e.getMessage() + ")");
            return current;
        }
        if (!l.toString().equals(current.toString())) D.log("desktop look (" + why + "): " + l);
        current = l;
        why = null;
        return l;
    }

    /** Reads the portal and follows its changes; changed runs on a change. */
    static synchronized void start(Runnable onChange) {
        if (changed != null) return;
        changed = onChange;
        queued = true;
        READ.execute(DesktopLook::read);
    }

    /** ReadAll of the namespaces of the look: everything they hold now, in place of what was read before */
    @SuppressWarnings("unchecked")
    private static void read() {
        String what;
        Dbus b;
        synchronized (DesktopLook.class) { what = told; told = null; queued = false; b = bus; }
        try {
            if (b == null) {   // the first read: subscribed before it, a change in between is not lost
                b = Dbus.session();
                b.subscribe(Portal.NAME, Portal.PATH, SETTINGS, "SettingChanged", (p, i, m, a) -> set((String) a[0], (String) a[1], a[2]));
                synchronized (DesktopLook.class) { bus = b; }
            }
            Map<Object, Object> all = (Map<Object, Object>) b.call(Portal.NAME, Portal.PATH, SETTINGS, "ReadAll", "as",
                    List.of(APPEARANCE, GNOME, GNOME_WM, KDE + "*"))[0];
            synchronized (DesktopLook.class) {
                ALL.clear();
                for (Map.Entry<Object, Object> n : all.entrySet())
                    for (Map.Entry<Object, Object> k : ((Map<Object, Object>) n.getValue()).entrySet())
                        ALL.computeIfAbsent((String) n.getKey(), x -> new TreeMap<>()).put((String) k.getKey(), k.getValue());
            }
        } catch (Dbus.Error | RuntimeException e) {
            if (what == null) { D.warn("desktop look: no Settings portal (" + e.getMessage() + "): " + current); return; }
            D.warn("desktop look: the Settings portal not read again (" + e.getMessage() + "): the keys it told");   // (set kept them)
        }
        make(what == null ? "read" : "changed " + what);
    }

    /** SettingChanged: the key kept, the portal read again (the keys that changed with it) */
    private static void set(String ns, String key, Object v) {
        if (!ns.equals(APPEARANCE) && !ns.equals(GNOME) && !ns.equals(GNOME_WM) && !ns.startsWith(KDE)) return;
        synchronized (DesktopLook.class) {
            ALL.computeIfAbsent(ns, x -> new TreeMap<>()).put(key, v);
            told = told == null ? ns + " " + key : told + ", " + ns + " " + key;
            if (queued) return;   // a read to come reads this change too
            queued = true;
        }
        READ.execute(DesktopLook::read);
    }

    /** what the portal gave changed: the look is made again when it is asked for next, its users hear it */
    private static void make(String what) {
        Title t;
        synchronized (DesktopLook.class) { t = title(ALL); }
        if (t != null) resolve(t.family, t.weight);   // here, not on the bars' thread: fontconfig may scan the fonts first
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
            Title t = title(all);
            l.family = t.family;
            l.titleSize = t.pt * 96f / 72f;
            l.bold = t.weight >= 600;
            typeface(l, t.weight);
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
            l.height = 46; l.button = 34; l.spacing = 3; l.edge = 7; l.back = 32;
            Title t = title(all);
            l.family = t.family;
            l.titleSize = t.pt * 96f / 72f;
            l.bold = true;
            typeface(l, t.weight);
            l.layout = layout != null ? layout : "appmenu:close";
        }
        return l;
    }

    /** The title's font as the desktop names it: family, size in points, weight (OpenType's 1..1000). */
    private static final class Title {
        final String family; final float pt; final int weight;
        Title(String family, float pt, int weight) { this.family = family; this.pt = pt; this.weight = weight; }
    }

    /** The title's font of the desktop's look (look: KDE or GNOME), null if the portal gives neither */
    private static Title title(Map<String, Map<String, Object>> all) {
        if (all.keySet().stream().anyMatch(n -> n.startsWith(KDE))) {   // KWin's title font: [WM] activeFont, QFont::toString
            String[] f = str(ns(all, KDE + "WM").get("activeFont"), str(ns(all, KDE + "General").get("font"), "Noto Sans,10")).split(",");
            float pt = f.length > 1 ? number(f[1], 10f) : 10f;
            int w = f.length > 4 ? (int) number(f[4], -1f) : -1;
            // Qt 6 writes 16 fields or more with OpenType's weight; Qt 5's 10 or 11 have its own scale (QFont::fromString converts it)
            if (w >= 0 && f.length < 16) w = legacyWeight(w);
            return new Title(f[0], pt > 0 ? pt : 10f, w > 0 ? w : 400);
        }
        Map<String, Object> gnome = ns(all, GNOME);
        if (gnome.isEmpty()) return null;
        String font = str(gnome.get("font-name"), "Adwaita Sans 11");   // Pango's "FAMILY [STYLE-OPTIONS] SIZE"
        int sp = font.lastIndexOf(' ');
        String size = sp > 0 ? font.substring(sp + 1) : "";
        boolean sized = size.matches("[0-9]+([.][0-9]*)?(px)?");   // points, or pixels (px: at 96 dpi, as Pango has them)
        float pt = !sized ? 11f : size.endsWith("px") ? number(size.substring(0, size.length() - 2), 14.67f) * 0.75f : number(size, 11f);
        return new Title(pangoFamily(sized ? font.substring(0, sp) : font), pt > 0 ? pt : 11f, 700);   // libadwaita's title: font-weight bold
    }

    /** Pango's style options (pango_font_description_from_string: style, variant, weight, stretch, gravity), lower case */
    private static final java.util.Set<String> PANGO_STYLES = java.util.Set.of("normal", "roman", "oblique", "italic",
            "small-caps", "all-small-caps", "petite-caps", "all-petite-caps", "unicase", "title-caps",
            "thin", "ultra-light", "ultralight", "extra-light", "extralight", "light", "semi-light", "semilight", "demi-light",
            "demilight", "book", "regular", "medium", "semi-bold", "semibold", "demi-bold", "demibold", "bold", "ultra-bold",
            "ultrabold", "extra-bold", "extrabold", "heavy", "black", "ultra-black", "ultrablack", "extra-black", "extrablack",
            "ultra-condensed", "extra-condensed", "condensed", "semi-condensed", "semi-expanded", "expanded", "extra-expanded",
            "ultra-expanded", "not-rotated", "south", "upside-down", "north", "rotated-left", "east", "rotated-right", "west");

    /** The family of a Pango font description without its size: its style options at the end are no part of it, as Pango
     *  takes them off ("Cantarell Bold" is Cantarell; libadwaita's title is bold anyway), the first family of a list */
    static String pangoFamily(String d) {
        String f = d.trim();
        for (int sp; (sp = f.lastIndexOf(' ')) > 0 && PANGO_STYLES.contains(f.substring(sp + 1).toLowerCase(java.util.Locale.ROOT)); )
            f = f.substring(0, sp).trim();
        int comma = f.indexOf(',');
        return (comma > 0 ? f.substring(0, comma) : f).trim();
    }

    /** Qt 5's weight (0..99) as Qt 6 converts it: the closest of its named weights */
    private static int legacyWeight(int w) {
        int[][] map = {{0, 100}, {12, 200}, {25, 300}, {50, 400}, {57, 500}, {63, 600}, {75, 700}, {81, 800}, {87, 900}};
        int[] best = map[0];
        for (int[] m : map) if (Math.abs(m[0] - w) < Math.abs(best[0] - w)) best = m;
        return best[1];
    }

    /** family and weight -> {file, face index, family, variable} as fontconfig matches them; an empty array: none */
    private static final Map<String, String[]> MATCHED = new TreeMap<>();
    private static final Map<String, Typeface> LOADED = new TreeMap<>();

    /** The desktop's font for that family and weight as fontconfig matches it (fc-match), once per family and weight. */
    private static String[] resolve(String family, int weight) {
        String key = family + "\0" + weight;
        synchronized (MATCHED) {
            String[] m = MATCHED.get(key);
            if (m != null) return m;
            // fontconfig's pattern: the family escaped (\ - : , are its syntax), the weight by its name
            String[] names = {"thin", "extralight", "light", "regular", "medium", "demibold", "bold", "extrabold", "black"};
            String pattern = family.replaceAll("([\\\\:,-])", "\\\\$1") + ":weight=" + names[Math.max(1, Math.min(9, Math.round(weight / 100f))) - 1];
            m = new String[0];
            try {
                ProcessBuilder pb = new ProcessBuilder("fc-match", "-f", "%{file}\\n%{index}\\n%{family[0]}\\n%{variable}\\n", pattern)
                        .redirectError(ProcessBuilder.Redirect.to(new File("/dev/null")));
                pb.environment().remove("LD_PRELOAD");   // a glibc program of the host or the runtime
                pb.environment().remove("LD_LIBRARY_PATH");
                String home = System.getenv("AHL_DESKTOP_HOME");   // the user's fonts and fontconfig configuration (natively)
                if (home != null) pb.environment().put("HOME", home);
                Process p = pb.start();
                // its few lines fit the pipe: wait first, so that the limit holds when fc-match hangs
                boolean done = p.waitFor(5, java.util.concurrent.TimeUnit.SECONDS);
                String[] out = done ? new String(p.getInputStream().readAllBytes(), java.nio.charset.StandardCharsets.UTF_8).split("\n") : new String[0];
                if (done && p.exitValue() == 0 && out.length >= 3 && out[0].startsWith("/")) m = out;
                else { p.destroyForcibly(); D.log("desktop look: fontconfig has no font for " + pattern); }
            } catch (java.io.IOException | InterruptedException e) {
                D.warn("desktop look: no fontconfig (" + e.getMessage() + "): Android's sans-serif for " + family);
            }
            if (m.length > 0) D.log("desktop look: font " + pattern + " is " + m[2] + " " + m[0] + " (index " + m[1] + ")");
            MATCHED.put(key, m);
            return m;
        }
    }

    /** The look's title font: the desktop's file at that weight (a variable font's instance through its axis wght, a static
     *  one as it is, made bolder by Android when it is lighter than asked), Android's sans-serif for what it lacks; without
     *  it Android's sans-serif. On the bars' thread (Android's fonts ready). */
    private static void typeface(Look l, int weight) {
        String[] m = resolve(l.family, weight);
        Typeface t = null;
        if (m.length > 0) {
            String key = m[0] + "\0" + m[1] + "\0" + weight;
            synchronized (LOADED) {
                t = LOADED.get(key);
                if (t == null) {
                    try {
                        long index = Long.parseLong(m[1]);
                        Font.Builder b = new Font.Builder(new File(m[0])).setTtcIndex((int) (index & 0xffff));
                        if ((index >> 16) != 0 || (m.length > 3 && "True".equals(m[3]))) b.setFontVariationSettings("'wght' " + weight).setWeight(weight);
                        t = new Typeface.CustomFallbackBuilder(new FontFamily.Builder(b.build()).build()).setSystemFallback("sans-serif").build();
                        LOADED.put(key, t);
                    } catch (java.io.IOException | RuntimeException e) {
                        D.warn("desktop look: font " + m[0] + " not loaded (" + e + "): Android's sans-serif");
                    }
                }
            }
        }
        if (t != null) l.fontFile = m[0];
        l.font = Typeface.create(t != null ? t : Typeface.SANS_SERIF, weight, false);
    }

    private static Map<String, Object> ns(Map<String, Map<String, Object>> all, String n) { Map<String, Object> m = all.get(n); return m != null ? m : Map.of(); }
    private static String str(Object v, String def) { return v instanceof String && !((String) v).isEmpty() ? (String) v : def; }
    private static float number(String s, float def) { try { return Float.parseFloat(s.trim()); } catch (NumberFormatException e) { return def; } }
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

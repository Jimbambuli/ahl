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
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** The look of the desktop's own title bars for the world's window bars (WindowBar): read from the Settings portal (ReadAll, again on each SettingChanged, since KDE's portal tells only some keys of a color scheme change). */
final class DesktopLook {
    private DesktopLook() {}

    static final String SETTINGS = "org.freedesktop.portal.Settings", APPEARANCE = "org.freedesktop.appearance",
            GNOME = "org.gnome.desktop.interface", GNOME_WM = "org.gnome.desktop.wm.preferences", KDE = "org.kde.kdeglobals.";

    /** One look of the bars; kind "" is none of the desktop's (WMShell's themed header). */
    static final class Look {
        String kind = "";
        boolean dark;
        int bg, fg, bg2, fg2;
        float height, button, spacing, edge, back, titleSize;
        Typeface font = Typeface.DEFAULT;
        String family = "sans-serif", layout = "", fontFile;
        boolean bold;
        int closeHot;

        @Override public String toString() {
            if (kind.isEmpty()) return "none (WMShell's themed header)";
            return String.format("%s %s, bar %.0f dp, buttons %.0f dp %.0f apart %.0f from the edges, Back %.0f dp, title %s %.1f dp%s (%s),"
                    + " colors #%08x on #%08x, inactive #%08x on #%08x, buttons %s", kind, dark ? "dark" : "light", height, button, spacing, edge,
                    back, family, titleSize, bold ? " bold" : "", fontFile != null ? fontFile : "Android's sans-serif", fg, bg, fg2, bg2, layout);
        }
    }

    private static final Map<String, Map<String, Object>> ALL = new TreeMap<>();
    private static Look current = new Look();
    private static String why;
    private static final List<Runnable> CHANGED = new java.util.concurrent.CopyOnWriteArrayList<>();
    private static final java.util.concurrent.CountDownLatch FIRST = new java.util.concurrent.CountDownLatch(1);   // the first read ended
    private static float textSize = -1;
    private static Dbus bus;
    private static String told;
    private static boolean queued;
    private static final java.util.concurrent.ExecutorService READ = java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
        Thread t = new Thread(r, "desktop-look");
        t.setDaemon(true);
        return t;
    });

    /** The look as the portal gives it now, made when asked for: Android's fonts are ready by then, not at the broker's start */
    static synchronized Look current() {
        if (why == null) return current;
        Look l;
        try { l = look(ALL); }
        catch (RuntimeException e) {
            D.warn("desktop look: not made yet (" + e.getMessage() + ")");
            return current;
        }
        if (!l.toString().equals(current.toString())) D.log("desktop look (" + why + "): " + l);
        current = l;
        why = null;
        return l;
    }

    /** onChange after each read; waits at most ms for the first one: whether the portal answered */
    static boolean listen(Runnable onChange, long ms) {
        synchronized (DesktopLook.class) {
            boolean first = CHANGED.isEmpty();
            CHANGED.add(onChange);
            if (first) { queued = true; READ.execute(DesktopLook::read); }
            else if (why != null) READ.execute(onChange);
        }
        try { if (ms > 0) FIRST.await(ms, java.util.concurrent.TimeUnit.MILLISECONDS); }
        catch (InterruptedException e) { Thread.currentThread().interrupt(); }
        return textSize() >= 0;
    }

    /** A key of the appearance namespace, null: the portal tells it not, or did not answer yet (textSize below 0) */
    static synchronized Object appearance(String key) {
        Object v = ns(ALL, APPEARANCE).get(key);
        return v instanceof Dbus.Var ? ((Dbus.Var) v).value : v;
    }

    /** The desktop's text size in logical pixels, 0: it tells none, below 0: the portal did not answer yet */
    static synchronized float textSize() { return textSize; }

    @SuppressWarnings("unchecked")
    private static void read() {
        String what;
        Dbus b;
        synchronized (DesktopLook.class) { what = told; told = null; queued = false; b = bus; }
        try {
            if (b == null) {
                b = Dbus.session();
                b.subscribe(Portal.NAME, Portal.PATH, SETTINGS, "SettingChanged", (p, i, m, a) -> set((String) a[0], (String) a[1], a[2]));
                boolean[] seen = {false};   // a portal that starts anew, not the one asked here
                b.watch(Portal.NAME, false, present -> { if (present && seen[0]) again(); seen[0] = true; });
                synchronized (DesktopLook.class) { bus = b; }
            }
            // as long as it takes: a portal that hangs may answer later, and one that ends fails the call
            Map<Object, Object> all = (Map<Object, Object>) b.callLong(Portal.NAME, Portal.PATH, SETTINGS, "ReadAll", "as",
                    List.of(APPEARANCE, GNOME, GNOME_WM, KDE + "*"))[0];
            synchronized (DesktopLook.class) {
                ALL.clear();
                for (Map.Entry<Object, Object> n : all.entrySet())
                    for (Map.Entry<Object, Object> k : ((Map<Object, Object>) n.getValue()).entrySet())
                        ALL.computeIfAbsent((String) n.getKey(), x -> new TreeMap<>()).put((String) k.getKey(), k.getValue());
            }
        } catch (Dbus.Error | RuntimeException e) {
            if (what == null) { D.warn("desktop look: no Settings portal (" + e.getMessage() + "): " + current); FIRST.countDown(); return; }
            D.warn("desktop look: the Settings portal not read again (" + e.getMessage() + "): the keys it told");
        }
        make(what == null ? "read" : "changed " + what);
    }

    private static void again() {
        synchronized (DesktopLook.class) {
            if (queued) return;
            queued = true;
        }
        READ.execute(DesktopLook::read);
    }

    private static void set(String ns, String key, Object v) {
        if (!ns.equals(APPEARANCE) && !ns.equals(GNOME) && !ns.equals(GNOME_WM) && !ns.startsWith(KDE)) return;
        synchronized (DesktopLook.class) {
            ALL.computeIfAbsent(ns, x -> new TreeMap<>()).put(key, v);
            told = told == null ? ns + " " + key : told + ", " + ns + " " + key;
        }
        again();
    }

    private static void make(String what) {
        Title t;
        synchronized (DesktopLook.class) { t = title(ALL); textSize = textSize(ALL); }
        FIRST.countDown();
        if (t != null) resolve(t.family, t.weight);
        synchronized (DesktopLook.class) { why = why == null ? what : why + ", " + what; }
        for (Runnable r : CHANGED) r.run();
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
            if (bg == null || fg == null) return l;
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

    private static final class Title {
        final String family; final float pt; final int weight;
        Title(String family, float pt, int weight) { this.family = family; this.pt = pt; this.weight = weight; }
    }

    private static Title title(Map<String, Map<String, Object>> all) {
        if (all.keySet().stream().anyMatch(n -> n.startsWith(KDE))) {
            String[] f = str(ns(all, KDE + "WM").get("activeFont"), str(ns(all, KDE + "General").get("font"), "Noto Sans,10")).split(",");
            float pt = f.length > 1 ? number(f[1], 10f) : 10f;
            int w = f.length > 4 ? (int) number(f[4], -1f) : -1;
            // Qt 6 writes 16 fields or more with OpenType's weight; Qt 5's 10 or 11 have its own scale (QFont::fromString converts it)
            if (w >= 0 && f.length < 16) w = legacyWeight(w);
            return new Title(f[0], pt > 0 ? pt : 10f, w > 0 ? w : 400);
        }
        Map<String, Object> gnome = ns(all, GNOME);
        if (gnome.isEmpty()) return null;
        String font = str(gnome.get("font-name"), "Adwaita Sans 11");
        Matcher size = PANGO_SIZE.matcher(font);
        return new Title(pangoFamily(size.find() ? font.substring(0, size.start()) : font), pangoPoints(font), 700);
    }

    private static final Pattern PANGO_SIZE = Pattern.compile(" ([0-9]+(?:[.][0-9]*)?)(px)?$");

    /** the size of a Pango font description in points, 11 without one */
    private static float pangoPoints(String font) {
        Matcher m = PANGO_SIZE.matcher(font);
        float n = m.find() ? number(m.group(1), 0) : 0;
        return n <= 0 ? 11f : m.group(2) != null ? n * 0.75f : n;
    }

    /** KDE's general font (Qt: family, points or -1, pixels), GNOME's font times its text scaling; the desktops' own default where they tell none */
    private static float textSize(Map<String, Map<String, Object>> all) {
        if (all.keySet().stream().anyMatch(n -> n.startsWith(KDE))) {
            String[] f = str(ns(all, KDE + "General").get("font"), "Noto Sans,10").split(",");
            float pt = f.length > 1 ? number(f[1], 0) : 0, px = f.length > 2 ? number(f[2], 0) : 0;
            return pt > 0 ? pt * 96f / 72f : px > 0 ? px : 10f * 96f / 72f;
        }
        Map<String, Object> gnome = ns(all, GNOME);
        if (gnome.isEmpty()) return 0;
        Object f = gnome.get("text-scaling-factor");
        float scaling = f instanceof Number ? ((Number) f).floatValue() : 1;
        return pangoPoints(str(gnome.get("font-name"), "Adwaita Sans 11")) * 96f / 72f * (scaling > 0 ? scaling : 1);
    }

    private static final java.util.Set<String> PANGO_STYLES = java.util.Set.of("normal", "roman", "oblique", "italic",
            "small-caps", "all-small-caps", "petite-caps", "all-petite-caps", "unicase", "title-caps",
            "thin", "ultra-light", "ultralight", "extra-light", "extralight", "light", "semi-light", "semilight", "demi-light",
            "demilight", "book", "regular", "medium", "semi-bold", "semibold", "demi-bold", "demibold", "bold", "ultra-bold",
            "ultrabold", "extra-bold", "extrabold", "heavy", "black", "ultra-black", "ultrablack", "extra-black", "extrablack",
            "ultra-condensed", "extra-condensed", "condensed", "semi-condensed", "semi-expanded", "expanded", "extra-expanded",
            "ultra-expanded", "not-rotated", "south", "upside-down", "north", "rotated-left", "east", "rotated-right", "west");

    /** The family of a Pango font description without its size: trailing style options are no part of it ("Cantarell Bold" is Cantarell), the first family of a list */
    static String pangoFamily(String d) {
        String f = d.trim();
        for (int sp; (sp = f.lastIndexOf(' ')) > 0 && PANGO_STYLES.contains(f.substring(sp + 1).toLowerCase(java.util.Locale.ROOT)); )
            f = f.substring(0, sp).trim();
        int comma = f.indexOf(',');
        return (comma > 0 ? f.substring(0, comma) : f).trim();
    }

    private static int legacyWeight(int w) {
        int[][] map = {{0, 100}, {12, 200}, {25, 300}, {50, 400}, {57, 500}, {63, 600}, {75, 700}, {81, 800}, {87, 900}};
        int[] best = map[0];
        for (int[] m : map) if (Math.abs(m[0] - w) < Math.abs(best[0] - w)) best = m;
        return best[1];
    }

    private static final Map<String, String[]> MATCHED = new TreeMap<>();
    private static final Map<String, Typeface> LOADED = new TreeMap<>();

    private static String[] resolve(String family, int weight) {
        String key = family + "\0" + weight;
        synchronized (MATCHED) {
            String[] m = MATCHED.get(key);
            if (m != null) return m;
            String[] names = {"thin", "extralight", "light", "regular", "medium", "demibold", "bold", "extrabold", "black"};
            String pattern = family.replaceAll("([\\\\:,-])", "\\\\$1") + ":weight=" + names[Math.max(1, Math.min(9, Math.round(weight / 100f))) - 1];
            m = new String[0];
            try {
                ProcessBuilder pb = new ProcessBuilder("fc-match", "-f", "%{file}\\n%{index}\\n%{family[0]}\\n%{variable}\\n", pattern)
                        .redirectError(ProcessBuilder.Redirect.to(new File("/dev/null")));
                pb.environment().remove("LD_PRELOAD");
                pb.environment().remove("LD_LIBRARY_PATH");
                String home = System.getenv("AHL_DESKTOP_HOME");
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

    /** The look's title font: the desktop's file at that weight (a variable font's instance through axis wght, a static one made bolder by Android if lighter than asked), else Android's sans-serif. On the bars' thread (Android's fonts ready). */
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
    static Integer rgb(Object v) {
        if (!(v instanceof String)) return null;
        String[] p = ((String) v).split(",");
        try {
            int a = p.length > 3 ? Integer.parseInt(p[3].trim()) : 255;
            return p.length >= 3 ? a << 24 | Integer.parseInt(p[0].trim()) << 16 | Integer.parseInt(p[1].trim()) << 8 | Integer.parseInt(p[2].trim()) : null;
        } catch (NumberFormatException e) { return null; }
    }
    static Integer accent(Object[] v) {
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

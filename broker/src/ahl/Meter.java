package ahl;

import android.graphics.Bitmap;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Typeface;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.concurrent.ScheduledFuture;
import java.util.concurrent.TimeUnit;

/**
 * The overlay of measured values in an app's window (AppConfig "overlay", Shift+F12 in the window): drawn here twice a second, shown by the composer as a surface
 * over the window. Nothing is measured, drawn or kept while no window has one. A value that this computer does not tell has no line.
 */
final class Meter {
    private Meter() {}

    static final List<String> ALL = List.of("fps", "time", "cpu", "gpu", "ram");   // AppConfig "overlayshows", in the order they are drawn
    private static final long TICK_MS = 500, RAM_MS = 10000;
    private static final int MEAN = 4;   // ticks the loads are the mean of: a card's load jumps between two readings
    // logical pixels
    private static final float WIDE = 150, PAD = 10, LARGE = 24, SMALL = 13, LINE = 19, CURVE = 34;
    private static final int GROUND = 0xd80e1014, TEXT = 0xffffffff, NAME = 0xffc4cad4, STROKE = 0xff6ee7b7, GRID = 0x40ffffff;

    private static final class One {
        final String pkg;
        final int uid;
        long ramAt, ram = -1;
        One(String pkg) { this.pkg = pkg; android.content.pm.ApplicationInfo a = AppConfig.info(SystemServices.ctx.getPackageManager(), pkg); uid = a == null ? -1 : a.uid; }
    }
    private static final Map<Integer, One> ON = new TreeMap<>();   // by task
    private static ScheduledFuture<?> ticks;
    private static final double[] cpu = new double[MEAN];   // %, -1: not told
    private static final Map<String, double[]> GPU = new TreeMap<>();   // ... of each card an app with an overlay draws with, by its id
    private static int read;
    private static long busy, total;

    static boolean on(String pkg) { return "1".equals(AppConfig.get(pkg, "overlay")); }

    /** Shift+F12 in the task's window */
    static void toggle(String pkg) {
        AppConfig.put(pkg, "overlay", on(pkg) ? null : "1");
        DesktopTasks.settingsChanged(pkg);
    }

    /** The task is there, or its app's setting may be another one; pkg null: it is gone */
    static synchronized void task(int id, String pkg) {
        boolean on = pkg != null && on(pkg);
        if (on == ON.containsKey(id)) return;
        Performance.hold(id, on);
        if (on) ON.put(id, new One(pkg));
        else {
            ON.remove(id);
            if (pkg != null) DesktopTasks.meter(id, null, 0);
        }
        if (ON.isEmpty() == (ticks == null)) return;
        if (ticks == null) {
            read = 0;
            total = 0;
            GPU.clear();
            ticks = Performance.LEASES.scheduleWithFixedDelay(Meter::tick, 0, TICK_MS, TimeUnit.MILLISECONDS);
        } else {
            ticks.cancel(false);
            ticks = null;
        }
    }

    private static synchronized void tick() {
        try {
            boolean loads = false;
            java.util.Set<String> now = new java.util.HashSet<>();   // the cards read in this tick
            for (Map.Entry<Integer, One> e : ON.entrySet()) {
                if (DesktopTasks.away(e.getKey())) continue;
                if (!loads) load();
                loads = true;
                String card = Cards.now(e.getValue().uid);
                double[] gpu = GPU.computeIfAbsent(card, k -> new double[] {-1, -1, -1, -1});
                if (now.add(card)) gpu[(read - 1) % MEAN] = Machine.load(card);
                draw(e.getKey(), e.getValue());
            }
        } catch (RuntimeException e) { D.warn("overlay: " + e); }   // (thrown on, it would be the last tick)
    }

    private static void load() {
        long[] now = Machine.load();   // busy, all (ticks)
        cpu[read % MEAN] = total > 0 && now[1] > total ? 100.0 * (now[0] - busy) / (now[1] - total) : -1;
        busy = now[0];
        total = now[1];
        read++;
    }

    private static double mean(double[] of) {
        double sum = 0;
        int n = 0;
        for (int i = 0; i < Math.min(read, MEAN); i++) if (of[i] >= 0) { sum += of[i]; n++; }
        return n == 0 ? -1 : sum / n;
    }

    private static void draw(int id, One o) {
        String shows = AppConfig.get(o.pkg, "overlayshows");
        List<String> want = shows == null ? ALL : List.of(shows.split(","));
        long[] shown = Performance.shown(id);
        double fps = Performance.drawn(id);
        long now = android.os.SystemClock.elapsedRealtime();
        if (want.contains("ram") && now - o.ramAt >= RAM_MS) {
            o.ram = Performance.memory(o.pkg);
            o.ramAt = now;
        }
        Map<String, String> loads = new java.util.LinkedHashMap<>();
        if (want.contains("cpu")) percent(loads, "CPU", mean(cpu));
        if (want.contains("gpu")) percent(loads, "GPU", mean(GPU.get(Cards.now(o.uid))));
        if (want.contains("ram") && o.ram > 0) loads.put("RAM", o.ram >= 1 << 20 ? String.format("%.1f GB", o.ram / 1048576f) : o.ram / 1024 + " MB");
        boolean large = want.contains("fps"), time = want.contains("time");
        float high = 2 * PAD + (large ? LINE + 6 : 0) + (time ? LINE + CURVE + 4 : 0) + loads.size() * LINE;

        float s = DesktopDensity.scale();
        Bitmap b = Bitmap.createBitmap(Math.round(WIDE * s), Math.round(high * s), Bitmap.Config.ARGB_8888);
        Canvas c = new Canvas(b);
        c.scale(s, s);
        Paint p = new Paint(Paint.ANTI_ALIAS_FLAG);
        p.setColor(GROUND);
        c.drawRoundRect(0, 0, WIDE, high, 8, 8, p);
        p.setFontFeatureSettings("tnum");
        float y = PAD;
        if (large) {
            p.setTypeface(Typeface.create(Typeface.SANS_SERIF, 700, false));
            p.setTextSize(LARGE);
            p.setColor(TEXT);
            String n = String.valueOf(Math.round(fps));
            c.drawText(n, PAD, y + LINE, p);
            float x = PAD + p.measureText(n) + 5;
            p.setTextSize(SMALL);
            p.setColor(NAME);
            c.drawText("FPS", x, y + LINE, p);
            y += LINE + 6;
        }
        p.setTypeface(Typeface.create(Typeface.SANS_SERIF, 500, false));
        p.setTextSize(SMALL);
        if (time) {
            row(c, p, y, "Frametime", fps > 0 ? String.format("%.1f ms", 1000 / fps) : "–");
            y += LINE;
            curve(c, p, y, shown);
            y += CURVE + 4;
        }
        for (Map.Entry<String, String> e : loads.entrySet()) {
            row(c, p, y, e.getKey(), e.getValue());
            y += LINE;
        }
        DesktopTasks.meter(id, b, Math.round(WindowBar.heights(id)[0] / s));
        b.recycle();
    }

    private static void percent(Map<String, String> to, String name, double v) { if (v >= 0) to.put(name, Math.round(v) + " %"); }

    private static void row(Canvas c, Paint p, float y, String name, String value) {
        p.setColor(NAME);
        c.drawText(name, PAD, y + SMALL, p);
        p.setColor(TEXT);
        c.drawText(value, WIDE - PAD - p.measureText(value), y + SMALL, p);
    }

    /** The times between the frames the desktop showed last, from 0 to 50 ms, with a line at 1/60 s */
    private static void curve(Canvas c, Paint p, float y, long[] shown) {
        float most = 50, wide = WIDE - 2 * PAD;
        p.setStyle(Paint.Style.STROKE);
        p.setStrokeWidth(1);
        p.setColor(GRID);
        for (float ms : new float[] {0, 1000 / 60f, 2000 / 60f}) c.drawLine(PAD, y + CURVE * (1 - ms / most), PAD + wide, y + CURVE * (1 - ms / most), p);
        int n = Math.min(shown.length - 1, 120);
        if (n > 1) {
            android.graphics.Path line = new android.graphics.Path();
            for (int i = 0; i < n; i++) {
                float ms = Math.min(most, (shown[shown.length - n + i] - shown[shown.length - n + i - 1]) / 1000f);
                float x = PAD + wide * i / (n - 1), at = y + CURVE * (1 - ms / most);
                if (i == 0) line.moveTo(x, at); else line.lineTo(x, at);
            }
            p.setStrokeWidth(1.5f);
            p.setColor(STROKE);
            c.drawPath(line, p);
        }
        p.setStyle(Paint.Style.FILL);
    }
}

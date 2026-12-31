package ahl;

import android.os.SystemProperties;
import android.util.DisplayMetrics;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;

/**
 * The display's density from the desktop's scale and text size: Android's body text (16 sp) is as large as the desktop's text. A world starts
 * with it as the display's own density (ro.sf.lcd_density), which is «Default» in Android's settings; a change while the world runs is a
 * forced density, as Android's settings set one. What the user chose there stays until the desktop's value is another one.
 */
final class DesktopDensity {
    private DesktopDensity() {}

    private static final float BODY = 16, LEAST = 0.8f, MOST = 1.25f;
    private static final long PORTAL_MS = 300;   // (the last text size then; a later answer is taken as a change)
    private static volatile int scale120 = 120;   // the desktop's scale in 1/120
    private static boolean touch, display;    // display: WindowManager has the display (the composer told its scale)

    /** text: the desktop's text size in logical pixels, 0: not known */
    static int dpi(int scale120, float text, boolean touch) {
        float f = text > 0 ? Math.max(touch ? 1 : LEAST, Math.min(MOST, text / BODY)) : 1;
        return 2 * Math.round(DisplayMetrics.DENSITY_DEFAULT * scale120 / 120f * f / 2);
    }

    /** Before SurfaceFlinger, which reads the property once */
    static void start() {
        long t = System.nanoTime();
        boolean read = DesktopLook.listen(DesktopDensity::text, PORTAL_MS);
        synchronized (DesktopDensity.class) {
            int s = number(DesktopState.last("scale"));
            try {   // ahl_seat's lines (ahl world)
                for (String l : Files.readAllLines(Path.of(System.getenv("AHL_RUN"), "device", "seat"))) {
                    if (l.equals("touch")) touch = true;
                    else if (l.startsWith("scale ")) s = number(l.substring(6));
                }
            } catch (IOException e) { D.warn("desktop density: " + e); }
            if (s > 0) scale120 = s;
            int own = own();
            SystemProperties.set("ro.sf.lcd_density", String.valueOf(own));
            D.log("desktop density: the display starts with " + own + " dpi (scale " + scale120 / 120f + ", text " + textSize() + " px"
                    + (touch ? ", touch" : "") + (read ? "" : ", no answer of the Settings portal") + ") in " + (System.nanoTime() - t) / 1000000 + " ms");
        }
    }

    /** The desktop's pixels per logical pixel */
    static float scale() { return scale120 / 120f; }

    /** The composer's "scale N" */
    static synchronized void scale(int n) {
        if (n <= 0) return;
        scale120 = n;
        display = true;
        take();
    }

    private static synchronized void text() { if (display) take(); }

    /** a portal that does not answer: the size it told last */
    private static float textSize() {
        float t = DesktopLook.textSize();
        if (t >= 0) return t;
        String last = DesktopState.last("text");
        try { return last == null ? 0 : Float.parseFloat(last); } catch (NumberFormatException e) { return 0; }
    }

    private static void take() {
        float text = textSize();
        int own = own();
        String now = String.valueOf(own), what = "desktop tasks: the desktop's scale " + scale120 / 120f + ": ", size = ", text " + text + " px";
        if (now.equals(DesktopState.last("density"))) D.log(what + own + " dpi is the last one taken: the display size stays" + size);
        else try {
            android.view.IWindowManager wm = android.view.WindowManagerGlobal.getWindowManagerService();
            int was = wm.getBaseDisplayDensity(android.view.Display.DEFAULT_DISPLAY);
            D.log(what + "density " + own + " dpi (was " + was + ")" + size);
            if (was != own) wm.setForcedDisplayDensityForUser(android.view.Display.DEFAULT_DISPLAY, own, android.os.UserHandle.USER_SYSTEM);
            DesktopState.taken("density", now);
        } catch (android.os.RemoteException e) { D.warn("desktop density: " + e); return; }
        for (List<String> v : List.of(List.of("scale", String.valueOf(scale120)), List.of("text", String.valueOf(text))))
            if (!v.get(1).equals(DesktopState.last(v.get(0)))) DesktopState.taken(v.get(0), v.get(1));
        DesktopTasks.minSizes();
    }

    /**
     * The density at which a dp is the desktop's logical pixel in a task of density dpi: the desktop's title bars follow neither its text size nor
     * the display size chosen in Android. Beside the density the display has now, which DisplayManager knows before the tasks do (also under WindowManager's lock).
     */
    static int logical(int dpi) {
        android.view.DisplayInfo d = com.android.server.LocalServices.getService(android.hardware.display.DisplayManagerInternal.class)
                .getDisplayInfo(android.view.Display.DEFAULT_DISPLAY);
        return Math.round(dpi * (DisplayMetrics.DENSITY_DEFAULT * scale()) / d.logicalDensityDpi);
    }

    private static int own() { return dpi(scale120, textSize(), touch); }

    private static int number(String s) {
        try { return s == null ? 0 : Integer.parseInt(s.trim()); } catch (NumberFormatException e) { return 0; }
    }
}

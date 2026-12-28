package ahl;

import android.content.res.Configuration;
import android.graphics.Rect;
import android.hardware.display.DisplayManager;
import android.hardware.display.DisplayManagerGlobal;
import android.view.Display;
import java.util.List;

/**
 * The display turns with the desktop's output: the composer has a mode for each way, DisplayManager changes to the one of the output's size.
 * Nothing is stored: a world starts with the output as it stands.
 */
final class DesktopDisplay {
    private DesktopDisplay() {}

    private static final long TURN_MS = 1000;
    private static final Rect last = new Rect();   // the display's bounds the windows are fitted to
    private static volatile long turnedAt = -TURN_MS;   // the output's last turn (uptime, ms)
    private static int[] turning;   // the size (W, H) the display takes, until WindowManager has it (under last)

    /** Before the composer starts: the size of a display without a desktop (ahl headless) */
    static void headless() {
        if (HEADLESS != null) android.os.SystemProperties.set("ro.vendor.ahl.display", HEADLESS);
    }
    static final String HEADLESS = System.getenv("AHL_HEADLESS");   // WxH, null: AHL is for a desktop

    /** Before the bridge connects: the windows follow once WindowManager has the display's new size */
    static void start() {
        android.view.IDisplayWindowListener l = new android.view.IDisplayWindowListener.Stub() {
            @Override public void onDisplayConfigurationChanged(int id, Configuration c) {
                if (id != Display.DEFAULT_DISPLAY) return;
                Rect now = c.windowConfiguration.getMaxBounds();
                synchronized (last) {
                    if (now.equals(last)) return;
                    last.set(now);
                    if (turning != null && now.width() == turning[0] && now.height() == turning[1]) turning = null;
                    last.notifyAll();
                }
                D.log("desktop display: " + now.toShortString());
                DesktopTasks.displayChanged();
            }
            @Override public void onDisplayAdded(int id) {}
            @Override public void onDisplayRemoved(int id) {}
            @Override public void onFixedRotationStarted(int id, int rotation) {}
            @Override public void onFixedRotationFinished(int id) {}
            @Override public void onKeepClearAreasChanged(int id, List<Rect> restricted, List<Rect> unrestricted) {}
            @Override public void onDesktopModeEligibleChanged(int id) {}
            @Override public void onDisplayAddSystemDecorations(int id) {}
            @Override public void onDisplayRemoveSystemDecorations(int id) {}
            @Override public void onDisplayAnimationsDisabledChanged(int id, boolean disabled) {}
        };
        try { android.view.WindowManagerGlobal.getWindowManagerService().registerDisplayWindowListener(l); }
        catch (android.os.RemoteException e) { throw e.rethrowAsRuntimeException(); }
    }

    /** The composer's "display W H": the output's pixels as it stands */
    static void size(android.content.Context ctx, int w, int h) {
        Display d = ctx.getSystemService(DisplayManager.class).getDisplay(Display.DEFAULT_DISPLAY);
        Display.Mode now = d.getMode();
        Display.Mode chosen = DisplayManagerGlobal.getInstance().getUserPreferredDisplayMode(Display.DEFAULT_DISPLAY);
        if (is(now, w, h) && (chosen == null || is(chosen, w, h))) return;
        for (Display.Mode m : d.getSupportedModes())
            if (is(m, w, h)) {
                D.log("desktop display: the output is " + w + "x" + h + ": mode " + m.getModeId() + " (was " + now.getPhysicalWidth() + "x" + now.getPhysicalHeight() + ")");
                turnedAt = android.os.SystemClock.uptimeMillis();
                DesktopTasks.turns();
                synchronized (last) { turning = last.width() == w && last.height() == h ? null : new int[] {w, h}; }
                DisplayManagerGlobal.getInstance().setUserPreferredDisplayMode(Display.DEFAULT_DISPLAY, m, false);
                return;
            }
        D.warn("desktop display: no mode of " + w + "x" + h + ": the display stays " + now.getPhysicalWidth() + "x" + now.getPhysicalHeight());
    }

    /** What the desktop asks for now comes from the output's turn, not from the user */
    static boolean justTurned() { return android.os.SystemClock.uptimeMillis() - turnedAt < TURN_MS; }

    /** A size the desktop asks for with the turn fits the turned display only: cut to the old one it would answer the desktop with a wrong size */
    static void awaitTurned() {
        long end = System.nanoTime() + TURN_MS * 1000000;
        synchronized (last) {
            while (turning != null) {
                long ms = (end - System.nanoTime()) / 1000000;
                if (ms <= 0) {
                    D.warn("desktop display: not " + turning[0] + "x" + turning[1] + " after " + TURN_MS + " ms: " + last.toShortString());
                    turning = null;
                } else try { last.wait(ms); } catch (InterruptedException e) { return; }
            }
        }
    }

    private static boolean is(Display.Mode m, int w, int h) { return m.getPhysicalWidth() == w && m.getPhysicalHeight() == h; }
}

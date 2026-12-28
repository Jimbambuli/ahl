package ahl;

import android.app.ActivityManager;
import android.graphics.Rect;
import android.window.DisplayAreaAppearedInfo;
import android.window.WindowContainerTransaction;

/**
 * The display area of the apps' overlays (vendor/ahl/overlayarea) has the bounds of the desktop's active window without the world's
 * bars: WindowManager lays the overlays out within them, so they, their touches and what they cover are where the bridge shows them.
 */
final class OverlayArea {
    private OverlayArea() {}

    /** com.android.server.wm.OverlayAreaPolicyProvider.FEATURE_APP_OVERLAYS */
    private static final int FEATURE = android.window.DisplayAreaOrganizer.FEATURE_VENDOR_FIRST;

    private static java.util.List<DisplayAreaAppearedInfo> areas;   // WindowManager makes one for each run of layers
    private static Rect bounds;

    /** Task id is active now, or its bounds or bars changed. Without an active window the area stays: nothing shows it. */
    static synchronized void follow(int id) {
        if (id <= 0 || id != DesktopTasks.active()) return;
        long token = android.os.Binder.clearCallingIdentity();
        try {
            ActivityManager.RunningTaskInfo i = DesktopTasks.task(id);
            if (i == null) return;
            Rect b = new Rect(i.configuration.windowConfiguration.getBounds());
            int[] bars = WindowBar.heights(id);
            b.top += bars[0];
            b.bottom -= bars[1];
            if (b.isEmpty() || b.equals(bounds)) return;
            var organizers = DesktopTasks.served().getWindowOrganizerController();
            if (areas == null) {   // only an organizer is told the areas' tokens; without one WindowManager moves their surfaces with the bounds
                var o = new Organizer();
                areas = organizers.getDisplayAreaOrganizerController().registerOrganizer(o, FEATURE).getList();
                organizers.getDisplayAreaOrganizerController().unregisterOrganizer(o);
            }
            WindowContainerTransaction wct = new WindowContainerTransaction();
            for (DisplayAreaAppearedInfo a : areas) wct.setBounds(a.getDisplayAreaInfo().token, b);
            organizers.applyTransaction(wct);
            bounds = b;
            D.log("overlay area: " + b.toShortString() + " of task " + id + " (" + areas.size() + " areas)");
        } catch (android.os.RemoteException | RuntimeException e) {
            D.warn("overlay area: task " + id + ": " + e);
        } finally {
            android.os.Binder.restoreCallingIdentity(token);
        }
    }

    private static final class Organizer extends android.window.IDisplayAreaOrganizer.Stub {
        @Override public void onDisplayAreaAppeared(android.window.DisplayAreaInfo i, android.view.SurfaceControl leash) {}
        @Override public void onDisplayAreaVanished(android.window.DisplayAreaInfo i) {}
        @Override public void onDisplayAreaInfoChanged(android.window.DisplayAreaInfo i) {}
    }
}

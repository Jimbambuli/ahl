package io.github.jimbambuli.ahl.hello;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/** Manifest receiver of io.github.jimbambuli.ahl.prov: logs what it gets; in an ordered broadcast it sets the result data.
 *  ACTIVE: the notifications NotificationManager shows it (the part notify: another app's are not among them). */
public class Rcv extends BroadcastReceiver {
    @Override public void onReceive(Context c, Intent in) {
        System.err.println("RCV " + c.getPackageName() + " got " + in.getAction() + " ordered " + isOrderedBroadcast());
        if ("io.github.jimbambuli.ahl.ACTIVE".equals(in.getAction())) {
            StringBuilder b = new StringBuilder();
            for (android.service.notification.StatusBarNotification n : c.getSystemService(android.app.NotificationManager.class).getActiveNotifications())
                b.append(' ').append(n.getPackageName()).append(':').append(n.getId());
            System.err.println("RCV " + c.getPackageName() + " active notifications" + (b.length() == 0 ? " none" : b));
        }
        if ("io.github.jimbambuli.ahl.OVERLAY".equals(in.getAction())) overlay(c, in.getBooleanExtra("remove", false));
        if (isOrderedBroadcast()) setResultData("from " + c.getPackageName());
    }

    /** OVERLAY (window.sh, G3): an overlay of the app without a window of it (TYPE_APPLICATION_OVERLAY, its user's
     *  SYSTEM_ALERT_WINDOW), teal 200x120 at 300,200 of the display; extra remove: it goes */
    private static android.view.View overlay;
    private static void overlay(Context c, boolean remove) {
        try {
            // a window context of the overlay's type (as AOSP asks of a non-visual context that adds windows)
            Context w = c.createWindowContext(c.getSystemService(android.hardware.display.DisplayManager.class)
                    .getDisplay(android.view.Display.DEFAULT_DISPLAY), android.view.WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY, null);
            android.view.WindowManager wm = w.getSystemService(android.view.WindowManager.class);
            if (overlay != null) wm.removeView(overlay);
            overlay = null;
            if (!remove) {
                android.view.View v = new android.view.View(w);
                v.setBackgroundColor(0xff00838f);
                android.view.WindowManager.LayoutParams lp = new android.view.WindowManager.LayoutParams(200, 120,
                        android.view.WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                        android.view.WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE, android.graphics.PixelFormat.OPAQUE);
                lp.gravity = android.view.Gravity.TOP | android.view.Gravity.LEFT;
                lp.x = 300;
                lp.y = 200;
                wm.addView(v, lp);
                overlay = v;
            }
            System.err.println("RCV " + c.getPackageName() + " overlay " + (remove ? "removed" : "shown"));
        } catch (RuntimeException e) {
            System.err.println("RCV " + c.getPackageName() + " overlay: " + e);
        }
    }
}

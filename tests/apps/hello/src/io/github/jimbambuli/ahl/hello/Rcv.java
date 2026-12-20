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
        if ("io.github.jimbambuli.ahl.OVERLAY".equals(in.getAction())) overlay(c, in.getBooleanExtra("remove", false), in.getStringExtra("kind"));
        if ("io.github.jimbambuli.ahl.LOGCAT".equals(in.getAction())) logcat(c, goAsync());
        if ("io.github.jimbambuli.ahl.LOGBURST".equals(in.getAction())) burst(c, goAsync(), in.getIntExtra("threads", 8), in.getIntExtra("lines", 500));
        if (isOrderedBroadcast()) setResultData("from " + c.getPackageName());
    }

    /** OVERLAY (window.sh, G3): an overlay of the app without a window of it (TYPE_APPLICATION_OVERLAY, its user's
     *  SYSTEM_ALERT_WINDOW), teal 200x120 at 300,200 of the display; extra remove: it goes. Extra kind: an invisible one
     *  that takes neither focus nor touches (NOT_FOCUSABLE, NOT_TOUCHABLE; Waydroid #2426): "clear" the whole display in
     *  transparent pixels, "alpha0" the teal one at window alpha 0, "zero" 0x0 */
    private static android.view.View overlay;
    private static void overlay(Context c, boolean remove, String kind) {
        try {
            // a window context of the overlay's type (as AOSP asks of a non-visual context that adds windows)
            Context w = c.createWindowContext(c.getSystemService(android.hardware.display.DisplayManager.class)
                    .getDisplay(android.view.Display.DEFAULT_DISPLAY), android.view.WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY, null);
            android.view.WindowManager wm = w.getSystemService(android.view.WindowManager.class);
            if (overlay != null) wm.removeView(overlay);
            overlay = null;
            if (!remove) {
                android.view.View v = new android.view.View(w);
                v.setBackgroundColor("clear".equals(kind) ? 0 : 0xff00838f);
                int size = "clear".equals(kind) ? android.view.ViewGroup.LayoutParams.MATCH_PARENT : "zero".equals(kind) ? 0 : -3;
                android.view.WindowManager.LayoutParams lp = new android.view.WindowManager.LayoutParams(size == -3 ? 200 : size,
                        size == -3 ? 120 : size, android.view.WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                        android.view.WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE | (kind != null ? android.view.WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE : 0),
                        kind != null ? android.graphics.PixelFormat.TRANSLUCENT : android.graphics.PixelFormat.OPAQUE);
                if ("alpha0".equals(kind)) lp.alpha = 0;
                lp.gravity = android.view.Gravity.TOP | android.view.Gravity.LEFT;
                lp.x = "clear".equals(kind) ? 0 : 300;
                lp.y = "clear".equals(kind) ? 0 : 200;
                wm.addView(v, lp);
                overlay = v;
            }
            System.err.println("RCV " + c.getPackageName() + " overlay " + (remove ? "removed" : "shown") + (kind != null && !remove ? " " + kind : ""));
        } catch (RuntimeException e) {
            System.err.println("RCV " + c.getPackageName() + " overlay: " + e);
        }
    }

    /** LOGBURST (part logload): THREADS threads log LINES lines each at once (tag BURST, "t THREAD n LINE") */
    private static void burst(Context c, PendingResult r, int threads, int lines) {
        new Thread(() -> {
            Thread[] ts = new Thread[threads];
            long t0 = System.nanoTime();
            for (int t = 0; t < threads; t++) {
                final int k = t;
                ts[t] = new Thread(() -> { for (int n = 0; n < lines; n++) android.util.Log.i("BURST", "t " + k + " n " + n); });
                ts[t].start();
            }
            for (Thread t : ts) try { t.join(); } catch (InterruptedException e) { }
            System.err.println("RCV " + c.getPackageName() + " logburst " + threads * lines + " lines in " + (System.nanoTime() - t0) / 1000000 + " ms");
            r.finish();
        }).start();
    }

    /** LOGCAT (part logcat): what the app's own `logcat -d` reads, as a crash reporter takes its log: a line of its own first,
     *  then the lines it gets (its own: that line; foreign: another process'), its exit and time */
    private static void logcat(Context c, PendingResult r) {
        new Thread(() -> {
            String mark = "RCV logcat mark " + android.os.SystemClock.uptimeMillis();
            android.util.Log.i("Rcv", mark);
            int lines = 0, own = 0, foreign = 0; String err = "", exit = "none"; long t0 = android.os.SystemClock.uptimeMillis();
            try {
                Process p = new ProcessBuilder("/system/bin/logcat", "-d", "-v", "threadtime").start();
                java.io.BufferedReader o = new java.io.BufferedReader(new java.io.InputStreamReader(p.getInputStream()));
                String me = " " + android.os.Process.myPid() + " ";
                for (String l; (l = o.readLine()) != null; ) {
                    lines++;
                    if (l.contains(mark)) own++;
                    else if (l.length() > 31 && !l.substring(18, 31).contains(me)) foreign++;
                }
                if (p.waitFor(10, java.util.concurrent.TimeUnit.SECONDS)) exit = String.valueOf(p.exitValue()); else p.destroyForcibly();
                err = new String(p.getErrorStream().readAllBytes()).trim().replace('\n', '|');
            } catch (Exception e) { err = e.toString(); }
            System.err.println("RCV " + c.getPackageName() + " logcat exit " + exit + " lines " + lines + " own " + own + " foreign "
                    + foreign + " ms " + (android.os.SystemClock.uptimeMillis() - t0) + " err " + (err.isEmpty() ? "none" : err));
            r.finish();
        }, "logcat").start();
    }
}

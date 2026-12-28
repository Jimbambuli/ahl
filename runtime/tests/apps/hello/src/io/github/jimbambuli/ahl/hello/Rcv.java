package io.github.jimbambuli.ahl.hello;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;

/** Manifest receiver of ...ahl.prov: logs what it gets; an ordered broadcast gets result data. ACTIVE: the notifications NotificationManager shows it (not another app's). */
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
        if ("io.github.jimbambuli.ahl.LOGCAT".equals(in.getAction())) logcat(c, goAsync(), in.getBooleanExtra("mark", false));
        if ("io.github.jimbambuli.ahl.LOGREADERS".equals(in.getAction())) readers(c, goAsync(), in.getIntExtra("n", 40));
        if ("io.github.jimbambuli.ahl.LOGBURST".equals(in.getAction())) burst(c, goAsync(), in.getIntExtra("threads", 8), in.getIntExtra("lines", 500));
        if ("io.github.jimbambuli.ahl.HANG".equals(in.getAction())) android.os.SystemClock.sleep(in.getIntExtra("ms", 0));
        if ("io.github.jimbambuli.ahl.EXITS".equals(in.getAction())) exits(c);
        if (isOrderedBroadcast()) setResultData("from " + c.getPackageName());
    }

    /**
     * OVERLAY (overlay.sh): overlays of an app without a window (TYPE_APPLICATION_OVERLAY); extra remove: they go. Extra kind: none, a teal one of 200x120 at
     * 100,200 that takes touches; bubble, 120x120 at the screen's right edge as apps place one, dragged by its touches, a tap is told; field, one that takes the
     * keys; beyond, 120x120 with its red right half beyond the edge (FLAG_LAYOUT_NO_LIMITS); and without focus or touches clear, alpha0, zero (Waydroid #2426), filter (a translucent red one over everything), stack (three red ones of alpha
     * 0.7 over each other at 100,300)
     */
    private static final java.util.List<android.view.View> overlays = new java.util.ArrayList<>();
    private static void overlay(Context c, boolean remove, String kind) {
        try {
            // a window context of the overlay's type, as AOSP asks of a non-visual context that adds windows
            Context w = c.createWindowContext(c.getSystemService(android.hardware.display.DisplayManager.class)
                    .getDisplay(android.view.Display.DEFAULT_DISPLAY), android.view.WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY, null);
            android.view.WindowManager wm = w.getSystemService(android.view.WindowManager.class);
            for (android.view.View v : overlays) wm.removeView(v);
            overlays.clear();
            String k = kind == null ? "" : kind;
            boolean whole = k.equals("clear") || k.equals("filter"), stack = k.equals("stack");
            boolean touched = k.isEmpty() || k.equals("bubble") || k.equals("field") || k.equals("beyond");
            for (int i = 0; i < (stack ? 3 : 1) && !remove; i++) {
                android.view.WindowManager.LayoutParams lp = new android.view.WindowManager.LayoutParams(200, 120, android.view.WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                        k.equals("field") ? android.view.WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL : android.view.WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE,
                        touched ? android.graphics.PixelFormat.OPAQUE : android.graphics.PixelFormat.TRANSLUCENT);
                if (!touched) lp.flags |= android.view.WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE;
                if (whole) lp.width = lp.height = android.view.ViewGroup.LayoutParams.MATCH_PARENT;
                if (k.equals("zero")) lp.width = lp.height = 0;
                if (k.equals("bubble") || k.equals("beyond")) lp.width = lp.height = 120;
                if (k.equals("beyond")) lp.flags |= android.view.WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS;
                if (k.equals("alpha0")) lp.alpha = 0;
                if (stack) lp.alpha = 0.7f;
                lp.gravity = android.view.Gravity.TOP | android.view.Gravity.LEFT;
                lp.x = whole ? 0 : k.equals("bubble") ? c.getResources().getDisplayMetrics().widthPixels - 120 : 100;
                if (k.equals("beyond")) lp.x = wm.getCurrentWindowMetrics().getBounds().width() - 60;
                lp.y = whole ? 0 : stack ? 300 : 200;
                android.view.View v = new Overlay(w, wm, lp, k);
                v.setBackgroundColor(k.equals("clear") ? 0 : k.equals("filter") ? 0x60ff0000 : stack ? 0xffff0000 : 0xff00838f);
                wm.addView(v, lp);
                overlays.add(v);
            }
            System.err.println("RCV " + c.getPackageName() + " overlay " + (remove ? "removed" : "shown") + (kind != null && !remove ? " " + kind : ""));
        } catch (RuntimeException e) {
            System.err.println("RCV " + c.getPackageName() + " overlay: " + e);
        }
    }

    private static final class Overlay extends android.view.View {
        private final android.view.WindowManager wm;
        private final android.view.WindowManager.LayoutParams lp;
        private final String kind;
        private int x, y;
        private float downX, downY;
        Overlay(Context c, android.view.WindowManager wm, android.view.WindowManager.LayoutParams lp, String kind) {
            super(c);
            this.wm = wm; this.lp = lp; this.kind = kind;
            setFocusableInTouchMode(kind.equals("field"));
        }
        @Override protected void onDraw(android.graphics.Canvas c) {
            if (!kind.equals("beyond")) return;
            c.clipRect(getWidth() / 2, 0, getWidth(), getHeight());
            c.drawColor(0xffff0000);
        }
        @Override public boolean onTouchEvent(android.view.MotionEvent e) {
            if (e.getActionMasked() == android.view.MotionEvent.ACTION_DOWN) {
                // where it is, not where it was asked for (at the screen's edge)
                int width = wm.getCurrentWindowMetrics().getBounds().width();
                x = Math.min(lp.x, width - getWidth()); y = lp.y;
                downX = e.getRawX(); downY = e.getRawY();
            }
            float dx = e.getRawX() - downX, dy = e.getRawY() - downY;
            if (kind.equals("bubble") && e.getActionMasked() == android.view.MotionEvent.ACTION_MOVE) {
                lp.x = x + Math.round(dx); lp.y = y + Math.round(dy);
                wm.updateViewLayout(this, lp);
            }
            if (e.getActionMasked() != android.view.MotionEvent.ACTION_MOVE)
                System.err.println("RCV overlay touch " + android.view.MotionEvent.actionToString(e.getActionMasked()) + " moved " + Math.round(dx) + "," + Math.round(dy));
            return true;
        }
        @Override public boolean onKeyUp(int code, android.view.KeyEvent e) {
            System.err.println("RCV overlay key " + android.view.KeyEvent.keyCodeToString(code));
            return true;
        }
        @Override protected void onWindowVisibilityChanged(int v) {
            super.onWindowVisibilityChanged(v);
            System.err.println("RCV overlay visibility " + v);
        }
    }

    /** EXITS: why the app's processes ended, and what the report of one that did not respond says of its main thread; the download cache's directory */
    private static void exits(Context c) {
        String pkg = c.getPackageName();
        for (android.app.ApplicationExitInfo i : c.getSystemService(android.app.ActivityManager.class).getHistoricalProcessExitReasons(null, 0, 0)) {
            String t = "none";
            try (java.io.InputStream in = i.getTraceInputStream()) {
                if (in != null) {
                    String s = new String(in.readAllBytes());
                    t = s.length() + " own " + s.contains("Cmd line: " + pkg) + " other " + s.replace("Cmd line: " + pkg, "").contains("Cmd line: ") + " main " + s.contains("Rcv.onReceive");
                }
            } catch (java.io.IOException e) { t = e.toString(); }
            System.err.println("RCV " + pkg + " exit reason " + i.getReason() + " trace " + t);
        }
        java.io.File d = android.os.Environment.getDownloadCacheDirectory();
        System.err.println("RCV " + pkg + " exits done, cache " + d + " directory " + d.isDirectory() + " writable " + d.canWrite());
    }

    /** LOGBURST: THREADS threads log LINES lines each at once (tag BURST). */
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

    /** LOGCAT: what the app's own logcat reads, as a crash reporter takes it: three own marks (extra mark: only these), then `logcat -d` (entries, own, foreign, other), `-d -t 2`, `-d --pid`, and `-T 1` (a later line comes). */
    private static void logcat(Context c, PendingResult r, boolean markOnly) {
        new Thread(() -> {
            String pkg = c.getPackageName(), mark = "RCV logcat mark " + pkg + " ";
            for (int i = 0; i < 3; i++) android.util.Log.i("Rcv", mark + android.os.SystemClock.uptimeMillis() + " " + i);
            if (markOnly) { System.err.println("RCV " + pkg + " logcat marked"); r.finish(); return; }
            int me = android.os.Process.myPid();
            long t0 = android.os.SystemClock.uptimeMillis();
            String[] d = run(10, "-d", "-v", "threadtime");
            int lines = 0, own = 0, foreign = 0, other = 0;
            for (String l : d[2].split("\n")) {
                int p = pid(l);
                if (p < 0) continue;
                lines++;
                if (l.contains(mark)) own++;
                else if (l.contains("RCV logcat mark ")) other++;
                if (p != me) foreign++;
            }
            long ms = android.os.SystemClock.uptimeMillis() - t0;
            String[] t = run(10, "-d", "-t", "2", "-v", "threadtime");
            int tail = 0; for (String l : t[2].split("\n")) if (pid(l) >= 0) tail++;
            String[] q = run(10, "-d", "--pid=" + me, "-v", "threadtime");
            int pidLines = 0, pidOwn = 0; for (String l : q[2].split("\n")) { int p = pid(l); if (p >= 0) { pidLines++; if (p == me) pidOwn++; } }
            String stream = stream(mark);
            System.err.println("RCV " + pkg + " logcat exit " + d[0] + " lines " + lines + " own " + own + " foreign " + foreign + " other " + other
                    + " ms " + ms + " tail " + t[0] + " " + tail + " pid " + q[0] + " " + pidOwn + "/" + pidLines + " stream " + stream
                    + " err " + (d[1].isEmpty() ? "none" : d[1]));
            r.finish();
        }, "logcat").start();
    }

    /** LOGREADERS: n connections to the app's log at once, for lines of a process there is not; how many are served; then all are closed, and the app logs nothing more */
    private static void readers(Context c, PendingResult r, int n) {
        new Thread(() -> {
            java.util.List<android.net.LocalSocket> all = new java.util.ArrayList<>();
            int kept = 0;
            for (int i = 0; i < n; i++) try {
                android.net.LocalSocket s = new android.net.LocalSocket(android.net.LocalSocket.SOCKET_SEQPACKET);
                all.add(s);
                s.connect(new android.net.LocalSocketAddress("/dev/socket/logdr", android.net.LocalSocketAddress.Namespace.FILESYSTEM));
                s.getOutputStream().write("stream lids=0 pid=2147483647".getBytes());
            } catch (java.io.IOException e) { }   // closed already
            android.os.SystemClock.sleep(2000);
            for (android.net.LocalSocket s : all) try {
                s.setSoTimeout(20);
                if (s.getInputStream().read() >= 0) kept++;
            } catch (java.io.IOException e) { if (String.valueOf(e.getMessage()).contains("Try again")) kept++; }
            System.err.println("RCV " + c.getPackageName() + " logreaders " + n + " kept " + kept);
            android.os.SystemClock.sleep(5000);
            for (android.net.LocalSocket s : all) try { s.close(); } catch (java.io.IOException e) { }
            r.finish();
        }, "logreaders").start();
    }

    private static String[] run(int s, String... args) {
        String exit = "none", err = "", out = "";
        try {
            java.util.List<String> a = new java.util.ArrayList<>(java.util.Arrays.asList(args));
            a.add(0, "/system/bin/logcat");
            Process p = new ProcessBuilder(a).start();
            java.util.concurrent.CompletableFuture<byte[]> o = java.util.concurrent.CompletableFuture.supplyAsync(() -> {
                try { return p.getInputStream().readAllBytes(); } catch (java.io.IOException e) { return new byte[0]; } });
            if (p.waitFor(s, java.util.concurrent.TimeUnit.SECONDS)) exit = String.valueOf(p.exitValue()); else p.destroyForcibly();
            out = new String(o.get(s, java.util.concurrent.TimeUnit.SECONDS));
            err = new String(p.getErrorStream().readAllBytes()).trim().replace('\n', '|');
        } catch (Exception e) { err = e.toString(); }
        return new String[] {exit, err, out};
    }

    private static String stream(String mark) {
        boolean first = false, late = false;
        Process p = null;
        try {
            p = new ProcessBuilder("/system/bin/logcat", "-T", "1", "-v", "threadtime").start();
            java.util.concurrent.LinkedBlockingQueue<String> q = new java.util.concurrent.LinkedBlockingQueue<>();
            final java.io.BufferedReader o = new java.io.BufferedReader(new java.io.InputStreamReader(p.getInputStream()));
            Thread t = new Thread(() -> { try { for (String l; (l = o.readLine()) != null; ) q.add(l); } catch (java.io.IOException e) { } });
            t.setDaemon(true);
            t.start();
            String late0 = mark + "late " + android.os.SystemClock.uptimeMillis();
            for (String l; !first && (l = q.poll(5, java.util.concurrent.TimeUnit.SECONDS)) != null; ) first = pid(l) >= 0;
            android.util.Log.i("Rcv", late0);
            for (String l; !late && (l = q.poll(5, java.util.concurrent.TimeUnit.SECONDS)) != null; ) late = l.contains(late0);
        } catch (Exception e) { }
        if (p != null) p.destroyForcibly();
        return (first ? "first" : "none") + " " + (late ? "late" : "none");
    }

    private static int pid(String l) {
        String[] f = l.trim().split(" +", 5);
        if (f.length < 5 || !f[0].matches("\\d\\d-\\d\\d")) return -1;
        try { return Integer.parseInt(f[2]); } catch (NumberFormatException e) { return -1; }
    }
}

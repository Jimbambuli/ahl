package io.github.jimbambuli.ahl.ndktest;

import android.app.Activity;
import android.graphics.Canvas;
import android.graphics.Color;
import android.view.Surface;
import android.view.SurfaceControl;
import android.view.SurfaceHolder;
import android.view.SurfaceView;
import android.view.View;
import android.widget.FrameLayout;

/** Layers an app shows as it likes (tests/smoke/composer.sh): a SurfaceView with the native code's layers (Layers.show) or one that names another app's task, beside a view that draws all the time. */
final class Layers {
    static native String show(String what, Surface s);

    static void run(Activity a) {
        final String what = a.getIntent().getStringExtra("what");
        final int task = a.getIntent().getIntExtra("task", 0);
        a.runOnUiThread(() -> {
            FrameLayout f = new FrameLayout(a);
            final int[] drawn = {0};
            f.addView(new View(a) {
                @Override protected void onSizeChanged(int w, int h, int ow, int oh) {   // its first frame at a new size takes long
                    if (drawn[0] > 0 && "pipsoon".equals(what)) android.os.SystemClock.sleep(1500);
                }
                @Override protected void onDraw(Canvas c) {
                    c.drawColor(what.startsWith("pip") ? 0xffd81b60 : 0xff5e35b1);
                    c.drawRect(0, 0, drawn[0]++ % 64, 8, new android.graphics.Paint());
                    if (drawn[0] == 1 && "pipsoon".equals(what))
                        new Thread(() -> { android.os.SystemClock.sleep(500); Main.log("pip " + a.enterPictureInPictureMode(new android.app.PictureInPictureParams.Builder().build())); }).start();
                    if (!what.startsWith("pip") && !"slow".equals(what) && !"quick".equals(what)) invalidate();
                }
            });
            a.setContentView(f);
            if ("pip".equals(what)) {
                f.postDelayed(() -> Main.log("pip " + a.enterPictureInPictureMode(new android.app.PictureInPictureParams.Builder().build())), 1500);
                return;
            }
            if ("pipsoon".equals(what)) return;
            SurfaceView v = new SurfaceView(a);
            FrameLayout.LayoutParams p = new FrameLayout.LayoutParams(256, 160);
            p.topMargin = 200;
            v.setZOrderOnTop(true);
            v.getHolder().addCallback(new SurfaceHolder.Callback() {
                public void surfaceCreated(SurfaceHolder h) {
                    new Thread(() -> {
                        try {
                            Thread.sleep(1500);
                            int n = drawn[0];
                            long t = System.nanoTime();
                            if ("round".equals(what)) new SurfaceControl.Transaction().setCornerRadius(v.getSurfaceControl(), 20).apply();   // SurfaceFlinger composes it
                            if ("slow".equals(what)) beside(v);
                            String r = "task".equals(what) ? task(a, v, task) : show(what, h.getSurface());
                            Main.log("layers " + r + "; the view beside drew " + (drawn[0] - n) + " frames in " + (System.nanoTime() - t) / 1000000 + " ms" + (waited.isEmpty() ? "" : "; changes of another layer took ms " + waited.toString().replaceAll("[^0-9 ]", "")));
                        } catch (Throwable e) { Main.log("layers " + what + " failed: " + e); }
                    }).start();
                }
                public void surfaceChanged(SurfaceHolder h, int f, int w, int hh) { }
                public void surfaceDestroyed(SurfaceHolder h) { }
            });
            f.addView(v, p);
        });
    }

    static final java.util.List<Long> waited = java.util.Collections.synchronizedList(new java.util.ArrayList<>());

    /** Another layer changes every 50 ms, in an order of its own as another app's: how long until SurfaceFlinger took each change. */
    private static void beside(SurfaceView v) {
        SurfaceControl sc = new SurfaceControl.Builder().setName("beside").setParent(v.getSurfaceControl()).build();
        final android.os.IBinder own = new android.os.Binder(), shared = SurfaceControl.Transaction.getDefaultApplyToken();
        Thread t = new Thread(() -> {
            for (int i = 0; i < 55; i++) {
                final long at = System.nanoTime();
                SurfaceControl.Transaction.setDefaultApplyToken(own);
                new SurfaceControl.Transaction().setAlpha(sc, i % 2 == 0 ? 1f : 0.5f).addTransactionCommittedListener(Runnable::run, () -> waited.add((System.nanoTime() - at) / 1000000)).apply();
                SurfaceControl.Transaction.setDefaultApplyToken(shared);
                android.os.SystemClock.sleep(50);
            }
        });
        t.start();
    }

    /** A new layer made with another app's task id, then the window's own layer given it (hidden API: the test's shell allows it). */
    private static String task(Activity a, SurfaceView v, int task) {
        SurfaceControl made = new SurfaceControl.Builder().setName("of another task").setParent(v.getSurfaceControl())
                .setMetadata(SurfaceControl.METADATA_TASK_ID, task).setBufferSize(256, 160).setFormat(android.graphics.PixelFormat.RGBA_8888).build();
        Surface s = new Surface(made);
        Canvas c = s.lockCanvas(null);
        c.drawColor(Color.YELLOW);
        s.unlockCanvasAndPost(c);
        new SurfaceControl.Transaction().setLayer(made, 1).show(made).apply();
        android.os.SystemClock.sleep(500);
        SurfaceControl window = ((android.view.ViewRootImpl) v.getRootView().getParent()).getSurfaceControl();
        new SurfaceControl.Transaction().setMetadata(window, SurfaceControl.METADATA_TASK_ID, task).setMetadata(window, 9 /* METADATA_CALLING_UID */, 1000).apply();
        return "task " + task;
    }
}

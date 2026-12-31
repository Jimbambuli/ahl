package io.github.jimbambuli.ahl.perftest;

/** Draws a moving bar every frame (with Vulkan, as hwui; with the extra "gl" a scene of its own with GLES, "work" loops a pixel, "swap" its swap interval; the frames it drew are in the log each second), with a mark in the lower left corner that a finger or click turns white or dark, and plays a quiet 440 Hz tone (AudioTrack, streaming) while it is shown, with the extra "music" in
 *  a foreground service instead (Music). With the extra "crash" it throws on its main thread after a second: a crash with its stack for the page Troubleshooting. */
public final class Main extends android.app.Activity {
    private final Tone tone = new Tone();
    static volatile boolean mark;   // white

    @Override public boolean dispatchTouchEvent(android.view.MotionEvent e) {
        if (e.getActionMasked() == android.view.MotionEvent.ACTION_DOWN) {
            mark = !mark;
            android.util.Log.i("perftest", "mark " + mark);
        }
        return super.dispatchTouchEvent(e);
    }

    @Override protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        if (getIntent().getBooleanExtra("gl", false)) { setContentView(new Scene(this, getIntent().getIntExtra("work", 40), getIntent().getIntExtra("swap", 1))); return; }
        setContentView(new android.view.View(this) {
            @Override protected void onSizeChanged(int w, int h, int ow, int oh) { android.util.Log.i("perftest", "size " + w + "x" + h); }
            private final android.graphics.Paint paint = new android.graphics.Paint();
            @Override protected void onDraw(android.graphics.Canvas c) {
                long t = android.os.SystemClock.uptimeMillis();
                c.drawColor(0xff202020);
                paint.setColor(0xff40a0ff);
                float x = (t % 2000) / 2000f * getWidth();
                c.drawRect(x, 0, x + getWidth() / 10f, getHeight(), paint);
                paint.setColor(mark ? 0xffffffff : 0xff000000);
                c.drawRect(0, getHeight() - 64, 64, getHeight(), paint);
                invalidate();
            }
        });
        if (getIntent().getBooleanExtra("crash", false))
            new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
                throw new IllegalStateException("perftest: the crash asked for");
            }, 1000);
    }

    private boolean music() { return getIntent().getBooleanExtra("music", false); }

    @Override protected void onStart() {
        super.onStart();
        android.util.Log.i("perftest", "start");
        if (music()) startForegroundService(new android.content.Intent(this, Music.class));
    }

    @Override protected void onStop() {
        android.util.Log.i("perftest", "stop");
        super.onStop();
    }

    @Override public boolean dispatchKeyEvent(android.view.KeyEvent e) {
        if (e.getAction() == android.view.KeyEvent.ACTION_DOWN) android.util.Log.i("perftest", "key " + android.view.KeyEvent.keyCodeToString(e.getKeyCode()));
        return super.dispatchKeyEvent(e);
    }

    @Override protected void onResume() {
        super.onResume();
        if (!music()) tone.start();
    }

    @Override protected void onPause() {
        tone.stop();
        super.onPause();
    }
}

package io.github.jimbambuli.ahl.perftest;

/** Draws a moving bar every frame (with Vulkan, as hwui; with the extra "gl" a scene of its own with GLES, "work" loops a pixel) and plays a quiet 440 Hz tone (AudioTrack, streaming) while it is shown. With the extra
 *  "crash" it throws on its main thread after a second: a crash with its stack for the page Troubleshooting. */
public final class Main extends android.app.Activity {
    private volatile boolean playing;

    @Override protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        if (getIntent().getBooleanExtra("gl", false)) { setContentView(new Scene(this, getIntent().getIntExtra("work", 40))); return; }
        setContentView(new android.view.View(this) {
            @Override protected void onSizeChanged(int w, int h, int ow, int oh) { android.util.Log.i("perftest", "size " + w + "x" + h); }
            private final android.graphics.Paint paint = new android.graphics.Paint();
            @Override protected void onDraw(android.graphics.Canvas c) {
                long t = android.os.SystemClock.uptimeMillis();
                c.drawColor(0xff202020);
                paint.setColor(0xff40a0ff);
                float x = (t % 2000) / 2000f * getWidth();
                c.drawRect(x, 0, x + getWidth() / 10f, getHeight(), paint);
                invalidate();
            }
        });
        if (getIntent().getBooleanExtra("crash", false))
            new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
                throw new IllegalStateException("perftest: the crash asked for");
            }, 1000);
    }

    @Override protected void onResume() {
        super.onResume();
        playing = true;
        new Thread(this::play, "tone").start();
    }

    @Override protected void onPause() {
        playing = false;
        super.onPause();
    }

    private void play() {
        android.media.AudioTrack t = new android.media.AudioTrack.Builder()
            .setAudioAttributes(new android.media.AudioAttributes.Builder().setUsage(android.media.AudioAttributes.USAGE_GAME).build())
            .setAudioFormat(new android.media.AudioFormat.Builder().setEncoding(android.media.AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(48000).setChannelMask(android.media.AudioFormat.CHANNEL_OUT_STEREO).build())
            .setTransferMode(android.media.AudioTrack.MODE_STREAM).build();
        short[] buf = new short[480 * 2];
        double phase = 0;
        t.play();
        while (playing) {
            for (int i = 0; i < 480; i++) {
                short v = (short) (0.05 * 32767 * Math.sin(phase));
                buf[2 * i] = v; buf[2 * i + 1] = v;
                phase += 2 * Math.PI * 440 / 48000;
            }
            if (t.write(buf, 0, buf.length, android.media.AudioTrack.WRITE_BLOCKING) < 0) break;
        }
        t.stop();
        t.release();
    }
}

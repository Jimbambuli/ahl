package io.github.jimbambuli.ahl.audtest;

/** Runs the cases of the extra "cases" (WAY:LOAD,...; ways callback, write, opensl, track; loads none, cpu, gc; see
 *  jni/audtest.c; the way effect: the system's key click, AudioManager.playSoundEffect, 4 a second, load none only), each the
 *  extra "seconds" long (default 4), one after the other on a thread of its own: a line "AUD case WAY LOAD ABI START_MS
 *  END_MS RESULT" each (the times: System.currentTimeMillis), then "AUD done". */
public final class Main extends android.app.Activity {
    static native String abi();
    static native String run(String way, String load, int seconds);
    static native boolean loadOn(String load, int tid);
    static native void wrote(int frames);
    static native String loadOff(int seconds, long elapsedMs);

    static void log(String s) { System.err.println("AUD " + s); }

    /** android.media.AudioTrack in streaming mode, 16 bit stereo at 48000 Hz, blocking writes of 10 ms from this thread. */
    private static String track(String load, int seconds) {
        android.media.AudioTrack t = new android.media.AudioTrack.Builder()
            .setAudioAttributes(new android.media.AudioAttributes.Builder().setUsage(android.media.AudioAttributes.USAGE_GAME).build())
            .setAudioFormat(new android.media.AudioFormat.Builder().setEncoding(android.media.AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(48000).setChannelMask(android.media.AudioFormat.CHANNEL_OUT_STEREO).build())
            .setTransferMode(android.media.AudioTrack.MODE_STREAM).build();
        if (!loadOn(load, android.os.Process.myTid())) { t.release(); loadOff(seconds, 0); return "FAIL the load did not start"; }
        long t0 = android.os.SystemClock.elapsedRealtime();
        short[] buf = new short[480 * 2];
        double phase = 0;
        t.play();
        for (long done = 0; done < 48000L * seconds; ) {
            for (int i = 0; i < 480; i++) {
                short v = (short) (0.2 * 32767 * Math.sin(phase));
                buf[2 * i] = v; buf[2 * i + 1] = v;
                phase += 2 * Math.PI * 440 / 48000;
            }
            int n = t.write(buf, 0, buf.length, android.media.AudioTrack.WRITE_BLOCKING);
            wrote(n < 0 ? n : n / 2);
            if (n < 0) break;
            done += n / 2;
        }
        t.stop(); t.release();
        return loadOff(seconds, android.os.SystemClock.elapsedRealtime() - t0);
    }

    /** The system's key click (AudioService's sound effect, its file in /product/media/audio/ui), 4 a second: played by the
     *  system's SoundPool, at the volume given (playSoundEffect(int, float): whatever the setting of sound effects is). */
    private String effect(int seconds) throws InterruptedException {
        android.media.AudioManager am = getSystemService(android.media.AudioManager.class);
        for (int i = 0; i < 4 * seconds; i++) {
            am.playSoundEffect(android.media.AudioManager.FX_KEY_CLICK, 1.0f);
            Thread.sleep(250);
        }
        return "ok clicks " + 4 * seconds;
    }

    @Override protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        String cases = getIntent().getStringExtra("cases");
        int seconds = getIntent().getIntExtra("seconds", 4);
        new Thread(() -> {
            try {
                System.loadLibrary("audtest");
                String abi = abi();
                log("abi " + abi);
                for (String c : (cases == null ? "callback:none" : cases).split(",")) {
                    String[] w = c.split(":");
                    long s = System.currentTimeMillis();
                    String r = w[0].equals("track") ? track(w[1], seconds) : w[0].equals("effect") ? effect(seconds) : run(w[0], w[1], seconds);
                    log("case " + w[0] + " " + w[1] + " " + abi + " " + s + " " + System.currentTimeMillis() + " " + r);
                }
            } catch (Throwable t) { log("FAILED " + android.util.Log.getStackTraceString(t)); }
            log("done");
        }, "aud").start();
    }
}

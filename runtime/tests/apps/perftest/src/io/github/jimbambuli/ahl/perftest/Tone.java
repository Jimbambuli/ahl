package io.github.jimbambuli.ahl.perftest;

/** A quiet 440 Hz tone (AudioTrack, streaming); the seconds of it are in the log. */
final class Tone {
    private volatile boolean playing;

    void start() {
        playing = true;
        new Thread(this::play, "tone").start();
    }

    void stop() { playing = false; }

    private void play() {
        android.media.AudioTrack t = new android.media.AudioTrack.Builder()
            .setAudioAttributes(new android.media.AudioAttributes.Builder().setUsage(android.media.AudioAttributes.USAGE_GAME).build())
            .setAudioFormat(new android.media.AudioFormat.Builder().setEncoding(android.media.AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(48000).setChannelMask(android.media.AudioFormat.CHANNEL_OUT_STEREO).build())
            .setTransferMode(android.media.AudioTrack.MODE_STREAM).build();
        short[] buf = new short[480 * 2];
        double phase = 0;
        t.play();
        for (int n = 1; playing; n++) {
            for (int i = 0; i < 480; i++) {
                short v = (short) (0.05 * 32767 * Math.sin(phase));
                buf[2 * i] = v; buf[2 * i + 1] = v;
                phase += 2 * Math.PI * 440 / 48000;
            }
            if (t.write(buf, 0, buf.length, android.media.AudioTrack.WRITE_BLOCKING) < 0) break;
            if (n % 100 == 0) android.util.Log.i("perftest", "tone " + n / 100 + " s");
        }
        t.stop();
        t.release();
    }
}

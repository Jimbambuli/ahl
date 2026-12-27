package io.github.jimbambuli.ahl.audtest;

/** Runs the cases of extra "cases" (WAY:LOAD,...; see jni/audtest.c; way effect: the key click, 4 a second, way alarm: the default alarm sound, both load none only), each "seconds" long (default 4), in turn on a thread of its own: "AUD case WAY LOAD ABI START_MS END_MS RESULT", then "AUD done". */
public final class Main extends android.app.Activity {
    static native String abi();
    static native String run(String way, String load, int seconds);
    static native boolean loadOn(String load, int tid);
    static native void wrote(int frames);
    static native String loadOff(int seconds, long elapsedMs);

    static void log(String s) { System.err.println("AUD " + s); }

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

    /** The system's key click (sound effect from /product/media/audio/ui), 4 a second, played by the system's SoundPool at the given volume whatever the sound effects setting is. */
    private String effect(int seconds) throws InterruptedException {
        android.media.AudioManager am = getSystemService(android.media.AudioManager.class);
        for (int i = 0; i < 4 * seconds; i++) {
            am.playSoundEffect(android.media.AudioManager.FX_KEY_CLICK, 1.0f);
            Thread.sleep(250);
        }
        return "ok clicks " + 4 * seconds;
    }

    /** An alarm as a clock app rings: RingtoneManager's default alarm sound with the usage alarm. */
    private String alarm(int seconds) throws InterruptedException {
        android.net.Uri u = android.media.RingtoneManager.getDefaultUri(android.media.RingtoneManager.TYPE_ALARM);
        android.media.Ringtone r = android.media.RingtoneManager.getRingtone(this, u);
        if (r == null) return "FAIL no ringtone for " + u;
        r.setAudioAttributes(new android.media.AudioAttributes.Builder().setUsage(android.media.AudioAttributes.USAGE_ALARM).build());
        r.play();
        Thread.sleep(1000L * seconds);
        boolean playing = r.isPlaying();
        r.stop();
        return (playing ? "ok " : "FAIL not playing: ") + r.getTitle(this);
    }

    private static final android.net.Uri LATE = android.net.Uri.parse("content://io.github.jimbambuli.ahl.audtest.late/late");
    /** The notification of broadcast NOTE's extra "note": the channels default, own (tone880.mp3), silent, low; again and once: own's anew; group: a child and its summary, which alerts; loop: insistent; end: none left. */
    private void note(String what) {
        android.app.NotificationManager nm = getSystemService(android.app.NotificationManager.class);
        if (what.equals("end")) { nm.cancelAll(); log("note end"); return; }
        android.media.AudioAttributes aa = new android.media.AudioAttributes.Builder().setUsage(android.media.AudioAttributes.USAGE_NOTIFICATION).build();
        for (String c : new String[] {"default", "own", "silent", "low", "latesound"}) {
            android.app.NotificationChannel n = new android.app.NotificationChannel(c, c, c.equals("low") ? android.app.NotificationManager.IMPORTANCE_LOW
                    : android.app.NotificationManager.IMPORTANCE_DEFAULT);
            if (c.equals("own")) n.setSound(android.net.Uri.parse("android.resource://" + getPackageName() + "/raw/tone880"), aa);
            if (c.equals("latesound")) n.setSound(LATE, aa);
            if (c.equals("silent")) n.setSound(null, null);
            nm.createNotificationChannel(n);
        }
        boolean channel = nm.getNotificationChannel(what) != null, group = what.equals("group");
        android.app.Notification.Builder n = new android.app.Notification.Builder(this, channel ? what : "own").setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle("Note " + what).setContentText("at " + System.currentTimeMillis()).setOnlyAlertOnce(what.equals("once"));
        // an image of 30000 x 30000 pixels; one of a provider that does not answer
        if (what.equals("big")) n.setLargeIcon(android.graphics.drawable.Icon.createWithResource(this, getResources().getIdentifier("big", "raw", getPackageName())));
        if (what.equals("late")) n.setLargeIcon(android.graphics.drawable.Icon.createWithContentUri(LATE));
        if (group) n.setGroup("g").setGroupAlertBehavior(android.app.Notification.GROUP_ALERT_SUMMARY);
        android.app.Notification built = n.build();
        if (what.equals("loop")) built.flags |= android.app.Notification.FLAG_INSISTENT;
        nm.notify(what.equals("again") || what.equals("once") ? "own" : what, 1, built);
        if (group) nm.notify("summary", 1, new android.app.Notification.Builder(this, "own").setSmallIcon(android.R.drawable.ic_dialog_info)
                .setContentTitle("Summary").setGroup("g").setGroupSummary(true).setGroupAlertBehavior(android.app.Notification.GROUP_ALERT_SUMMARY).build());
        log("note " + what);
    }

    @Override protected void onCreate(android.os.Bundle b) {
        super.onCreate(b);
        registerReceiver(new android.content.BroadcastReceiver() {
            @Override public void onReceive(android.content.Context c, android.content.Intent in) { note(in.getStringExtra("note")); }
        }, new android.content.IntentFilter(getPackageName() + ".NOTE"), RECEIVER_EXPORTED);
        if (getIntent().hasExtra("notes")) return;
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
                    String r = w[0].equals("track") ? track(w[1], seconds) : w[0].equals("effect") ? effect(seconds) : w[0].equals("alarm") ? alarm(seconds) : run(w[0], w[1], seconds);
                    log("case " + w[0] + " " + w[1] + " " + abi + " " + s + " " + System.currentTimeMillis() + " " + r);
                }
            } catch (Throwable t) { log("FAILED " + android.util.Log.getStackTraceString(t)); }
            log("done");
        }, "aud").start();
    }
}

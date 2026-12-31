package io.github.jimbambuli.ahl.perftest;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;

/** The tone as a music app plays: in a foreground service. */
public final class Music extends android.app.Service {
    private Tone tone;

    @Override public int onStartCommand(android.content.Intent i, int flags, int id) {
        getSystemService(NotificationManager.class).createNotificationChannel(new NotificationChannel("music", "Music", NotificationManager.IMPORTANCE_LOW));
        startForeground(1, new Notification.Builder(this, "music").setSmallIcon(android.R.drawable.ic_media_play).setContentTitle("Tone").build());
        if (tone == null) (tone = new Tone()).start();
        return START_NOT_STICKY;
    }

    @Override public void onDestroy() { if (tone != null) tone.stop(); }

    @Override public android.os.IBinder onBind(android.content.Intent i) { return null; }
}

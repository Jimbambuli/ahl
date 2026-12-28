package io.github.jimbambuli.ahl.settings;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Context;
import android.content.Intent;
import android.os.IBinder;

/** Keeps AHL Settings alive while it records an app whose window covers it; its notification stops the recording. */
public final class RecordService extends Service {
    private static final String STOP = "stop", CHANNEL = "recording";

    static void start(Context c, String pkg) {
        Monitor.of(c, pkg).record();
        c.startForegroundService(new Intent(c, RecordService.class));
    }

    /** Ends the recording under way and keeps it; null: there was none, or it holds no frame. */
    static Recording stop(Context c) {
        Monitor m = Monitor.recorded();
        Recording r = m == null ? null : m.stop();
        c.stopService(new Intent(c, RecordService.class));
        return r;
    }

    @Override
    public int onStartCommand(Intent i, int flags, int id) {
        Monitor m = Monitor.recorded();
        String name = m == null ? "" : PerformancePage.label(this, m.pkg);
        getSystemService(NotificationManager.class).createNotificationChannel(
                new NotificationChannel(CHANNEL, getString(R.string.perf_recording), NotificationManager.IMPORTANCE_LOW));
        PendingIntent open = PendingIntent.getActivity(this, 0, new Intent(this, MainActivity.class).putExtra("page", "PERFORMANCE"), PendingIntent.FLAG_IMMUTABLE);
        PendingIntent stop = PendingIntent.getService(this, 0, new Intent(this, RecordService.class).setAction(STOP), PendingIntent.FLAG_IMMUTABLE);
        startForeground(1, new Notification.Builder(this, CHANNEL).setSmallIcon(R.drawable.ic_page_performance)
                .setContentTitle(getString(R.string.perf_recording)).setContentText(name).setContentIntent(open).setUsesChronometer(true)
                .addAction(new Notification.Action.Builder(null, getString(R.string.perf_stop), stop).build()).build());
        if (m == null || STOP.equals(i.getAction())) stop(this);
        return START_NOT_STICKY;
    }

    /** AHL ends: what was recorded so far stays. */
    @Override
    public void onDestroy() {
        Monitor m = Monitor.recorded();
        if (m != null) m.stop();
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent i) {
        return null;
    }
}

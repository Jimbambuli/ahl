package io.github.jimbambuli.ahl.push;

import android.app.AlarmManager;
import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.app.job.JobInfo;
import android.app.job.JobParameters;
import android.app.job.JobScheduler;
import android.app.job.JobService;
import android.content.ComponentName;
import android.content.Intent;
import android.os.IBinder;
import android.os.SystemClock;
import android.util.Log;

/** A foreground service as microG's connection for push messages: no type in the manifest, there for good, connected anew by an alarm again and again (here every 6 s), a job running beside it. */
public class Push extends Service {
    @Override public int onStartCommand(Intent i, int flags, int id) {
        stopForeground(true);
        foreground(this);
        Log.i("PUSH", getPackageName() + " connected");
        getSystemService(AlarmManager.class).setExactAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + 6000,
                PendingIntent.getForegroundService(this, 0, new Intent(this, Push.class), PendingIntent.FLAG_UPDATE_CURRENT | PendingIntent.FLAG_IMMUTABLE));
        JobScheduler jobs = getSystemService(JobScheduler.class);
        if (jobs.getPendingJob(1) == null) jobs.schedule(new JobInfo.Builder(1, new ComponentName(this, Work.class)).setOverrideDeadline(0).build());
        return START_STICKY;
    }
    @Override public IBinder onBind(Intent i) { return null; }

    static void foreground(Service s) {
        s.getSystemService(NotificationManager.class).createNotificationChannel(new NotificationChannel("push", "push", NotificationManager.IMPORTANCE_LOW));
        s.startForeground(1, new Notification.Builder(s, "push").setSmallIcon(android.R.drawable.stat_notify_sync).setContentTitle("push").build());
    }

    public static class Work extends JobService {
        @Override public boolean onStartJob(JobParameters p) { Log.i("PUSH", getPackageName() + " job runs"); return true; }
        @Override public boolean onStopJob(JobParameters p) { return false; }
    }
}

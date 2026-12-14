package io.github.jimbambuli.ahl.evtest;

import android.app.AlarmManager;
import android.app.PendingIntent;
import android.app.job.JobInfo;
import android.app.job.JobParameters;
import android.app.job.JobScheduler;
import android.app.job.JobService;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;

/**
 * Jobs and alarms of the test app: a job per constraint of JobScheduler that the desktop's state decides (charging, battery
 * not low, an unmetered network, storage not low, the device idle; any network), each logged when it starts ("EV job ID
 * NAME started"), and AlarmManager's kinds of alarm: exact with a wake-up clock (allowed while idle), inexact, an alarm
 * clock, an exact one with a listener ("EV alarm NAME fired").
 */
public class Work extends JobService {
    static final String[] NAMES = {"", "charging", "batterynotlow", "unmetered", "storagenotlow", "idle", "anynetwork"};

    static void schedule(Context c) {
        JobScheduler js = c.getSystemService(JobScheduler.class);
        ComponentName w = new ComponentName(c, Work.class);
        JobInfo[] jobs = {
            new JobInfo.Builder(1, w).setRequiresCharging(true).build(),
            new JobInfo.Builder(2, w).setRequiresBatteryNotLow(true).build(),
            new JobInfo.Builder(3, w).setRequiredNetworkType(JobInfo.NETWORK_TYPE_UNMETERED).build(),
            new JobInfo.Builder(4, w).setRequiresStorageNotLow(true).build(),
            new JobInfo.Builder(5, w).setRequiresDeviceIdle(true).build(),
            new JobInfo.Builder(6, w).setRequiredNetworkType(JobInfo.NETWORK_TYPE_ANY).build(),
        };
        for (JobInfo j : jobs) Main.log("job " + j.getId() + " " + NAMES[j.getId()] + " scheduled " + (js.schedule(j) == JobScheduler.RESULT_SUCCESS));

        AlarmManager am = c.getSystemService(AlarmManager.class);
        Main.log("alarm exact allowed " + am.canScheduleExactAlarms());
        long e = SystemClock.elapsedRealtime(), t = System.currentTimeMillis();
        am.setExactAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, e + 2000, alarm(c, "exact-wakeup", 1));
        am.set(AlarmManager.RTC, t + 3000, alarm(c, "inexact", 2));
        am.setAlarmClock(new AlarmManager.AlarmClockInfo(t + 4000, null), alarm(c, "alarmclock", 3));
        Main.log("alarm next alarm clock " + (am.getNextAlarmClock() == null ? "none" : am.getNextAlarmClock().getTriggerTime() == t + 4000 ? "ours" : "other"));
        am.setExact(AlarmManager.ELAPSED_REALTIME, e + 2500, "evtest", () -> Main.log("alarm listener fired"), new Handler(Looper.getMainLooper()));
        Main.log("alarm set");
    }

    private static PendingIntent alarm(Context c, String name, int code) {
        return PendingIntent.getBroadcast(c, code, new Intent(c, Fired.class).putExtra("name", name), PendingIntent.FLAG_IMMUTABLE);
    }

    /** Receiver of the alarms with a PendingIntent. */
    public static class Fired extends android.content.BroadcastReceiver {
        @Override public void onReceive(Context c, Intent in) { Main.log("alarm " + in.getStringExtra("name") + " fired"); }
    }

    @Override public boolean onStartJob(JobParameters p) {
        Main.log("job " + p.getJobId() + " " + NAMES[p.getJobId()] + " started" + (p.getNetwork() != null ? " network" : ""));
        return false;
    }
    @Override public boolean onStopJob(JobParameters p) { Main.log("job " + p.getJobId() + " stopped"); return false; }
}

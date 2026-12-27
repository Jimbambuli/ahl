package io.github.jimbambuli.ahl.mod;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.job.JobInfo;
import android.app.job.JobParameters;
import android.app.job.JobScheduler;
import android.app.job.JobService;
import android.content.ComponentName;
import android.content.Context;
import android.net.NetworkCapabilities;
import android.net.NetworkRequest;
import android.os.Handler;

/** A data transfer the user started (setUserInitiated), as a browser's download: it runs for 45 s, with its notification. */
public class Transfer extends JobService {
    static void set(Context c) {
        // any network, also one without internet
        NetworkRequest n = new NetworkRequest.Builder().removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET).removeCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED).build();
        Main.log("transfer set " + c.getSystemService(JobScheduler.class).schedule(new JobInfo.Builder(8, new ComponentName(c, Transfer.class)).setUserInitiated(true).setRequiredNetwork(n)
                .setEstimatedNetworkBytes(1 << 20, 0).build()));
    }
    @Override public boolean onStartJob(JobParameters p) {
        getSystemService(NotificationManager.class).createNotificationChannel(new NotificationChannel("transfer", "Transfer", NotificationManager.IMPORTANCE_LOW));
        setNotification(p, 8, new Notification.Builder(this, "transfer").setSmallIcon(android.R.drawable.stat_sys_download).setContentTitle("Transfer").build(), JOB_END_NOTIFICATION_POLICY_REMOVE);
        Main.log("transfer runs");
        new Handler().postDelayed(() -> { Main.log("transfer done"); jobFinished(p, false); }, 45000);
        return true;
    }
    @Override public boolean onStopJob(JobParameters p) { Main.log("transfer stopped " + p.getStopReason()); return false; }
}

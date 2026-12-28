package com.android.printspooler.desktop;

import android.app.Application;
import android.app.NotificationChannel;
import android.app.NotificationManager;

/** The desktop shows a job's progress: AOSP's NotificationController tells failures alone. */
public final class SpoolerApplication extends Application {
    @Override public void onCreate() {
        super.onCreate();
        // the renderer of documents is an isolated process, which has no notifications
        if (android.os.Process.isIsolated()) return;
        // made before NotificationController makes its own, which then changes the name alone (a channel's importance is its first one)
        getSystemService(NotificationManager.class).createNotificationChannel(
                new NotificationChannel("PRINT_PROGRESS_V2", getString(com.android.printspooler.R.string.app_label), NotificationManager.IMPORTANCE_NONE));
    }
}

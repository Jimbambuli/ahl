package io.github.jimbambuli.ahl.settings;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.net.Uri;

/** The runtime kept an app from a service that the computer offers to itself alone (localhost): a notification says so, once for an app, and allows it (the app's page has the
 *  switch). From the runtime and the notification only (not exported). */
public final class ComputerService extends BroadcastReceiver {
    private static final String ALLOW = "allow", CHANNEL = "computer", PACKAGE = "package";

    @Override
    public void onReceive(Context c, Intent i) {
        String pkg = i.getStringExtra(PACKAGE);
        if (pkg == null) return;
        NotificationManager nm = c.getSystemService(NotificationManager.class);
        if (ALLOW.equals(i.getAction())) {
            nm.cancel(pkg, 0);
            PendingResult r = goAsync();
            MainActivity.config.execute(() -> {
                new AppSettingsStore(c.getContentResolver()).put(pkg, "computer", "1");
                r.finish();
            });
            return;
        }
        nm.createNotificationChannel(new NotificationChannel(CHANNEL, c.getString(R.string.app_computer), NotificationManager.IMPORTANCE_DEFAULT));
        // (the address tells the apps' PendingIntents apart)
        PendingIntent allow = PendingIntent.getBroadcast(c, 0, new Intent(ALLOW, Uri.parse("package:" + pkg), c, ComputerService.class).putExtra(PACKAGE, pkg),
                PendingIntent.FLAG_IMMUTABLE);
        PendingIntent open = PendingIntent.getActivity(c, 0, new Intent(c, MainActivity.class).putExtra("page", "APPS"), PendingIntent.FLAG_IMMUTABLE);
        String text = c.getString(R.string.computer_refused_text);
        nm.notify(pkg, 0, new Notification.Builder(c, CHANNEL).setSmallIcon(R.drawable.ic_page_desktop)
                .setContentTitle(c.getString(R.string.computer_refused, PerformancePage.label(c, pkg))).setContentText(text)
                .setStyle(new Notification.BigTextStyle().bigText(text)).setContentIntent(open).setAutoCancel(true)
                .addAction(new Notification.Action.Builder(null, c.getString(R.string.computer_allow), allow).build()).build());
    }
}

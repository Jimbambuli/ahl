package io.github.jimbambuli.ahl.call;

import android.app.Notification;
import android.app.Service;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.IBinder;

/** A music app's service: one instance a title. */
public class Player extends Service {
    @Override public int onStartCommand(Intent i, int f, int id) {
        startForeground(2, new Notification.Builder(this, "ongoing").setSmallIcon(android.R.drawable.ic_media_play).setContentTitle(i.getStringExtra("title")).build(),
                ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK);
        Phone.log("player foreground " + i.getStringExtra("title"));
        return START_NOT_STICKY;
    }
    @Override public IBinder onBind(Intent i) { return null; }
}

package io.github.jimbambuli.ahl.call;

import android.app.Service;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.IBinder;

public class Ongoing extends Service {
    @Override public int onStartCommand(Intent i, int f, int id) {
        startForeground(1, Phone.of(this).note(false), ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL | ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE);
        Phone.log("foreground");
        return START_NOT_STICKY;
    }
    @Override public IBinder onBind(Intent i) { return null; }
}

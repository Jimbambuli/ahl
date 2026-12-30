package io.github.jimbambuli.ahl.push;

import android.app.Service;
import android.content.Intent;
import android.os.IBinder;

/** A foreground service with a type in the manifest, as microG's ring tone, its cast and its companion's installation have. */
public class Typed extends Service {
    @Override public int onStartCommand(Intent i, int flags, int id) { Push.foreground(this); return START_NOT_STICKY; }
    @Override public IBinder onBind(Intent i) { return null; }
}

package io.github.jimbambuli.ahl.crash;

import android.app.Service;
import android.content.Intent;
import android.os.Binder;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;

/** An isolated process that crashes natively a moment after it is bound. */
public class Iso extends Service {
    @Override public IBinder onBind(Intent i) {
        System.err.println("CR iso bound");
        new Handler(Looper.getMainLooper()).postDelayed(Main::fault, 1000);
        return new Binder();
    }
}

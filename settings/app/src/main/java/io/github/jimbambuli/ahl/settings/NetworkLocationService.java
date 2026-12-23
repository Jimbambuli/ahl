package io.github.jimbambuli.ahl.settings;

import android.app.Service;
import android.content.Intent;
import android.location.Location;
import android.os.Bundle;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.Message;
import android.os.Messenger;
import android.os.SystemClock;
import android.os.WorkSource;
import android.util.Log;

import com.android.location.provider.LocationProviderBase;
import com.android.location.provider.ProviderPropertiesUnbundled;
import com.android.location.provider.ProviderRequestUnbundled;

/** Android's network location provider; the broker sends the locations (the desktop's, or the user's place) while Android asks for them. */
public final class NetworkLocationService extends Service {
    private static final String TAG = "AhlNetworkLocation";
    private static final int POWER_USAGE_LOW = 1, ACCURACY_COARSE = 2;
    private static final int MSG_LOCATION = 1, MSG_NONE = 2;

    private Provider provider;

    @Override
    public IBinder onBind(Intent intent) {
        if (provider == null) provider = new Provider();
        return provider.getBinder();
    }

    @Override
    public boolean onUnbind(Intent intent) {
        if (provider != null) provider.stop();
        return false;
    }

    @Override
    public void onDestroy() {
        if (provider != null) provider.stop();
        super.onDestroy();
    }

    private final class Provider extends LocationProviderBase {
        private final AppSettingsStore broker = new AppSettingsStore(getContentResolver());
        private final Messenger messenger = new Messenger(new Handler(Looper.getMainLooper(), this::onBrokerMessage));

        Provider() {
            super(NetworkLocationService.this, TAG, ProviderPropertiesUnbundled.create(false, false, false, false, false,
                    false, false, POWER_USAGE_LOW, ACCURACY_COARSE));
            setAllowed(true);
        }

        @Override
        protected void onSetRequest(ProviderRequestUnbundled request, WorkSource source) {
            if (!request.getReportLocation()) {
                stop();
            } else if (!broker.watchLocation(messenger, request.getInterval())) {
                Log.w(TAG, "the broker gives no locations");
            }
        }

        void stop() {
            broker.watchLocation(null, 0);
        }

        private boolean onBrokerMessage(Message m) {
            if (m.what == MSG_NONE) return true;
            if (m.what != MSG_LOCATION) return false;
            Bundle d = m.getData();
            Location l = new Location("network");
            l.setLatitude(d.getDouble("latitude"));
            l.setLongitude(d.getDouble("longitude"));
            l.setAccuracy(d.getFloat("accuracy"));
            l.setTime(d.getLong("time", System.currentTimeMillis()));
            l.setElapsedRealtimeNanos(SystemClock.elapsedRealtimeNanos());
            if (d.containsKey("altitude")) l.setAltitude(d.getDouble("altitude"));
            if (d.containsKey("speed")) l.setSpeed(d.getFloat("speed"));
            if (d.containsKey("bearing")) l.setBearing(d.getFloat("bearing"));
            reportLocation(l);
            return true;
        }
    }
}

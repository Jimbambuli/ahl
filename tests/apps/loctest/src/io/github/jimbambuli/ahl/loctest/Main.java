package io.github.jimbambuli.ahl.loctest;

import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.location.GnssStatus;
import android.location.Location;
import android.location.LocationListener;
import android.location.LocationManager;
import android.location.LocationRequest;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.util.Log;
import android.widget.TextView;

/** The location as an app sees it (public SDK only). Every step is a line "LOC ..." in the log. Started with the extra
 *  "mode": "list" names the providers, the features, the location switch and the GNSS's model; without it the app asks the
 *  network provider, the GNSS provider (where there are) and the fused provider for locations every second and watches the
 *  GNSS status.
 *  A new intent with "do": "stop" removes the requests, "listen" makes them again. */
public class Main extends Activity {
    static final String TAG = "loctest";
    static LocationManager lm;
    static boolean listening;

    static void out(String s) { Log.i(TAG, "LOC " + s); }

    static String fmt(Location l) {
        long age = (SystemClock.elapsedRealtimeNanos() - l.getElapsedRealtimeNanos()) / 1000000;
        long wall = System.currentTimeMillis() - l.getTime();
        return String.format(java.util.Locale.ROOT, "%.4f %.4f acc %.0f alt %s speed %s bearing %s age %s", l.getLatitude(), l.getLongitude(),
                l.getAccuracy(), l.hasAltitude() ? String.format(java.util.Locale.ROOT, "%.0f", l.getAltitude()) : "-",
                l.hasSpeed() ? String.format(java.util.Locale.ROOT, "%.1f", l.getSpeed()) : "-",
                l.hasBearing() ? String.format(java.util.Locale.ROOT, "%.0f", l.getBearing()) : "-",
                age >= 0 && age < 5000 && wall >= -1000 && wall < 5000 ? "ok" : age + "/" + wall + " ms");
    }

    static final LocationListener GPS = l -> out("location gps " + fmt(l));
    static final LocationListener FUSED = l -> out("location fused " + fmt(l));
    static final LocationListener NETWORK = l -> out("location network " + fmt(l));
    static final GnssStatus.Callback STATUS = new GnssStatus.Callback() {
        @Override public void onStarted() { out("gnss started"); }
        @Override public void onStopped() { out("gnss stopped"); }
        @Override public void onSatelliteStatusChanged(GnssStatus s) { out("gnss satellites " + s.getSatelliteCount()); }
    };

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        setContentView(new TextView(this));
        lm = getApplicationContext().getSystemService(LocationManager.class);
        if ("list".equals(getIntent().getStringExtra("mode"))) list();
        else if (!listening) listen();
        out("done");
    }

    @Override protected void onNewIntent(Intent i) {
        super.onNewIntent(i);
        String d = i.getStringExtra("do");
        if ("stop".equals(d)) { lm.removeUpdates(GPS); lm.removeUpdates(FUSED); lm.removeUpdates(NETWORK); lm.unregisterGnssStatusCallback(STATUS); listening = false; out("stopped"); }
        else if ("listen".equals(d) && !listening) listen();
    }

    void list() {
        PackageManager pm = getPackageManager();
        out("feature location " + pm.hasSystemFeature(PackageManager.FEATURE_LOCATION) + " gps " + pm.hasSystemFeature(PackageManager.FEATURE_LOCATION_GPS)
                + " network " + pm.hasSystemFeature(PackageManager.FEATURE_LOCATION_NETWORK));
        out("providers " + lm.getAllProviders() + " enabled " + lm.getProviders(true));
        out("switch " + lm.isLocationEnabled() + " gps " + lm.isProviderEnabled(LocationManager.GPS_PROVIDER));
        out("model \"" + lm.getGnssHardwareModelName() + "\" year " + lm.getGnssYearOfHardware() + " capabilities measurements "
                + lm.getGnssCapabilities().hasMeasurements() + " navigation " + lm.getGnssCapabilities().hasNavigationMessages()
                + " antenna " + lm.getGnssCapabilities().hasAntennaInfo());
        out("permission " + (checkSelfPermission(android.Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED));
    }

    void listen() {
        Looper main = Looper.getMainLooper();
        try {
            if (lm.hasProvider(LocationManager.GPS_PROVIDER)) {
                lm.registerGnssStatusCallback(STATUS, new Handler(main));
                lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, 1000, 0, GPS, main);
            } else out("no gps provider");
            if (lm.hasProvider(LocationManager.NETWORK_PROVIDER)) lm.requestLocationUpdates(LocationManager.NETWORK_PROVIDER, 1000, 0, NETWORK, main);
            else out("no network provider");
            // the fused provider with high accuracy: AOSP's FusedLocation takes the GNSS provider only for that (balanced: the network's)
            lm.requestLocationUpdates(LocationManager.FUSED_PROVIDER, new LocationRequest.Builder(1000).setQuality(LocationRequest.QUALITY_HIGH_ACCURACY).build(),
                    getMainExecutor(), FUSED);
            listening = true;
            out("listening");
        } catch (RuntimeException e) { out("listen failed " + e); }
    }
}

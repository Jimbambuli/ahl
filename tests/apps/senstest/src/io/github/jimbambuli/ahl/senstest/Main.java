package io.github.jimbambuli.ahl.senstest;

import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener;
import android.hardware.SensorEventListener2;
import android.hardware.SensorManager;
import android.os.Bundle;
import android.os.SystemClock;
import android.util.Log;
import android.widget.TextView;

/** The sensors as an app sees them (public SDK only). Every step is a line "SENS ..." in the log. Started with the extra
 *  "mode": "list" names the sensors, the default sensors and the features; without it the app listens to the light, the
 *  proximity and the device orientation sensor and to every dynamic sensor that comes; "mag" listens to the magnetic field
 *  sensors (calibrated and uncalibrated, SENSOR_DELAY_NORMAL) and to every dynamic one of them that comes, their events as
 *  "mag TYPE VALUES... acc ACCURACY age MS ts NS" (MS: how long before now the field was measured, NS: its timestamp).
 *  The listener is the process's, not the activity's: it stays registered when the activity is finished.
 *  A new intent with "do": "flush" flushes the listener, "stop" unregisters it, "finish" finishes the activity. */
public class Main extends Activity {
    static final String TAG = "senstest";
    static final int TYPE_DEVICE_ORIENTATION = 27;   // Sensor.TYPE_DEVICE_ORIENTATION, not in the SDK
    /** per sensor type: the event's reading is of now if it was taken after this (its registration, then its last event) */
    static final java.util.Map<Integer, Long> SINCE = new java.util.concurrent.ConcurrentHashMap<>();
    static final SensorEventListener LISTENER = new SensorEventListener2() {
        @Override public void onSensorChanged(SensorEvent e) {
            long now = SystemClock.elapsedRealtimeNanos(), since = SINCE.getOrDefault(e.sensor.getType(), 0L);
            SINCE.put(e.sensor.getType(), now);
            out("event " + e.sensor.getType() + " " + e.values[0] + " age " + (e.timestamp >= since && e.timestamp <= now ? "ok"
                    : (now - e.timestamp) / 1000000 + " ms, " + (e.timestamp - since) / 1000000 + " ms after its cause"));
        }
        @Override public void onAccuracyChanged(Sensor s, int accuracy) { }
        @Override public void onFlushCompleted(Sensor s) { out("flush complete " + s.getType()); }
    };
    /** the magnetic field sensors' events: all their values, the accuracy, and the age of the measurement in ms */
    static final SensorEventListener MAG = new SensorEventListener() {
        @Override public void onSensorChanged(SensorEvent e) {
            StringBuilder b = new StringBuilder("mag " + e.sensor.getType());
            for (float v : e.values) b.append(' ').append(v);
            out(b + " acc " + e.accuracy + " age " + (SystemClock.elapsedRealtimeNanos() - e.timestamp) / 1000000 + " ts " + e.timestamp);
        }
        @Override public void onAccuracyChanged(Sensor s, int accuracy) { }
    };
    static boolean listening;
    SensorManager sm;

    static void out(String s) { Log.i(TAG, "SENS " + s); }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        setContentView(new TextView(this));
        sm = getApplicationContext().getSystemService(SensorManager.class);
        if ("list".equals(getIntent().getStringExtra("mode"))) list();
        else if ("mag".equals(getIntent().getStringExtra("mode"))) { if (!listening) mag(); }
        else if (!listening) listen();
        out("done");
    }

    String name(Sensor s) {
        return s == null ? "null" : s.getType() + " " + s.getStringType() + " \"" + s.getName() + "\" vendor \"" + s.getVendor() + "\" range "
                + s.getMaximumRange() + " resolution " + s.getResolution() + " power " + s.getPower() + " delay " + s.getMinDelay() + ".."
                + s.getMaxDelay() + " mode " + s.getReportingMode() + " wakeup " + s.isWakeUpSensor() + " dynamic " + s.isDynamicSensor();
    }

    void list() {
        java.util.List<Sensor> all = sm.getSensorList(Sensor.TYPE_ALL);
        out("sensors " + all.size());
        for (Sensor s : all) out("sensor " + name(s));
        out("default light " + name(sm.getDefaultSensor(Sensor.TYPE_LIGHT)));
        out("default proximity " + name(sm.getDefaultSensor(Sensor.TYPE_PROXIMITY)));
        out("default orientation " + name(sm.getDefaultSensor(TYPE_DEVICE_ORIENTATION)));
        out("default accelerometer " + name(sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)));
        out("default magnetic " + name(sm.getDefaultSensor(Sensor.TYPE_MAGNETIC_FIELD)));
        out("default magnetic_uncalibrated " + name(sm.getDefaultSensor(Sensor.TYPE_MAGNETIC_FIELD_UNCALIBRATED)));
        PackageManager pm = getPackageManager();
        out("feature light " + pm.hasSystemFeature(PackageManager.FEATURE_SENSOR_LIGHT) + " proximity " + pm.hasSystemFeature(PackageManager.FEATURE_SENSOR_PROXIMITY)
                + " accelerometer " + pm.hasSystemFeature(PackageManager.FEATURE_SENSOR_ACCELEROMETER));
        out("feature compass " + pm.hasSystemFeature(PackageManager.FEATURE_SENSOR_COMPASS));
        out("dynamic discovery " + sm.isDynamicSensorDiscoverySupported() + " dynamic sensors " + sm.getDynamicSensorList(Sensor.TYPE_ALL).size());
    }

    void listen() {
        for (int type : new int[] {Sensor.TYPE_LIGHT, Sensor.TYPE_PROXIMITY, TYPE_DEVICE_ORIENTATION}) {
            Sensor s = sm.getDefaultSensor(type);
            SINCE.put(type, SystemClock.elapsedRealtimeNanos());
            out("register " + type + " " + (s != null && sm.registerListener(LISTENER, s, SensorManager.SENSOR_DELAY_NORMAL)));
        }
        sm.registerDynamicSensorCallback(new SensorManager.DynamicSensorCallback() {
            @Override public void onDynamicSensorConnected(Sensor s) {
                SINCE.put(s.getType(), SystemClock.elapsedRealtimeNanos());
                out("dynamic connected " + name(s) + " listed " + sm.getDynamicSensorList(s.getType()).contains(s)
                        + " register " + sm.registerListener(LISTENER, s, SensorManager.SENSOR_DELAY_NORMAL));
            }
            @Override public void onDynamicSensorDisconnected(Sensor s) {
                out("dynamic disconnected " + s.getType() + " listed " + sm.getDynamicSensorList(s.getType()).contains(s));
            }
        });
        listening = true;
    }

    void mag() {
        for (int type : new int[] {Sensor.TYPE_MAGNETIC_FIELD, Sensor.TYPE_MAGNETIC_FIELD_UNCALIBRATED}) {
            Sensor s = sm.getDefaultSensor(type);
            out("register " + type + " " + (s != null && sm.registerListener(MAG, s, SensorManager.SENSOR_DELAY_NORMAL)));
        }
        sm.registerDynamicSensorCallback(new SensorManager.DynamicSensorCallback() {
            @Override public void onDynamicSensorConnected(Sensor s) {
                out("dynamic connected " + name(s) + " listed " + sm.getDynamicSensorList(s.getType()).contains(s)
                        + " register " + sm.registerListener(MAG, s, SensorManager.SENSOR_DELAY_NORMAL));
            }
            @Override public void onDynamicSensorDisconnected(Sensor s) {
                out("dynamic disconnected " + s.getType() + " listed " + sm.getDynamicSensorList(s.getType()).contains(s));
            }
        });
        listening = true;
    }

    @Override protected void onNewIntent(Intent i) {
        super.onNewIntent(i);
        String d = i.getStringExtra("do");
        if ("flush".equals(d)) out("flush " + sm.flush(LISTENER));
        else if ("stop".equals(d)) { sm.unregisterListener(LISTENER); sm.unregisterListener(MAG); out("unregistered"); }
        else if ("register".equals(d)) {
            for (int type : new int[] {Sensor.TYPE_LIGHT, Sensor.TYPE_PROXIMITY}) {
                Sensor s = sm.getDefaultSensor(type);
                SINCE.put(type, SystemClock.elapsedRealtimeNanos());
            out("register " + type + " " + (s != null && sm.registerListener(LISTENER, s, SensorManager.SENSOR_DELAY_NORMAL)));
            }
        }
        else if ("finish".equals(d)) { out("finish"); finish(); }
    }
}

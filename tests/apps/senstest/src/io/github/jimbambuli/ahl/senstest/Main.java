package io.github.jimbambuli.ahl.senstest;

import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.hardware.Sensor;
import android.hardware.SensorEvent;
import android.hardware.SensorEventListener2;
import android.hardware.SensorManager;
import android.os.Bundle;
import android.os.SystemClock;
import android.util.Log;
import android.widget.TextView;

/** The sensors as an app sees them (public SDK only). Every step is a line "SENS ..." in the log. Started with the extra
 *  "mode": "list" names the sensors, the default sensors and the features; without it the app listens to the light, the
 *  proximity and the device orientation sensor and to every dynamic sensor that comes, and names the display's rotation.
 *  A new intent with "do": "flush" flushes the listener, "stop" unregisters it, "mark" writes a line, "back" moves the
 *  app's task to the back. */
public class Main extends Activity implements SensorEventListener2 {
    static final String TAG = "senstest";
    static final int TYPE_DEVICE_ORIENTATION = 27;   // Sensor.TYPE_DEVICE_ORIENTATION, not in the SDK
    SensorManager sm;
    TextView text;

    void out(String s) {
        Log.i(TAG, "SENS " + s);
        text.append(s + "\n");
    }

    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        text = new TextView(this);
        setContentView(text);
        sm = getSystemService(SensorManager.class);
        if ("list".equals(getIntent().getStringExtra("mode"))) list();
        else listen();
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
        PackageManager pm = getPackageManager();
        out("feature light " + pm.hasSystemFeature(PackageManager.FEATURE_SENSOR_LIGHT) + " proximity " + pm.hasSystemFeature(PackageManager.FEATURE_SENSOR_PROXIMITY)
                + " accelerometer " + pm.hasSystemFeature(PackageManager.FEATURE_SENSOR_ACCELEROMETER));
        out("dynamic discovery " + sm.isDynamicSensorDiscoverySupported() + " dynamic sensors " + sm.getDynamicSensorList(Sensor.TYPE_ALL).size());
    }

    void listen() {
        for (int type : new int[] {Sensor.TYPE_LIGHT, Sensor.TYPE_PROXIMITY, TYPE_DEVICE_ORIENTATION}) {
            Sensor s = sm.getDefaultSensor(type);
            out("register " + type + " " + (s != null && sm.registerListener(this, s, SensorManager.SENSOR_DELAY_NORMAL)));
        }
        sm.registerDynamicSensorCallback(new SensorManager.DynamicSensorCallback() {
            @Override public void onDynamicSensorConnected(Sensor s) {
                out("dynamic connected " + name(s) + " listed " + sm.getDynamicSensorList(s.getType()).contains(s)
                        + " register " + sm.registerListener(Main.this, s, SensorManager.SENSOR_DELAY_NORMAL));
            }
            @Override public void onDynamicSensorDisconnected(Sensor s) {
                out("dynamic disconnected " + s.getType() + " listed " + sm.getDynamicSensorList(s.getType()).contains(s));
            }
        });
        out("rotation " + getDisplay().getRotation());
    }

    @Override protected void onNewIntent(Intent i) {
        super.onNewIntent(i);
        String d = i.getStringExtra("do");
        if ("flush".equals(d)) out("flush " + sm.flush(this));
        else if ("stop".equals(d)) { sm.unregisterListener(this); out("unregistered"); }
        else if ("back".equals(d)) out("back " + moveTaskToBack(true));
        else if ("mark".equals(d)) out("mark " + i.getStringExtra("name") + " rotation " + getDisplay().getRotation());
    }

    @Override public void onConfigurationChanged(Configuration c) {
        super.onConfigurationChanged(c);
        out("configuration orientation " + c.orientation + " rotation " + getDisplay().getRotation());
    }

    @Override public void onSensorChanged(SensorEvent e) {
        long age = (SystemClock.elapsedRealtimeNanos() - e.timestamp) / 1000000;
        out("event " + e.sensor.getType() + " " + e.values[0] + " age " + (age >= 0 && age < 1000 ? "ok" : age + " ms"));
    }
    @Override public void onAccuracyChanged(Sensor s, int accuracy) { }
    @Override public void onFlushCompleted(Sensor s) { out("flush complete " + s.getType()); }
}

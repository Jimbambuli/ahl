package io.github.jimbambuli.ahl.bluetooth;

import android.app.Activity;
import android.os.Bundle;
import android.util.Log;

/**
 * The Bluetooth app's sharing activities (OPP: "send by Bluetooth"), which BluetoothManagerService switches on and off with
 * the user restrictions DISALLOW_BLUETOOTH and DISALLOW_BLUETOOTH_SHARING (SharingRestriction.oppActivities: it takes them
 * to be the stack's). This stack has no OPP (a named limit, vendor/ahl/hal/README.md): the manifest names them as aliases of
 * this activity, disabled and without an intent filter, so the switch finds them; should one be started all the same, it
 * ends at once.
 */
public class NoOpp extends Activity {
    @Override protected void onCreate(Bundle b) {
        super.onCreate(b);
        Log.w(StackService.TAG, "no Bluetooth sharing (OPP) in this stack: " + getComponentName().getClassName());
        finish();
    }
}

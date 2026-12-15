package io.github.jimbambuli.ahl.bluetooth;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.content.pm.PackageManager;

/** The world started: with Bluetooth (an adapter of the desktop at the start), PowerObserver watches the adapter. */
public class BootReceiver extends BroadcastReceiver {
    @Override public void onReceive(Context context, Intent intent) {
        if (!context.getPackageManager().hasSystemFeature(PackageManager.FEATURE_BLUETOOTH)) return;
        context.startService(new Intent(context, PowerObserver.class));
    }
}

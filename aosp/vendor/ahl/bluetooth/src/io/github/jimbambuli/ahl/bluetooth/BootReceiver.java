package io.github.jimbambuli.ahl.bluetooth;

import android.content.BroadcastReceiver;
import android.content.Context;
import android.content.Intent;
import android.os.UserManager;

/**
 * The world started: with Bluetooth (an adapter of the desktop at the start), PowerObserver watches the adapter. Without one
 * Android's Bluetooth cannot be switched on in this world (the broker's user restriction DISALLOW_BLUETOOTH, which
 * BluetoothManagerService obeys): there is nothing to follow.
 */
public class BootReceiver extends BroadcastReceiver {
    @Override public void onReceive(Context context, Intent intent) {
        if (context.getSystemService(UserManager.class).hasUserRestriction(UserManager.DISALLOW_BLUETOOTH)) return;
        context.startService(new Intent(context, PowerObserver.class));
    }
}

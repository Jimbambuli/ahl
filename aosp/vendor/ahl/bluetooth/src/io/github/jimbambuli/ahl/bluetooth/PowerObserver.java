package io.github.jimbambuli.ahl.bluetooth;

import ahl.bluetooth.IBluetoothHelper;
import ahl.bluetooth.IBluetoothHelperCallback;

import android.app.Service;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothManager;
import android.content.Intent;
import android.os.IBinder;
import android.os.RemoteException;
import android.util.Log;

/**
 * Android's Bluetooth follows the desktop's adapter also while it is off: when the desktop switches its adapter on (or the
 * adapter or bluetoothd comes back), Android's Bluetooth is switched on as its user would. BluetoothManagerService ends
 * the stack's process when Bluetooth goes off, so this service has a process of its own (the manifest), started with the
 * world (BootReceiver) and by the stack when the adapter goes (StackService). It watches the adapter through the service
 * ahl.bluetooth and acts only on a change it saw from "not on" to "on".
 */
public class PowerObserver extends Service {
    private static final String TAG = StackService.TAG;

    private Boolean mUsable;   // the adapter as last told; null: not told yet
    private boolean mWatching;

    private final IBluetoothHelperCallback mCallback = new IBluetoothHelperCallback.Stub() {
        /** Not for one that only watches the adapter */
        @Override public void onConnection(byte[] message, android.os.ParcelFileDescriptor socket) { StackService.close(socket); }
        @Override public void onMessage(byte[] message) {
            Protocol.Adapter adapter;
            try { adapter = new Protocol.Adapter(new Protocol.Message(message)); }
            catch (RuntimeException e) { Log.e(TAG, "observer: " + e); return; }
            synchronized (PowerObserver.this) {
                boolean on = mUsable != null && !mUsable && adapter.usable();
                mUsable = adapter.usable();
                if (!on) return;
            }
            Log.i(TAG, "the desktop's Bluetooth adapter is on: Android's Bluetooth goes on");
            BluetoothAdapter android = getSystemService(BluetoothManager.class).getAdapter();
            if (android != null && !android.isEnabled() && !android.enable()) Log.e(TAG, "BluetoothManagerService did not take the switch-on");
        }
    };

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        synchronized (this) {
            if (!mWatching) { mWatching = true; new Thread(this::watch, "watch").start(); }
        }
        return START_STICKY;
    }

    @Override public IBinder onBind(Intent intent) { return null; }

    /** Watches the adapter; again when the service ahl.bluetooth ended and is back (its start is waited for) */
    private void watch() {
        try {
            IBluetoothHelper service = Helper.service();
            if (service == null) { Log.e(TAG, "observer: no service " + Helper.SERVICE); again(); return; }
            service.asBinder().linkToDeath(() -> new Thread(this::watch, "watch").start(), 0);
            service.watch(mCallback);
        } catch (RemoteException | RuntimeException e) {
            Log.e(TAG, "observer: " + e);
            again();
        }
    }

    /** Nothing is watched: the next start of this service tries it anew */
    private synchronized void again() { mWatching = false; }
}

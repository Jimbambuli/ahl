package io.github.jimbambuli.ahl.bluetooth;

import android.bluetooth.BluetoothDevice;
import android.bluetooth.IBluetoothMetadataListener;
import android.os.RemoteCallbackList;
import android.os.RemoteException;
import android.util.Log;

import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.util.HashMap;
import java.util.HexFormat;
import java.util.Map;
import java.util.Properties;

/**
 * What Android keeps of a remote device besides what the device tells (BluetoothDevice.setMetadata and getMetadata:
 * manufacturer, model, icons, battery levels of earbuds, the companion app), as the Bluetooth app keeps it in its
 * database (btservice/storage/DatabaseManager: setCustomMeta, getCustomMeta). BlueZ has no place for it, and it is
 * Android's own: kept here, in a file of this app's data, per device address; a device whose bond goes loses it, as the
 * Bluetooth app's database drops the device then. The listeners of a device (BluetoothAdapter
 * .addOnMetadataChangedListener) are told each change.
 */
final class Metadata {
    private static final String TAG = StackService.TAG;
    /** BluetoothDevice.METADATA_ZOOMED_IN_ICON, the last key the Bluetooth app's database has a column for */
    private static final int LAST_KEY = 30;

    private final File mFile;
    private final Map<String, byte[]> mValues = new HashMap<>();   // "ADDRESS/key" -> value
    private final Map<BluetoothDevice, RemoteCallbackList<IBluetoothMetadataListener>> mListeners = new HashMap<>();

    Metadata(File file) {
        mFile = file;
        if (!file.exists()) return;
        Properties p = new Properties();
        try (FileInputStream in = new FileInputStream(file)) {
            p.load(in);
            for (String name : p.stringPropertyNames()) mValues.put(name, HexFormat.of().parseHex(p.getProperty(name)));
        } catch (IOException | IllegalArgumentException e) {
            Log.w(TAG, "metadata: " + file + " not read: " + e);
        }
    }

    private static boolean valid(int key) { return key >= 0 && key <= LAST_KEY; }
    private static String name(BluetoothDevice device, int key) { return device.getAddress() + "/" + key; }

    private void save() {
        Properties p = new Properties();
        for (Map.Entry<String, byte[]> e : mValues.entrySet()) p.setProperty(e.getKey(), HexFormat.of().formatHex(e.getValue()));
        File next = new File(mFile.getPath() + ".new");
        try (FileOutputStream out = new FileOutputStream(next)) {
            p.store(out, null);
            out.getFD().sync();
        } catch (IOException e) {
            Log.w(TAG, "metadata: " + next + " not written: " + e);
            return;
        }
        if (!next.renameTo(mFile)) Log.w(TAG, "metadata: " + mFile + " not replaced");
    }

    synchronized byte[] get(BluetoothDevice device, int key) {
        if (device == null || !valid(key)) return null;
        byte[] value = mValues.get(name(device, key));
        return value == null ? null : value.clone();
    }

    /** AdapterService.setMetadata of the Bluetooth app: false for a value too long or a key it has no place for */
    boolean set(BluetoothDevice device, int key, byte[] value) {
        if (device == null || value == null || value.length > BluetoothDevice.METADATA_MAX_LENGTH || !valid(key)) return false;
        RemoteCallbackList<IBluetoothMetadataListener> listeners;
        synchronized (this) {
            byte[] old = mValues.put(name(device, key), value.clone());
            if (java.util.Arrays.equals(old, value)) return true;
            save();
            listeners = mListeners.get(device);
        }
        if (listeners == null) return true;
        synchronized (listeners) {   // a list takes one broadcast at a time, and two binder threads may set
            int n = listeners.beginBroadcast();
            for (int i = 0; i < n; i++) {
                try { listeners.getBroadcastItem(i).onMetadataChanged(device, key, value); }
                catch (RemoteException e) { Log.w(TAG, "metadata listener: " + e); }
            }
            listeners.finishBroadcast();
        }
        return true;
    }

    synchronized void register(BluetoothDevice device, IBluetoothMetadataListener listener) {
        mListeners.computeIfAbsent(device, d -> new RemoteCallbackList<>()).register(listener);
    }

    synchronized void unregister(BluetoothDevice device, IBluetoothMetadataListener listener) {
        RemoteCallbackList<IBluetoothMetadataListener> l = mListeners.get(device);
        if (l == null) return;
        l.unregister(listener);
        if (l.getRegisteredCallbackCount() == 0) mListeners.remove(device);
    }

    /** The device's bond went: what was kept of it goes */
    synchronized void forget(String address) {
        if (mValues.keySet().removeIf(name -> name.startsWith(address + "/"))) save();
    }
}

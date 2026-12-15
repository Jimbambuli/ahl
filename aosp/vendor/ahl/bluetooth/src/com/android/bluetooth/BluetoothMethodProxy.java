package com.android.bluetooth;

import android.content.ContentResolver;
import android.content.ContentValues;
import android.net.Uri;

/**
 * What the Bluetooth app's permission checks (Utils, built into this app unchanged) name of the Bluetooth app's
 * BluetoothMethodProxy: the one call of Utils.moveMessageToFolder, a helper of the message profile in the same file.
 * The Bluetooth app's class wraps the calls of all its profiles for its tests (OBEX, telephony); AHL's stack has none of
 * them.
 */
public final class BluetoothMethodProxy {
    private static final BluetoothMethodProxy INSTANCE = new BluetoothMethodProxy();

    private BluetoothMethodProxy() {}

    public static BluetoothMethodProxy getInstance() { return INSTANCE; }

    public int contentResolverUpdate(ContentResolver contentResolver, Uri contentUri, ContentValues contentValues, String where, String[] selectionArgs) {
        return contentResolver.update(contentUri, contentValues, where, selectionArgs);
    }
}

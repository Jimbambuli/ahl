package com.android.location.provider;

import android.content.Context;
import android.location.Location;
import android.os.IBinder;
import android.os.WorkSource;

/** Stub of the device's com.android.location.provider.LocationProviderBase (compile time only). */
public abstract class LocationProviderBase {
    public LocationProviderBase(Context context, String tag, ProviderPropertiesUnbundled properties) {
        throw new RuntimeException("Stub!");
    }

    public IBinder getBinder() {
        throw new RuntimeException("Stub!");
    }

    public void setAllowed(boolean allowed) {
        throw new RuntimeException("Stub!");
    }

    public void reportLocation(Location location) {
        throw new RuntimeException("Stub!");
    }

    protected abstract void onSetRequest(ProviderRequestUnbundled request, WorkSource source);
}

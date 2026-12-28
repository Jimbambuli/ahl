package com.android.bluetooth.profile;

/**
 * What the Bluetooth app's permission checks (com.android.bluetooth.PermissionUtil, built into this app unchanged) name of a
 * profile service: whether it is available. AHL's stack has no profile services of its own (audio is the desktop's
 * PipeWire, input devices are the desktop's).
 */
public abstract class ProfileService {
    public abstract boolean isAvailable();
}

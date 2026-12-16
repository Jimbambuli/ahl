package ahl.bluetooth;

/** A message of the Bluetooth helper (ahl_bluetooth.h): a reply or an event. */
oneway interface IBluetoothHelperCallback {
    void onMessage(in byte[] message);
    /** The helper's event that comes with a descriptor (AHL_BT_PROFILE_CONNECTION: the connection's socket). */
    void onConnection(in byte[] message, in ParcelFileDescriptor socket);
}

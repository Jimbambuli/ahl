package ahl.bluetooth;

/** A message of the Bluetooth helper (ahl_bluetooth.h): a reply or an event. */
oneway interface IBluetoothHelperCallback {
    void onMessage(in byte[] message);
}

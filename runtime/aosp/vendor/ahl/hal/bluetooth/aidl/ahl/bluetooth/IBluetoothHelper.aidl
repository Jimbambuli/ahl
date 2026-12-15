package ahl.bluetooth;

import ahl.bluetooth.IBluetoothHelperCallback;

/**
 * The service ahl.bluetooth: the way of AHL's Bluetooth stack app to the Bluetooth helper (ahl_bluetooth.h), for
 * callers of the Bluetooth uid alone (any other: a SecurityException).
 */
interface IBluetoothHelper {
    /**
     * The caller is the helper's client from now on: the replies to its requests and the helper's events come to
     * callback. The client before it, if any, is none any more. When the client's process ends, so does its session
     * with the helper.
     */
    void open(in IBluetoothHelperCallback callback);
    /** A request of the client to the helper, one message of the protocol. */
    void send(in byte[] message);
    /** The client's session with the helper ends. */
    void close();
    /**
     * The adapter as the desktop has it (the protocol's AHL_BT_ADAPTER as an event) comes to callback now and at
     * every change, until the caller's process ends.
     */
    void watch(in IBluetoothHelperCallback callback);
}

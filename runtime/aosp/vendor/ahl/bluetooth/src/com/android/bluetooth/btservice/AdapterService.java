package com.android.bluetooth.btservice;

import io.github.jimbambuli.ahl.bluetooth.StackService;

/**
 * AHL's Bluetooth stack under the name the framework knows the stack's service by: BluetoothManagerService binds the
 * service of the intent android.bluetooth.IAdapter and takes it only as com.android.bluetooth.btservice.AdapterService,
 * and the Bluetooth app's permission checks, built into this app unchanged (com.android.bluetooth.PermissionUtil), ask an
 * AdapterService about a device. Everything of it is StackService.
 */
public class AdapterService extends StackService {
}

package io.github.jimbambuli.ahl.bluetooth;

import static android.Manifest.permission.BLUETOOTH_CONNECT;
import static android.Manifest.permission.BLUETOOTH_PRIVILEGED;
import static android.Manifest.permission.MODIFY_PHONE_STATE;

import android.app.PendingIntent;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothProfile;
import android.bluetooth.BluetoothSinkAudioPolicy;
import android.bluetooth.BluetoothStatusCodes;
import android.bluetooth.BondStatus;
import android.bluetooth.EncryptionStatus;
import android.bluetooth.GattOffloadCapabilities;
import android.bluetooth.IAdapterSuspendCallbacks;
import android.bluetooth.IBluetooth;
import android.bluetooth.IBluetoothActivityEnergyInfoListener;
import android.bluetooth.IBluetoothConnectionCallback;
import android.bluetooth.IBluetoothHciVendorSpecificCallback;
import android.bluetooth.IBluetoothMetadataListener;
import android.bluetooth.IBluetoothOobDataCallback;
import android.bluetooth.IBluetoothPreferredAudioProfilesCallback;
import android.bluetooth.IBluetoothProfileCallback;
import android.bluetooth.IBluetoothQualityReportReadyCallback;
import android.bluetooth.IBluetoothSocketManager;
import android.bluetooth.IBluetoothTakCallback;
import android.bluetooth.IncomingRfcommSocketInfo;
import android.bluetooth.OobData;
import android.bluetooth.TakStatus;
import android.companion.CompanionDeviceManager;
import android.content.AttributionSource;
import android.os.Bundle;
import android.os.IBinder;
import android.os.ParcelUuid;
import android.os.RemoteException;
import android.util.Log;

import com.android.bluetooth.PermissionUtil;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/**
 * IBluetooth, the binder BluetoothManagerService hands every app's BluetoothAdapter (the Bluetooth app's
 * AdapterServiceBinder), on what the desktop's BlueZ has (StackService). Each method checks its caller as the Bluetooth
 * app does, with that app's own checks (com.android.bluetooth.PermissionUtil): the system or the user in front, the permission
 * with the caller's attribution, BLUETOOTH_PRIVILEGED where the interface names it. What BlueZ's D-Bus interface has no
 * counterpart for, or what is the desktop's to decide, answers as the interface says a failure: false, null, an error code;
 * what a device without that capability answers is answered so.
 */
final class BluetoothBinder extends IBluetooth.Stub {
    private static final String TAG = StackService.TAG;
    private static final String NO_HCI = "no HCI: the adapter is run by the desktop's BlueZ";

    private static final long BONDING_APIS_REQUIRE_PRIVILEGED_PERMISSION = 401333807L;

    private final StackService mService;

    BluetoothBinder(StackService service) { mService = service; }

    private boolean connect(AttributionSource source, String method) {
        return PermissionUtil.callerIsSystemOrActiveOrManagedUser(mService, TAG, method) && PermissionUtil.enforceConnectForDataDelivery(mService, source, TAG, method);
    }
    private boolean scan(AttributionSource source, String method) {
        return PermissionUtil.callerIsSystemOrActiveOrManagedUser(mService, TAG, method) && PermissionUtil.enforceScanForDataDelivery(mService, source, TAG, method);
    }
    private boolean advertise(AttributionSource source, String method) {
        return PermissionUtil.callerIsSystemOrActiveOrManagedUser(mService, TAG, method) && PermissionUtil.enforceAdvertiseForDataDelivery(mService, source, TAG + "." + method + "()");
    }
    private void privileged() { mService.enforceCallingOrSelfPermission(BLUETOOTH_PRIVILEGED, null); }
    /** BLUETOOTH_PRIVILEGED, or the caller's companion device association with the device */
    private void associated(BluetoothDevice device, AttributionSource source) {
        PermissionUtil.enforceCdmAssociationIfNotBluetoothPrivileged(mService, mService.getSystemService(CompanionDeviceManager.class), source, device);
    }
    /** For an app made for Android 17, as the Bluetooth app (com.android.bluetooth.ChangeIds, in the APEX' compat config) */
    private void privilegedPairing() {
        if (!com.android.bluetooth.flags.Flags.apairing26q2PermissionImprovements()
                || !android.bluetooth.platform.flags.Flags.bluetoothPairingHardening()) return;
        int uid = android.os.Binder.getCallingUid();
        long token = android.os.Binder.clearCallingIdentity();
        boolean on;
        try { on = android.app.compat.CompatChanges.isChangeEnabled(BONDING_APIS_REQUIRE_PRIVILEGED_PERMISSION, uid); } finally { android.os.Binder.restoreCallingIdentity(token); }
        if (on) privileged();
    }
    private boolean bonded(BluetoothDevice device) { return mService.bondState(device) == BluetoothDevice.BOND_BONDED; }

    /** The checks of the Bluetooth app for a privileged setting it keeps of a bonded device, or a call about its audio; none is kept here, the audio is the desktop's (PipeWire) */
    private int setting(BluetoothDevice device, AttributionSource source, String method) {
        java.util.Objects.requireNonNull(device);
        if (!PermissionUtil.callerIsSystemOrActiveOrManagedUser(mService, TAG, method)) return BluetoothStatusCodes.ERROR_BLUETOOTH_NOT_ALLOWED;
        if (!PermissionUtil.enforceConnectForDataDelivery(mService, source, TAG, method)) return BluetoothStatusCodes.ERROR_MISSING_BLUETOOTH_CONNECT_PERMISSION;
        privileged();
        return bonded(device) ? BluetoothStatusCodes.FEATURE_NOT_SUPPORTED : BluetoothStatusCodes.ERROR_DEVICE_NOT_BONDED;
    }

    @Override public List<ParcelUuid> getUuids(AttributionSource attributionSource) {
        if (!connect(attributionSource, "getUuids")) return null;
        Protocol.Adapter a = mService.adapter(); return a == null ? null : a.uuids;
    }
    @Override public String getIdentityAddress(String address, AttributionSource source) {
        if (!connect(source, "getIdentityAddress")) return null;
        privileged();
        return mService.getIdentityAddress(address);
    }
    @Override public BluetoothDevice.BluetoothAddress getIdentityAddressWithType(String address, AttributionSource source) {
        if (!connect(source, "getIdentityAddressWithType")) return new BluetoothDevice.BluetoothAddress(null, BluetoothDevice.ADDRESS_TYPE_UNKNOWN);
        privileged();
        Protocol.Device d = mService.device(address);
        return d == null ? new BluetoothDevice.BluetoothAddress(null, BluetoothDevice.ADDRESS_TYPE_UNKNOWN)
                : new BluetoothDevice.BluetoothAddress(d.address, d.androidAddressType());
    }
    @Override public int getNameLengthForAdvertise(AttributionSource attributionSource) {
        if (!advertise(attributionSource, "getNameLengthForAdvertise")) return 0;
        Protocol.Adapter a = mService.adapter(); return a == null ? 0 : a.alias.getBytes(java.nio.charset.StandardCharsets.UTF_8).length;
    }
    @Override public int getScanMode(AttributionSource attributionSource) {
        if (!scan(attributionSource, "getScanMode")) return BluetoothAdapter.SCAN_MODE_NONE;
        Protocol.Adapter a = mService.adapter(); return a == null ? BluetoothAdapter.SCAN_MODE_NONE : StackService.scanMode(a);
    }
    /** Whether the adapter is visible is the desktop's */
    @Override public int setScanMode(int mode, AttributionSource attributionSource) {
        if (!scan(attributionSource, "setScanMode")) return BluetoothStatusCodes.ERROR_UNKNOWN;
        privileged();
        return BluetoothStatusCodes.ERROR_UNKNOWN;
    }
    @Override public long getDiscoverableTimeout(AttributionSource attributionSource) {
        if (!scan(attributionSource, "getDiscoverableTimeout")) return -1;
        Protocol.Adapter a = mService.adapter(); return a == null ? -1 : a.discoverableTimeout;
    }
    /** As setScanMode */
    @Override public int setDiscoverableTimeout(long timeout, AttributionSource attributionSource) {
        if (!scan(attributionSource, "setDiscoverableTimeout")) return BluetoothStatusCodes.ERROR_UNKNOWN;
        privileged();
        return BluetoothStatusCodes.ERROR_UNKNOWN;
    }
    @Override public boolean startDiscovery(AttributionSource attributionSource) {
        if (!scan(attributionSource, "startDiscovery")) return false;
        return mService.startDiscovery(attributionSource);
    }
    @Override public boolean cancelDiscovery(AttributionSource attributionSource) {
        if (!scan(attributionSource, "cancelDiscovery")) return false;
        return mService.cancelDiscovery();
    }
    @Override public boolean isDiscovering(AttributionSource attributionSource) {
        if (!scan(attributionSource, "isDiscovering")) return false;
        return mService.isDiscovering();
    }
    @Override public long getDiscoveryEndMillis(AttributionSource attributionSource) {
        if (!connect(attributionSource, "getDiscoveryEndMillis")) return -1;
        privileged();
        return mService.discoveryEndMillis();
    }
    @Override public int getAdapterConnectionState() {
        for (Protocol.Device d : mService.devices()) if (d.is(Protocol.DEVICE_CONNECTED)) return BluetoothAdapter.STATE_CONNECTED;
        return BluetoothAdapter.STATE_DISCONNECTED;
    }
    /** A2DP and Headset as the desktop has them (AudioProfiles); no other profile */
    @Override public int getProfileConnectionState(int profile, AttributionSource source) {
        if (!connect(source, "getProfileConnectionState")) return BluetoothProfile.STATE_DISCONNECTED;
        return mService.audio().connectionState(profile);
    }
    @Override public List<BluetoothDevice> getBondedDevices(AttributionSource attributionSource) {
        if (!PermissionUtil.enforceConnectForDataDelivery(mService, attributionSource, TAG, "getBondedDevices")) return Collections.emptyList();
        List<BluetoothDevice> r = new ArrayList<>();
        for (Protocol.Device d : mService.devices()) if (d.bondState() == BluetoothDevice.BOND_BONDED) r.add(mService.remote(d));
        return r;
    }
    /** BlueZ pairs, with the desktop's agent and its dialog */
    @Override public boolean createBond(BluetoothDevice device, int transport, AttributionSource attributionSource) {
        if (!connect(attributionSource, "createBond")) return false;
        return mService.createBond(device, attributionSource.getPackageName());
    }
    /** No out-of-band pairing in BlueZ's D-Bus interface */
    @Override public boolean createBondOutOfBand(BluetoothDevice device, int transport, OobData p192Data, OobData p256Data,
            AttributionSource attributionSource) {
        if (!connect(attributionSource, "createBondOutOfBand")) return false;
        privileged();
        return false;
    }
    @Override public boolean cancelBondProcess(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "cancelBondProcess")) return false;
        privileged();
        return mService.cancelBond(device);
    }
    /** A pairing this world made alone: no pairing of the desktop is removed */
    @Override public boolean removeBond(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "removeBond")) return false;
        privilegedPairing();
        return mService.removeBond(device);
    }
    @Override public int getBondState(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getBondState")) return BluetoothDevice.BOND_NONE;
        return mService.bondState(device);
    }
    @Override public boolean isBondingInitiatedLocally(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "isBondingInitiatedLocally")) return false;
        return mService.isBondingInitiatedLocally(device);
    }
    /** GATT (getBluetoothGatt), and A2DP and Headset as a state (getProfile: AudioProfiles) */
    @Override public int[] getSupportedProfiles(AttributionSource attributionSource) {
        if (!connect(attributionSource, "getSupportedProfiles")) return new int[0];
        privileged();
        return new int[] {BluetoothProfile.HEADSET, BluetoothProfile.A2DP, BluetoothProfile.GATT};
    }
    @Override public int getConnectionState(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getConnectionState")) return BluetoothDevice.CONNECTION_STATE_DISCONNECTED;
        Protocol.Device d = mService.device(device);
        return d != null && d.is(Protocol.DEVICE_CONNECTED) ? BluetoothDevice.CONNECTION_STATE_CONNECTED : BluetoothDevice.CONNECTION_STATE_DISCONNECTED;
    }
    /** BlueZ hands out no HCI handle */
    @Override public int getConnectionHandle(BluetoothDevice device, int transport, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getConnectionHandle")) return BluetoothDevice.ERROR;
        privileged();
        return BluetoothDevice.ERROR;
    }
    @Override public String getRemoteName(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getRemoteName")) return null;
        Protocol.Device d = mService.device(device); return d == null || d.name.isEmpty() ? null : d.name;
    }
    @Override public int getRemoteType(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getRemoteType")) return BluetoothDevice.DEVICE_TYPE_UNKNOWN;
        Protocol.Device d = mService.device(device); return d == null ? BluetoothDevice.DEVICE_TYPE_UNKNOWN : d.type();
    }
    @Override public int getRemoteLeAppearance(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getRemoteLeAppearance")) return 0;
        Protocol.Device d = mService.device(device); return d == null ? 0 : d.appearance;
    }
    @Override public String getRemoteAlias(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getRemoteAlias")) return null;
        Protocol.Device d = mService.device(device); return d == null || d.alias.isEmpty() ? null : d.alias;
    }
    /** A device's alias is the desktop's: refused after AOSP's checks, also for an app with a companion device association
     *  (a named rejection: the name the user gave a device is the desktop's) */
    @Override public int setRemoteAlias(BluetoothDevice device, String name, AttributionSource attributionSource) {
        if (!PermissionUtil.callerIsSystemOrActiveOrManagedUser(mService, TAG, "setRemoteAlias")) return BluetoothStatusCodes.ERROR_BLUETOOTH_NOT_ALLOWED;
        if (name != null && name.isEmpty()) throw new IllegalArgumentException("alias cannot be the empty string");
        if (!PermissionUtil.enforceConnectForDataDelivery(mService, attributionSource, TAG, "setRemoteAlias")) {
            return BluetoothStatusCodes.ERROR_MISSING_BLUETOOTH_CONNECT_PERMISSION;
        }
        associated(device, attributionSource);
        return bonded(device) ? BluetoothStatusCodes.ERROR_UNKNOWN : BluetoothStatusCodes.ERROR_DEVICE_NOT_BONDED;
    }
    @Override public int getRemoteClass(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getRemoteClass")) return 0;
        return mService.getRemoteClass(device);
    }
    @Override public List<ParcelUuid> getRemoteUuids(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getRemoteUuids")) return null;
        Protocol.Device d = mService.device(device); return d == null || d.uuids.isEmpty() ? null : d.uuids;
    }
    /** BlueZ runs the service discovery itself: ACTION_UUID with what it has of the device */
    @Override public boolean fetchRemoteUuids(BluetoothDevice device, int transport, AttributionSource attributionSource) {
        if (!connect(attributionSource, "fetchRemoteUuids")) return false;
        mService.sendUuids(device);
        return true;
    }
    /** As fetchRemoteUuids: which protocol asks the device is BlueZ's to choose */
    @Override public boolean fetchRemoteUuidsWithSdp(BluetoothDevice device, int transport, AttributionSource attributionSource) {
        if (!connect(attributionSource, "fetchRemoteUuidsWithSdp")) return false;
        if (transport != BluetoothDevice.TRANSPORT_AUTO) privileged();
        mService.sendUuids(device);
        return true;
    }
    /** No SDP search in BlueZ's D-Bus interface */
    @Override public boolean sdpSearch(BluetoothDevice device, ParcelUuid uuid, AttributionSource attributionSource) {
        if (!connect(attributionSource, "sdpSearch")) return false;
        return false;
    }
    @Override public int getBatteryLevel(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getBatteryLevel")) return BluetoothDevice.BATTERY_LEVEL_UNKNOWN;
        return StackService.batteryLevel(mService.device(device));
    }
    @Override public int getMaxConnectedAudioDevices(AttributionSource attributionSource) {
        if (!connect(attributionSource, "getMaxConnectedAudioDevices")) return 1;
        return 1;
    }
    /** Pairing is answered in the desktop's dialog alone */
    @Override public boolean setPin(BluetoothDevice device, boolean accept, int len, byte[] pinCode, AttributionSource attributionSource) {
        if (!connect(attributionSource, "setPin")) return false;
        privilegedPairing();
        return false;
    }
    /** As setPin */
    @Override public boolean setPairingConfirmation(BluetoothDevice device, boolean accept, AttributionSource attributionSource) {
        if (!connect(attributionSource, "setPairingConfirmation")) return false;
        privileged();
        return false;
    }
    /** No phone book profile */
    @Override public int getPhonebookAccessPermission(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getPhonebookAccessPermission")) return BluetoothDevice.ACCESS_UNKNOWN;
        return BluetoothDevice.ACCESS_UNKNOWN;
    }
    @Override public boolean setSilenceMode(BluetoothDevice device, boolean silence, AttributionSource attributionSource) {
        if (!connect(attributionSource, "setSilenceMode")) return false;
        privileged();
        return false;
    }
    @Override public boolean getSilenceMode(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getSilenceMode")) return false;
        privileged();
        return false;
    }
    @Override public boolean setPhonebookAccessPermission(BluetoothDevice device, int value, AttributionSource attributionSource) {
        if (!connect(attributionSource, "setPhonebookAccessPermission")) return false;
        privileged();
        return false;
    }
    /** No message profile */
    @Override public int getMessageAccessPermission(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getMessageAccessPermission")) return BluetoothDevice.ACCESS_UNKNOWN;
        return BluetoothDevice.ACCESS_UNKNOWN;
    }
    @Override public boolean setMessageAccessPermission(BluetoothDevice device, int value, AttributionSource attributionSource) {
        if (!connect(attributionSource, "setMessageAccessPermission")) return false;
        privileged();
        return false;
    }
    /** No SIM access profile */
    @Override public int getSimAccessPermission(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getSimAccessPermission")) return BluetoothDevice.ACCESS_UNKNOWN;
        return BluetoothDevice.ACCESS_UNKNOWN;
    }
    @Override public boolean setSimAccessPermission(BluetoothDevice device, int value, AttributionSource attributionSource) {
        if (!connect(attributionSource, "setSimAccessPermission")) return false;
        privileged();
        return false;
    }
    /** A metric of the Bluetooth app */
    @Override public void logL2capcocServerConnection(BluetoothDevice device, int port, boolean isSecured, int result, long socketCreationTimeMillis,
            long socketCreationLatencyMillis, long socketConnectionTimeMillis, long timeoutMillis) {
    }
    @Override public IBluetoothSocketManager getSocketManager() { return mService.socketManager(); }
    /** A metric of the Bluetooth app */
    @Override public void logL2capcocClientConnection(BluetoothDevice device, int port, boolean isSecured, int result, long socketCreationTimeNanos,
            long socketCreationLatencyNanos, long socketConnectionTimeNanos) {
    }
    /** BlueZ advertises for the world where the adapter has the role peripheral (getBluetoothAdvertise) */
    @Override public boolean isMultiAdvertisementSupported() { return mService.advertises(); }
    /** BlueZ's advertisement monitors are experimental: the filters are ScanBinder's */
    @Override public boolean isOffloadedFilteringSupported() { return false; }
    @Override public boolean isOffloadedScanBatchingSupported() { return false; }
    @Override public boolean isActivityAndEnergyReportingSupported() { return false; }
    @Override public boolean isLe2MPhySupported() { Protocol.Adapter a = mService.adapter(); return a != null && (a.phys & Protocol.PHY_2M) != 0; }
    @Override public boolean isLeCodedPhySupported() {
        Protocol.Adapter a = mService.adapter(); return a != null && (a.phys & Protocol.PHY_CODED) != 0;
    }
    /** BlueZ names the secondary channels of advertisements where the controller has extended advertising */
    @Override public boolean isLeExtendedAdvertisingSupported() { Protocol.Adapter a = mService.adapter(); return mService.advertises() && a.phys != 0; }
    /** No periodic advertising in BlueZ's D-Bus interface */
    @Override public boolean isLePeriodicAdvertisingSupported() { return false; }
    /** Audio is the desktop's PipeWire */
    @Override public boolean isLeAudioSupported() { return false; }
    @Override public boolean isLeAudioBroadcastSourceSupported() { return false; }
    @Override public boolean isLeAudioBroadcastAssistantSupported() { return false; }
    @Override public int isDistanceMeasurementSupported(AttributionSource attributionSource) {
        if (!connect(attributionSource, "isDistanceMeasurementSupported")) return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
        privileged();
        return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
    }
    @Override public int getLeMaximumAdvertisingDataLength() {
        Protocol.Adapter a = mService.adapter(); return a == null || a.advertisingLength == 0 ? 31 : a.advertisingLength;
    }
    /** A device's metadata, for which BlueZ has no place, is kept by this app as the Bluetooth app keeps it (Metadata); the checks are AdapterServiceBinder's */
    @Override public boolean registerMetadataListener(IBluetoothMetadataListener listener, BluetoothDevice device,
            AttributionSource attributionSource) {
        java.util.Objects.requireNonNull(device);
        java.util.Objects.requireNonNull(listener);
        if (!connect(attributionSource, "registerMetadataListener")) return false;
        privileged();
        mService.metadata().register(device, listener);
        return true;
    }
    @Override public boolean unregisterMetadataListener(IBluetoothMetadataListener listener, BluetoothDevice device,
            AttributionSource attributionSource) {
        java.util.Objects.requireNonNull(device);
        java.util.Objects.requireNonNull(listener);
        if (!connect(attributionSource, "unregisterMetadataListener")) return false;
        privileged();
        mService.metadata().unregister(device, listener);
        return true;
    }
    @Override public boolean setMetadata(BluetoothDevice device, int key, byte[] value, AttributionSource attributionSource) {
        if (!connect(attributionSource, "setMetadata")) return false;
        privileged();
        return mService.metadata().set(device, key, value);
    }
    @Override public byte[] getMetadata(BluetoothDevice device, int key, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getMetadata")) return null;
        privileged();
        return mService.metadata().get(device, key);
    }
    /** As a controller that reports none */
    @Override public void requestActivityInfo(IBluetoothActivityEnergyInfoListener listener, AttributionSource attributionSource) {
        if (!connect(attributionSource, "requestActivityInfo")) return;
        privileged();
        try { listener.onBluetoothActivityEnergyInfoAvailable(null); } catch (RemoteException e) { Log.w(TAG, "requestActivityInfo: " + e); }
    }
    /** A device's connections are the desktop's */
    @Override public int connectAllEnabledProfiles(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "connectAllEnabledProfiles")) return BluetoothStatusCodes.ERROR_UNKNOWN;
        associated(device, attributionSource);
        return BluetoothStatusCodes.ERROR_UNKNOWN;
    }
    /** As connectAllEnabledProfiles */
    @Override public int disconnectAllEnabledProfiles(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "disconnectAllEnabledProfiles")) return BluetoothStatusCodes.ERROR_UNKNOWN;
        associated(device, attributionSource);
        return BluetoothStatusCodes.ERROR_UNKNOWN;
    }
    /** The active audio device is chosen on the desktop */
    @Override public boolean setActiveDevice(BluetoothDevice device, int profiles, AttributionSource attributionSource) {
        if (!connect(attributionSource, "setActiveDevice")) return false;
        privileged();
        mService.enforceCallingOrSelfPermission(MODIFY_PHONE_STATE, null);
        return false;
    }
    @Override public List<BluetoothDevice> getActiveDevices(int profile, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getActiveDevices")) return Collections.emptyList();
        privileged();
        return mService.audio().activeDevices(profile);
    }
    /** The devices connected now */
    @Override public List<BluetoothDevice> getMostRecentlyConnectedDevices(AttributionSource attributionSource) {
        if (!connect(attributionSource, "getMostRecentlyConnectedDevices")) return Collections.emptyList();
        privileged();
        List<BluetoothDevice> r = new ArrayList<>();
        for (Protocol.Device d : mService.devices()) if (d.is(Protocol.DEVICE_CONNECTED)) r.add(mService.remote(d));
        return r;
    }
    @Override public boolean removeActiveDevice(int profiles, AttributionSource attributionSource) {
        if (!connect(attributionSource, "removeActiveDevice")) return false;
        privileged();
        mService.enforceCallingOrSelfPermission(MODIFY_PHONE_STATE, null);
        return false;
    }
    @Override public void registerBluetoothConnectionCallback(IBluetoothConnectionCallback callback, AttributionSource attributionSource) {
        if (!connect(attributionSource, "registerBluetoothConnectionCallback")) return;
        privileged();
        mService.mConnectionCallbacks.register(callback);
    }
    @Override public void unregisterBluetoothConnectionCallback(IBluetoothConnectionCallback callback, AttributionSource attributionSource) {
        if (!connect(attributionSource, "unregisterBluetoothConnectionCallback")) return;
        privileged();
        mService.mConnectionCallbacks.unregister(callback);
    }
    @Override public boolean canBondWithoutDialog(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "canBondWithoutDialog")) return false;
        privileged();
        return false;
    }
    @Override public String getPackageNameOfBondingApplication(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getPackageNameOfBondingApplication")) return null;
        privileged();
        return mService.packageOfBondingApplication(device);
    }
    /** As createBondOutOfBand */
    @Override public void generateLocalOobData(int transport, IBluetoothOobDataCallback callback, AttributionSource attributionSource) {
        if (!connect(attributionSource, "generateLocalOobData")) return;
        privileged();
        try { callback.onError(BluetoothStatusCodes.ERROR_UNKNOWN); } catch (RemoteException e) { Log.w(TAG, "generateLocalOobData: " + e); }
    }
    @Override public boolean allowLowLatencyAudio(boolean allowed, BluetoothDevice device, AttributionSource source) {
        java.util.Objects.requireNonNull(device);
        if (!connect(source, "allowLowLatencyAudio")) return false;
        privileged();
        return false;
    }
    /** As a stack without the hands-free client profile answers */
    @Override public int isRequestAudioPolicyAsSinkSupported(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "isRequestAudioPolicyAsSinkSupported")) return BluetoothStatusCodes.FEATURE_NOT_CONFIGURED;
        privileged();
        return BluetoothStatusCodes.FEATURE_NOT_CONFIGURED;
    }
    @Override public int requestAudioPolicyAsSink(BluetoothDevice device, BluetoothSinkAudioPolicy policies, AttributionSource attributionSource) {
        if (!PermissionUtil.callerIsSystemOrActiveOrManagedUser(mService, TAG, "requestAudioPolicyAsSink")) return BluetoothStatusCodes.ERROR_BLUETOOTH_NOT_ALLOWED;
        if (!PermissionUtil.enforceConnectForDataDelivery(mService, attributionSource, TAG, "requestAudioPolicyAsSink")) {
            return BluetoothStatusCodes.ERROR_MISSING_BLUETOOTH_CONNECT_PERMISSION;
        }
        privileged();
        return bonded(device) ? BluetoothStatusCodes.ERROR_PROFILE_NOT_CONNECTED : BluetoothStatusCodes.ERROR_DEVICE_NOT_BONDED;
    }
    @Override public BluetoothSinkAudioPolicy getRequestedAudioPolicyAsSink(BluetoothDevice device, AttributionSource attributionSource) {
        if (!connect(attributionSource, "getRequestedAudioPolicyAsSink")) return null;
        privileged();
        return null;
    }
    /** A listener in the background for a privileged app: not built (no need shown) */
    @Override public int startRfcommListener(String name, ParcelUuid uuid, PendingIntent intent, AttributionSource attributionSource) {
        if (!connect(attributionSource, "startRfcommListener")) return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
        privileged();
        return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
    }
    @Override public int stopRfcommListener(ParcelUuid uuid, AttributionSource attributionSource) {
        if (!connect(attributionSource, "stopRfcommListener")) return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
        privileged();
        return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
    }
    @Override public IncomingRfcommSocketInfo retrievePendingSocketForServiceRecord(ParcelUuid uuid, AttributionSource attributionSource) {
        if (!connect(attributionSource, "retrievePendingSocketForServiceRecord")) return null;
        privileged();
        return null;
    }
    @Override public int setPreferredAudioProfiles(BluetoothDevice device, Bundle modeToProfileBundle, AttributionSource source) {
        if (!PermissionUtil.callerIsSystemOrActiveOrManagedUser(mService, TAG, "setPreferredAudioProfiles")) return BluetoothStatusCodes.ERROR_BLUETOOTH_NOT_ALLOWED;
        java.util.Objects.requireNonNull(modeToProfileBundle);
        return setting(device, source, "setPreferredAudioProfiles");
    }
    @Override public Bundle getPreferredAudioProfiles(BluetoothDevice device, AttributionSource source) {
        if (!PermissionUtil.callerIsSystemOrActiveOrManagedUser(mService, TAG, "getPreferredAudioProfiles")) return Bundle.EMPTY;
        java.util.Objects.requireNonNull(device);
        if (!PermissionUtil.enforceConnectForDataDelivery(mService, source, TAG, "getPreferredAudioProfiles")) return Bundle.EMPTY;
        privileged();
        return Bundle.EMPTY;
    }
    @Override public int isDualModeAudioEnabled(AttributionSource attributionSource) {
        if (!connect(attributionSource, "isDualModeAudioEnabled")) return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
        privileged();
        return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
    }
    @Override public int registerPreferredAudioProfilesChangedCallback(IBluetoothPreferredAudioProfilesCallback callback,
            AttributionSource attributionSource) {
        if (!connect(attributionSource, "registerPreferredAudioProfilesChangedCallback")) return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
        privileged();
        return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
    }
    @Override public int unregisterPreferredAudioProfilesChangedCallback(IBluetoothPreferredAudioProfilesCallback callback,
            AttributionSource attributionSource) {
        if (!connect(attributionSource, "unregisterPreferredAudioProfilesChangedCallback")) return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
        privileged();
        return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
    }
    @Override public int notifyActiveDeviceChangeApplied(BluetoothDevice device, AttributionSource attributionSource) {
        if (!PermissionUtil.callerIsSystem(TAG, "notifyActiveDeviceChangeApplied")) return BluetoothStatusCodes.ERROR_BLUETOOTH_NOT_ALLOWED;
        return setting(device, attributionSource, "notifyActiveDeviceChangeApplied");
    }
    @Override public int registerBluetoothQualityReportReadyCallback(IBluetoothQualityReportReadyCallback callback,
            AttributionSource attributionSource) {
        if (!connect(attributionSource, "registerBluetoothQualityReportReadyCallback")) return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
        privileged();
        return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
    }
    @Override public int unregisterBluetoothQualityReportReadyCallback(IBluetoothQualityReportReadyCallback callback,
            AttributionSource attributionSource) {
        if (!connect(attributionSource, "unregisterBluetoothQualityReportReadyCallback")) return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
        privileged();
        return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
    }
    @Override public void registerHciVendorSpecificCallback(IBluetoothHciVendorSpecificCallback callback, int[] eventCodes, int[] aclHandles) {
        privileged();
        throw new UnsupportedOperationException(NO_HCI);
    }
    @Override public void unregisterHciVendorSpecificCallback(IBluetoothHciVendorSpecificCallback callback) {
        privileged();
        throw new UnsupportedOperationException(NO_HCI);
    }
    @Override public void sendHciVendorSpecificCommand(int ocf, byte[] parameters, IBluetoothHciVendorSpecificCallback callback) {
        privileged();
        throw new UnsupportedOperationException(NO_HCI);
    }
    @Override public int getOffloadedTransportDiscoveryDataScanSupported(AttributionSource attributionSource) {
        if (!scan(attributionSource, "getOffloadedTransportDiscoveryDataScanSupported")) return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
        privileged();
        return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
    }
    /** No GATT yet: BluetoothDevice.connectGatt returns null, as without LE */
    @Override public IBinder getBluetoothGatt() { return mService.gattBinder(); }
    @Override public IBinder getBluetoothScan() { return mService.scanBinder(); }
    /** No profile services: a profile proxy's listener is not called, as for a profile the device has not enabled */
    /** A2DP and Headset (AudioProfiles); no binder of another profile: this stack has no such service, as a device that has the profile not enabled */
    @Override public void getProfile(int profile, IBluetoothProfileCallback callback) {
        try { callback.getProfileReply(mService.audio().binder(profile)); } catch (RemoteException e) { Log.w(TAG, "getProfile: " + e); }
    }
    @Override public int setActiveAudioDevicePolicy(BluetoothDevice device, int activeAudioDevicePolicy, AttributionSource source) {
        return setting(device, source, "setActiveAudioDevicePolicy");
    }
    @Override public int getActiveAudioDevicePolicy(BluetoothDevice device, AttributionSource source) {
        if (!connect(source, "getActiveAudioDevicePolicy")) return BluetoothDevice.ACTIVE_AUDIO_DEVICE_POLICY_DEFAULT;
        privileged();
        return BluetoothDevice.ACTIVE_AUDIO_DEVICE_POLICY_DEFAULT;
    }
    @Override public int setMicrophonePreferredForCalls(BluetoothDevice device, boolean enabled, AttributionSource source) {
        return setting(device, source, "setMicrophonePreferredForCalls");
    }
    /** The Bluetooth app's value of a device nothing was set for */
    @Override public boolean isMicrophonePreferredForCalls(BluetoothDevice device, AttributionSource source) {
        if (!connect(source, "isMicrophonePreferredForCalls")) return true;
        privileged();
        return true;
    }
    @Override public int setOnHeadDetectionEnabled(BluetoothDevice device, int enableState, AttributionSource source) {
        if (!connect(source, "setOnHeadDetectionEnabled")) return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
        privileged();
        return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
    }
    @Override public int setOnHead(BluetoothDevice device, int state, AttributionSource source) {
        if (!connect(source, "setOnHead")) return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
        privileged();
        return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
    }
    @Override public boolean isLeCocSocketOffloadSupported(AttributionSource source) {
        privileged();
        return false;
    }
    @Override public boolean isRfcommSocketOffloadSupported(AttributionSource source) {
        privileged();
        return false;
    }
    /** Null without the role peripheral: BluetoothLeAdvertiser reports ADVERTISE_FAILED_INTERNAL_ERROR */
    @Override public IBinder getBluetoothAdvertise() { return mService.advertiseBinder(); }
    /** No channel sounding */
    @Override public IBinder getDistanceMeasurement() { return null; }
    /** BlueZ tells no loss of a bond's keys: none of a bonded device, -1 of any other as the Bluetooth app answers */
    @Override public int getKeyMissingCount(BluetoothDevice device, AttributionSource source) {
        if (!connect(source, "getKeyMissingCount")) return -1;
        return bonded(device) ? 0 : -1;
    }
    /** BlueZ tells no key size of a link */
    @Override public EncryptionStatus.InnerParcel getEncryptionStatus(BluetoothDevice device, AttributionSource source, int transport) {
        if (!connect(source, "getEncryptionStatus")) return null;
        return null;
    }
    @Override public boolean isConnected(BluetoothDevice device, AttributionSource source, int transport) {
        if (!connect(source, "isConnected")) return false;
        Protocol.Device d = mService.device(device); return d != null && d.is(Protocol.DEVICE_CONNECTED);
    }

    // ---- what BlueZ's D-Bus interface has no counterpart for, answered after the Bluetooth app's own checks

    /** No encryption with a key of the app's own */
    @Override public int startTakSession(BluetoothDevice device, byte[] key, ParcelUuid uuid, IBluetoothTakCallback callback, AttributionSource source) {
        for (Object o : new Object[] {device, key, uuid, callback}) java.util.Objects.requireNonNull(o);
        if (key.length != 16) throw new IllegalArgumentException("TAK key must be 16 bytes long");
        if (!PermissionUtil.callerIsSystemOrActiveOrManagedUser(mService, TAG, "startTakSession")) return BluetoothStatusCodes.ERROR_BLUETOOTH_NOT_ALLOWED;
        if (!PermissionUtil.enforceConnectForDataDelivery(mService, source, TAG, "startTakSession")) return BluetoothStatusCodes.ERROR_MISSING_BLUETOOTH_CONNECT_PERMISSION;
        privileged();
        return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
    }
    @Override public TakStatus.InnerParcel getTakStatus(BluetoothDevice device, AttributionSource source) {
        java.util.Objects.requireNonNull(device);
        if (connect(source, "getTakStatus")) privileged();
        return null;
    }
    @Override public boolean isLeHighDataThroughputPhySupported() { return false; }
    /** A link is the desktop's, and may serve it too */
    @Override public int disconnectAcl(BluetoothDevice device, int transport, AttributionSource source) {
        java.util.Objects.requireNonNull(device);
        if (!PermissionUtil.callerIsSystemOrActiveOrManagedUser(mService, TAG, "disconnectAcl")) return BluetoothStatusCodes.ERROR_BLUETOOTH_NOT_ALLOWED;
        if (!PermissionUtil.enforceConnectForDataDelivery(mService, source, TAG, "disconnectAcl")) return BluetoothStatusCodes.ERROR_MISSING_BLUETOOTH_CONNECT_PERMISSION;
        associated(device, source);
        return BluetoothStatusCodes.ERROR_UNKNOWN;
    }
    @Override public GattOffloadCapabilities.InnerParcel getSupportedGattOffloadCapabilities(AttributionSource source) {
        privileged();
        return null;
    }
    /** BlueZ tells that a device is bonded, not with which keys */
    @Override public BondStatus.InnerParcel getBondStatus(BluetoothDevice device, AttributionSource source, int transport) {
        java.util.Objects.requireNonNull(device);
        PermissionUtil.enforceConnectForDataDelivery(mService, source, TAG, "getBondStatus");
        return null;
    }
    /** No service with a car's information for a phone */
    private boolean carInformation(BluetoothDevice device, String value, AttributionSource source, String method) {
        java.util.Objects.requireNonNull(device);
        java.util.Objects.requireNonNull(value);
        if (value.length() > BluetoothDevice.CARKIT_RDI_STRING_MAX_LENGTH) throw new IllegalArgumentException("value exceeds maximum length");
        if (PermissionUtil.enforceConnectForDataDelivery(mService, source, TAG, method)) privileged();
        return false;
    }
    @Override public boolean setCarManufacturerName(BluetoothDevice device, String value, AttributionSource source) {
        return carInformation(device, value, source, "setCarManufacturerName");
    }
    @Override public boolean setCarModelName(BluetoothDevice device, String value, AttributionSource source) {
        return carInformation(device, value, source, "setCarModelName");
    }
    @Override public boolean setCarModelYear(BluetoothDevice device, String value, AttributionSource source) {
        return carInformation(device, value, source, "setCarModelYear");
    }
    @Override public boolean setHeadUnitManufacturerName(BluetoothDevice device, String value, AttributionSource source) {
        return carInformation(device, value, source, "setHeadUnitManufacturerName");
    }
    @Override public boolean setHeadUnitModelName(BluetoothDevice device, String value, AttributionSource source) {
        return carInformation(device, value, source, "setHeadUnitModelName");
    }
    @Override public boolean setHeadUnitBuild(BluetoothDevice device, String value, AttributionSource source) {
        return carInformation(device, value, source, "setHeadUnitBuild");
    }
    @Override public boolean setHeadUnitSoftwareVersion(BluetoothDevice device, String value, AttributionSource source) {
        return carInformation(device, value, source, "setHeadUnitSoftwareVersion");
    }
    /** When the adapter sleeps is Linux's */
    @Override public boolean isAdapterSuspendSupported(AttributionSource source) { privileged(); return false; }
    @Override public void registerForAdapterSuspendCallbacks(IAdapterSuspendCallbacks callbacks, AttributionSource source) {
        java.util.Objects.requireNonNull(callbacks);
        privileged();
    }
    @Override public void unregisterForAdapterSuspendCallbacks(IAdapterSuspendCallbacks callbacks, AttributionSource source) {
        java.util.Objects.requireNonNull(callbacks);
        privileged();
    }
}

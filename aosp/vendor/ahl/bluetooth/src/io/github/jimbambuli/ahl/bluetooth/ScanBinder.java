package io.github.jimbambuli.ahl.bluetooth;

import static android.Manifest.permission.BLUETOOTH_PRIVILEGED;
import static android.Manifest.permission.UPDATE_DEVICE_STATS;

import android.app.PendingIntent;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.IBluetoothScan;
import android.bluetooth.le.BluetoothLeScanner;
import android.bluetooth.le.IPeriodicAdvertisingCallback;
import android.bluetooth.le.IScannerCallback;
import android.bluetooth.le.PeriodicAdvertisingCallback;
import android.bluetooth.le.ScanCallback;
import android.bluetooth.le.ScanFilter;
import android.bluetooth.le.ScanRecord;
import android.bluetooth.le.ScanResult;
import android.bluetooth.le.ScanSettings;
import android.companion.CompanionDeviceManager;
import android.content.AttributionSource;
import android.content.Intent;
import android.os.Binder;
import android.os.Build;
import android.os.IBinder;
import android.os.RemoteException;
import android.os.SystemClock;
import android.os.UserHandle;
import android.os.WorkSource;
import android.provider.DeviceConfig;
import android.util.Log;

import com.android.bluetooth.PermissionUtil;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Collection;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.Objects;
import java.util.stream.Collectors;

/**
 * LE scans (IBluetoothScan; the Bluetooth app's ScanBinder and ScanController) on BlueZ's discovery. BlueZ has no scan
 * filters for a client without its experimental interfaces and no scan modes: every scan of the world is the helper's one
 * discovery session, and the filters, the permissions and the results per app are here. A result is a device's
 * advertisement as BlueZ reports it, at every change; its scan record is put together again from BlueZ's fields
 * (Protocol.Device.scanRecord). As a controller without offload: no batches, no first-match and match-lost callbacks, no
 * periodic sync (BluetoothLeScanner refuses the first two itself). The clients change on the main thread alone.
 * As the Bluetooth app's ScanManager: a scan that runs longer than the scan timeout (DeviceConfig bluetooth
 * scan_timeout_millis, 10 minutes) without a filter becomes opportunistic (it no longer makes BlueZ discover, it gets what
 * other scans find); one with filters goes on (its downgrade to a lower duty cycle has no counterpart: BlueZ has no scan
 * modes). A companion app gets the results of the devices it is associated with even without location (ScanController).
 */
final class ScanBinder extends IBluetoothScan.Stub {
    private static final String TAG = StackService.TAG;
    /** AdapterService's scan quota of the Bluetooth app: more scans than this within the window is scanning too frequently */
    private static final int QUOTA_COUNT = 5;
    private static final long QUOTA_WINDOW_MS = 30_000;
    /** AdapterService's scan timeout of the Bluetooth app (DeviceConfigListener: namespace bluetooth, its default) */
    private static final String SCAN_TIMEOUT_MILLIS = "scan_timeout_millis";
    private static final long DEFAULT_SCAN_TIMEOUT_MS = 10 * 60_000;

    private final class Client implements IBinder.DeathRecipient {
        int id;   // given when it is registered
        final int uid;
        final String packageName;
        final UserHandle user;
        final IScannerCallback callback;   // or
        final PendingIntent intent;
        ScanSettings settings;
        List<ScanFilter> filters;
        boolean started, disavowedLocation, locationPermission, withoutLocation;
        boolean timedOut;   // it scanned too long without a filter: opportunistic from then on (ScanManager.regularScanTimeout)
        List<String> associated = List.of();   // the addresses of its companion devices (ScanController.getAssociatedDevices)
        long since;
        final Runnable timeout = () -> timedOut(this);

        /** On the caller's binder thread */
        Client(AttributionSource source, IScannerCallback callback, PendingIntent intent) {
            uid = source.getUid(); packageName = source.getPackageName(); user = Binder.getCallingUserHandle();
            this.callback = callback; this.intent = intent;
        }
        /** The app ended in the middle of its scan */
        @Override public void binderDied() { mService.runOnMain(() -> remove(this)); }
    }

    private final StackService mService;
    private final Map<Integer, Client> mClients = new HashMap<>();
    private final Map<Integer, ArrayDeque<Long>> mEnded = new HashMap<>();   // by uid: when its last scans that are over began
    private int mLastId;

    ScanBinder(StackService service) { mService = service; }

    private boolean allowed(AttributionSource source, String method) {
        return PermissionUtil.enforceScanForDataDelivery(mService, source, TAG, method);
    }

    /** A scan that makes BlueZ discover runs (an opportunistic one only listens to what others find) */
    boolean scanning() {
        for (Client c : mClients.values()) if (c.started && !opportunistic(c)) return true;
        return false;
    }

    private static boolean opportunistic(Client c) {
        return c.settings.getScanMode() == ScanSettings.SCAN_MODE_OPPORTUNISTIC || c.timedOut;
    }

    /** Android's Bluetooth goes off: every scanner with it */
    void off() {
        for (Client c : new ArrayList<>(mClients.values())) {
            if (c.callback != null) c.callback.asBinder().unlinkToDeath(c, 0);
            mService.cancelOnMain(c.timeout);
        }
        mClients.clear();
    }

    private void ended(Client c) {
        if (!c.started) return;
        c.started = false;
        mService.cancelOnMain(c.timeout);
        ArrayDeque<Long> starts = mEnded.computeIfAbsent(c.uid, uid -> new ArrayDeque<>());
        starts.add(c.since);
        if (starts.size() > QUOTA_COUNT) starts.remove();
    }

    private boolean tooFrequent(int uid) {
        ArrayDeque<Long> starts = mEnded.get(uid);
        return starts != null && starts.size() == QUOTA_COUNT && SystemClock.elapsedRealtime() - starts.peek() < QUOTA_WINDOW_MS;
    }

    private void remove(Client c) {
        if (mClients.remove(c.id) != c) return;
        if (c.callback != null) c.callback.asBinder().unlinkToDeath(c, 0);
        ended(c);
        mService.updateSession(ok -> {});
    }

    /** The caller's scanner; another uid's does not exist for it */
    private Client mine(IScannerCallback callback, int uid) {
        for (Client c : mClients.values()) if (c.callback != null && c.uid == uid && c.callback.asBinder() == callback.asBinder()) return c;
        return null;
    }

    /** ScanBinder.enforcePrivilegedPermissionIfNeeded of the Bluetooth app, for the settings and for the filters */
    private void enforcePrivilegedIfNeeded(ScanSettings settings, List<ScanFilter> filters) {
        boolean needed = !mService.isOn();   // a scan while only LE is on
        needed |= settings.getScanMode() == ScanSettings.SCAN_MODE_AMBIENT_DISCOVERY;
        for (ScanFilter f : filters) {
            needed |= f.getDeviceAddress() != null && (f.getAddressType() != BluetoothDevice.ADDRESS_TYPE_PUBLIC || f.getIrk() != null);
        }
        if (needed) mService.enforceCallingOrSelfPermission(BLUETOOTH_PRIVILEGED, null);
    }

    /** What the Bluetooth app answers without filters and batches in the controller; NO_ERROR: the scan may start */
    private int refused(ScanSettings settings, List<ScanFilter> filters, int whileOff) {
        if ((settings.getCallbackType() & (ScanSettings.CALLBACK_TYPE_FIRST_MATCH | ScanSettings.CALLBACK_TYPE_MATCH_LOST)) != 0) {
            return ScanCallback.SCAN_FAILED_OUT_OF_HARDWARE_RESOURCES;
        }
        if (settings.getCallbackType() != ScanSettings.CALLBACK_TYPE_ALL_MATCHES || settings.getReportDelayMillis() != 0) {
            return ScanCallback.SCAN_FAILED_FEATURE_UNSUPPORTED;
        }
        if (!mService.isOn() && !PermissionUtil.callerHasPrivileged(mService)) return whileOff;
        for (ScanFilter f : filters) {
            if (f.getTransportBlockFilter() != null) throw new IllegalArgumentException("Transport Discovery Data filter is not supported");
        }
        return ScanCallback.NO_ERROR;
    }

    /** ScanController.startScan of the Bluetooth app: what the caller may get, looked at when its scan starts. On the binder thread */
    private void prepare(Client c, ScanSettings settings, List<ScanFilter> filters, AttributionSource source) {
        c.settings = settings;
        c.filters = filters;
        c.disavowedLocation = PermissionUtil.hasDisavowedLocationForScan(mService, source, false);
        if (!c.disavowedLocation) {
            c.locationPermission = PermissionUtil.callerTargetSdk(mService, source, Build.VERSION_CODES.Q)
                    ? PermissionUtil.callerHasFineLocation(mService, source, c.user) : PermissionUtil.callerHasCoarseOrFineLocation(mService, source, c.user);
        }
        c.withoutLocation = PermissionUtil.callerHasNetworkSettings(mService) || PermissionUtil.callerHasNetworkSetupWizard(mService)
                || PermissionUtil.callerHasScanWithoutLocation(mService);
        c.associated = associatedDevices(c.packageName);
    }

    /** ScanController.getAssociatedDevices: the devices of the app's associations that are not self-managed */
    private List<String> associatedDevices(String packageName) {
        CompanionDeviceManager cdm = mService.getSystemService(CompanionDeviceManager.class);
        if (cdm == null) return List.of();
        long identity = Binder.clearCallingIdentity();
        try {
            return cdm.getAllAssociations().stream()
                    .filter(info -> info.getPackageName().equals(packageName) && !info.isSelfManaged() && info.getDeviceMacAddress() != null)
                    .map(info -> info.getDeviceMacAddress().toString()).collect(Collectors.toList());
        } catch (SecurityException e) {
            return List.of();   // not an app with associated devices
        } catch (RuntimeException e) {
            Log.e(TAG, "Cannot check device associations for " + packageName, e);
            return List.of();
        } finally {
            Binder.restoreCallingIdentity(identity);
        }
    }

    /** ScanManager.configureTimeout: an opportunistic scan has none (nor has a first-match scan, which there is not here) */
    private void startTimeout(Client c) {
        if (opportunistic(c)) return;
        long ms = DeviceConfig.getLong(DeviceConfig.NAMESPACE_BLUETOOTH, SCAN_TIMEOUT_MILLIS, DEFAULT_SCAN_TIMEOUT_MS);
        mService.runOnMainDelayed(c.timeout, ms);
        Log.d(TAG, "Apply scan timeout (" + ms + " ms) to scanner " + c.id + " of " + c.packageName);
    }

    /** ScanManager.regularScanTimeout. On the main thread */
    private void timedOut(Client c) {
        if (!c.started || mClients.get(c.id) != c) return;
        if (c.filters.isEmpty()) {
            Log.w(TAG, "Moving unfiltered scan to opportunistic scan for scanner " + c.id + " of " + c.packageName);
            c.timedOut = true;
            mService.updateSession(ok -> {});
        } else {
            Log.w(TAG, "Moving filtered scan to downgraded scan for scanner " + c.id + " of " + c.packageName + " (BlueZ: no scan modes, it goes on)");
        }
    }

    /** On the main thread */
    private void start(Client c) {
        if (!mService.isOn()) { remove(c); return; }
        c.started = true;
        c.timedOut = false;
        c.since = SystemClock.elapsedRealtime();
        startTimeout(c);
        mService.updateSession(ok -> {
            if (!ok && mClients.get(c.id) == c) {
                try { if (c.callback != null) c.callback.onError(ScanCallback.SCAN_FAILED_INTERNAL_ERROR); }
                catch (RemoteException e) { Log.w(TAG, "startScan: " + e); }
                c.started = false;   // it did not scan: nothing for the quota
                mService.cancelOnMain(c.timeout);
                remove(c);   // kept, it would refuse the same PendingIntent's next scan as one that runs
                return;
            }
            for (Protocol.Device d : mService.devices()) {   // in range already
                if (d.rssi != Protocol.NONE && d.is(Protocol.DEVICE_LE)) deliver(List.of(c), d);
            }
        });
    }

    @Override public int startScan(AttributionSource source, IScannerCallback callback, List<ScanFilter> filters, ScanSettings settings) {
        return startScanFromWorkSource(source, callback, filters, settings, null);
    }

    @Override public int startScanFromWorkSource(AttributionSource source, IScannerCallback callback, List<ScanFilter> filters, ScanSettings settings,
            WorkSource workSource) {
        if (workSource != null) mService.enforceCallingOrSelfPermission(UPDATE_DEVICE_STATS, null);
        Objects.requireNonNull(callback);
        int refused = refused(settings, filters, ScanCallback.SCAN_FAILED_INTERNAL_ERROR);
        if (refused != ScanCallback.NO_ERROR) return refused;
        enforcePrivilegedIfNeeded(settings, filters);
        if (!allowed(source, "startScan")) return ScanCallback.SCAN_FAILED_APPLICATION_REGISTRATION_FAILED;
        boolean privileged = PermissionUtil.callerHasPrivileged(mService);
        Client c = new Client(source, callback, null);
        prepare(c, settings, filters, source);
        mService.runForApp(() -> {
            if (mine(callback, c.uid) != null) return;   // it scans already
            try {
                if (!privileged && tooFrequent(c.uid)) {
                    Log.e(TAG, c.packageName + " is scanning too frequently");
                    callback.onError(ScanCallback.SCAN_FAILED_SCANNING_TOO_FREQUENTLY);
                    return;
                }
                callback.asBinder().linkToDeath(c, 0);
            } catch (RemoteException e) { Log.w(TAG, "startScan: " + e); return; }
            c.id = ++mLastId;
            mClients.put(c.id, c);
            start(c);
        });
        return ScanCallback.NO_ERROR;
    }

    @Override public int startScanPendingIntent(AttributionSource source, PendingIntent intent, List<ScanFilter> filters, ScanSettings settings) {
        Objects.requireNonNull(intent);
        int refused = refused(settings, filters, ScanCallback.SCAN_FAILED_APPLICATION_REGISTRATION_FAILED);
        if (refused != ScanCallback.NO_ERROR) return refused;
        enforcePrivilegedIfNeeded(settings, filters);
        if (!allowed(source, "startScanPendingIntent")) return ScanCallback.NO_ERROR;   // as the Bluetooth app answers
        Client c = new Client(source, null, intent);
        prepare(c, settings, filters, source);
        mService.runForApp(() -> {
            for (Client other : mClients.values()) if (intent.equals(other.intent)) return;   // the same scan runs already
            c.id = ++mLastId;
            mClients.put(c.id, c);
            start(c);
        });
        return ScanCallback.NO_ERROR;
    }

    @Override public void stopScan(IScannerCallback callback, AttributionSource source) {
        if (!allowed(source, "stopScan")) return;
        Objects.requireNonNull(callback);
        int uid = Binder.getCallingUid();
        mService.runForApp(() -> { Client c = mine(callback, uid); if (c != null) remove(c); });
    }

    @Override public void stopScanForIntent(PendingIntent intent, AttributionSource source) {
        if (!allowed(source, "stopScanForIntent")) return;
        Objects.requireNonNull(intent);
        int uid = Binder.getCallingUid();
        mService.runForApp(() -> {
            for (Client c : new ArrayList<>(mClients.values())) if (intent.equals(c.intent) && c.uid == uid) remove(c);
        });
    }

    /** No batches (IBluetooth.isOffloadedScanBatchingSupported is false) */
    @Override public void flushPendingBatchResults(IScannerCallback callback, AttributionSource source) { allowed(source, "flushPendingBatchResults"); }

    /** Periodic advertising sync is not in BlueZ's D-Bus interface: no sync is established */
    @Override public void registerSync(ScanResult scanResult, int skip, int timeout, IPeriodicAdvertisingCallback callback, AttributionSource source) {
        if (!allowed(source, "registerSync")) return;
        try { callback.onSyncEstablished(0, scanResult.getDevice(), 0, skip, timeout, PeriodicAdvertisingCallback.SYNC_NO_RESOURCES); }
        catch (RemoteException e) { Log.w(TAG, "registerSync: " + e); }
    }
    @Override public void unregisterSync(IPeriodicAdvertisingCallback callback, AttributionSource source) { allowed(source, "unregisterSync"); }
    @Override public void transferSync(BluetoothDevice device, int serviceData, int syncHandle, AttributionSource source) { allowed(source, "transferSync"); }
    @Override public void transferSetInfo(BluetoothDevice device, int serviceData, int advertisingHandle, IPeriodicAdvertisingCallback callback,
            AttributionSource source) {
        if (!allowed(source, "transferSetInfo")) return;
        try { callback.onSyncTransferred(device, PeriodicAdvertisingCallback.SYNC_NO_RESOURCES); }
        catch (RemoteException e) { Log.w(TAG, "transferSetInfo: " + e); }
    }
    /** No filters in the controller */
    @Override public int numHwTrackFiltersAvailable(AttributionSource source) { allowed(source, "numHwTrackFiltersAvailable"); return 0; }

    // ---- results

    /** An LE device's advertisement as BlueZ reports it now (StackService, on the main thread) */
    void advertisement(Protocol.Device d) {
        if (!mClients.isEmpty()) deliver(mClients.values(), d);
    }

    /**
     * AdapterService's default location denylist of the Bluetooth app (DEFAULT_LOCATION_DENYLIST_ADVERTISING_DATA), for apps
     * that declared neverForLocation: Eddystone but for its encrypted ids, and iBeacon. An AD structure: length, type, data.
     */
    private static boolean isLocationBeacon(byte[] f) {
        return f.length > 3 && f[1] == 0x16 && f[2] == (byte) 0xAA && f[3] == (byte) 0xFE && !(f.length > 4 && (f[4] & 0xF0) == 0x40)
                || f.length > 4 && f[1] == (byte) 0xFF && f[2] == 0x4C && f[3] == 0 && f[4] == 2;
    }
    static boolean isLocationBeacon(Protocol.Device d) {
        ScanRecord record = ScanRecord.parseFromBytes(d.scanRecord());
        return record != null && record.matchesAnyField(ScanBinder::isLocationBeacon);
    }

    private void deliver(Collection<Client> clients, Protocol.Device d) {
        ScanResult result = null;
        for (Client c : new ArrayList<>(clients)) {
            if (!c.started) continue;
            // ScanController.hasScanResultPermission: looked at when the scan started, the location setting at every result;
            // without it the devices the app is associated with as a companion app
            if (!(c.withoutLocation || c.disavowedLocation || c.locationPermission && !PermissionUtil.INSTANCE.blockedByLocationOff(mService, c.user)
                    || isAssociated(c, d.address))) continue;
            if (result == null) {
                // as ScanResult(device, record, rssi, time): a legacy, connectable advertisement on 1M
                result = new ScanResult(mService.remote(d), ScanResult.DATA_COMPLETE << 5 | 0x11, BluetoothDevice.PHY_LE_1M, ScanResult.PHY_UNUSED,
                        ScanResult.SID_NOT_PRESENT, d.txPower == Protocol.NONE ? ScanResult.TX_POWER_NOT_PRESENT : d.txPower, d.rssi,
                        ScanResult.PERIODIC_INTERVAL_NOT_PRESENT, ScanRecord.parseFromBytes(d.scanRecord()), SystemClock.elapsedRealtimeNanos());
            }
            if (c.disavowedLocation && result.getScanRecord() != null && result.getScanRecord().matchesAnyField(ScanBinder::isLocationBeacon)) continue;
            if (!matches(c, result)) continue;
            int type = c.settings.getCallbackType();
            if (type != ScanSettings.CALLBACK_TYPE_ALL_MATCHES && type != ScanSettings.CALLBACK_TYPE_ALL_MATCHES_AUTO_BATCH) continue;
            try {
                if (c.callback != null) {
                    c.callback.onScanResult(result);
                } else {
                    c.intent.send(mService, 0, new Intent()
                            .putParcelableArrayListExtra(BluetoothLeScanner.EXTRA_LIST_SCAN_RESULT, new ArrayList<>(List.of(result)))
                            .putExtra(BluetoothLeScanner.EXTRA_CALLBACK_TYPE, ScanSettings.CALLBACK_TYPE_ALL_MATCHES));
                }
            } catch (RemoteException | PendingIntent.CanceledException e) {
                remove(c);
            }
        }
    }

    private static boolean isAssociated(Client c, String address) {
        for (String a : c.associated) if (a.equalsIgnoreCase(address)) return true;
        return false;
    }

    private static boolean matches(Client c, ScanResult result) {
        if (result.getRssi() < c.settings.getRssiThreshold()) return false;
        if (c.filters.isEmpty()) return true;
        for (ScanFilter f : c.filters) if (f.matches(result)) return true;
        return false;
    }
}

package io.github.jimbambuli.ahl.bluetooth;

import static android.Manifest.permission.BLUETOOTH_PRIVILEGED;

import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothUuid;
import android.bluetooth.IBluetoothAdvertise;
import android.bluetooth.IBluetoothGattServerCallback;
import android.bluetooth.le.AdvertiseCallback;
import android.bluetooth.le.AdvertiseData;
import android.bluetooth.le.AdvertisingSetCallback;
import android.bluetooth.le.AdvertisingSetParameters;
import android.bluetooth.le.IAdvertisingSetCallback;
import android.bluetooth.le.PeriodicAdvertisingParameters;
import android.bluetooth.le.TransportDiscoveryData;
import android.content.AttributionSource;
import android.os.IBinder;
import android.os.ParcelUuid;
import android.os.RemoteException;
import android.util.Log;

import com.android.bluetooth.PermissionUtil;

import java.io.ByteArrayOutputStream;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.function.IntConsumer;

/**
 * IBluetoothAdvertise, the binder of an app's BluetoothLeAdvertiser and AdvertisingSet (the Bluetooth app's AdvertiseBinder
 * and AdvertiseManager), on the advertisements of the desktop's BlueZ (LEAdvertisingManager1, through the helper). Each
 * method checks its caller as the Bluetooth app does (BLUETOOTH_ADVERTISE with the caller's attribution).
 * <ul>
 * <li>An advertising set that is enabled is one advertisement registered at BlueZ; BlueZ takes an advertisement as a whole,
 *     so new data or parameters of an enabled set register it anew.
 * <li>BlueZ builds the packets: the services, manufacturer and service data go into the advertisement, the adapter's name
 *     into the scan response, the flags as BlueZ sets them for the adapter. A scan response's other data is given to BlueZ
 *     as AD structures by type, each type once.
 * <li>The interval and the tx power are BlueZ's to take or not; the tx power told to the app is the one it asked for.
 * <li>No counterpart in BlueZ's D-Bus interface, refused as the interface says (the set does not start, or the failure
 *     callback): periodic advertising, an own address of a set (its type, reading it), directed advertising, a number of
 *     advertising events, a GATT server of a set's own.
 * </ul>
 * The sets change on the main thread alone.
 */
final class AdvertiseBinder extends IBluetoothAdvertise.Stub {
    private static final String TAG = StackService.TAG;
    private static final int SUCCESS = AdvertisingSetCallback.ADVERTISE_SUCCESS;

    private final StackService mService;
    private final Map<IBinder, Set> mSets = new HashMap<>();
    private int mAdvertiser;   // the last advertiser id given to an app
    private int mNumber;       // the last number of an advertisement at the helper

    AdvertiseBinder(StackService service) { mService = service; }

    /** An app's advertising set */
    private final class Set implements IBinder.DeathRecipient {
        final IAdvertisingSetCallback callback;
        final int id = ++mAdvertiser;
        AdvertisingSetParameters parameters;
        AdvertiseData data, scanResponse;
        int duration;   // in 10 ms, 0: until it is stopped
        int number;     // its advertisement at the helper; 0: not enabled
        final List<IntConsumer> waiting = new ArrayList<>();   // the calls BlueZ's next answer is for: a later one registers what the earlier ones changed too

        Set(IAdvertisingSetCallback callback) { this.callback = callback; }
        @Override public void binderDied() { mService.runOnMain(() -> { if (mSets.remove(callback.asBinder(), this)) withdraw(this); }); }
    }

    private interface Call { void run() throws RemoteException; }
    private static void tell(Call call) { try { call.run(); } catch (RemoteException e) { Log.w(TAG, "advertise callback: " + e); } }

    /** The caller may advertise and Bluetooth is on: what it asks for runs on the main thread */
    private void run(AttributionSource source, String method, Runnable r) {
        int state = mService.state();
        if (state != BluetoothAdapter.STATE_ON && state != BluetoothAdapter.STATE_BLE_ON) return;
        if (PermissionUtil.enforceAdvertiseForDataDelivery(mService, source, TAG + "." + method + "()")) mService.runForApp(r);
    }

    private Set set(int advertiserId) {
        for (Set s : mSets.values()) if (s.id == advertiserId) return s;
        Log.w(TAG, "advertise: no advertising set " + advertiserId);
        return null;
    }

    private static List<byte[]> bytes(List<ParcelUuid> uuids, int length) {
        List<byte[]> r = new ArrayList<>();
        for (ParcelUuid u : uuids) { byte[] b = BluetoothUuid.uuidToBytes(u); if (b.length == length) r.add(b); }
        return r;
    }

    /** A scan response as AD structures (type, contents), in the order of the Bluetooth app's AdvertiseHelper */
    private static void structures(Protocol.Body body, AdvertiseData d) {
        ByteArrayOutputStream out = new ByteArrayOutputStream();
        int count = 0;
        if (d != null) {
            for (int i = 0; i < d.getManufacturerSpecificData().size(); i++) {
                int id = d.getManufacturerSpecificData().keyAt(i);
                count += structure(out, 0xff, List.of(new byte[] {(byte) id, (byte) (id >> 8)}, d.getManufacturerSpecificData().valueAt(i)));
            }
            int[][] types = {{2, 0x03, 0x14}, {4, 0x05, 0x1f}, {16, 0x07, 0x15}};   // the length of a UUID: its list of services, of solicited services
            for (int[] t : types) {
                List<byte[]> services = bytes(d.getServiceUuids(), t[0]), solicited = bytes(d.getServiceSolicitationUuids(), t[0]);
                if (!services.isEmpty()) count += structure(out, t[1], services);
                if (!solicited.isEmpty()) count += structure(out, t[2], solicited);
            }
            for (Map.Entry<ParcelUuid, byte[]> e : d.getServiceData().entrySet()) {
                byte[] uuid = BluetoothUuid.uuidToBytes(e.getKey());
                count += structure(out, uuid.length == 2 ? 0x16 : uuid.length == 4 ? 0x20 : 0x21, List.of(uuid, e.getValue()));
            }
            for (TransportDiscoveryData t : d.getTransportDiscoveryData()) count += structure(out, 0x26, List.of(contents(t)));
        }
        body.u16(count).raw(out.toByteArray());
    }

    /** Transport discovery data without its AD type (0x26), which toByteArray begins with */
    private static byte[] contents(TransportDiscoveryData t) { return java.util.Arrays.copyOfRange(t.toByteArray(), 1, t.totalBytes()); }

    private static int structure(ByteArrayOutputStream out, int type, List<byte[]> parts) {
        Protocol.Body b = new Protocol.Body();
        for (byte[] p : parts) b.raw(p);
        byte[] all = new Protocol.Body().u8(type).bytes(b.done()).done();
        out.write(all, 0, all.length);
        return 1;
    }

    /** The set as the helper's advertisement of this number */
    private byte[] advertisement(Set s, int number) {
        AdvertisingSetParameters p = s.parameters;
        AdvertiseData d = s.data, r = s.scanResponse;
        boolean name = d != null && d.getIncludeDeviceName() || r != null && r.getIncludeDeviceName();
        boolean power = p.includeTxPower() || d != null && d.getIncludeTxPowerLevel() || r != null && r.getIncludeTxPowerLevel();
        int flags = (p.isConnectable() ? Protocol.ADVERTISE_CONNECTABLE : 0) | (p.isDiscoverable() ? Protocol.ADVERTISE_DISCOVERABLE : 0)
                | (name ? Protocol.ADVERTISE_NAME : 0) | (power ? Protocol.ADVERTISE_TX_POWER : 0);
        int interval = p.getInterval() * 5 / 8;   // from 0.625 ms
        int phy = p.isLegacy() ? 0 : p.getSecondaryPhy() == 2 ? Protocol.PHY_2M : p.getSecondaryPhy() == 3 ? Protocol.PHY_CODED : Protocol.PHY_1M;
        Protocol.Body b = new Protocol.Body().u32(number).u8(flags).u16((s.duration + 99) / 100).u32(interval).u32(interval).u16(p.getTxPowerLevel()).u8(phy);
        List<ParcelUuid> services = d == null || d.getServiceUuids() == null ? List.of() : d.getServiceUuids();
        List<ParcelUuid> solicited = d == null ? List.of() : d.getServiceSolicitationUuids();
        b.u16(services.size());
        for (ParcelUuid u : services) b.uuid(u.getUuid());
        b.u16(solicited.size());
        for (ParcelUuid u : solicited) b.uuid(u.getUuid());
        int manufacturers = d == null ? 0 : d.getManufacturerSpecificData().size();
        b.u16(manufacturers);
        for (int i = 0; i < manufacturers; i++) b.u16(d.getManufacturerSpecificData().keyAt(i)).bytes(d.getManufacturerSpecificData().valueAt(i));
        b.u16(d == null ? 0 : d.getServiceData().size());
        if (d != null) for (Map.Entry<ParcelUuid, byte[]> e : d.getServiceData().entrySet()) b.uuid(e.getKey().getUuid()).bytes(e.getValue());
        b.u16(d == null ? 0 : d.getTransportDiscoveryData().size());
        if (d != null) for (TransportDiscoveryData t : d.getTransportDiscoveryData()) b.u8(0x26).bytes(contents(t));
        structures(b, r);
        return b.done();
    }

    /** Why BlueZ did not take an advertisement, as AdvertiseCallback.ADVERTISE_FAILED_* */
    private static int failure(int status) {
        return switch (status) {
            case 0 -> SUCCESS;
            case Protocol.E2BIG -> AdvertiseCallback.ADVERTISE_FAILED_DATA_TOO_LARGE;
            case Protocol.EUSERS -> AdvertiseCallback.ADVERTISE_FAILED_TOO_MANY_ADVERTISERS;
            default -> AdvertiseCallback.ADVERTISE_FAILED_INTERNAL_ERROR;
        };
    }

    /** The set, as it is now, is registered at BlueZ (anew if it was); done hears the result as the app's callbacks name it */
    private void advertise(Set s, IntConsumer done) {
        withdraw(s);
        s.waiting.add(done);
        int number = s.number = ++mNumber;
        mService.request(Protocol.ADVERTISE_REGISTER, reply -> {
            if (s.number != number) return;   // stopped or changed meanwhile
            if (reply.status != 0) { Log.w(TAG, "advertise: BlueZ did not take the advertisement of set " + s.id + ": " + reply.status); s.number = 0; }
            answer(s, failure(reply.status));
        }, advertisement(s, number));
    }

    private static void answer(Set s, int status) {
        List<IntConsumer> waiting = List.copyOf(s.waiting);
        s.waiting.clear();
        for (IntConsumer done : waiting) done.accept(status);
    }

    private void withdraw(Set s) {
        if (s.number == 0) return;
        mService.request(Protocol.ADVERTISE_UNREGISTER, reply -> {}, Protocol.u32(s.number));
        s.number = 0;
    }

    /** What BlueZ's advertisements cannot be: the set is refused */
    private static boolean unsupported(AdvertisingSetParameters p) {
        return p.getOwnAddressType() != AdvertisingSetParameters.ADDRESS_TYPE_DEFAULT || p.isDirected() || p.isAnonymous();
    }

    // ---- IBluetoothAdvertise

    @Override public void startAdvertisingSet(AdvertisingSetParameters parameters, AdvertiseData advertiseData, AdvertiseData scanResponse,
            PeriodicAdvertisingParameters periodicParameters, AdvertiseData periodicData, int duration, int maxExtAdvEvents,
            IBluetoothGattServerCallback gattServerCallback, IAdvertisingSetCallback callback, AttributionSource source) {
        java.util.Objects.requireNonNull(callback);
        if (parameters.getOwnAddressType() != AdvertisingSetParameters.ADDRESS_TYPE_DEFAULT || gattServerCallback != null || parameters.isDirected()) {
            mService.enforceCallingOrSelfPermission(BLUETOOTH_PRIVILEGED, null);
        }
        run(source, "startAdvertisingSet", () -> {
            IBinder binder = callback.asBinder();
            if (mSets.containsKey(binder)) return;
            if (unsupported(parameters) || gattServerCallback != null || periodicParameters != null || maxExtAdvEvents != 0) {
                Log.w(TAG, "advertise: a set BlueZ has no counterpart for (own address, directed, anonymous, periodic, a GATT server of its own, a number of events)");
                tell(() -> callback.onAdvertisingSetStarted(0, 0, AdvertiseCallback.ADVERTISE_FAILED_FEATURE_UNSUPPORTED));
                return;
            }
            Set s = new Set(callback);
            s.parameters = parameters; s.data = advertiseData; s.scanResponse = scanResponse; s.duration = duration;
            try { binder.linkToDeath(s, 0); } catch (RemoteException e) { return; }   // the app is gone
            mSets.put(binder, s);
            advertise(s, status -> {
                if (status != SUCCESS && mSets.remove(binder, s)) binder.unlinkToDeath(s, 0);
                tell(() -> callback.onAdvertisingSetStarted(s.id, parameters.getTxPowerLevel(), status));
            });
        });
    }

    @Override public void stopAdvertisingSet(IAdvertisingSetCallback callback, AttributionSource source) {
        java.util.Objects.requireNonNull(callback);
        run(source, "stopAdvertisingSet", () -> {
            Set s = mSets.remove(callback.asBinder());
            if (s == null) return;
            callback.asBinder().unlinkToDeath(s, 0);
            withdraw(s);
            tell(() -> callback.onAdvertisingSetStopped(s.id));
        });
    }

    /** BlueZ does not tell the address it advertises a set with */
    @Override public void getOwnAddress(int advertiserId, AttributionSource source) {
        mService.enforceCallingOrSelfPermission(BLUETOOTH_PRIVILEGED, null);
        run(source, "getOwnAddress", () -> Log.w(TAG, "advertise: getOwnAddress: BlueZ does not tell a set's address"));
    }

    @Override public void enableAdvertisingSet(int advertiserId, boolean enable, int duration, int maxExtAdvEvents, AttributionSource source) {
        run(source, "enableAdvertisingSet", () -> {
            Set s = set(advertiserId);
            if (s == null) return;
            if (!enable) { withdraw(s); answer(s, SUCCESS); tell(() -> s.callback.onAdvertisingEnabled(s.id, false, SUCCESS)); return; }
            if (maxExtAdvEvents != 0) { tell(() -> s.callback.onAdvertisingEnabled(s.id, true, AdvertiseCallback.ADVERTISE_FAILED_FEATURE_UNSUPPORTED)); return; }
            s.duration = duration;
            advertise(s, status -> tell(() -> s.callback.onAdvertisingEnabled(s.id, true, status)));
        });
    }

    /** The set's new state takes effect: at once if it is enabled, with its next enabling else */
    private void changed(Set s, IntConsumer done) {
        if (s.number == 0) done.accept(SUCCESS);
        else advertise(s, done);
    }

    @Override public void setAdvertisingData(int advertiserId, AdvertiseData data, AttributionSource source) {
        run(source, "setAdvertisingData", () -> {
            Set s = set(advertiserId);
            if (s == null) return;
            s.data = data;
            changed(s, status -> tell(() -> s.callback.onAdvertisingDataSet(s.id, status)));
        });
    }

    @Override public void setScanResponseData(int advertiserId, AdvertiseData data, AttributionSource source) {
        run(source, "setScanResponseData", () -> {
            Set s = set(advertiserId);
            if (s == null) return;
            s.scanResponse = data;
            changed(s, status -> tell(() -> s.callback.onScanResponseDataSet(s.id, status)));
        });
    }

    @Override public void setAdvertisingParameters(int advertiserId, AdvertisingSetParameters parameters, AttributionSource source) {
        if (parameters.getOwnAddressType() != AdvertisingSetParameters.ADDRESS_TYPE_DEFAULT || parameters.isDirected()) {
            mService.enforceCallingOrSelfPermission(BLUETOOTH_PRIVILEGED, null);
        }
        run(source, "setAdvertisingParameters", () -> {
            Set s = set(advertiserId);
            if (s == null) return;
            if (unsupported(parameters)) {
                tell(() -> s.callback.onAdvertisingParametersUpdated(s.id, 0, AdvertiseCallback.ADVERTISE_FAILED_FEATURE_UNSUPPORTED));
                return;
            }
            s.parameters = parameters;
            changed(s, status -> tell(() -> s.callback.onAdvertisingParametersUpdated(s.id, parameters.getTxPowerLevel(), status)));
        });
    }

    // No periodic advertising in BlueZ's D-Bus interface (isLePeriodicAdvertisingSupported is false)

    @Override public void setPeriodicAdvertisingParameters(int advertiserId, PeriodicAdvertisingParameters parameters, AttributionSource source) {
        run(source, "setPeriodicAdvertisingParameters", () -> {
            Set s = set(advertiserId);
            if (s != null) tell(() -> s.callback.onPeriodicAdvertisingParametersUpdated(s.id, AdvertiseCallback.ADVERTISE_FAILED_FEATURE_UNSUPPORTED));
        });
    }

    @Override public void setPeriodicAdvertisingData(int advertiserId, AdvertiseData data, AttributionSource source) {
        run(source, "setPeriodicAdvertisingData", () -> {
            Set s = set(advertiserId);
            if (s != null) tell(() -> s.callback.onPeriodicAdvertisingDataSet(s.id, AdvertiseCallback.ADVERTISE_FAILED_FEATURE_UNSUPPORTED));
        });
    }

    @Override public void setPeriodicAdvertisingEnable(int advertiserId, boolean enable, AttributionSource source) {
        run(source, "setPeriodicAdvertisingEnable", () -> {
            Set s = set(advertiserId);
            if (s != null) tell(() -> s.callback.onPeriodicAdvertisingEnabled(s.id, enable, AdvertiseCallback.ADVERTISE_FAILED_FEATURE_UNSUPPORTED));
        });
    }

    // ---- StackService (main thread)

    /** BlueZ ended an advertisement (its timeout): the set is disabled, as the Bluetooth stack tells the end of a set's duration */
    void released(int number) {
        for (Set s : mSets.values()) {
            if (s.number != number) continue;
            s.number = 0;
            tell(() -> s.callback.onAdvertisingEnabled(s.id, false, SUCCESS));
            return;
        }
    }

    /** Android's Bluetooth goes off, the session with the helper ends (and with it the world's advertisements at BlueZ) */
    void off() {
        for (Map.Entry<IBinder, Set> e : mSets.entrySet()) e.getKey().unlinkToDeath(e.getValue(), 0);
        mSets.clear();
    }
}

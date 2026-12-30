package io.github.jimbambuli.ahl.bluetooth;

import static android.Manifest.permission.ACCESS_COARSE_LOCATION;
import static android.Manifest.permission.ACCESS_FINE_LOCATION;
import static android.Manifest.permission.BLUETOOTH_CONNECT;
import static android.Manifest.permission.BLUETOOTH_PRIVILEGED;
import static android.Manifest.permission.BLUETOOTH_SCAN;
import static android.Manifest.permission.NETWORK_SETTINGS;
import static android.Manifest.permission.NETWORK_SETUP_WIZARD;

import android.app.AppOpsManager;
import android.app.Service;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothClass;
import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothManager;
import android.bluetooth.IAdapter;
import android.bluetooth.IBluetoothCallback;
import android.bluetooth.IBluetoothConnectionCallback;
import android.content.AttributionSource;
import android.content.Intent;
import android.os.Binder;
import android.os.Build;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.os.RemoteCallbackList;
import android.os.RemoteException;
import android.os.UserHandle;
import android.util.Log;

import com.android.bluetooth.PermissionUtil;
import com.android.bluetooth.Util;

import java.util.ArrayList;
import java.util.Collection;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.TimeUnit;
import java.util.function.Consumer;

/**
 * AHL's Bluetooth stack (a deliberate deviation from a device: Bluetooth): the service BluetoothManagerService binds in the place of
 * AOSP's Bluetooth app (as com.android.bluetooth.btservice.AdapterService, the name it asks for). Linux has the adapter:
 * the desktop's BlueZ runs it. This service is Android's view of that adapter, through the Bluetooth helper (Helper,
 * Protocol), which alone talks to BlueZ:
 * <ul>
 * <li>Android's Bluetooth is on while the desktop's adapter is there and on. It is never switched off from here: "off"
 *     ends this world's session with the helper. Switching on (BluetoothManagerService's offToBleOn: the user's answer to
 *     ACTION_REQUEST_ENABLE, the Settings app, an app of a target SDK before 33) switches the desktop's adapter on. A
 *     switch-on for BLE alone (enableBle: an app, or the setting ble_scan_always_enabled) does not: Android's Bluetooth
 *     setting is off then (BluetoothManagerService persists it on before it binds the stack for any other switch-on), and
 *     with the desktop's adapter off Android's Bluetooth stays off.
 * <li>The desktop switches the adapter off, or bluetoothd ends: this service has BluetoothManagerService switch
 *     Android's Bluetooth off (BluetoothAdapter.disable, persisted: Android's setting follows the desktop's switch, as at the
 *     world's start). PowerObserver, in a process of its own, switches it on again with the desktop's adapter.
 * <li>The devices are BlueZ's, with the desktop's pairings and connections; the name, the visibility and every setting of
 *     the adapter are the desktop's and only read.
 * <li>Discovery and LE scans are one discovery session of the helper with BlueZ, counted here for the apps of the world.
 * <li>Pairing is BlueZ's, with the desktop's agent and its dialog; an app removes only a pairing this world made.
 * <li>Bluetooth audio is the desktop's (PipeWire): the profiles A2DP and Headset are a state here (AudioProfiles), and
 *     AudioService gets a connected A2DP device from it as from the Bluetooth app.
 * <li>What Android keeps of a device besides what BlueZ has (BluetoothDevice.setMetadata) is kept by this app (Metadata).
 * <li>GATT clients are BlueZ's (GattBinder), and so are the GATT services (GattServers), the advertisements (AdvertiseBinder) and
 *     the RFCOMM sockets (SocketBinder) of the world's apps.
 * </ul>
 * State, devices and discovery change on the main thread alone; binder threads read snapshots.
 * <p>What framework-bluetooth caches of a stack's answers in every process (IpcDataCache: bond state, connection states)
 * is never invalidated here, so these caches stay off and every query reaches this service: the Bluetooth app invalidates
 * them through system properties (cache_key.bluetooth.*), and the world's property service takes none from the Bluetooth
 * uid (of the system's packages only the uids radio's and system's).
 */
public class StackService extends Service implements Helper.Listener {
    static final String TAG = "AhlBluetooth";
    /** AdapterProperties.DEFAULT_DISCOVERY_TIMEOUT_MS: an inquiry of the Bluetooth app ends by itself after it */
    private static final long DISCOVERY_MS = 12_800;
    /** how long the desktop's adapter may take to be on after it was switched on */
    private static final long POWER_ON_MS = 5_000;
    /** how long a binder call waits for the helper's reply */
    private static final long REPLY_MS = 5_000;

    private final Handler mHandler = new Handler(Looper.getMainLooper());
    private final Helper mHelper = new Helper(mHandler, this);
    private final RemoteCallbackList<IBluetoothCallback> mCallbacks = new RemoteCallbackList<>();
    final RemoteCallbackList<IBluetoothConnectionCallback> mConnectionCallbacks = new RemoteCallbackList<>();
    private final Map<String, Protocol.Device> mDevices = new ConcurrentHashMap<>();
    private final BluetoothBinder mBinder = new BluetoothBinder(this);
    private final ScanBinder mScan = new ScanBinder(this);
    private final GattBinder mGatt = new GattBinder(this);
    private final SocketBinder mSockets = new SocketBinder(this);
    private final AdvertiseBinder mAdvertise = new AdvertiseBinder(this);
    private final AudioProfiles mAudio = new AudioProfiles(this);
    private Metadata mMetadata;
    private BluetoothAdapter mBluetoothAdapter;
    private AppOpsManager mAppOps;

    private volatile int mState = BluetoothAdapter.STATE_OFF;
    private volatile Protocol.Adapter mAdapter;
    private boolean mPoweringOn;   // BLE_TURNING_ON: the desktop's adapter was switched on, its state is awaited
    private boolean mLeaving;      // the desktop's adapter went: BluetoothManagerService was asked to switch off

    /** An app that discovers: its package, the location permission its results need (null: none), neverForLocation */
    private record Discovering(String packageName, String permission, boolean disavowedLocation) {}
    private final List<Discovering> mDiscovering = new ArrayList<>();
    private final Set<String> mFound = new HashSet<>();   // the devices told in this discovery
    private volatile boolean mDiscovery;
    private volatile long mDiscoveryEnd;
    private int mSessionTransport = -1;   // the helper's discovery session: its transport, -1: none
    private boolean mSessionDuplicates;
    private boolean mSessionAsked;   // a request for it is under way
    private final List<Consumer<Boolean>> mSessionWaiting = new ArrayList<>();

    /** The pairings under way that an app of the world began (createBond): the device's address -> the app's package */
    private final Map<String, String> mBonding = new ConcurrentHashMap<>();
    /** The app of the world that last began a pairing with a device, while this process lives: address -> package */
    private final Map<String, String> mBondedBy = new ConcurrentHashMap<>();

    @Override public void onCreate() {
        super.onCreate();
        mBluetoothAdapter = getSystemService(BluetoothManager.class).getAdapter();
        mAppOps = getSystemService(AppOpsManager.class);
        mMetadata = new Metadata(new java.io.File(getFilesDir(), "metadata"));
    }

    @Override public IBinder onBind(Intent intent) { return mAdapterBinder; }

    // ---- the adapter's state, as BluetoothManagerService runs it (IAdapter)

    private final IAdapter.Stub mAdapterBinder = new IAdapter.Stub() {
        /** AdapterBinder of the Bluetooth app: BLUETOOTH_PRIVILEGED, and the system or the user in front */
        private boolean allowed(String method) {
            enforceCallingOrSelfPermission(BLUETOOTH_PRIVILEGED, null);
            return PermissionUtil.callerIsSystemOrActiveOrManagedUser(StackService.this, TAG, method);
        }
        @Override public void offToBleOn() { if (allowed("offToBleOn")) mHandler.post(StackService.this::offToBleOn); }
        @Override public void onToBleOn() { if (allowed("onToBleOn")) mHandler.post(StackService.this::onToBleOn); }
        @Override public void bleOnToOn(boolean quietMode) { if (allowed("bleOnToOn")) mHandler.post(StackService.this::bleOnToOn); }
        @Override public void bleOnToOff() { if (allowed("bleOnToOff")) mHandler.post(StackService.this::bleOnToOff); }
        @Override public void registerCallback(IBluetoothCallback callback) {
            if (!allowed("registerCallback")) return;
            mCallbacks.register(callback);
            try { callback.setAdapterServiceBinder(mBinder); } catch (RemoteException e) { Log.w(TAG, "registerCallback: " + e); }
        }
        @Override public void unregisterCallback(IBluetoothCallback callback) { if (allowed("unregisterCallback")) mCallbacks.unregister(callback); }
        /** The adapter's name is the desktop's (tellName) */
        @Override public void setName(String name) { enforceCallingOrSelfPermission(BLUETOOTH_PRIVILEGED, null); }
        @Override public void killBluetoothProcess() {
            enforceCallingPermission(BLUETOOTH_PRIVILEGED, null);
            Log.i(TAG, "killBluetoothProcess");
            mHandler.post(() -> System.exit(0));   // on the main thread, after what is queued there
        }
    };

    private interface CallbackCall { void run(IBluetoothCallback callback) throws RemoteException; }

    private void toSystemServer(CallbackCall call) {
        int n = mCallbacks.beginBroadcast();
        for (int i = 0; i < n; i++) {
            try { call.run(mCallbacks.getBroadcastItem(i)); } catch (RemoteException e) { Log.w(TAG, "callback: " + e); }
        }
        mCallbacks.finishBroadcast();
    }

    private void setState(int to) {
        int from = mState;
        mState = to;
        Log.i(TAG, "state " + BluetoothAdapter.nameForState(from) + " -> " + BluetoothAdapter.nameForState(to));
        toSystemServer(c -> c.onBluetoothStateChange(from, to));
    }

    private void offToBleOn() {
        if (mState != BluetoothAdapter.STATE_OFF) return;
        setState(BluetoothAdapter.STATE_BLE_TURNING_ON);
        if (!mHelper.open()) { off(); return; }
        mHelper.request(Protocol.HELLO, reply -> {
            if (mState != BluetoothAdapter.STATE_BLE_TURNING_ON) return;
            if (reply.status != 0) { Log.e(TAG, "the Bluetooth helper refused the session: " + reply.status); off(); return; }
            mAdapter = new Protocol.Adapter(reply);
            if (!mAdapter.present) { Log.w(TAG, "the desktop has no Bluetooth adapter"); off(); return; }
            if (mAdapter.powered) { loadDevices(); return; }
            if (android.provider.Settings.Global.getInt(getContentResolver(), android.provider.Settings.Global.BLUETOOTH_ON, 0) != 1) {
                Log.i(TAG, "a switch-on for BLE alone: the desktop's Bluetooth adapter stays off");
                off();
                return;
            }
            Log.i(TAG, "switching the desktop's Bluetooth adapter on");
            mPoweringOn = true;
            mHandler.postDelayed(mPowerOnTimeout, POWER_ON_MS);
            mHelper.request(Protocol.POWER_ON, on -> {
                if (on.status != 0 && mPoweringOn) { Log.e(TAG, "the desktop's adapter was not switched on: " + on.status); off(); }
            });
        }, Protocol.u32(Protocol.VERSION));
    }

    private final Runnable mPowerOnTimeout = () -> { Log.e(TAG, "the desktop's adapter did not come on"); off(); };

    /** BluetoothManagerService keeps the adapter's name and tells the apps of it */
    private void tellName(Protocol.Adapter a) { getSystemService(BluetoothManager.class).getAdapter().setName(a.alias); }

    /** BLE_TURNING_ON with the adapter on: BlueZ's devices, then BLE_ON */
    private void loadDevices() {
        mPoweringOn = false;
        mHandler.removeCallbacks(mPowerOnTimeout);
        mHelper.request(Protocol.DEVICE_LIST, reply -> {
            if (mState != BluetoothAdapter.STATE_BLE_TURNING_ON) return;
            if (reply.status != 0) { off(); return; }
            Protocol.Adapter a = mAdapter;
            tellName(a);
            toSystemServer(c -> c.onAdapterAddressChange(a.address));
            setState(BluetoothAdapter.STATE_BLE_ON);
        });
    }

    /** From any state to OFF: the session with the helper ends */
    private void off() {
        mPoweringOn = false;
        mHandler.removeCallbacks(mPowerOnTimeout);
        mScan.off();
        mGatt.off();
        mSockets.off();
        mAdvertise.off();
        mAudio.off();
        mBonding.clear();
        endDiscovery(false);
        mHelper.close();
        mSessionTransport = -1;
        mDevices.clear();
        if (mState != BluetoothAdapter.STATE_OFF) setState(BluetoothAdapter.STATE_OFF);
    }

    private void bleOnToOn() {
        if (mState != BluetoothAdapter.STATE_BLE_ON) return;
        setState(BluetoothAdapter.STATE_TURNING_ON);
        setState(BluetoothAdapter.STATE_ON);
        mAudio.on();
    }

    private void onToBleOn() {
        if (mState != BluetoothAdapter.STATE_ON) return;
        setState(BluetoothAdapter.STATE_TURNING_OFF);
        endDiscovery(true);
        setState(BluetoothAdapter.STATE_BLE_TURNING_OFF);   // to OFF without a stop in BLE_ON, as AdapterState: BluetoothManagerService starts again for an app's BLE
        off();
    }

    private void bleOnToOff() {
        if (mState != BluetoothAdapter.STATE_BLE_ON) return;
        setState(BluetoothAdapter.STATE_BLE_TURNING_OFF);
        off();
    }

    // ---- the helper's events

    @Override public void onEvent(Protocol.Message event) {
        switch (event.type) {
            case Protocol.ADAPTER -> adapterChanged(new Protocol.Adapter(event));
            case Protocol.DEVICE -> deviceChanged(new Protocol.Device(event));
            case Protocol.DEVICE_GONE -> deviceGone(event.address());
            case Protocol.GATT_VALUE -> { String address = event.address(); event.u8(); mGatt.value(address, event.u16(), event.bytes()); }
            case Protocol.PROFILE_DISCONNECT -> mSockets.disconnect(event.u32(), event.address());
            case Protocol.PROFILE_RELEASED -> mSockets.released(event.u32());
            case Protocol.ADVERTISE_RELEASED -> mAdvertise.released(event.u32());
            case Protocol.GATT_SERVER_READ, Protocol.GATT_SERVER_WRITE -> {
                int request = event.u32(), handle = event.u16();
                String address = event.address();
                event.u8();
                mGatt.servers().request(request, handle, address, event.u16(), event.u16(), event.type == Protocol.GATT_SERVER_WRITE ? event.bytes() : null);
            }
            case Protocol.GATT_SERVER_SUBSCRIBED -> {
                int handle = event.u16();
                String address = event.address();
                event.u8();
                mGatt.servers().subscribed(handle, address, event.u8() != 0, event.u16());
            }
            default -> Log.w(TAG, "helper: event " + event.type);
        }
    }

    @Override public void onConnection(Protocol.Message event, android.os.ParcelFileDescriptor socket) {
        if (event.type != Protocol.PROFILE_CONNECTION) { Log.w(TAG, "helper: event " + event.type + " with a descriptor"); close(socket); return; }
        mSockets.connection(event.u32(), event.address(), socket);
    }

    static void close(android.os.ParcelFileDescriptor fd) {
        try { if (fd != null) fd.close(); } catch (java.io.IOException e) { Log.w(TAG, "close: " + e); }
    }

    /** Without the service there is no way to BlueZ: this process ends, as a stack that crashed; BluetoothManagerService starts it anew */
    @Override public void onGone() { System.exit(1); }

    private void adapterChanged(Protocol.Adapter now) {
        Protocol.Adapter before = mAdapter;
        mAdapter = now;
        if (mState == BluetoothAdapter.STATE_OFF || before == null) return;
        if (mPoweringOn) { if (now.usable()) loadDevices(); return; }
        if (!now.usable()) { desktopOff(); return; }
        if (!now.alias.equals(before.alias)) tellName(now);
        if (!now.address.equals(before.address)) toSystemServer(c -> c.onAdapterAddressChange(now.address));
        if (scanMode(now) != scanMode(before) && mState == BluetoothAdapter.STATE_ON) {
            sendBroadcast(new Intent(BluetoothAdapter.ACTION_SCAN_MODE_CHANGED).putExtra(BluetoothAdapter.EXTRA_SCAN_MODE, scanMode(now))
                    .addFlags(Intent.FLAG_RECEIVER_REGISTERED_ONLY_BEFORE_BOOT), BLUETOOTH_SCAN, Util.getTempBroadcastBundle());
        }
    }

    static int scanMode(Protocol.Adapter a) {
        return a.discoverable ? BluetoothAdapter.SCAN_MODE_CONNECTABLE_DISCOVERABLE : a.connectable ? BluetoothAdapter.SCAN_MODE_CONNECTABLE
                : BluetoothAdapter.SCAN_MODE_NONE;
    }

    /**
     * The desktop switched its adapter off, or the adapter or bluetoothd went: Android's Bluetooth goes off as when its user
     * switches it off, by BluetoothManagerService (which would start a stack that only reported OFF again), persisted as the
     * user's switch-off is: a switch-on for BLE alone then leaves the desktop's adapter off (offToBleOn). PowerObserver
     * switches it on again with the desktop's adapter (enable: persisted on).
     */
    private void desktopOff() {
        if (mLeaving) return;
        mLeaving = true;
        Log.i(TAG, "the desktop's Bluetooth adapter is off or gone: Android's Bluetooth goes off");
        mScan.off();
        mGatt.off();
        mSockets.off();
        mAdvertise.off();
        endDiscovery(true);
        mSessionTransport = -1;
        startService(new Intent(this, PowerObserver.class));
        if (mBluetoothAdapter.disable(true)) return;
        Log.e(TAG, "BluetoothManagerService did not take the switch-off");
        mLeaving = false;   // asked again with the adapter's next change
    }

    private void deviceChanged(Protocol.Device now) {
        Protocol.Device before = mDevices.put(now.address, now);
        boolean on = mState == BluetoothAdapter.STATE_ON;
        BluetoothDevice device = remote(now);
        int was = before != null && before.bondState() == BluetoothDevice.BOND_BONDED ? BluetoothDevice.BOND_BONDED
                : mBonding.containsKey(now.address) ? BluetoothDevice.BOND_BONDING : BluetoothDevice.BOND_NONE;
        if (now.bondState() == BluetoothDevice.BOND_BONDED) mBonding.remove(now.address);
        int is = bondState(now);
        if (on && was != is) bondStateChanged(device, was, is, BluetoothDevice.UNBOND_REASON_REMOVED);
        if (was == BluetoothDevice.BOND_BONDED && is == BluetoothDevice.BOND_NONE) mMetadata.forget(now.address);
        mGatt.deviceChanged(before, now);
        mAudio.deviceChanged(before, now);
        boolean connected = now.is(Protocol.DEVICE_CONNECTED);
        if (connected != (before != null && before.is(Protocol.DEVICE_CONNECTED))) {
            connectionChanged(device, now, connected);
            if (now.is(Protocol.DEVICE_LE)) mGatt.servers().connectionChanged(device, connected);
        }
        if (on && before != null) {
            if (!now.name.isEmpty() && !now.name.equals(before.name)) {
                sendBroadcast(new Intent(BluetoothDevice.ACTION_NAME_CHANGED).putExtra(BluetoothDevice.EXTRA_DEVICE, device)
                        .putExtra(BluetoothDevice.EXTRA_NAME, now.name).addFlags(Intent.FLAG_RECEIVER_REGISTERED_ONLY_BEFORE_BOOT),
                        BLUETOOTH_CONNECT, Util.getTempBroadcastBundle());
            }
            if (!now.alias.equals(before.alias)) {
                sendBroadcast(new Intent(BluetoothDevice.ACTION_ALIAS_CHANGED).putExtra(BluetoothDevice.EXTRA_DEVICE, device)
                        .putExtra(BluetoothDevice.EXTRA_NAME, now.alias), BLUETOOTH_CONNECT, Util.getTempBroadcastBundle());
            }
            if (now.deviceClass != before.deviceClass) {
                sendBroadcast(new Intent(BluetoothDevice.ACTION_CLASS_CHANGED).putExtra(BluetoothDevice.EXTRA_DEVICE, device)
                        .putExtra(BluetoothDevice.EXTRA_CLASS, new BluetoothClass(now.deviceClass))
                        .addFlags(Intent.FLAG_RECEIVER_REGISTERED_ONLY_BEFORE_BOOT), BLUETOOTH_CONNECT, Util.getTempBroadcastBundle());
            }
            if (now.battery != before.battery) {
                sendBroadcast(new Intent(BluetoothDevice.ACTION_BATTERY_LEVEL_CHANGED).putExtra(BluetoothDevice.EXTRA_DEVICE, device)
                        .putExtra(BluetoothDevice.EXTRA_BATTERY_LEVEL, batteryLevel(now))
                        .addFlags(Intent.FLAG_RECEIVER_REGISTERED_ONLY_BEFORE_BOOT | Intent.FLAG_RECEIVER_INCLUDE_BACKGROUND),
                        BLUETOOTH_CONNECT, Util.getTempBroadcastBundle());
            }
        }
        if (now.rssi == Protocol.NONE) return;   // not seen by a discovery now
        if (mDiscovery) found(now);
        if (now.is(Protocol.DEVICE_LE)) mScan.advertisement(now);
    }

    private void deviceGone(String address) {
        Protocol.Device before = mDevices.remove(address);
        if (before == null) return;
        mGatt.deviceGone(address);
        mAudio.deviceChanged(before, null);
        if (before.bondState() != BluetoothDevice.BOND_NONE) mMetadata.forget(address);
        BluetoothDevice device = remote(before);
        if (before.is(Protocol.DEVICE_CONNECTED)) {
            connectionChanged(device, before, false);
            if (before.is(Protocol.DEVICE_LE)) mGatt.servers().connectionChanged(device, false);
        }
        if (before.bondState() != BluetoothDevice.BOND_NONE && isOn()) {
            bondStateChanged(device, before.bondState(), BluetoothDevice.BOND_NONE, BluetoothDevice.UNBOND_REASON_REMOVED);
        }
    }

    /** BondStateMachine.sendIntent of the Bluetooth app; reason: why there is no bond (BluetoothDevice.UNBOND_REASON_*) */
    private void bondStateChanged(BluetoothDevice device, int from, int to, int reason) {
        Intent intent = new Intent(BluetoothDevice.ACTION_BOND_STATE_CHANGED).putExtra(BluetoothDevice.EXTRA_DEVICE, device)
                .putExtra(BluetoothDevice.EXTRA_BOND_STATE, to).putExtra(BluetoothDevice.EXTRA_PREVIOUS_BOND_STATE, from);
        if (to == BluetoothDevice.BOND_NONE) intent.putExtra(BluetoothDevice.EXTRA_UNBOND_REASON, reason);
        sendBroadcastAsUser(intent, UserHandle.ALL, BLUETOOTH_CONNECT, Util.getTempBroadcastBundle());
    }

    // ---- pairing (BluetoothDevice.createBond): BlueZ's, with the desktop's agent and its dialog

    /** A device's bond state as an app has it: bonded as BlueZ has it paired, bonding while a pairing an app began is under way */
    int bondState(Protocol.Device d) {
        if (d == null) return BluetoothDevice.BOND_NONE;
        return d.bondState() == BluetoothDevice.BOND_BONDED ? BluetoothDevice.BOND_BONDED
                : mBonding.containsKey(d.address) ? BluetoothDevice.BOND_BONDING : BluetoothDevice.BOND_NONE;
    }
    int bondState(BluetoothDevice device) {
        Protocol.Device d = device(device);
        return d != null ? bondState(d) : device != null && mBonding.containsKey(device.getAddress()) ? BluetoothDevice.BOND_BONDING : BluetoothDevice.BOND_NONE;
    }

    /**
     * BlueZ pairs with the device (Device1.Pair); what the user is asked, the desktop's agent asks in its own dialog. False:
     * the device is paired or pairing already. A device BlueZ does not know (it has seen no advertisement and no inquiry
     * response of it) cannot be paired with: the pairing begins and fails, as with a device that does not answer.
     */
    boolean createBond(BluetoothDevice device, String packageName) {
        String address = device.getAddress();
        Protocol.Device d = device(device);
        if (!isOn() || d != null && d.bondState() != BluetoothDevice.BOND_NONE || mBonding.putIfAbsent(address, packageName) != null) return false;
        mBondedBy.put(address, packageName);
        mHandler.post(() -> {
            if (!isOn()) { mBonding.remove(address); return; }
            bondStateChanged(device, BluetoothDevice.BOND_NONE, BluetoothDevice.BOND_BONDING, 0);
            mHelper.request(Protocol.PAIR, reply -> {
                Protocol.Device now = mDevices.get(address);
                boolean bonded = now != null && now.bondState() == BluetoothDevice.BOND_BONDED;
                Log.i(TAG, "pairing with " + device + ": " + reply.status + (bonded ? ", bonded" : ""));
                if (reply.status == 0 && !bonded) return;   // BlueZ tells the device as paired next (deviceChanged)
                if (mBonding.remove(address) == null || bonded) return;
                if (isOn()) bondStateChanged(device, BluetoothDevice.BOND_BONDING, BluetoothDevice.BOND_NONE, unbondReason(reply.status));
            }, Protocol.device(address));
        });
        return true;
    }

    /** Why BlueZ did not pair, as BluetoothDevice.UNBOND_REASON_* */
    private static int unbondReason(int status) {
        return switch (status) {
            case Protocol.EACCES -> BluetoothDevice.UNBOND_REASON_AUTH_REJECTED;
            case Protocol.ECANCELED -> BluetoothDevice.UNBOND_REASON_AUTH_CANCELED;
            case Protocol.ETIMEDOUT -> BluetoothDevice.UNBOND_REASON_AUTH_TIMEOUT;
            case Protocol.ECONNREFUSED, Protocol.ENOENT -> BluetoothDevice.UNBOND_REASON_REMOTE_DEVICE_DOWN;
            default -> BluetoothDevice.UNBOND_REASON_AUTH_FAILED;
        };
    }

    /** Device1.CancelPairing of a pairing an app of the world began. False: none is under way */
    boolean cancelBond(BluetoothDevice device) {
        if (!mBonding.containsKey(device.getAddress())) return false;
        mHandler.post(() -> mHelper.request(Protocol.PAIR_CANCEL, reply -> {}, Protocol.device(device.getAddress())));
        return true;
    }

    /**
     * A pairing this world made is removed at BlueZ (the device with it, as BlueZ has it). False, and nothing removed: a
     * pairing of the desktop, which the helper keeps apart, or none.
     */
    boolean removeBond(BluetoothDevice device) {
        Protocol.Device d = device(device);
        if (!isOn() || d == null || d.bondState() != BluetoothDevice.BOND_BONDED) return false;
        int status = requestAndWait(Protocol.REMOVE, Protocol.device(d.address));
        if (status != 0) Log.i(TAG, "removeBond " + device + ": " + (status == Protocol.EPERM ? "the desktop's pairing, not removed" : "status " + status));
        return status == 0;
    }

    boolean isBondingInitiatedLocally(BluetoothDevice device) {
        return mBondedBy.containsKey(device.getAddress()) && bondState(device) != BluetoothDevice.BOND_NONE;
    }
    String packageOfBondingApplication(BluetoothDevice device) { return mBondedBy.get(device.getAddress()); }

    /** A device's link to the adapter came or went (BlueZ's Connected: whoever connected it, the desktop or this world) */
    private void connectionChanged(BluetoothDevice device, Protocol.Device d, boolean connected) {
        if (mState != BluetoothAdapter.STATE_ON) return;
        int transport = d.is(Protocol.DEVICE_BREDR) ? BluetoothDevice.TRANSPORT_BREDR : BluetoothDevice.TRANSPORT_LE;
        sendBroadcast(new Intent(connected ? BluetoothDevice.ACTION_ACL_CONNECTED : BluetoothDevice.ACTION_ACL_DISCONNECTED)
                .putExtra(BluetoothDevice.EXTRA_DEVICE, device).putExtra(BluetoothDevice.EXTRA_TRANSPORT, transport)
                .addFlags(Intent.FLAG_RECEIVER_REGISTERED_ONLY_BEFORE_BOOT | Intent.FLAG_RECEIVER_INCLUDE_BACKGROUND),
                BLUETOOTH_CONNECT, Util.getTempBroadcastBundle());
        int n = mConnectionCallbacks.beginBroadcast();
        for (int i = 0; i < n; i++) {
            try {
                if (connected) mConnectionCallbacks.getBroadcastItem(i).onDeviceConnected(device);
                else mConnectionCallbacks.getBroadcastItem(i).onDeviceDisconnected(device, android.bluetooth.BluetoothStatusCodes.ERROR_UNKNOWN);
            } catch (RemoteException e) { Log.w(TAG, "connection callback: " + e); }
        }
        mConnectionCallbacks.finishBroadcast();
    }

    // ---- what the binders read

    int state() { return mState; }
    boolean isOn() { return mState == BluetoothAdapter.STATE_ON; }
    /** The desktop's adapter as last told; null before the first start */
    Protocol.Adapter adapter() { return mAdapter; }
    Collection<Protocol.Device> devices() { return mDevices.values(); }
    Protocol.Device device(String address) { return address == null ? null : mDevices.get(address); }
    Protocol.Device device(BluetoothDevice device) { return device == null ? null : mDevices.get(device.getAddress()); }
    BluetoothDevice remote(Protocol.Device d) {
        return d.is(Protocol.DEVICE_BREDR) ? mBluetoothAdapter.getRemoteDevice(d.address) : mBluetoothAdapter.getRemoteLeDevice(d.address, d.androidAddressType());
    }
    /** A device by its address: BlueZ's if it has it */
    BluetoothDevice remote(String address) { Protocol.Device d = mDevices.get(address); return d != null ? remote(d) : mBluetoothAdapter.getRemoteDevice(address); }
    AudioProfiles audio() { return mAudio; }
    Metadata metadata() { return mMetadata; }
    IBinder scanBinder() { return mScan; }
    IBinder gattBinder() { return mGatt; }
    android.bluetooth.IBluetoothSocketManager socketManager() { return mSockets; }
    /** The binder of the world's advertisers; null: the desktop's adapter does not advertise (no role peripheral) */
    IBinder advertiseBinder() { return advertises() ? mAdvertise : null; }
    boolean advertises() { Protocol.Adapter a = mAdapter; return a != null && (a.roles & Protocol.ROLE_PERIPHERAL) != 0 && a.advertisingInstances > 0; }
    void runOnMainDelayed(Runnable r, long ms) { mHandler.postDelayed(r, ms); }
    void cancelOnMain(Runnable r) { mHandler.removeCallbacks(r); }
    /** A request to the helper, on the main thread; its reply comes there */
    void request(int type, Consumer<Protocol.Message> reply, byte... body) { mHelper.request(type, reply, body); }
    static int batteryLevel(Protocol.Device d) { return d == null || d.battery > 100 ? BluetoothDevice.BATTERY_LEVEL_UNKNOWN : d.battery; }
    void runOnMain(Runnable r) { mHandler.post(r); }
    /** What an app asked for, on the main thread: arguments it cannot be done with are that app's failure, not the stack's */
    void runForApp(Runnable r) {
        mHandler.post(() -> { try { r.run(); } catch (RuntimeException e) { Log.w(TAG, "an app's request failed", e); } });
    }

    /** A request to the helper from a binder thread: its status, -ETIMEDOUT without a reply in time */
    int requestAndWait(int type, byte... body) {
        CompletableFuture<Integer> status = new CompletableFuture<>();
        mHandler.post(() -> mHelper.request(type, reply -> status.complete(reply.status), body));
        try { return status.get(REPLY_MS, TimeUnit.MILLISECONDS); }
        catch (InterruptedException | java.util.concurrent.ExecutionException | java.util.concurrent.TimeoutException e) { return -110; }
    }

    /** BluetoothDevice.fetchUuidsWithSdp: ACTION_UUID with the services BlueZ has found of the device (none: a device it does not know) */
    void sendUuids(BluetoothDevice device) {
        Protocol.Device d = device(device);
        mHandler.post(() -> sendBroadcast(new Intent(BluetoothDevice.ACTION_UUID).putExtra(BluetoothDevice.EXTRA_DEVICE, device)
                .putExtra(BluetoothDevice.EXTRA_UUID, d == null || d.uuids.isEmpty() ? null : d.uuids.toArray(new android.os.ParcelUuid[0])),
                BLUETOOTH_CONNECT, Util.getTempBroadcastBundle()));
    }

    // What the Bluetooth app's permission checks (com.android.bluetooth.PermissionUtil) ask its AdapterService

    public int getRemoteClass(BluetoothDevice device) { Protocol.Device d = device(device); return d == null ? 0 : d.deviceClass; }
    public byte[] getMetadata(BluetoothDevice device, int key) { return mMetadata.get(device, key); }
    /** BlueZ names a device by its identity address */
    public String getIdentityAddress(String address) { return device(address) == null ? null : address; }
    public byte[] getByteIdentityAddress(BluetoothDevice device) { return device(device) == null ? null : Util.getByteAddress(device); }

    // ---- discovery (BluetoothAdapter.startDiscovery): BR/EDR and LE, for the apps that asked, 12.8 s

    /** AdapterService.startDiscovery of the Bluetooth app: who gets the results, with which location permission */
    boolean startDiscovery(AttributionSource source) {
        UserHandle user = Binder.getCallingUserHandle();
        String pkg = source.getPackageName();
        mAppOps.checkPackage(Binder.getCallingUid(), pkg);
        boolean isQApp = PermissionUtil.callerTargetSdk(this, source, Build.VERSION_CODES.Q);
        boolean disavowed = PermissionUtil.hasDisavowedLocationForScan(this, source, false);
        String permission = null;
        if (PermissionUtil.callerHasNetworkSettings(this)) permission = NETWORK_SETTINGS;
        else if (PermissionUtil.callerHasNetworkSetupWizard(this)) permission = NETWORK_SETUP_WIZARD;
        else if (!disavowed) {
            if (isQApp) {
                if (!PermissionUtil.callerHasFineLocation(this, source, user)) return false;
                permission = ACCESS_FINE_LOCATION;
            } else {
                if (!PermissionUtil.callerHasCoarseLocation(this, source, user)) return false;
                permission = ACCESS_COARSE_LOCATION;
            }
        }
        Discovering who = new Discovering(pkg, permission, disavowed);
        CompletableFuture<Boolean> started = new CompletableFuture<>();
        mHandler.post(() -> {
            if (!isOn()) { started.complete(false); return; }
            mDiscovering.add(who);
            if (mDiscovery) { started.complete(true); return; }
            mDiscovery = true;
            mFound.clear();
            updateSession(ok -> {
                if (!ok) { mDiscovery = false; mDiscovering.clear(); started.complete(false); return; }
                mDiscoveryEnd = System.currentTimeMillis() + DISCOVERY_MS;
                mHandler.postDelayed(mDiscoveryTimeout, DISCOVERY_MS);
                sendBroadcast(new Intent(BluetoothAdapter.ACTION_DISCOVERY_STARTED), BLUETOOTH_SCAN, Util.getTempBroadcastBundle());
                for (Protocol.Device d : mDevices.values()) if (d.rssi != Protocol.NONE) found(d);   // in range already
                started.complete(true);
            });
        });
        try { return started.get(REPLY_MS, TimeUnit.MILLISECONDS); }
        catch (InterruptedException | java.util.concurrent.ExecutionException | java.util.concurrent.TimeoutException e) { return false; }
    }

    private final Runnable mDiscoveryTimeout = () -> endDiscovery(true);

    boolean cancelDiscovery() { mHandler.post(() -> endDiscovery(true)); return true; }
    boolean isDiscovering() { return mDiscovery; }
    long discoveryEndMillis() { return mDiscoveryEnd; }

    private void endDiscovery(boolean tell) {
        if (!mDiscovery) return;
        mDiscovery = false;
        mHandler.removeCallbacks(mDiscoveryTimeout);
        mDiscovering.clear();
        mDiscoveryEnd = System.currentTimeMillis();
        if (tell) updateSession(ok -> {});
        android.app.BroadcastOptions options = Util.getTempBroadcastOptions();
        options.setDeliveryGroupPolicy(android.app.BroadcastOptions.DELIVERY_GROUP_POLICY_MOST_RECENT);
        options.setDeferralPolicy(android.app.BroadcastOptions.DEFERRAL_POLICY_UNTIL_ACTIVE);
        sendBroadcast(new Intent(BluetoothAdapter.ACTION_DISCOVERY_FINISHED), BLUETOOTH_SCAN, options.toBundle());
    }

    /** RemoteDevices.deviceFoundCallback of the Bluetooth app: ACTION_FOUND to each app that discovers, once per discovery */
    private void found(Protocol.Device d) {
        if (!mFound.add(d.address)) return;
        BluetoothDevice device = remote(d);
        Intent intent = new Intent(BluetoothDevice.ACTION_FOUND).putExtra(BluetoothDevice.EXTRA_DEVICE, device)
                .putExtra(BluetoothDevice.EXTRA_CLASS, new BluetoothClass(d.deviceClass)).putExtra(BluetoothDevice.EXTRA_RSSI, (short) d.rssi)
                .putExtra(BluetoothDevice.EXTRA_NAME, d.name.isEmpty() ? null : d.name)
                .putExtra(BluetoothDevice.EXTRA_IS_COORDINATED_SET_MEMBER, false);
        boolean beacon = ScanBinder.isLocationBeacon(d);
        for (Discovering who : mDiscovering) {
            if (who.disavowedLocation() && beacon) continue;
            intent.setPackage(who.packageName());
            if (who.permission() != null) {
                sendBroadcastMultiplePermissions(intent, new String[] {BLUETOOTH_SCAN, who.permission()}, Util.getTempBroadcastOptions());
            } else {
                sendBroadcast(intent, BLUETOOTH_SCAN, Util.getTempBroadcastBundle());
            }
        }
    }

    /**
     * The helper's one discovery session with BlueZ as the world needs it now: BR/EDR and LE while an app discovers, LE with
     * every advertisement while only LE scans run, none else. BlueZ goes on discovering for the desktop and its other
     * clients, whatever this session does. On the main thread; done hears whether BlueZ took it.
     */
    void updateSession(Consumer<Boolean> done) {
        mSessionWaiting.add(done);
        if (!mSessionAsked) session(true);
    }

    /** One request at a time; after its reply what is wanted by then. again: also what was refused */
    private void session(boolean again) {
        List<Consumer<Boolean>> waiting = new ArrayList<>(mSessionWaiting);
        if (waiting.isEmpty() && !again) return;
        mSessionWaiting.clear();
        boolean scanning = mScan.scanning() || mGatt.searching();
        int transport = mDiscovery ? Protocol.TRANSPORT_AUTO : scanning ? Protocol.TRANSPORT_LE : -1;
        if (transport == mSessionTransport && (transport == -1 || scanning == mSessionDuplicates)) { for (Consumer<Boolean> w : waiting) w.accept(true); return; }
        mSessionAsked = true;
        Consumer<Boolean> done = ok -> {
            mSessionAsked = false;
            for (Consumer<Boolean> w : waiting) w.accept(ok);
            if (!mSessionAsked) session(ok);
        };
        if (transport == -1) {
            mSessionTransport = -1;
            mHelper.request(Protocol.DISCOVERY_STOP, reply -> done.accept(reply.status == 0));
            return;
        }
        mHelper.request(Protocol.DISCOVERY_START, reply -> {
            if (reply.status == 0) { mSessionTransport = transport; mSessionDuplicates = scanning; }
            else Log.e(TAG, "BlueZ did not start the discovery: " + reply.status);
            done.accept(reply.status == 0);
        }, (byte) transport, (byte) (scanning ? 1 : 0));
    }
}

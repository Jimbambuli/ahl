package io.github.jimbambuli.ahl.bluetooth;

import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattDescriptor;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothStatusCodes;
import android.bluetooth.IBluetoothGattServerCallback;
import android.bluetooth.ILeConnectionCallback;
import android.os.Binder;
import android.os.IBinder;
import android.os.RemoteException;
import android.util.Log;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;

/**
 * The GATT servers of the world's apps (an app's BluetoothGattServer; the server half of the Bluetooth app's GattService),
 * on the GATT database of the desktop's BlueZ (GattManager1, through the helper). GattBinder checks the callers.
 * <ul>
 * <li>A service an app adds is registered at BlueZ as an application of its own: BlueZ takes an application as a whole and
 *     Android adds and removes services one by one. BlueZ gives the attributes their handles on the air; the handles an
 *     app's requests name are this class's own numbers. A service that includes another cannot be registered so and is
 *     refused.
 * <li>A device's reads and writes come from BlueZ and are answered with the app's sendResponse. BlueZ does not tell a write
 *     command from a write request (it drops the answer to a command): every write asks the app for a response. BlueZ puts
 *     queued writes together itself: an app sees one write, never a prepared one or an execute.
 * <li>The client characteristic configuration is BlueZ's own. What a device writes there reaches the app as a write of the
 *     descriptor the app declared for it (notifications where the characteristic has them, else indications: BlueZ does not
 *     tell which a device asked for). A notification goes to a device that subscribed, as BlueZ sends it (an indication if
 *     the device asked for those); to a device that has not subscribed BlueZ sends none.
 * <li>A device is connected to the world's servers while BlueZ has an LE link with it, whoever made the link. A server that
 *     connects to a device itself (BluetoothGattServer.connect) uses the link as a GATT client of the world does
 *     (GattBinder: one link per device for all of them, cut when the last of them lets go and only if the world made it).
 * <li>Not here: the PHY of a link.
 * </ul>
 * Everything of it changes on the main thread alone.
 */
final class GattServers {
    private static final String TAG = StackService.TAG;
    private static final UUID CONFIGURATION = new UUID(0x2902L << 32 | 0x1000, 0x800000805F9B34FBL);

    private final StackService mService;

    private final java.util.function.Consumer<IBinder> mGone;   // GattBinder: a server is no more

    GattServers(StackService service, java.util.function.Consumer<IBinder> gone) { mService = service; mGone = gone; }

    /** An app's BluetoothGattServer */
    private final class Server implements IBinder.DeathRecipient {
        final IBluetoothGattServerCallback callback;
        final ILeConnectionCallback connection;
        final int uid;
        final Map<Integer, Integer> services = new HashMap<>();   // a service's handle -> its application at the helper
        final java.util.Set<String> connected = new java.util.HashSet<>();   // the devices it was told are connected

        Server(IBluetoothGattServerCallback callback, ILeConnectionCallback connection, int uid) {
            this.callback = callback; this.connection = connection; this.uid = uid;
        }
        @Override public void binderDied() { mService.runOnMain(() -> unregister(callback)); }
    }

    /** An attribute of a server's service: whose, of which application, what it is; a characteristic's configuration descriptor (0: none declared) */
    private record Attribute(Server server, int application, int kind, int properties, int configuration) {}

    private final Map<IBinder, Server> mServers = new ConcurrentHashMap<>();
    private final Map<Integer, Attribute> mAttributes = new HashMap<>();
    /** A device's request that waits for the sendResponse of the server that has it; request: the helper's (0: answered by BlueZ already) */
    private record Request(Server server, String address, int request) {}
    private final Map<Integer, Request> mRequests = new HashMap<>();   // by the id the app has
    private final Map<String, Integer> mMtu = new HashMap<>();   // a device's address -> its link's MTU as told to the servers
    private static final int HANDLES = 0xffff, HANDLES_PER_APP = 4096, NO_RESOURCES = 0x80;
    private final Map<Integer, Integer> mHandles = new HashMap<>();   // the handles in use -> the uid of the app
    private int mHandle, mApplication, mRequest;

    private interface Call { void run() throws RemoteException; }
    private static void tell(Call call) { try { call.run(); } catch (RemoteException e) { Log.w(TAG, "gatt server callback: " + e); } }

    boolean registered(IBluetoothGattServerCallback callback) { return callback != null && mServers.containsKey(callback.asBinder()); }

    boolean registered(ILeConnectionCallback callback) {
        for (Server s : mServers.values()) if (s.connection.asBinder() == callback.asBinder()) return s.uid == Binder.getCallingUid();
        return false;
    }

    void tellConnection(IBluetoothGattServerCallback callback, int status, boolean connected, BluetoothDevice device) {
        Server s = mServers.get(callback.asBinder());
        if (s != null) tell(() -> s.connection.onConnectionState(status, connected, device));
    }

    void register(IBluetoothGattServerCallback callback, ILeConnectionCallback connection, int uid) {
        Server s = new Server(callback, connection, uid);
        try { callback.asBinder().linkToDeath(s, 0); } catch (RemoteException e) { return; }
        mServers.put(callback.asBinder(), s);
        tell(() -> callback.onServerRegistered(BluetoothGatt.GATT_SUCCESS));
        // the devices connected already, as AOSP's stack tells a new server (GATT_StartIf)
        for (Protocol.Device d : mService.devices()) {
            if (d.is(Protocol.DEVICE_CONNECTED) && d.is(Protocol.DEVICE_LE)) connected(callback, mService.remote(d));
        }
    }

    /** The server and its services go */
    void unregister(IBluetoothGattServerCallback callback) {
        Server s = mServers.remove(callback.asBinder());
        if (s == null) return;
        callback.asBinder().unlinkToDeath(s, 0);
        clear(s);
        mRequests.values().removeIf(r -> r.server() == s);
        mGone.accept(callback.asBinder());
    }

    private void clear(Server s) {
        for (int handle : new ArrayList<>(s.services.keySet())) remove(s, handle);
    }

    void clearServices(IBluetoothGattServerCallback callback) {
        Server s = mServers.get(callback.asBinder());
        if (s != null) clear(s);
    }

    void removeService(IBluetoothGattServerCallback callback, int handle) {
        Server s = mServers.get(callback.asBinder());
        if (s != null) remove(s, handle);
    }

    private void remove(Server s, int handle) {
        Integer application = s.services.remove(handle);
        if (application == null) return;
        mHandles.keySet().removeIf(h -> { Attribute a = mAttributes.get(h); return a != null && a.application() == application; });
        mAttributes.values().removeIf(a -> a.application() == application);
        mService.request(Protocol.GATT_SERVER_REMOVE, reply -> {}, Protocol.u32(application));
    }

    /** A handle nothing uses, for a server of uid: the next one, so that a late event of BlueZ does not meet another's */
    private int handle(int uid) {
        do mHandle = mHandle % HANDLES + 1; while (mHandles.containsKey(mHandle));
        mHandles.put(mHandle, uid);
        return mHandle;
    }

    /**
     * The service with handles for it, its characteristics and their descriptors, in the app's order (BluetoothGattServer
     * takes them over one by one), is registered at BlueZ; the app hears onServiceAdded.
     */
    void addService(IBluetoothGattServerCallback callback, BluetoothGattService service) {
        Server s = mServers.get(callback.asBinder());
        if (s == null) { Log.w(TAG, "addService: not registered"); return; }
        if (!service.getIncludedServices().isEmpty()) {
            Log.w(TAG, "addService " + service.getUuid() + ": a service that includes another is not registered at BlueZ");
            tell(() -> callback.onServiceAdded(BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED, service));
            return;
        }
        int needed = 1;
        for (BluetoothGattCharacteristic c : service.getCharacteristics()) needed += 1 + c.getDescriptors().size();
        if (mHandles.size() + needed > HANDLES || java.util.Collections.frequency(mHandles.values(), s.uid) + needed > HANDLES_PER_APP) {
            Log.w(TAG, "addService " + service.getUuid() + ": too many attributes of uid " + s.uid);
            tell(() -> callback.onServiceAdded(NO_RESOURCES, service));
            return;
        }
        int application = ++mApplication, serviceHandle = handle(s.uid);
        Map<Integer, Attribute> attributes = new HashMap<>();
        BluetoothGattService added = new BluetoothGattService(service.getUuid(), serviceHandle, service.getType());
        Protocol.Body list = new Protocol.Body();
        int count = 1;
        attribute(list, serviceHandle, Protocol.SERVICE, service.getUuid(), service.getType() == BluetoothGattService.SERVICE_TYPE_PRIMARY ? 1 : 0, 0);
        attributes.put(serviceHandle, new Attribute(s, application, Protocol.SERVICE, 0, 0));
        for (BluetoothGattCharacteristic c : service.getCharacteristics()) {
            int handle = handle(s.uid), configuration = 0;
            BluetoothGattCharacteristic copy = new BluetoothGattCharacteristic(c.getUuid(), handle, c.getProperties(), c.getPermissions());
            added.addCharacteristic(copy);
            attribute(list, handle, Protocol.CHARACTERISTIC, c.getUuid(), c.getProperties(), c.getPermissions());
            count++;
            for (BluetoothGattDescriptor d : c.getDescriptors()) {
                int descriptor = handle(s.uid);
                copy.addDescriptor(new BluetoothGattDescriptor(d.getUuid(), descriptor, d.getPermissions()));
                attribute(list, descriptor, Protocol.DESCRIPTOR, d.getUuid(), 0, d.getPermissions());
                count++;
                if (CONFIGURATION.equals(d.getUuid())) configuration = descriptor;
                attributes.put(descriptor, new Attribute(s, application, Protocol.DESCRIPTOR, 0, 0));
            }
            attributes.put(handle, new Attribute(s, application, Protocol.CHARACTERISTIC, c.getProperties(), configuration));
        }
        mService.request(Protocol.GATT_SERVER_ADD, reply -> {
            if (mServers.get(callback.asBinder()) != s) {   // unregistered meanwhile
                mHandles.keySet().removeAll(attributes.keySet());
                if (reply.status == 0) mService.request(Protocol.GATT_SERVER_REMOVE, r -> {}, Protocol.u32(application));
                return;
            }
            if (reply.status != 0) {
                mHandles.keySet().removeAll(attributes.keySet());
                Log.w(TAG, "addService " + service.getUuid() + ": BlueZ did not take it: " + reply.status);
                tell(() -> callback.onServiceAdded(BluetoothGatt.GATT_FAILURE, service));
                return;
            }
            s.services.put(serviceHandle, application);
            mAttributes.putAll(attributes);
            tell(() -> callback.onServiceAdded(BluetoothGatt.GATT_SUCCESS, added));
        }, new Protocol.Body().u32(application).u16(count).raw(list.done()).done());
    }

    private static void attribute(Protocol.Body list, int handle, int kind, UUID uuid, int flags, int permissions) {
        list.u16(handle).u8(kind).uuid(uuid).u16(flags).u16(permissions);
    }

    /** The app's answer to a device's read or write that its server was asked */
    void sendResponse(IBluetoothGattServerCallback callback, int requestId, int status, byte[] value) {
        Request r = mRequests.get(requestId);
        if (r == null || r.server() != mServers.get(callback.asBinder())) { Log.w(TAG, "sendResponse: no request " + requestId + " of this server"); return; }
        mRequests.remove(requestId);
        if (r.request() == 0) return;
        mService.request(Protocol.GATT_SERVER_RESPOND, reply -> {}, new Protocol.Body().u32(r.request()).u8(status).bytes(value == null ? new byte[0] : value).done());
    }

    /** A notification or indication of the value of a server's own characteristic to a device; BluetoothStatusCodes */
    int sendNotification(IBluetoothGattServerCallback callback, BluetoothDevice device, int handle, byte[] value) {
        Protocol.Device d = mService.device(device);
        if (d == null || !d.is(Protocol.DEVICE_CONNECTED)) return BluetoothStatusCodes.ERROR_DEVICE_NOT_CONNECTED;
        mService.runOnMain(() -> {
            Attribute a = mAttributes.get(handle);
            if (a == null || a.kind() != Protocol.CHARACTERISTIC || a.server() != mServers.get(callback.asBinder())) {
                Log.w(TAG, "sendNotification: no characteristic " + handle + " of this server");
                tell(() -> callback.onNotificationSent(device, Protocol.ATT_ERROR));
                return;
            }
            mService.request(Protocol.GATT_SERVER_NOTIFY, reply -> {
                if (reply.status != 0) Log.i(TAG, "sendNotification to " + device + ": " + reply.status);
                tell(() -> callback.onNotificationSent(device, reply.status == 0 ? BluetoothGatt.GATT_SUCCESS : Protocol.ATT_ERROR));
            }, new Protocol.Body().u16(handle).address(device.getAddress()).bytes(value).done());
        });
        return BluetoothStatusCodes.SUCCESS;
    }

    // ---- the helper's events (StackService)

    /** A device reads (value null) or writes an attribute of a server */
    void request(int request, int handle, String address, int offset, int mtu, byte[] value) {
        Attribute a = mAttributes.get(handle);
        if (a == null || a.kind() == Protocol.SERVICE) {   // its service went meanwhile
            mService.request(Protocol.GATT_SERVER_RESPOND, reply -> {}, new Protocol.Body().u32(request).u8(BluetoothGatt.GATT_FAILURE & 0xff).bytes(new byte[0]).done());
            return;
        }
        BluetoothDevice device = mService.remote(address);
        IBluetoothGattServerCallback callback = a.server().callback;
        mtu(device, mtu);
        int id = ++mRequest;
        mRequests.put(id, new Request(a.server(), address, request));
        boolean characteristic = a.kind() == Protocol.CHARACTERISTIC;
        tell(() -> {
            if (value == null && characteristic) callback.onCharacteristicReadRequest(device, id, offset, offset > 0, handle);
            else if (value == null) callback.onDescriptorReadRequest(device, id, offset, offset > 0, handle);
            else if (characteristic) callback.onCharacteristicWriteRequest(device, id, offset, value.length, false, true, handle, value);
            else callback.onDescriptorWriteRequest(device, id, offset, value.length, false, true, handle, value);
        });
    }

    /** A device subscribed to a characteristic, or does so no more: the write of the configuration descriptor the app declared */
    void subscribed(int handle, String address, boolean enable, int mtu) {
        Attribute a = mAttributes.get(handle);
        if (a == null || a.configuration() == 0) return;
        BluetoothDevice device = mService.remote(address);
        if (enable) mtu(device, mtu);
        byte[] value = !enable ? BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE
                : (a.properties() & BluetoothGattCharacteristic.PROPERTY_NOTIFY) != 0 ? BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
                : BluetoothGattDescriptor.ENABLE_INDICATION_VALUE;
        int id = ++mRequest;
        mRequests.put(id, new Request(a.server(), address, 0));
        tell(() -> a.server().callback.onDescriptorWriteRequest(device, id, 0, value.length, false, true, a.configuration(), value));
    }

    /** The MTU BlueZ names with a device's request, told when it is not what the servers know */
    private void mtu(BluetoothDevice device, int mtu) {
        Integer known = mMtu.put(device.getAddress(), mtu);
        if (mtu == 0 || known != null && known == mtu) return;
        for (Server x : mServers.values()) tell(() -> x.callback.onMtuChanged(device, mtu));
    }

    /** StackService: a device's LE link came or went */
    void connectionChanged(BluetoothDevice device, boolean connected) {
        if (!connected) { mMtu.remove(device.getAddress()); mRequests.values().removeIf(r -> r.address().equals(device.getAddress())); }
        for (Server s : mServers.values()) {
            if (connected ? s.connected.add(device.getAddress()) : s.connected.remove(device.getAddress())) {
                tell(() -> s.connection.onConnectionState(BluetoothGatt.GATT_SUCCESS, connected, device));
            }
        }
    }

    /** GattBinder: the link a server asked for is there; the server is told unless it knows already */
    void connected(IBluetoothGattServerCallback callback, BluetoothDevice device) {
        Server s = mServers.get(callback.asBinder());
        if (s != null && s.connected.add(device.getAddress())) tell(() -> s.connection.onConnectionState(BluetoothGatt.GATT_SUCCESS, true, device));
    }

    /** StackService: Android's Bluetooth goes off, the session with the helper ends (and with it the world's services at BlueZ) */
    void off() {
        for (Server s : mServers.values()) { s.services.clear(); s.connected.clear(); }
        mAttributes.clear(); mHandles.clear(); mRequests.clear(); mMtu.clear();
    }
}

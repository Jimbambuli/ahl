package io.github.jimbambuli.ahl.bluetooth;

import static android.Manifest.permission.BLUETOOTH_PRIVILEGED;

import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothGatt;
import android.bluetooth.BluetoothGattCharacteristic;
import android.bluetooth.BluetoothGattConnectionSettings;
import android.bluetooth.BluetoothGattDatabase;
import android.bluetooth.BluetoothGattDescriptor;
import android.bluetooth.BluetoothGattService;
import android.bluetooth.BluetoothProfile;
import android.bluetooth.BluetoothStatusCodes;
import android.bluetooth.GattOffloadSession;
import android.bluetooth.IBluetoothGatt;
import android.bluetooth.IBluetoothGattCallback;
import android.bluetooth.IBluetoothGattDatabaseCallback;
import android.bluetooth.IBluetoothGattServerCallback;
import android.bluetooth.ILeConnectionCallback;
import android.content.AttributionSource;
import android.os.Binder;
import android.os.Build;
import android.os.IBinder;
import android.os.ParcelUuid;
import android.os.RemoteException;
import android.util.Log;

import com.android.bluetooth.PermissionUtil;

import java.util.ArrayList;
import java.util.Collections;
import java.util.HashMap;
import java.util.HashSet;
import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.TreeMap;
import java.util.UUID;
import java.util.concurrent.ConcurrentHashMap;
import java.util.function.Consumer;
import java.util.function.IntConsumer;

/**
 * IBluetoothGatt, the binder of an app's BluetoothGatt (the Bluetooth app's GattServiceBinder and GattService), on the
 * GATT clients of the desktop's BlueZ. Each method checks its caller as the Bluetooth app does (BLUETOOTH_CONNECT with the
 * caller's attribution; BLUETOOTH_PRIVILEGED for the attributes the Bluetooth app restricts).
 * <ul>
 * <li>A link is BlueZ's (Device1): the apps of the world that use a device are counted here, the helper is asked for the
 *     link with the first and told that it is used no more with the last. Whether that disconnects the device is the
 *     helper's rule: only a link this world made (ahl_bluetooth.h); a device the desktop had connected stays connected.
 * <li>A device BlueZ does not know yet has no object to connect: the world discovers (LE) until it advertises. A direct
 *     connection gives up after 30 s as the Bluetooth stack does; one with autoConnect waits and connects again after a loss.
 * <li>BlueZ discovers the services itself when the link comes up and exchanges the MTU then; discoverServices and
 *     requestMtu answer with what it has. Handles are those of BlueZ's object paths.
 * <li>BlueZ keeps the client characteristic configuration to itself (StartNotify, StopNotify) and shows no such descriptor:
 *     every characteristic that notifies or indicates has one here, and reading or writing it is answered from the
 *     subscriptions of the world's apps, which are counted as the links are.
 * <li>No counterpart in BlueZ's D-Bus interface, answered as the interface says a failure: the PHY, connection parameters,
 *     the RSSI of a link, reliable (queued) writes over several characteristics, signed writes, a cache refresh.
 * <li>The GATT servers of the world's apps are GattServers'.
 * </ul>
 * The clients, links and subscriptions change on the main thread alone; binder threads look a client up and read a link's
 * attributes once they are loaded.
 */
final class GattBinder extends IBluetoothGatt.Stub {
    private static final String TAG = StackService.TAG;
    /** gatt_api.h, hci_error_code.h: the stack's own status values of a connection */
    private static final int GATT_ERROR = Protocol.ATT_ERROR, CONN_TERMINATE_PEER_USER = 0x13, CONN_TERMINATE_LOCAL_HOST = 0x16;
    /** a direct connection that does not come up is given up (the Bluetooth stack's 30 s) */
    private static final long DIRECT_MS = 30_000;
    /** a connection with autoConnect that failed is tried again */
    private static final long RETRY_MS = 2_000;
    /** GattService.GATT_CLIENT_LIMIT_PER_APP */
    private static final int CLIENT_LIMIT_PER_APP = 32;
    private static final int DEFAULT_MTU = 23;
    private static final UUID CCCD = uuid(0x2902);
    /** a handle for the client characteristic configuration BlueZ does not show: above every handle of a device */
    private static final int CCCD_HANDLE = 0x10000;
    private static final int INVALID_HANDLE = 0x01, INSUFFICIENT_AUTHORIZATION = 0x08;   // of the attribute protocol
    /** GattUtil of the Bluetooth app: the services whose attributes need BLUETOOTH_PRIVILEGED (FIDO, the Android TV remote, LE
     *  audio), and of the HID service the report characteristics */
    private static final Set<UUID> RESTRICTED = Set.of(uuid(0xFFFD), UUID.fromString("AB5E0001-5A21-4F05-BC7D-AF01F617B664"), uuid(0x1844),
            uuid(0x1845), uuid(0x1843), uuid(0x1850), uuid(0x184E), uuid(0x184F), uuid(0x1854), uuid(0x1846));
    private static final UUID HID = uuid(0x1812);
    private static final Set<UUID> HID_CHARACTERISTICS = Set.of(uuid(0x2A4A), uuid(0x2A4B), uuid(0x2A4C), uuid(0x2A4D));

    private static UUID uuid(int short16) { return new UUID((long) short16 << 32 | 0x1000, 0x800000805F9B34FBL); }

    private final StackService mService;

    GattBinder(StackService service) { mService = service; mServers = new GattServers(service, binder -> serverGone(binder)); }

    /** An app's BluetoothGatt */
    private final class Client implements IBinder.DeathRecipient {
        final IBluetoothGattCallback callback;
        final ILeConnectionCallback connection;
        final int uid;
        String address;
        BluetoothDevice device;
        boolean want;            // connect until it disconnects
        boolean direct;          // not autoConnect
        boolean opportunistic;   // only while another has the link
        volatile boolean connected;   // as the app knows it
        boolean gone;            // unregistered
        final Set<Integer> notify = new HashSet<>();   // the characteristics whose notifications it takes (registerForNotification)
        final Runnable timeout = () -> { if (want && !connected) fail(this, BluetoothGatt.GATT_CONNECTION_TIMEOUT); };

        Client(IBluetoothGattCallback callback, ILeConnectionCallback connection, int uid) {
            this.callback = callback; this.connection = connection; this.uid = uid;
        }
        @Override public void binderDied() { mService.runOnMain(() -> unregister(this)); }
    }

    /** An app's GATT server that asked for the link to a device itself (BluetoothGattServer.connect) */
    private final class ServerUse {
        final IBluetoothGattServerCallback callback;
        final BluetoothDevice device;
        final Runnable timeout = () -> fail(this, BluetoothGatt.GATT_CONNECTION_TIMEOUT);

        ServerUse(IBluetoothGattServerCallback callback, BluetoothDevice device) { this.callback = callback; this.device = device; }
    }

    private enum LinkState { IDLE, ASKED, UP, CLOSING }

    /** A device the world's apps use: the helper's link to it, and what BlueZ has of its GATT server */
    private final class Link {
        final String address;
        LinkState state = LinkState.IDLE;
        final Set<Client> users = new HashSet<>();
        final Map<IBinder, ServerUse> servers = new HashMap<>();   // the GATT servers that asked for it, by their callback
        boolean used() { return !users.isEmpty() || !servers.isEmpty(); }
        volatile Attributes attributes;   // null: not loaded
        boolean loading;
        final List<Consumer<Attributes>> waiting = new ArrayList<>();
        final Map<Integer, Set<Client>> subscriptions = new HashMap<>();   // a characteristic's handle -> who enabled its notifications
        final Set<Client> reliable = new HashSet<>();                      // who began a reliable write

        Link(String address) { this.address = address; }
    }

    /** A device's attributes as an app gets them, and what the checks of a handle need */
    private static final class Attributes {
        int mtu = DEFAULT_MTU;
        boolean failed;   // the helper cannot name them
        final List<BluetoothGattService> services = new ArrayList<>();
        final Set<Integer> descriptors = new HashSet<>();
        final Set<Integer> restricted = new HashSet<>();           // handles that need BLUETOOTH_PRIVILEGED
        final Map<Integer, Integer> configuration = new HashMap<>();   // the handle of a client characteristic configuration -> its characteristic's
        final Map<Integer, Integer> properties = new HashMap<>();      // a characteristic's handle -> its properties
    }

    private final Map<IBinder, Client> mClients = new ConcurrentHashMap<>();
    private final Map<String, Link> mLinks = new ConcurrentHashMap<>();
    private final Set<Client> mSearching = new HashSet<>();   // clients whose device BlueZ does not know yet
    private final GattServers mServers;

    private interface Call { void run() throws RemoteException; }
    private static void tell(Call call) { try { call.run(); } catch (RemoteException e) { Log.w(TAG, "gatt callback: " + e); } }

    private boolean allowed(AttributionSource source, String method) {
        int state = mService.state();
        if (state != android.bluetooth.BluetoothAdapter.STATE_ON && state != android.bluetooth.BluetoothAdapter.STATE_BLE_ON) return false;
        return PermissionUtil.enforceConnectForDataDelivery(mService, source, TAG, method);
    }

    /** Arguments the call cannot do without: a NullPointerException for the caller */
    private static void need(Object... arguments) { for (Object a : arguments) java.util.Objects.requireNonNull(a); }

    /** The caller's client of this callback; null: not registered */
    private Client client(IBluetoothGattCallback callback) {
        Client c = callback == null ? null : mClients.get(callback.asBinder());
        return c != null && c.uid == Binder.getCallingUid() ? c : null;
    }

    /** Whether the callback of a link belongs to a client or a server that is registered */
    private boolean registered(ILeConnectionCallback callback) {
        if (callback == null) return false;
        for (Client c : mClients.values()) if (c.connection.asBinder() == callback.asBinder()) return c.uid == Binder.getCallingUid();
        return mServers.registered(callback);
    }

    /** The world needs a discovery to find a client's device (StackService.updateSession) */
    boolean searching() { return !mSearching.isEmpty(); }

    private void search(Client c, boolean on) {
        if (on ? mSearching.add(c) : mSearching.remove(c)) mService.updateSession(ok -> {});
    }

    // ---- clients and links

    @Override public List<BluetoothDevice> getDevicesMatchingConnectionStates(int[] states, AttributionSource source) {
        if (!allowed(source, "getDevicesMatchingConnectionStates")) return Collections.emptyList();
        Map<BluetoothDevice, Integer> found = new HashMap<>();
        for (Protocol.Device d : mService.devices()) {
            if (d.bondState() == BluetoothDevice.BOND_BONDED && d.is(Protocol.DEVICE_LE)) found.put(mService.remote(d), BluetoothProfile.STATE_DISCONNECTED);
        }
        for (Client c : mClients.values()) if (c.connected) found.put(c.device, BluetoothProfile.STATE_CONNECTED);
        List<BluetoothDevice> r = new ArrayList<>();
        found.forEach((device, state) -> { for (int s : states) if (s == state) { r.add(device); break; } });
        return r;
    }

    @Override public void registerClient(IBluetoothGattCallback callback, ILeConnectionCallback leConnectionCallback, boolean eattSupport, int transport,
            AttributionSource source) {
        need(callback, leConnectionCallback);
        if (!allowed(source, "registerClient")) return;
        int uid = Binder.getCallingUid(), count = 0;
        for (Client c : mClients.values()) if (c.uid == uid) count++;
        if (count >= CLIENT_LIMIT_PER_APP) {
            Log.w(TAG, "registerClient: too many clients of uid " + uid);
            tell(() -> callback.onClientRegistered(BluetoothGatt.GATT_FAILURE));
            return;
        }
        Client c = new Client(callback, leConnectionCallback, uid);
        try { callback.asBinder().linkToDeath(c, 0); } catch (RemoteException e) { return; }
        mClients.put(callback.asBinder(), c);
        tell(() -> callback.onClientRegistered(BluetoothGatt.GATT_SUCCESS));
    }

    @Override public void unregisterClient(IBluetoothGattCallback callback, AttributionSource source) {
        if (!allowed(source, "unregisterClient")) return;
        Client c = client(callback);
        if (c == null) return;
        // out of the map at once: an app that disconnected unregisters and registers the same callback again with its next
        // connect(), and what is posted here must not take that registration away
        mClients.remove(callback.asBinder(), c);
        mService.runForApp(() -> unregister(c));
    }

    private void unregister(Client c) {
        if (c.gone) return;
        c.gone = true;
        mClients.remove(c.callback.asBinder(), c);
        c.callback.asBinder().unlinkToDeath(c, 0);
        leave(c, false);
    }

    @Override public void clientConnect(IBluetoothGattCallback callback, BluetoothDevice device, BluetoothGattConnectionSettings.InnerParcel settings,
            AttributionSource source) {
        need(device, settings);
        boolean isDirect = settings.isDirectConnection(), opportunistic = settings.isOpportunistic();
        if (!allowed(source, "clientConnect")) return;
        Client c = client(callback);
        if (c == null) { Log.w(TAG, "clientConnect: not registered"); return; }
        mService.runForApp(() -> {
            if (c.address != null && !c.address.equals(device.getAddress())) leave(c, false);
            c.address = device.getAddress(); c.device = device; c.want = true; c.direct = isDirect; c.opportunistic = opportunistic;
            mService.cancelOnMain(c.timeout);
            if (isDirect && !opportunistic) mService.runOnMainDelayed(c.timeout, DIRECT_MS);
            connect(c);
        });
    }

    /** A step towards the client's connection, as far as it can go now */
    private void connect(Client c) {
        if (!c.want || c.connected || c.gone) return;
        Protocol.Device d = mService.device(c.address);
        if (d == null) { search(c, true); return; }   // deviceChanged goes on
        search(c, false);
        Link link = mLinks.computeIfAbsent(c.address, Link::new);
        if (c.opportunistic && link.state != LinkState.UP && !d.is(Protocol.DEVICE_CONNECTED)) return;
        link.users.add(c);
        switch (link.state) {
            case UP -> up(c);
            case IDLE -> ask(link);
            default -> { }   // the helper's reply goes on
        }
    }

    private void ask(Link link) {
        link.state = LinkState.ASKED;
        mService.request(Protocol.CONNECT, reply -> {
            if (link.state != LinkState.ASKED) return;   // nobody waits any more (close), or Bluetooth went off
            if (reply.status == 0) {
                link.state = LinkState.UP;
                for (Client c : new ArrayList<>(link.users)) up(c);
                for (ServerUse u : new ArrayList<>(link.servers.values())) up(u);
                return;
            }
            Log.w(TAG, "gatt: no link to " + link.address + ": " + reply.status);
            link.state = LinkState.IDLE;
            boolean again = false;
            for (Client c : new ArrayList<>(link.users)) {
                if (c.direct) fail(c, GATT_ERROR); else again = true;
            }
            for (ServerUse u : new ArrayList<>(link.servers.values())) fail(u, GATT_ERROR);
            if (again) retry(link);
        }, Protocol.device(link.address));
    }

    /** The clients that wait for the link try again: a device BlueZ has dropped meanwhile is searched for, an opportunistic one asks for no link */
    private void retry(Link link) {
        mService.runOnMainDelayed(() -> {
            if (link.state == LinkState.IDLE) for (Client c : new ArrayList<>(link.users)) connect(c);
        }, RETRY_MS);
    }

    private void up(Client c) {
        if (!c.want || c.connected) return;
        mService.cancelOnMain(c.timeout);
        c.connected = true;
        tell(() -> c.connection.onConnectionState(BluetoothGatt.GATT_SUCCESS, true, c.device));
    }

    /** A direct connection did not come up */
    private void fail(Client c, int status) {
        leave(c, true);
        tell(() -> c.connection.onConnectionState(status, false, c.device));
    }

    /** The client uses its device no more. silent: it is told by the caller, or not at all (its app is gone) */
    private void leave(Client c, boolean silent) {
        boolean told = c.want;
        c.want = false; c.connected = false;
        mService.cancelOnMain(c.timeout);
        search(c, false);
        c.notify.clear();
        Link link = c.address == null ? null : mLinks.get(c.address);
        if (link == null || !link.users.remove(c)) {
            if (told && !silent) tell(() -> c.connection.onConnectionState(BluetoothGatt.GATT_SUCCESS, false, c.device));
            return;
        }
        link.reliable.remove(c);
        for (Integer handle : new ArrayList<>(link.subscriptions.keySet())) unsubscribe(link, c, handle, att -> {});
        Runnable done = () -> { if (!silent) tell(() -> c.connection.onConnectionState(BluetoothGatt.GATT_SUCCESS, false, c.device)); };
        if (link.used() || link.state == LinkState.IDLE || link.state == LinkState.CLOSING) { done.run(); return; }
        close(link, done);
    }

    // ---- a GATT server's own use of a link (BluetoothGattServer.connect and cancelConnection)

    private void up(ServerUse u) {
        mService.cancelOnMain(u.timeout);
        mServers.connected(u.callback, u.device);
    }

    /** The link a server asked for did not come up */
    private void fail(ServerUse u, int status) {
        release(u);
        mServers.tellConnection(u.callback, status, false, u.device);
    }

    /** The server uses the link no more; the last of the world to let go ends the helper's use of it */
    private void release(ServerUse u) {
        mService.cancelOnMain(u.timeout);
        Link link = mLinks.get(u.device.getAddress());
        if (link == null || !link.servers.remove(u.callback.asBinder(), u)) return;
        if (link.used() || link.state == LinkState.CLOSING) return;
        if (link.state == LinkState.IDLE) mLinks.remove(link.address, link);
        else close(link, () -> {});
    }

    /** GattServers: a server is unregistered, or its app is gone */
    private void serverGone(IBinder callback) {
        for (Link link : new ArrayList<>(mLinks.values())) {
            ServerUse u = link.servers.get(callback);
            if (u != null) release(u);
        }
    }

    /** The helper is told that the world uses the link no more; then() after its answer */
    private void close(Link link, Runnable then) {
        link.state = LinkState.CLOSING;
        forget(link);
        mService.request(Protocol.DISCONNECT, reply -> {
            then.run();
            if (link.state != LinkState.CLOSING) return;
            link.state = LinkState.IDLE;
            if (!link.used()) mLinks.remove(link.address, link);
            else ask(link);   // an app connected meanwhile
        }, Protocol.device(link.address));
    }

    private static void forget(Link link) {
        link.attributes = null; link.loading = false; link.waiting.clear(); link.subscriptions.clear(); link.reliable.clear();
    }

    @Override public void clientDisconnect(IBluetoothGattCallback callback, BluetoothDevice device, AttributionSource source) {
        if (!allowed(source, "clientDisconnect")) return;
        Client c = client(callback);
        if (c != null) mService.runForApp(() -> leave(c, false));
    }

    /** StackService: BlueZ has a new device, or one changed */
    void deviceChanged(Protocol.Device before, Protocol.Device now) {
        if (before == null) {
            for (Client c : new ArrayList<>(mSearching)) if (now.address.equals(c.address)) connect(c);
        }
        Link link = mLinks.get(now.address);
        if (link == null) return;
        if (link.state == LinkState.UP && !now.is(Protocol.DEVICE_CONNECTED)) { lost(link, CONN_TERMINATE_PEER_USER); return; }
        if (now.is(Protocol.DEVICE_SERVICES_RESOLVED) && !link.waiting.isEmpty()) load(link);
        if (now.is(Protocol.DEVICE_CONNECTED)) {
            for (Client c : mClients.values()) if (c.opportunistic && c.want && !c.connected && now.address.equals(c.address)) connect(c);
        }
    }

    /** StackService: BlueZ has the device no more */
    void deviceGone(String address) {
        Link link = mLinks.get(address);
        if (link != null && link.state == LinkState.UP) lost(link, CONN_TERMINATE_PEER_USER);
    }

    /** The link went without the world's doing: its clients are told; those with autoConnect wait for it again */
    private void lost(Link link, int status) {
        link.state = LinkState.IDLE;
        forget(link);
        for (ServerUse u : link.servers.values()) mService.cancelOnMain(u.timeout);   // GattServers tells the servers that the device is gone
        link.servers.clear();
        List<Client> users = new ArrayList<>(link.users);
        for (Client c : users) {
            boolean was = c.connected;
            c.connected = false; c.notify.clear();
            if (c.direct) { c.want = false; link.users.remove(c); }
            if (was) tell(() -> c.connection.onConnectionState(status, false, c.device));
        }
        if (link.users.isEmpty()) mLinks.remove(link.address, link);
        else retry(link);
    }

    /** StackService: Android's Bluetooth goes off, the session with the helper ends (and with it the world's links) */
    void off() {
        mServers.off();
        for (Link link : mLinks.values()) {
            link.state = LinkState.IDLE; forget(link); link.users.clear();
            for (ServerUse u : link.servers.values()) mService.cancelOnMain(u.timeout);
            link.servers.clear();
        }
        mLinks.clear();
        mSearching.clear();
        for (Client c : mClients.values()) {
            boolean was = c.connected;
            mService.cancelOnMain(c.timeout);
            c.want = false; c.connected = false; c.notify.clear();
            if (was) tell(() -> c.connection.onConnectionState(CONN_TERMINATE_LOCAL_HOST, false, c.device));
        }
    }

    // ---- the device's attributes

    /** The attributes of the link's device, once BlueZ has resolved them */
    private void withAttributes(Link link, Consumer<Attributes> then) {
        if (link.attributes != null) { then.accept(link.attributes); return; }
        link.waiting.add(then);
        load(link);
    }

    private void load(Link link) {
        Protocol.Device d = mService.device(link.address);
        if (link.loading || link.state != LinkState.UP || d == null || !d.is(Protocol.DEVICE_SERVICES_RESOLVED)) return;   // deviceChanged goes on
        link.loading = true;
        mService.request(Protocol.GATT_DATABASE, reply -> {
            if (!link.loading) return;   // the link went meanwhile
            link.loading = false;
            if (reply.status == Protocol.EMSGSIZE) { link.attributes = new Attributes(); link.attributes.failed = true; }
            else if (reply.status != 0) { Log.w(TAG, "gatt: no attributes of " + link.address + ": " + reply.status); return; }   // not resolved yet: deviceChanged
            else link.attributes = attributes(new Protocol.Database(reply));
            List<Consumer<Attributes>> waiting = new ArrayList<>(link.waiting);
            link.waiting.clear();
            for (Consumer<Attributes> w : waiting) w.accept(link.attributes);
        }, Protocol.device(link.address));
    }

    private static Attributes attributes(Protocol.Database db) {
        Attributes a = new Attributes();
        a.mtu = db.mtu == 0 ? DEFAULT_MTU : db.mtu;
        Map<Integer, BluetoothGattService> services = new TreeMap<>();
        Map<Integer, BluetoothGattCharacteristic> characteristics = new TreeMap<>();
        Map<Integer, Protocol.Attribute> byHandle = new HashMap<>();
        Set<Integer> configured = new HashSet<>();
        List<Protocol.Attribute> sorted = new ArrayList<>(db.attributes);
        sorted.sort((x, y) -> Integer.compare(x.handle(), y.handle()));
        for (Protocol.Attribute x : sorted) {
            byHandle.put(x.handle(), x);
            if (x.kind() == Protocol.SERVICE) {
                services.put(x.handle(), new BluetoothGattService(x.uuid(), x.handle(),
                        (x.flags() & 1) != 0 ? BluetoothGattService.SERVICE_TYPE_PRIMARY : BluetoothGattService.SERVICE_TYPE_SECONDARY));
            }
        }
        for (Protocol.Attribute x : sorted) {
            BluetoothGattService s = services.get(x.parent());
            if (x.kind() != Protocol.CHARACTERISTIC || s == null) continue;
            BluetoothGattCharacteristic c = new BluetoothGattCharacteristic(x.uuid(), x.handle(), x.flags(), 0);
            s.addCharacteristic(c);
            characteristics.put(x.handle(), c);
            a.properties.put(x.handle(), x.flags());
            if (RESTRICTED.contains(s.getUuid()) || HID.equals(s.getUuid()) && HID_CHARACTERISTICS.contains(x.uuid())) a.restricted.add(x.handle());
        }
        for (Protocol.Attribute x : sorted) {
            BluetoothGattCharacteristic c = characteristics.get(x.parent());
            if (x.kind() != Protocol.DESCRIPTOR || c == null) continue;
            c.addDescriptor(new BluetoothGattDescriptor(x.uuid(), x.handle(), 0));
            a.descriptors.add(x.handle());
            if (a.restricted.contains(x.parent())) a.restricted.add(x.handle());
            if (CCCD.equals(x.uuid())) { a.configuration.put(x.handle(), x.parent()); configured.add(x.parent()); }
        }
        int notifies = BluetoothGattCharacteristic.PROPERTY_NOTIFY | BluetoothGattCharacteristic.PROPERTY_INDICATE;
        characteristics.forEach((handle, c) -> {
            if ((c.getProperties() & notifies) == 0 || configured.contains(handle)) return;
            c.addDescriptor(new BluetoothGattDescriptor(CCCD, CCCD_HANDLE | handle, 0));
            a.configuration.put(CCCD_HANDLE | handle, handle);
            a.descriptors.add(CCCD_HANDLE | handle);
            if (a.restricted.contains(handle)) a.restricted.add(CCCD_HANDLE | handle);
        });
        for (int[] include : db.includes) {
            BluetoothGattService s = services.get(include[0]), included = services.get(include[1]);
            if (s != null && included != null) s.addIncludedService(included);
        }
        a.services.addAll(services.values());
        return a;
    }

    /** The link of a connected client; null: none */
    private Link link(Client c) {
        Link link = c != null && c.connected ? mLinks.get(c.address) : null;
        return link != null && link.state == LinkState.UP ? link : null;
    }

    @Override public void discoverServices(IBluetoothGattCallback callback, BluetoothDevice device, AttributionSource source) {
        if (!allowed(source, "discoverServices")) return;
        discover(client(callback), null);
    }

    @Override public void discoverServiceByUuid(IBluetoothGattCallback callback, BluetoothDevice device, ParcelUuid uuid, AttributionSource source) {
        if (!allowed(source, "discoverServiceByUuid")) return;
        discover(client(callback), uuid.getUuid());
    }

    private void discover(Client c, UUID only) {
        if (c == null) { Log.w(TAG, "discoverServices: not registered"); return; }
        mService.runForApp(() -> {
            Link link = link(c);
            if (link == null) return;
            withAttributes(link, a -> {
                if (!c.connected) return;
                List<BluetoothGattService> services = new ArrayList<>(a.services);
                if (only != null) services.removeIf(s -> !only.equals(s.getUuid()));
                tell(() -> c.callback.onSearchComplete(c.device, services, a.failed ? BluetoothGatt.GATT_FAILURE : BluetoothGatt.GATT_SUCCESS));
            });
        });
    }

    /** BlueZ exchanges the MTU itself when the link comes up: the answer is the link's */
    @Override public void configureMTU(IBluetoothGattCallback callback, BluetoothDevice device, int mtu, AttributionSource source) {
        if (!allowed(source, "configureMTU")) return;
        Client c = client(callback);
        if (c == null) { Log.w(TAG, "configureMTU: not registered"); return; }
        mService.runForApp(() -> {
            Link link = link(c);
            if (link == null) return;
            withAttributes(link, a -> { if (c.connected) tell(() -> c.callback.onConfigureMTU(c.device, a.mtu, BluetoothGatt.GATT_SUCCESS)); });
        });
    }

    /** GattServiceBinder.enforcePrivilegedPermissionIfNeededForHandle */
    private void enforcePrivilegedIfRestricted(Client c, int handle) {
        Link link = c == null ? null : mLinks.get(c.address == null ? "" : c.address);
        Attributes a = link == null ? null : link.attributes;
        if (a != null && a.restricted.contains(handle)) mService.enforceCallingOrSelfPermission(BLUETOOTH_PRIVILEGED, null);
    }
    private boolean privileged() { return mService.checkCallingOrSelfPermission(BLUETOOTH_PRIVILEGED) == android.content.pm.PackageManager.PERMISSION_GRANTED; }

    private interface Use { void run(Link link, Attributes a); }
    /**
     * On the main thread, with the attributes of the client's device (an app may name a handle without having discovered them): the
     * use of a handle that is one of them, of this kind (Protocol.CHARACTERISTIC or DESCRIPTOR) and, where it is restricted, the
     * caller's to use; any other is refused with the attribute protocol's status.
     */
    private void withHandle(Client c, int handle, int kind, boolean privileged, Use use, IntConsumer refused) {
        mService.runForApp(() -> {
            Link link = link(c);
            if (link == null) return;
            withAttributes(link, a -> {
                if (link(c) != link) return;
                boolean known = kind == Protocol.CHARACTERISTIC ? a.properties.containsKey(handle) : a.descriptors.contains(handle);
                if (known && (privileged || !a.restricted.contains(handle))) { use.run(link, a); return; }
                Log.w(TAG, "gatt: handle " + handle + (known ? " is restricted" : " is none of the device's"));
                refused.accept(known ? INSUFFICIENT_AUTHORIZATION : INVALID_HANDLE);
            });
        });
    }

    /** As GattServiceBinder: the refusal is an exception only for an app of a target SDK from Android 13 on */
    private boolean mayRead(Client c, int handle, AttributionSource source, String method) {
        try { enforcePrivilegedIfRestricted(c, handle); return true; }
        catch (SecurityException e) {
            if (PermissionUtil.callerTargetSdk(mService, source, Build.VERSION_CODES.TIRAMISU)) throw e;
            Log.w(TAG, method + ": permission check failed");
            return false;
        }
    }

    private interface Result { void run(int status, byte[] value) throws RemoteException; }

    /** A read or a write of the helper for a connected client; the result as the attribute protocol's status */
    private void attribute(Client c, int type, byte[] rest, Result result) {
        mService.request(type, reply -> {
            if (!c.connected) return;
            int status = reply.status != 0 || !reply.hasBody() ? GATT_ERROR : reply.u8();
            byte[] value = type == Protocol.GATT_READ && reply.status == 0 && reply.hasBody() ? reply.bytes() : new byte[0];
            tell(() -> result.run(status, value));
        }, Protocol.device(c.address, rest));
    }

    @Override public void readCharacteristic(IBluetoothGattCallback callback, BluetoothDevice device, int handle, int authReq, AttributionSource source) {
        if (!allowed(source, "readCharacteristic")) return;
        Client c = client(callback);
        if (c == null) { Log.w(TAG, "readCharacteristic: not registered"); return; }
        if (!mayRead(c, handle, source, "readCharacteristic")) return;
        withHandle(c, handle, Protocol.CHARACTERISTIC, privileged(), (link, a) -> attribute(c, Protocol.GATT_READ, Protocol.attribute(handle, Protocol.CHARACTERISTIC),
                (status, value) -> c.callback.onCharacteristicRead(c.device, status, handle, value)),
                status -> tell(() -> c.callback.onCharacteristicRead(c.device, status, handle, new byte[0])));
    }

    /** A privileged read by UUID over a range of handles: not in BlueZ's D-Bus interface */
    @Override public void readUsingCharacteristicUuid(IBluetoothGattCallback callback, BluetoothDevice device, ParcelUuid uuid, int startHandle, int endHandle,
            int authReq, AttributionSource source) {
        if (!allowed(source, "readUsingCharacteristicUuid")) return;
        Client c = client(callback);
        if (c == null) return;
        try {
            if (HID_CHARACTERISTICS.contains(uuid.getUuid())) mService.enforceCallingOrSelfPermission(BLUETOOTH_PRIVILEGED, null);
        } catch (SecurityException e) {
            if (PermissionUtil.callerTargetSdk(mService, source, Build.VERSION_CODES.TIRAMISU)) throw e;
            return;
        }
        mService.runForApp(() -> { if (link(c) != null) tell(() -> c.callback.onCharacteristicRead(c.device, BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED, 0, new byte[0])); });
    }

    @Override public int writeCharacteristic(IBluetoothGattCallback callback, BluetoothDevice device, int handle, int writeType, int authReq, byte[] value,
            AttributionSource source) {
        if (!allowed(source, "writeCharacteristic")) return BluetoothStatusCodes.ERROR_PROFILE_SERVICE_NOT_BOUND;
        Client c = client(callback);
        if (c == null) return BluetoothStatusCodes.ERROR_CALLBACK_NOT_REGISTERED;
        enforcePrivilegedIfRestricted(c, handle);
        if (!c.connected) return BluetoothStatusCodes.ERROR_DEVICE_NOT_CONNECTED;
        byte[] bytes = value == null ? new byte[0] : value;
        withHandle(c, handle, Protocol.CHARACTERISTIC, privileged(), (link, a) -> {
            // a signed write, and a write queued for a reliable one, have no counterpart: refused, nothing is written
            if (writeType == BluetoothGattCharacteristic.WRITE_TYPE_SIGNED || link.reliable.contains(c)) {
                tell(() -> c.callback.onCharacteristicWrite(c.device, BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED, handle, bytes));
                return;
            }
            boolean response = writeType != BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE;
            attribute(c, Protocol.GATT_WRITE, Protocol.write(handle, Protocol.CHARACTERISTIC, response, bytes),
                    (status, none) -> c.callback.onCharacteristicWrite(c.device, status, handle, bytes));
        }, status -> tell(() -> c.callback.onCharacteristicWrite(c.device, status, handle, bytes)));
        return BluetoothStatusCodes.SUCCESS;
    }

    @Override public void readDescriptor(IBluetoothGattCallback callback, BluetoothDevice device, int handle, int authReq, AttributionSource source) {
        if (!allowed(source, "readDescriptor")) return;
        Client c = client(callback);
        if (c == null) { Log.w(TAG, "readDescriptor: not registered"); return; }
        if (!mayRead(c, handle, source, "readDescriptor")) return;
        withHandle(c, handle, Protocol.DESCRIPTOR, privileged(), (link, a) -> {
            Integer characteristic = a.configuration.get(handle);
            if (characteristic != null) {   // the client characteristic configuration: BlueZ's subscription for the world
                byte[] value = link.subscriptions.containsKey(characteristic) ? configuration(a, characteristic)
                        : BluetoothGattDescriptor.DISABLE_NOTIFICATION_VALUE.clone();
                tell(() -> c.callback.onDescriptorRead(c.device, BluetoothGatt.GATT_SUCCESS, handle, value));
                return;
            }
            attribute(c, Protocol.GATT_READ, Protocol.attribute(handle, Protocol.DESCRIPTOR), (status, value) -> c.callback.onDescriptorRead(c.device, status, handle, value));
        }, status -> tell(() -> c.callback.onDescriptorRead(c.device, status, handle, new byte[0])));
    }

    /** What BlueZ writes into the configuration with StartNotify: notifications, or indications where there are only those */
    private static byte[] configuration(Attributes a, int characteristic) {
        return ((a.properties.getOrDefault(characteristic, 0) & BluetoothGattCharacteristic.PROPERTY_NOTIFY) != 0
                ? BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE : BluetoothGattDescriptor.ENABLE_INDICATION_VALUE).clone();
    }

    @Override public int writeDescriptor(IBluetoothGattCallback callback, BluetoothDevice device, int handle, int authReq, byte[] value, AttributionSource source) {
        if (!allowed(source, "writeDescriptor")) return BluetoothStatusCodes.ERROR_PROFILE_SERVICE_NOT_BOUND;
        Client c = client(callback);
        if (c == null) return BluetoothStatusCodes.ERROR_CALLBACK_NOT_REGISTERED;
        enforcePrivilegedIfRestricted(c, handle);
        if (!c.connected) return BluetoothStatusCodes.ERROR_DEVICE_NOT_CONNECTED;
        byte[] bytes = value == null ? new byte[0] : value;
        withHandle(c, handle, Protocol.DESCRIPTOR, privileged(), (link, a) -> {
            Integer characteristic = a.configuration.get(handle);
            if (characteristic == null) {
                attribute(c, Protocol.GATT_WRITE, Protocol.write(handle, Protocol.DESCRIPTOR, true, bytes),
                        (status, none) -> c.callback.onDescriptorWrite(c.device, status, handle, bytes));
                return;
            }
            Consumer<Integer> done = status -> { if (c.connected) tell(() -> c.callback.onDescriptorWrite(c.device, status, handle, bytes)); };
            if (bytes.length == 2 && (bytes[0] & 3) != 0 && bytes[1] == 0) subscribe(link, c, characteristic, done);
            else if (bytes.length == 2 && bytes[0] == 0 && bytes[1] == 0) unsubscribe(link, c, characteristic, done);
            else done.accept(BluetoothGatt.GATT_INVALID_ATTRIBUTE_LENGTH);
        }, status -> tell(() -> c.callback.onDescriptorWrite(c.device, status, handle, bytes)));
        return BluetoothStatusCodes.SUCCESS;
    }

    private void subscribe(Link link, Client c, int characteristic, Consumer<Integer> done) {
        Set<Client> who = link.subscriptions.get(characteristic);
        if (who != null && who.contains(c)) { done.accept(BluetoothGatt.GATT_SUCCESS); return; }
        mService.request(Protocol.GATT_SUBSCRIBE, reply -> {
            int status = reply.status != 0 || !reply.hasBody() ? GATT_ERROR : reply.u8();
            if (status == 0 && link.state == LinkState.UP && link.users.contains(c)) link.subscriptions.computeIfAbsent(characteristic, h -> new HashSet<>()).add(c);
            done.accept(status);
        }, Protocol.device(link.address, (byte) characteristic, (byte) (characteristic >> 8), (byte) 1));
    }

    private void unsubscribe(Link link, Client c, int characteristic, Consumer<Integer> done) {
        Set<Client> who = link.subscriptions.get(characteristic);
        if (who == null || !who.remove(c) || !who.isEmpty()) { done.accept(BluetoothGatt.GATT_SUCCESS); return; }   // another app of the world still has it
        link.subscriptions.remove(characteristic);
        mService.request(Protocol.GATT_SUBSCRIBE, reply -> done.accept(reply.status != 0 || !reply.hasBody() ? GATT_ERROR : reply.u8()),
                Protocol.device(link.address, (byte) characteristic, (byte) (characteristic >> 8), (byte) 0));
    }

    @Override public void registerForNotification(IBluetoothGattCallback callback, BluetoothDevice device, int handle, boolean enable, AttributionSource source) {
        if (!allowed(source, "registerForNotification")) return;
        Client c = client(callback);
        if (c == null) { Log.w(TAG, "registerForNotification: not registered"); return; }
        enforcePrivilegedIfRestricted(c, handle);
        withHandle(c, handle, Protocol.CHARACTERISTIC, privileged(), (link, a) -> { if (enable) c.notify.add(handle); else c.notify.remove(handle); }, status -> { });
    }

    /** StackService: a notification or indication of a characteristic the world subscribed to */
    void value(String address, int handle, byte[] value) {
        Link link = mLinks.get(address);
        if (link == null || link.state != LinkState.UP) return;
        for (Client c : link.users) if (c.connected && c.notify.contains(handle)) tell(() -> c.callback.onNotify(c.device, handle, value));
    }

    // ---- what BlueZ's D-Bus interface has no counterpart for

    @Override public void setPreferredPhy(ILeConnectionCallback callback, BluetoothDevice device, int txPhy, int rxPhy, int phyOptions, AttributionSource source) {
        if (!allowed(source, "setPreferredPhy")) return;
        if (registered(callback)) tell(() -> callback.onPhyUpdate(device, BluetoothDevice.PHY_LE_1M, BluetoothDevice.PHY_LE_1M, BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED));
    }
    @Override public void readPhy(ILeConnectionCallback callback, BluetoothDevice device, AttributionSource source) {
        if (!allowed(source, "readPhy")) return;
        if (registered(callback)) tell(() -> callback.onPhyRead(device, BluetoothDevice.PHY_LE_1M, BluetoothDevice.PHY_LE_1M, BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED));
    }
    /** No controller that serves characteristics by itself */
    @Override public GattOffloadSession.InnerParcel offloadClientCharacteristics(IBluetoothGattCallback callback, BluetoothDevice device, BluetoothGattService service,
            List<BluetoothGattCharacteristic> characteristics, long endpointId, long hubId, AttributionSource source) {
        return noOffload(source, "offloadClientCharacteristics");
    }
    @Override public void unoffloadClientCharacteristics(IBluetoothGattCallback callback, BluetoothDevice device, int sessionId, AttributionSource source) {
        noOffload(source, "unoffloadClientCharacteristics");
    }
    @Override public GattOffloadSession.InnerParcel offloadServerCharacteristics(IBluetoothGattServerCallback callback, BluetoothDevice device, BluetoothGattService service,
            List<BluetoothGattCharacteristic> characteristics, long endpointId, long hubId, AttributionSource source) {
        return noOffload(source, "offloadServerCharacteristics");
    }
    @Override public void unoffloadServerCharacteristics(IBluetoothGattServerCallback callback, BluetoothDevice device, int sessionId, AttributionSource source) {
        noOffload(source, "unoffloadServerCharacteristics");
    }
    private GattOffloadSession.InnerParcel noOffload(AttributionSource source, String method) {
        if (allowed(source, method)) mService.enforceCallingOrSelfPermission(BLUETOOTH_PRIVILEGED, null);
        return new GattOffloadSession.InnerParcel(0, GattOffloadSession.STATUS_SERVICE_UNAVAILABLE);
    }
    /** BlueZ keeps its database of a device itself */
    @Override public void preloadGattDatabase(BluetoothGattDatabase db, IBluetoothGattDatabaseCallback callback, AttributionSource source) {
        need(db, callback);
        if (allowed(source, "preloadGattDatabase")) mService.enforceCallingOrSelfPermission(BLUETOOTH_PRIVILEGED, null);
        tell(() -> callback.onError(BluetoothGatt.GATT_FAILURE));
    }
    /** BlueZ's cache of a device's attributes is not cleared from outside; the interface has no way to say so */
    @Override public void refreshDevice(IBluetoothGattCallback callback, BluetoothDevice device, AttributionSource source) {
        if (allowed(source, "refreshDevice")) Log.w(TAG, "refreshDevice: not supported on BlueZ");
    }
    /** Writes are queued for a reliable write from here on: each is refused (writeCharacteristic), and so is the execution */
    @Override public void beginReliableWrite(BluetoothDevice device, AttributionSource source) {
        need(device);
        if (!allowed(source, "beginReliableWrite")) return;
        int uid = Binder.getCallingUid();
        mService.runForApp(() -> {
            Link link = mLinks.get(device.getAddress());
            if (link != null) for (Client c : link.users) if (c.uid == uid) link.reliable.add(c);
        });
    }
    @Override public void endReliableWrite(IBluetoothGattCallback callback, BluetoothDevice device, boolean execute, AttributionSource source) {
        if (!allowed(source, "endReliableWrite")) return;
        Client c = client(callback);
        if (c == null) return;
        mService.runForApp(() -> {
            Link link = link(c);
            if (link == null) return;
            link.reliable.remove(c);
            tell(() -> c.callback.onExecuteWrite(c.device, execute ? BluetoothGatt.GATT_REQUEST_NOT_SUPPORTED : BluetoothGatt.GATT_SUCCESS));
        });
    }
    /** BlueZ tells a device's RSSI only while it discovers */
    @Override public boolean readRemoteRssi(ILeConnectionCallback callback, BluetoothDevice device, AttributionSource source) {
        if (!allowed(source, "readRemoteRssi") || !registered(callback)) return false;
        tell(() -> callback.onReadRemoteRssi(device, 0, GATT_ERROR));
        return true;
    }
    /** The interface has no way to say that the connection's parameters stay as BlueZ set them */
    @Override public void connectionParameterUpdate(ILeConnectionCallback callback, BluetoothDevice device, int connectionPriority, AttributionSource source) {
        if (allowed(source, "connectionParameterUpdate")) Log.w(TAG, "connectionParameterUpdate: not supported on BlueZ");
    }
    @Override public void leConnectionUpdate(ILeConnectionCallback callback, BluetoothDevice device, int minInterval, int maxInterval, int peripheralLatency,
            int supervisionTimeout, int minConnectionEventLen, int maxConnectionEventLen, AttributionSource source) {
        if (allowed(source, "leConnectionUpdate")) Log.w(TAG, "leConnectionUpdate: not supported on BlueZ");
    }
    @Override public int subrateModeRequest(ILeConnectionCallback callback, BluetoothDevice device, int subrateMode, AttributionSource source) {
        if (!allowed(source, "subrateModeRequest")) return BluetoothStatusCodes.ERROR_MISSING_BLUETOOTH_CONNECT_PERMISSION;
        PermissionUtil.enforceCdmAssociationIfNotBluetoothPrivileged(mService, mService.getSystemService(android.companion.CompanionDeviceManager.class), source, device);
        if (subrateMode < BluetoothGatt.SUBRATE_MODE_OFF || subrateMode > BluetoothGatt.SUBRATE_MODE_HIGH) {
            throw new IllegalArgumentException("Subrate Mode not within valid range");
        }
        return BluetoothStatusCodes.FEATURE_NOT_SUPPORTED;
    }

    // ---- GATT servers (GattServers): the callers are checked here

    @Override public void registerServer(IBluetoothGattServerCallback callback, ILeConnectionCallback leConnectionCallback, boolean eattSupport, int transport,
            AttributionSource source) {
        need(callback, leConnectionCallback);
        int uid = Binder.getCallingUid();
        if (allowed(source, "registerServer")) mService.runForApp(() -> mServers.register(callback, leConnectionCallback, uid));
    }
    @Override public void unregisterServer(IBluetoothGattServerCallback callback, AttributionSource source) {
        need(callback);
        if (allowed(source, "unregisterServer")) mService.runForApp(() -> mServers.unregister(callback));
    }
    /** The server asks for a link to a device BlueZ knows: BlueZ connects it unless it is connected (one link for all of the world
     *  that use the device). A direct connection that does not come up is given up as a client's; without isDirect the server waits. */
    @Override public void serverConnect(IBluetoothGattServerCallback callback, BluetoothDevice device, int addressType, boolean isDirect, int transport, AttributionSource source) {
        need(callback, device);
        if (!allowed(source, "serverConnect") || !mServers.registered(callback)) return;
        mService.runForApp(() -> {
            if (!mServers.registered(callback)) return;
            if (mService.device(device) == null) {   // BlueZ connects no device it has not seen
                mServers.tellConnection(callback, GATT_ERROR, false, device);
                return;
            }
            Link link = mLinks.computeIfAbsent(device.getAddress(), Link::new);
            if (link.servers.containsKey(callback.asBinder())) return;
            ServerUse u = new ServerUse(callback, device);
            link.servers.put(callback.asBinder(), u);
            if (isDirect) mService.runOnMainDelayed(u.timeout, DIRECT_MS);
            switch (link.state) {
                case UP -> up(u);
                case IDLE -> ask(link);
                default -> { }   // the helper's reply goes on
            }
        });
    }
    /** The server lets go of the link it asked for. A link the world did not make stays (the desktop's, or a device's own). */
    @Override public void serverDisconnect(IBluetoothGattServerCallback callback, BluetoothDevice device, AttributionSource source) {
        need(callback, device);
        if (!allowed(source, "serverDisconnect")) return;
        mService.runForApp(() -> {
            Link link = mLinks.get(device.getAddress());
            ServerUse u = link == null ? null : link.servers.get(callback.asBinder());
            if (u != null) release(u);
        });
    }
    @Override public void addService(IBluetoothGattServerCallback callback, BluetoothGattService service, AttributionSource source) {
        need(callback, service);
        if (allowed(source, "addService")) mService.runForApp(() -> mServers.addService(callback, service));
    }
    @Override public void removeService(IBluetoothGattServerCallback callback, int handle, AttributionSource source) {
        need(callback);
        if (allowed(source, "removeService")) mService.runForApp(() -> mServers.removeService(callback, handle));
    }
    @Override public void clearServices(IBluetoothGattServerCallback callback, AttributionSource source) {
        need(callback);
        if (allowed(source, "clearServices")) mService.runForApp(() -> mServers.clearServices(callback));
    }
    @Override public void sendResponse(IBluetoothGattServerCallback callback, BluetoothDevice device, int requestId, int status, int offset, byte[] value,
            AttributionSource source) {
        need(callback);
        if (allowed(source, "sendResponse") && mServers.registered(callback)) mService.runForApp(() -> mServers.sendResponse(callback, requestId, status, value));
    }
    @Override public int sendNotification(IBluetoothGattServerCallback callback, BluetoothDevice device, int handle, boolean confirm, byte[] value,
            AttributionSource source) {
        need(device, value);
        if (!allowed(source, "sendNotification")) return BluetoothStatusCodes.ERROR_PROFILE_SERVICE_NOT_BOUND;
        if (!mServers.registered(callback)) return BluetoothStatusCodes.ERROR_CALLBACK_NOT_REGISTERED;
        return mServers.sendNotification(callback, device, handle, value);
    }

    GattServers servers() { return mServers; }
}

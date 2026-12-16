package io.github.jimbambuli.ahl.bluetooth;

import static android.Manifest.permission.BLUETOOTH_PRIVILEGED;

import android.bluetooth.BluetoothDevice;
import android.bluetooth.BluetoothSocket;
import android.bluetooth.BluetoothSocketSettings;
import android.bluetooth.IBluetoothSocketManager;
import android.content.AttributionSource;
import android.os.ParcelFileDescriptor;
import android.os.ParcelUuid;
import android.system.ErrnoException;
import android.system.Os;
import android.system.OsConstants;
import android.system.StructCmsghdr;
import android.system.StructMsghdr;
import android.util.Log;

import com.android.bluetooth.Utils;

import java.io.IOException;
import java.io.InterruptedIOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;

/**
 * IBluetoothSocketManager, the binder of an app's BluetoothSocket and BluetoothServerSocket (the Bluetooth app's
 * BluetoothSocketManagerBinder and btif_sock), on the profiles of the desktop's BlueZ: RFCOMM by a service's UUID.
 * <ul>
 * <li>BlueZ publishes a server's SDP record and listens, or looks a service's channel up and connects, and hands the
 *     connected socket over (Profile1, through the helper). As with the Bluetooth stack the app has one end of a socket
 *     pair that speaks the stack's protocol (the channel, then a signal for each connection, a server's with the
 *     connection's own socket); the data is copied between the pair and BlueZ's socket here, and an end that closes closes
 *     the other.
 * <li>BlueZ has one profile for a UUID and a role: the world's client sockets of a UUID share one, and a UUID has one
 *     server socket in the world. BlueZ closes a profile's connections when the profile is unregistered, so a profile
 *     stays until its server socket is closed and its last connection has ended; what connects to a server that is
 *     closed meanwhile is closed at once.
 * <li>BlueZ finds or chooses the RFCOMM channel and does not tell it: the port a socket has (no API of an app) is 1.
 * <li>No counterpart in BlueZ's D-Bus interface, so no socket (BluetoothSocket reports it as an IOException): an RFCOMM
 *     channel by its number, L2CAP and LE connection-oriented channels, any offload.
 * </ul>
 * The profiles change on the main thread alone.
 */
final class SocketBinder extends IBluetoothSocketManager.Stub {
    private static final String TAG = StackService.TAG;
    /** BluetoothSocket.SEC_FLAG_AUTH */
    private static final int SEC_FLAG_AUTH = 1 << 1;
    /** sock_connect_signal_t of the stack (bt_sock.h; BluetoothSocket.SOCK_CONNECTION_SIGNAL_SIZE) */
    private static final int SIGNAL_SIZE = 44;
    /** BTA_JV_DEF_RFC_MTU, the packet size the stack names for RFCOMM */
    private static final int PACKET_SIZE = 990;
    private static final int CHANNEL = 1;
    private static final int INVALID_CID = -1;
    /** socket.h; no constant of android.system.OsConstants */
    private static final int SCM_RIGHTS = 1;

    private final StackService mService;
    private final Map<Integer, Profile> mProfiles = new HashMap<>();
    private int mNumber;

    SocketBinder(StackService service) { mService = service; }

    /** A connection: the app's socket (our end of its pair) and BlueZ's, each copied to the other by a thread; the last one closes both */
    private final class Link {
        final Profile profile;
        final String address;
        final ParcelFileDescriptor app, device;
        private int copying = 2;

        Link(Profile profile, String address, ParcelFileDescriptor app, ParcelFileDescriptor device) {
            this.profile = profile; this.address = address; this.app = app; this.device = device;
        }

        /**
         * The app hears of the connection (hello to its socket to, with a descriptor or null, which is closed here), then the
         * data is copied. On a thread of its own: the main thread writes to no socket.
         */
        void start(ParcelFileDescriptor to, byte[] hello, ParcelFileDescriptor with) {
            new Thread(() -> {
                try {
                    send(to, hello, with);
                } catch (ErrnoException | IOException e) {
                    Log.w(TAG, "socket: the app does not take the connection with " + address + ": " + e);
                    shut();
                } finally {
                    close(with);
                }
                new Thread(() -> copy(app, device), "bt-socket-out").start();
                copy(device, app);
            }, "bt-socket-in").start();
        }

        /** Both ends see their end: the threads end */
        void shut() { shutdown(app); shutdown(device); }

        private void copy(ParcelFileDescriptor from, ParcelFileDescriptor to) {
            byte[] buffer = new byte[8192];
            try {
                for (int n; (n = Os.read(from.getFileDescriptor(), buffer, 0, buffer.length)) > 0; ) {
                    for (int done = 0; done < n; ) done += Os.write(to.getFileDescriptor(), buffer, done, n - done);
                }
            } catch (ErrnoException | InterruptedIOException e) {
                // an end is closed
            }
            shut();
            synchronized (this) { if (--copying > 0) return; }
            close(app); close(device);
            mService.runOnMain(() -> { profile.links.remove(this); profile.release(); });
        }
    }

    /** A client socket that waits for its connection */
    private record Connecting(String address, ParcelFileDescriptor app) {}

    /** A profile of the world at BlueZ: the client sockets of a UUID, or a UUID's server socket */
    private final class Profile {
        final int number = ++mNumber;
        final ParcelUuid uuid;
        final boolean server, authenticated;
        String name;                             // a server's, for its SDP record
        boolean registered;                      // BlueZ has it
        final List<Runnable> waiting = new ArrayList<>();   // what goes on when it is registered
        ParcelFileDescriptor listening;          // a server's socket (our end of the app's pair, closed by the thread that reads it); null: closed
        final List<Connecting> connecting = new ArrayList<>();
        final List<Link> links = new ArrayList<>();

        Profile(ParcelUuid uuid, boolean server, boolean authenticated) { this.uuid = uuid; this.server = server; this.authenticated = authenticated; }

        /** Nothing uses the profile any more: BlueZ is told */
        void release() {
            if (listening != null || !connecting.isEmpty() || !links.isEmpty() || mProfiles.get(number) != this) return;
            mProfiles.remove(number);
            if (registered) mService.request(Protocol.PROFILE_UNREGISTER, reply -> {}, Protocol.u32(number));
        }

        /** Everything of it ends (Bluetooth goes off, BlueZ dropped the profile) */
        void end() {
            mProfiles.remove(number);
            if (listening != null) shutdown(listening);
            listening = null;
            for (Connecting c : connecting) close(c.app());
            connecting.clear();
            for (Link l : new ArrayList<>(links)) l.shut();
        }
    }

    private static void shutdown(ParcelFileDescriptor fd) {
        try { Os.shutdown(fd.getFileDescriptor(), OsConstants.SHUT_RDWR); } catch (ErrnoException e) { /* closed or not connected any more */ }
    }
    private static void close(ParcelFileDescriptor fd) { StackService.close(fd); }

    private Profile find(ParcelUuid uuid, boolean server) {
        for (Profile p : mProfiles.values()) if (p.server == server && p.uuid.equals(uuid)) return p;
        return null;
    }

    private static byte[] channel() { return ByteBuffer.allocate(4).order(ByteOrder.nativeOrder()).putInt(CHANNEL).array(); }

    /** The stack's signal of a connection with the device */
    private static byte[] signal(String address) {
        ByteBuffer b = ByteBuffer.allocate(SIGNAL_SIZE).order(ByteOrder.nativeOrder());
        UUID connection = UUID.randomUUID();
        b.putShort((short) SIGNAL_SIZE).put(Protocol.device(address), 0, 6).putInt(CHANNEL).putInt(0).putShort((short) PACKET_SIZE).putShort((short) PACKET_SIZE)
                .putLong(connection.getLeastSignificantBits()).putLong(connection.getMostSignificantBits()).putLong(0);
        return b.array();
    }

    /** data to the app's socket, with a descriptor (null: none) */
    private static void send(ParcelFileDescriptor to, byte[] data, ParcelFileDescriptor with) throws ErrnoException, IOException {
        StructCmsghdr[] control = with == null ? null : new StructCmsghdr[] {
                new StructCmsghdr(OsConstants.SOL_SOCKET, SCM_RIGHTS, ByteBuffer.allocate(4).order(ByteOrder.nativeOrder()).putInt(with.getFd()).array())};
        Os.sendmsg(to.getFileDescriptor(), new StructMsghdr(null, new ByteBuffer[] {ByteBuffer.wrap(data)}, control, 0), 0);
    }

    private void enforceActiveUser() {
        if (!Utils.checkCallerIsSystemOrActiveOrManagedUser(mService, TAG)) throw new SecurityException("Not allowed for non-active user");
    }

    /** What BlueZ's profiles can be asked for: RFCOMM by a service's UUID, while Bluetooth is on */
    private boolean possible(int type, ParcelUuid uuid, int port) {
        return type == BluetoothSocket.TYPE_RFCOMM && uuid != null && port <= 0 && mService.isOn();
    }

    private void register(Profile p, Runnable then) {
        mProfiles.put(p.number, p);
        mService.request(Protocol.PROFILE_REGISTER, reply -> {
            if (mProfiles.get(p.number) != p) return;
            if (reply.status != 0) { Log.w(TAG, "socket: BlueZ did not take the profile " + p.uuid + ": " + reply.status); p.end(); return; }
            p.registered = true;
            then.run();
            for (Runnable r : p.waiting) r.run();
            p.waiting.clear();
        }, new Protocol.Body().u32(p.number).uuid(p.uuid.getUuid()).u8(p.server ? Protocol.ROLE_SERVER : Protocol.ROLE_CLIENT).u8(p.authenticated ? 1 : 0)
                .string(p.server ? p.name : null).done());
    }

    // ---- IBluetoothSocketManager

    @Override public ParcelFileDescriptor connectSocket(BluetoothDevice device, int type, ParcelUuid uuid, int port, int flag, AttributionSource source) {
        enforceActiveUser();
        if (!Utils.checkConnectPermissionForPreflight(mService, source)) return null;
        Log.i(TAG, "connectSocket: device=" + device + ", type=" + type + ", uuid=" + uuid + ", port=" + port + ", from " + Utils.getUidPidString());
        if (!possible(type, uuid, port)) return null;
        String address = device.getAddress();
        boolean authenticated = (flag & SEC_FLAG_AUTH) != 0;
        ParcelFileDescriptor[] pair;
        try { pair = ParcelFileDescriptor.createSocketPair(); } catch (IOException e) { Log.e(TAG, "connectSocket: " + e); return null; }
        Connecting c = new Connecting(address, pair[0]);
        mService.runOnMain(() -> {
            Profile known = find(uuid, false);
            if (!mService.isOn() || known != null && known.authenticated != authenticated) {   // one profile of BlueZ cannot be both
                if (known != null) Log.w(TAG, "connectSocket: " + uuid + " is in use with other security");
                close(c.app());
                return;
            }
            Profile p = known != null ? known : new Profile(uuid, false, authenticated);
            p.connecting.add(c);
            Runnable connect = () -> mService.request(Protocol.PROFILE_CONNECT, reply -> {
                if (reply.status == 0 || !p.connecting.remove(c)) return;   // connected: its socket comes, or has come
                Log.i(TAG, "connectSocket: no connection of " + uuid + " with " + address + ": " + reply.status);
                close(c.app());
                p.release();
            }, new Protocol.Body().u32(p.number).address(address).done());
            if (p.registered) connect.run();
            else if (known == null) register(p, connect);
            else p.waiting.add(connect);
        });
        return pair[1];
    }

    @Override public ParcelFileDescriptor connectSocketWithOffload(BluetoothDevice device, int type, ParcelUuid uuid, int port, int flag, int dataPath,
            String socketName, long hubId, long endpointId, int maximumPacketSize, AttributionSource source) {
        enforceActiveUser();
        if (!Utils.checkConnectPermissionForPreflight(mService, source)) return null;
        enforceNoOffload(dataPath, type);
        return connectSocket(device, type, uuid, port, flag, source);
    }

    @Override public ParcelFileDescriptor createSocketChannel(int type, String serviceName, ParcelUuid uuid, int port, int flag, AttributionSource source) {
        enforceActiveUser();
        if (!Utils.checkConnectPermissionForPreflight(mService, source)) return null;
        Log.i(TAG, "createSocketChannel: type=" + type + ", serviceName=" + serviceName + ", uuid=" + uuid + ", port=" + port + ", from " + Utils.getUidPidString());
        if (!possible(type, uuid, port)) return null;
        ParcelFileDescriptor[] pair;
        try {
            pair = ParcelFileDescriptor.createSocketPair();
            send(pair[0], channel(), null);
        } catch (ErrnoException | IOException e) { Log.e(TAG, "createSocketChannel: " + e); return null; }
        ParcelFileDescriptor ours = pair[0];
        mService.runOnMain(() -> {
            if (!mService.isOn() || find(uuid, true) != null) {   // BlueZ has one server of a UUID
                Log.w(TAG, "createSocketChannel: " + (mService.isOn() ? uuid + " has a server socket in the world" : "Bluetooth is off"));
                close(ours);
                return;
            }
            Profile p = new Profile(uuid, true, (flag & SEC_FLAG_AUTH) != 0);
            p.name = serviceName;
            p.listening = ours;
            register(p, () -> {});
            new Thread(() -> {   // the app writes nothing here: the read ends when it closes its server socket
                try { while (Os.read(ours.getFileDescriptor(), new byte[16], 0, 16) > 0) { } } catch (ErrnoException | InterruptedIOException e) { /* closed */ }
                mService.runOnMain(() -> {
                    close(ours);
                    if (p.listening != ours) return;
                    p.listening = null;
                    p.release();
                });
            }, "bt-socket-listen").start();
        });
        return pair[1];
    }

    @Override public ParcelFileDescriptor createSocketChannelWithOffload(int type, String serviceName, ParcelUuid uuid, int port, int flag, int dataPath,
            String socketName, long hubId, long endpointId, int maximumPacketSize, AttributionSource source) {
        enforceActiveUser();
        if (!Utils.checkConnectPermissionForPreflight(mService, source)) return null;
        enforceNoOffload(dataPath, type);
        return createSocketChannel(type, serviceName, uuid, port, flag, source);
    }

    /** BluetoothSocketManagerBinder: an offloaded data path is privileged, and no socket type has one here */
    private void enforceNoOffload(int dataPath, int type) {
        if (dataPath == BluetoothSocketSettings.DATA_PATH_NO_OFFLOAD) return;
        mService.enforceCallingOrSelfPermission(BLUETOOTH_PRIVILEGED, null);
        throw new IllegalStateException("Unsupported socket type for offload " + type);
    }

    /** The data length of an LE link is not in BlueZ's D-Bus interface, and there are no LE sockets */
    @Override public void requestMaximumTxDataLength(BluetoothDevice device, AttributionSource source) {
        enforceActiveUser();
        Utils.checkConnectPermissionForPreflight(mService, source);
    }

    /** No L2CAP sockets */
    @Override public int getL2capLocalChannelId(ParcelUuid connectionUuid, AttributionSource source) { return channelId(source, "getL2capLocalChannelId"); }
    @Override public int getL2capRemoteChannelId(ParcelUuid connectionUuid, AttributionSource source) { return channelId(source, "getL2capRemoteChannelId"); }

    private int channelId(AttributionSource source, String method) {
        if (!Utils.callerIsSystemOrActiveOrManagedUser(mService, TAG, method) || !Utils.checkConnectPermissionForDataDelivery(mService, source, TAG, method)) {
            return INVALID_CID;
        }
        mService.enforceCallingOrSelfPermission(BLUETOOTH_PRIVILEGED, null);
        return INVALID_CID;
    }

    // ---- the helper's events (StackService, main thread)

    /** BlueZ hands a profile's connection with a device over: a client's to the socket that waits for it, a server's to its server socket */
    void connection(int number, String address, ParcelFileDescriptor device) {
        Profile p = mProfiles.get(number);
        try {
            if (p == null) throw new IOException("no such profile");
            Link link;
            if (p.server) {
                if (p.listening == null) throw new IOException("the server socket is closed");
                ParcelFileDescriptor[] pair = ParcelFileDescriptor.createSocketPair();
                link = new Link(p, address, pair[0], device);
                link.start(p.listening, signal(address), pair[1]);
            } else {
                Connecting c = null;
                for (Connecting x : p.connecting) if (x.address().equals(address)) { c = x; break; }
                if (c == null) throw new IOException("not asked for");
                p.connecting.remove(c);
                link = new Link(p, address, c.app(), device);
                link.start(c.app(), ByteBuffer.allocate(4 + SIGNAL_SIZE).put(channel()).put(signal(address)).array(), null);
            }
            Log.i(TAG, "socket: " + p.uuid + (p.server ? " accepted " : " connected with ") + address);
            p.links.add(link);
        } catch (IOException e) {
            Log.w(TAG, "socket: a connection of profile " + number + " with " + address + " is closed: " + e);
            close(device);
            if (p != null) p.release();
        }
    }

    /** BlueZ asks to close a profile's connections with a device */
    void disconnect(int number, String address) {
        Profile p = mProfiles.get(number);
        if (p == null) return;
        for (Link l : new ArrayList<>(p.links)) if (l.address.equals(address)) l.shut();
    }

    /** BlueZ has the profile no more */
    void released(int number) {
        Profile p = mProfiles.get(number);
        if (p == null) return;
        Log.i(TAG, "socket: BlueZ dropped the profile " + p.uuid);
        p.registered = false;
        p.end();
    }

    /** StackService: Bluetooth goes off, the session with the helper ends (and with it the world's profiles at BlueZ) */
    void off() {
        for (Profile p : new ArrayList<>(mProfiles.values())) { p.registered = false; p.end(); }
    }
}

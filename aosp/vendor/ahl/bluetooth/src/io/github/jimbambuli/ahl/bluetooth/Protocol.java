package io.github.jimbambuli.ahl.bluetooth;

import android.bluetooth.BluetoothDevice;
import android.os.ParcelUuid;
import android.util.SparseArray;

import java.io.ByteArrayOutputStream;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.UUID;

/**
 * The protocol of the Bluetooth helper (vendor/ahl/hal/bluetooth/ahl_bluetooth.h, whose names these are): its messages as
 * the stack app writes and reads them.
 */
final class Protocol {
    static final int VERSION = 1;
    static final int HEADER = 16;

    static final int HELLO = 1, ADAPTER = 2, POWER_ON = 3, DISCOVERY_START = 4, DISCOVERY_STOP = 5, DEVICE = 6, DEVICE_GONE = 7,
            DEVICE_LIST = 8, PAIR = 10, PAIR_CANCEL = 11, REMOVE = 12, CONNECT = 13, DISCONNECT = 14, GATT_DATABASE = 15, GATT_READ = 16,
            GATT_WRITE = 17, GATT_SUBSCRIBE = 18, GATT_VALUE = 19, PROFILE_REGISTER = 20, PROFILE_UNREGISTER = 21, PROFILE_CONNECT = 22,
            PROFILE_CONNECTION = 23, PROFILE_DISCONNECT = 24, PROFILE_RELEASED = 25, ADVERTISE_REGISTER = 26, ADVERTISE_UNREGISTER = 27,
            ADVERTISE_RELEASED = 28, GATT_SERVER_ADD = 29, GATT_SERVER_REMOVE = 30, GATT_SERVER_READ = 31, GATT_SERVER_WRITE = 32,
            GATT_SERVER_RESPOND = 33, GATT_SERVER_SUBSCRIBED = 34, GATT_SERVER_NOTIFY = 35;
    static final int ROLE_CLIENT = 0, ROLE_SERVER = 1;
    static final int ADVERTISE_CONNECTABLE = 1, ADVERTISE_DISCOVERABLE = 2, ADVERTISE_NAME = 4, ADVERTISE_TX_POWER = 8;
    static final int SERVICE = 1, CHARACTERISTIC = 2, DESCRIPTOR = 3;
    static final int ATT_ERROR = 0x85;
    /** errno values the helper answers with */
    static final int EPERM = -1, ENOENT = -2, E2BIG = -7, EAGAIN = -11, EEXIST = -17, EACCES = -13, EUSERS = -87, EMSGSIZE = -90, ETIMEDOUT = -110, ECONNREFUSED = -111,
            ECANCELED = -125, EKEYREJECTED = -129;
    static final int ADDRESS_BREDR = 0, ADDRESS_LE_PUBLIC = 1, ADDRESS_LE_RANDOM = 2;
    static final int TRANSPORT_AUTO = 0, TRANSPORT_BREDR = 1, TRANSPORT_LE = 2;
    static final int ROLE_CENTRAL = 1, ROLE_PERIPHERAL = 2;
    static final int PHY_1M = 1, PHY_2M = 2, PHY_CODED = 4;
    static final int DEVICE_PAIRED = 1, DEVICE_BONDED = 2, DEVICE_CONNECTED = 4, DEVICE_SERVICES_RESOLVED = 8, DEVICE_LEGACY_PAIRING = 16,
            DEVICE_BREDR = 32, DEVICE_LE = 64, DEVICE_A2DP = 128, DEVICE_A2DP_PLAYING = 256;
    static final int NONE = Short.MIN_VALUE;

    private Protocol() {}

    /** A request: the header and its body */
    static byte[] request(int type, int seq, byte... body) {
        return ByteBuffer.allocate(HEADER + body.length).order(ByteOrder.LITTLE_ENDIAN).putInt(type).putInt(seq).putInt(0).putInt(body.length)
                .put(body).array();
    }

    static byte[] u32(int v) { return ByteBuffer.allocate(4).order(ByteOrder.LITTLE_ENDIAN).putInt(v).array(); }

    /** A request's body that begins with a device: its address ("AA:BB:CC:DD:EE:FF"; the helper finds the device by it alone), then more */
    static byte[] device(String address, byte... more) {
        ByteBuffer b = ByteBuffer.allocate(7 + more.length);
        for (String x : address.split(":")) b.put((byte) Integer.parseInt(x, 16));
        return b.put((byte) 0).put(more).array();
    }

    /** The rest of a GATT request's body after the device: the attribute, and for a write whether it is answered and the value */
    static byte[] attribute(int handle, int kind) { return new byte[] {(byte) handle, (byte) (handle >> 8), (byte) kind}; }
    static byte[] write(int handle, int kind, boolean response, byte[] value) {
        return ByteBuffer.allocate(6 + value.length).order(ByteOrder.LITTLE_ENDIAN).putShort((short) handle).put((byte) kind).put((byte) (response ? 1 : 0))
                .putShort((short) value.length).put(value).array();
    }

    /** A request's body, written field by field */
    static final class Body {
        private final ByteArrayOutputStream out = new ByteArrayOutputStream();

        Body u8(int v) { out.write(v); return this; }
        Body u16(int v) { out.write(v); out.write(v >> 8); return this; }
        Body u32(int v) { return u16(v).u16(v >> 16); }
        Body raw(byte[] b) { out.write(b, 0, b.length); return this; }
        Body bytes(byte[] b) { return u16(b.length).raw(b); }
        Body string(String s) { return bytes(s == null ? new byte[0] : s.getBytes(StandardCharsets.UTF_8)); }
        Body uuid(UUID u) { return raw(ByteBuffer.allocate(16).putLong(u.getMostSignificantBits()).putLong(u.getLeastSignificantBits()).array()); }
        /** A device by its address ("AA:BB:CC:DD:EE:FF"), which the helper finds it by alone */
        Body address(String address) { return raw(device(address)); }
        byte[] done() { return out.toByteArray(); }
    }

    /** A message of the helper: its header, and its body to read field by field */
    static final class Message {
        final int type, seq, status;
        private final ByteBuffer body;

        /** @throws IllegalArgumentException the bytes are no message */
        Message(byte[] bytes) {
            if (bytes.length < HEADER) throw new IllegalArgumentException("a message of " + bytes.length + " bytes");
            ByteBuffer b = ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN);
            type = b.getInt(); seq = b.getInt(); status = b.getInt();
            if (b.getInt() != b.remaining()) throw new IllegalArgumentException("message " + type + ": its length is not its body's");
            body = b;
        }

        int u8() { return body.get() & 0xff; }
        int u16() { return body.getShort() & 0xffff; }
        int i16() { return body.getShort(); }
        int u32() { return body.getInt(); }
        byte[] bytes(int n) { byte[] r = new byte[n]; body.get(r); return r; }
        byte[] bytes() { return bytes(u16()); }
        String string() { return new String(bytes(), StandardCharsets.UTF_8); }
        ParcelUuid uuid() { ByteBuffer b = ByteBuffer.wrap(bytes(16)); return new ParcelUuid(new UUID(b.getLong(), b.getLong())); }
        List<ParcelUuid> uuids() { int n = u16(); List<ParcelUuid> r = new ArrayList<>(n); for (int i = 0; i < n; i++) r.add(uuid()); return r; }
        boolean hasBody() { return body.hasRemaining(); }
        /** An address as BluetoothDevice writes it; its type is the next field */
        String address() { byte[] a = bytes(6); return String.format(Locale.ROOT, "%02X:%02X:%02X:%02X:%02X:%02X", a[0], a[1], a[2], a[3], a[4], a[5]); }
    }

    /** An attribute of a device's GATT server in the reply to GATT_DATABASE */
    record Attribute(int handle, int parent, int kind, UUID uuid, int flags) {}

    /** The reply to GATT_DATABASE: the link's MTU, the attributes, and which service includes which (handles) */
    static final class Database {
        final int mtu;
        final List<Attribute> attributes = new ArrayList<>();
        final List<int[]> includes = new ArrayList<>();

        Database(Message m) {
            mtu = m.u16();
            for (int n = m.u16(); n > 0; n--) attributes.add(new Attribute(m.u16(), m.u16(), m.u8(), m.uuid().getUuid(), m.u16()));
            for (int n = m.u16(); n > 0; n--) includes.add(new int[] {m.u16(), m.u16()});
        }
    }

    /** The body of ADAPTER: the desktop's adapter as BlueZ has it */
    static final class Adapter {
        final boolean present, powered, discoverable, connectable;
        final int roles, advertisingInstances, advertisingLength, phys, deviceClass, discoverableTimeout;
        final String address, alias;
        final List<ParcelUuid> uuids;

        Adapter(Message m) {
            present = m.u8() != 0; powered = m.u8() != 0; roles = m.u8(); discoverable = m.u8() != 0; connectable = m.u8() != 0;
            advertisingInstances = m.u8(); advertisingLength = m.u8(); phys = m.u8(); deviceClass = m.u32(); discoverableTimeout = m.u32();
            address = m.address(); m.u8(); alias = m.string(); uuids = m.uuids();
        }

        /** Android's Bluetooth can be on: BlueZ has an adapter and it is on */
        boolean usable() { return present && powered; }
    }

    /** The body of DEVICE: a device as BlueZ has it */
    static final class Device {
        final String address, name, alias;
        final int addressType, flags, deviceClass, appearance, rssi, txPower, battery;
        final List<ParcelUuid> uuids;
        final SparseArray<byte[]> manufacturerData = new SparseArray<>();
        final Map<ParcelUuid, byte[]> serviceData = new LinkedHashMap<>();
        final byte[] advertisingFlags;
        final SparseArray<byte[]> advertisingData = new SparseArray<>();

        Device(Message m) {
            address = m.address(); addressType = m.u8(); flags = m.u16(); deviceClass = m.u32(); appearance = m.u16(); rssi = m.i16();
            txPower = m.i16(); battery = m.u8(); name = m.string(); alias = m.string(); uuids = m.uuids();
            for (int n = m.u16(); n > 0; n--) { int id = m.u16(); manufacturerData.put(id, m.bytes()); }
            for (int n = m.u16(); n > 0; n--) { ParcelUuid u = m.uuid(); serviceData.put(u, m.bytes()); }
            advertisingFlags = m.bytes();
            for (int n = m.u16(); n > 0; n--) { int type = m.u8(); advertisingData.put(type, m.bytes()); }
        }

        boolean is(int flag) { return (flags & flag) != 0; }
        /** BluetoothDevice.DEVICE_TYPE_* */
        int type() {
            return is(DEVICE_BREDR) ? is(DEVICE_LE) ? BluetoothDevice.DEVICE_TYPE_DUAL : BluetoothDevice.DEVICE_TYPE_CLASSIC
                    : is(DEVICE_LE) ? BluetoothDevice.DEVICE_TYPE_LE : BluetoothDevice.DEVICE_TYPE_UNKNOWN;
        }
        /** BluetoothDevice.ADDRESS_TYPE_* */
        int androidAddressType() { return addressType == ADDRESS_LE_RANDOM ? BluetoothDevice.ADDRESS_TYPE_RANDOM : BluetoothDevice.ADDRESS_TYPE_PUBLIC; }
        int bondState() { return is(DEVICE_BONDED) || is(DEVICE_PAIRED) ? BluetoothDevice.BOND_BONDED : BluetoothDevice.BOND_NONE; }

        /**
         * The advertisement as a scan record: its AD structures put together again from the fields BlueZ took them apart
         * into (not byte for byte what was on the air).
         */
        byte[] scanRecord() {
            ByteArrayOutputStream out = new ByteArrayOutputStream(), u16 = new ByteArrayOutputStream(), u32 = new ByteArrayOutputStream(),
                    u128 = new ByteArrayOutputStream();
            if (advertisingFlags.length > 0) ad(out, 0x01, advertisingFlags);
            for (ParcelUuid u : uuids) {
                byte[] b = android.bluetooth.BluetoothUuid.uuidToBytes(u);   // 2, 4 or 16 bytes, little endian
                (b.length == 2 ? u16 : b.length == 4 ? u32 : u128).write(b, 0, b.length);
            }
            if (u16.size() > 0) ad(out, 0x03, u16.toByteArray());
            if (u32.size() > 0) ad(out, 0x05, u32.toByteArray());
            if (u128.size() > 0) ad(out, 0x07, u128.toByteArray());
            if (!name.isEmpty()) ad(out, 0x09, name.getBytes(StandardCharsets.UTF_8));
            if (txPower != NONE) ad(out, 0x0a, new byte[] {(byte) txPower});
            if (appearance != 0) ad(out, 0x19, new byte[] {(byte) appearance, (byte) (appearance >> 8)});
            for (Map.Entry<ParcelUuid, byte[]> e : serviceData.entrySet()) {
                byte[] b = android.bluetooth.BluetoothUuid.uuidToBytes(e.getKey());
                ad(out, b.length == 2 ? 0x16 : b.length == 4 ? 0x20 : 0x21, join(b, e.getValue()));
            }
            for (int i = 0; i < manufacturerData.size(); i++) {
                int id = manufacturerData.keyAt(i);
                ad(out, 0xff, join(new byte[] {(byte) id, (byte) (id >> 8)}, manufacturerData.valueAt(i)));
            }
            for (int i = 0; i < advertisingData.size(); i++) ad(out, advertisingData.keyAt(i), advertisingData.valueAt(i));
            return out.toByteArray();
        }

        private static byte[] join(byte[] a, byte[] b) {
            byte[] r = java.util.Arrays.copyOf(a, a.length + b.length);
            System.arraycopy(b, 0, r, a.length, b.length);
            return r;
        }

        private static void ad(ByteArrayOutputStream out, int type, byte[] data) {
            int n = Math.min(data.length, 254);
            out.write(n + 1); out.write(type); out.write(data, 0, n);
        }
    }
}

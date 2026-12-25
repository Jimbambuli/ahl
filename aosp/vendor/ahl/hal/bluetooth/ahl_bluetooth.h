/*
 * The protocol between AHL's Bluetooth stack app (aosp/vendor/ahl/bluetooth, through the service ahl.bluetooth of this
 * directory) and the Bluetooth helper (native/bluetooth.c), which is the one process of the world on the desktop's BlueZ
 * (a deliberate deviation from a device: Bluetooth). The helper starts the service with one end of a SOCK_SEQPACKET socket pair at
 * AHL_BLUETOOTH_FD and serves the other end; it ends with the service. The service hands the stack app's messages on
 * unchanged, and the helper's to it.
 *
 * One message per packet, at most AHL_BT_MAX bytes: struct ahl_bt_header, then the body. All numbers little endian.
 * AHL_BT_PROFILE_CONNECTION alone comes with a descriptor (SCM_RIGHTS, one).
 *   a request   seq != 0, chosen by the caller (AHL_BT_SEQ_SERVICE: the service's own); answered by one reply of the same
 *               type and seq, status 0 or -errno
 *   an event    seq == 0, from the helper
 * Body fields:
 *   u8, u16, i16, u32   numbers
 *   address             6 bytes as written (AA:BB:.. = AA first), then u8 type (enum ahl_bt_address_type)
 *   string              u16 length, UTF-8 (no terminator)
 *   bytes               u16 length, data
 *   uuid                16 bytes as written
 *   list of X           u16 count, X...
 *
 * The helper's own rules towards the desktop, whatever it is asked:
 *   - the adapter is never switched off; it is switched on by AHL_BT_POWER_ON alone;
 *   - nothing of the adapter or of a device is written (alias, discoverable, pairable, trusted, blocked), no agent;
 *   - a device is disconnected only if this session connected it (AHL_BT_CONNECT found it not connected): a link the
 *     desktop had is used and left as it was;
 *   - a pairing is removed only if a session of this world made it (AHL_BT_PAIR; the helper keeps their addresses in the
 *     file its environment names, AHL_BLUETOOTH_BONDS, and forgets one when BlueZ has that pairing no more);
 *   - pairing is BlueZ's with the desktop's agent and its dialog: no PIN, passkey or confirmation comes from the world;
 *   - when the session ends (AHL_BT_HELLO anew, AHL_BT_BYE, the socket closes) its discovery ends, its notifications
 *     stop, a pairing it has under way is cancelled, the devices it connected are disconnected, and its profiles (with
 *     their SDP records), advertisements and GATT services are unregistered at BlueZ;
 *   - RFCOMM is BlueZ's, by a service's UUID (Profile1): BlueZ publishes the record and listens, or finds the channel and
 *     connects, and hands the connected socket over. No socket of the kernel's Bluetooth is ever opened here;
 *   - without bluetoothd or its adapter: AHL_BT_ADAPTER with present 0, requests fail with -ENETDOWN, the helper stays.
 * BlueZ's errors (org.bluez.Error.*) as status: NotReady -ENETDOWN, InvalidArguments -EINVAL, NotSupported -EOPNOTSUPP,
 * NotAuthorized and NotPermitted -EPERM, AlreadyExists -EEXIST, DoesNotExist -ENOENT, InProgress -EINPROGRESS,
 * AuthenticationFailed -EKEYREJECTED, AuthenticationRejected -EACCES, AuthenticationCanceled -ECANCELED,
 * AuthenticationTimeout -ETIMEDOUT, ConnectionAttemptFailed -ECONNREFUSED, anything else -EIO.
 */
#ifndef AHL_BLUETOOTH_H
#define AHL_BLUETOOTH_H

#include <stdint.h>

#define AHL_BLUETOOTH_FD 9   /* the service's end of the socket */
#define AHL_BT_VERSION 1
#define AHL_BT_MAX 65536
#define AHL_BT_SEQ_SERVICE UINT32_MAX

struct ahl_bt_header {
    uint32_t type;     /* enum ahl_bt_type */
    uint32_t seq;      /* request: chosen by the caller; reply: the same; event: 0 */
    int32_t status;    /* reply: 0 or -errno; request and event: 0 */
    uint32_t length;   /* bytes of the body that follows */
};

enum ahl_bt_type {
    /* request: u32 version. A session begins; what an earlier one had is ended. Reply: the body of AHL_BT_ADAPTER */
    AHL_BT_HELLO = 1,
    /* event, with or without a session: the adapter (BlueZ's first), at every change of it, when bluetoothd or the adapter
     * goes (present 0) and comes; request, no body, with or without a session: the reply has the same body:
     *   u8 present, u8 powered, u8 roles (AHL_BT_ROLE_*), u8 discoverable, u8 connectable (Adapter1.Connectable; 1 where
     *   BlueZ has no such property and the adapter is powered), u8 advertising instances, u8 longest advertising data,
     *   u8 phys of advertising (AHL_BT_PHY_*), u32 class, u32 discoverable timeout in s, address, string alias, list of uuid */
    AHL_BT_ADAPTER = 2,
    /* request, no body: Adapter1.Powered = true */
    AHL_BT_POWER_ON = 3,
    /* request: u8 transport (enum ahl_bt_transport), u8 duplicate data. Adapter1.SetDiscoveryFilter and, if the session
     * is not discovering yet, StartDiscovery. The devices come as AHL_BT_DEVICE */
    AHL_BT_DISCOVERY_START = 4,
    /* request, no body: Adapter1.StopDiscovery of the session's discovery (BlueZ goes on while another client discovers) */
    AHL_BT_DISCOVERY_STOP = 5,
    /* event: a device of the adapter, when BlueZ has a new one and at every change of one:
     *   address, u16 flags (AHL_BT_DEVICE_*), u32 class, u16 appearance, i16 rssi, i16 tx power (AHL_BT_NONE: unknown),
     *   u8 battery in percent (255: unknown), string name (Device1.Name; empty: none), string alias, list of uuid,
     *   list of manufacturer data (u16 id, bytes), list of service data (uuid, bytes), bytes advertising flags,
     *   list of other advertising data (u8 type, bytes) */
    AHL_BT_DEVICE = 6,
    /* event: address. BlueZ has the device no more */
    AHL_BT_DEVICE_GONE = 7,
    /* request, no body: one AHL_BT_DEVICE for every device BlueZ has, then the reply */
    AHL_BT_DEVICE_LIST = 8,
    /* request, no body, from the service: its client is gone, the session ends. No reply */
    AHL_BT_BYE = 9,
    /* request: address. Device1.Pair; the reply comes when BlueZ answers, after the desktop's dialog if its agent shows
     * one. With status 0 the pairing is one of this world's. -ENOENT: BlueZ has no such device */
    AHL_BT_PAIR = 10,
    /* request: address. Device1.CancelPairing */
    AHL_BT_PAIR_CANCEL = 11,
    /* request: address. Adapter1.RemoveDevice, for a pairing of this world alone; any other: -EPERM, nothing is removed */
    AHL_BT_REMOVE = 12,
    /* request: address. The session uses the device's link from now on: Device1.Connect if it is not connected (the reply
     * when BlueZ answers; the link is the session's then), else nothing (the link is the desktop's). -ENOENT: no such device */
    AHL_BT_CONNECT = 13,
    /* request: address. The session uses the link no more: Device1.Disconnect if the session connected it, else nothing */
    AHL_BT_DISCONNECT = 14,
    /* request: address. The attributes of the device's GATT server as BlueZ has resolved them (-EAGAIN: not resolved,
     * AHL_BT_DEVICE tells when they are). Reply: u16 MTU of the link (0: unknown), list of attribute:
     *   u16 handle (BlueZ's, of the object path: service0010, char0011, desc0013), u16 handle of the attribute it belongs to
     *   (a characteristic's service, a descriptor's characteristic; 0 for a service), u8 kind (enum ahl_bt_attribute), uuid,
     *   u16 flags (a characteristic's properties as the Bluetooth core has them: AHL_BT_PROPERTY_*; a service: 1 primary)
     * then list of included service: u16 handle of the service, u16 handle of the service it includes */
    AHL_BT_GATT_DATABASE = 15,
    /* request: address, u16 handle, u8 kind (characteristic or descriptor). ReadValue. Reply, status 0 when BlueZ answered:
     * u8 ATT status (0: read; else the error of the attribute protocol, AHL_BT_ATT_ERROR where BlueZ names none), bytes value */
    AHL_BT_GATT_READ = 16,
    /* request: address, u16 handle, u8 kind, u8 with response (0: a write command), bytes value. WriteValue. Reply as
     * AHL_BT_GATT_READ, without a value */
    AHL_BT_GATT_WRITE = 17,
    /* request: address, u16 handle of a characteristic, u8 enable. StartNotify or StopNotify (BlueZ writes the client
     * characteristic configuration itself: notifications, or indications where the characteristic has only those). Reply as
     * AHL_BT_GATT_WRITE. The values come as AHL_BT_GATT_VALUE */
    AHL_BT_GATT_SUBSCRIBE = 18,
    /* event: address, u16 handle, bytes value. A notification or indication of a characteristic the session subscribed to */
    AHL_BT_GATT_VALUE = 19,
    /* request: u32 profile (the caller's number of it), uuid, u8 role (enum ahl_bt_role), u8 require authentication,
     * string name (a server's, for its SDP record). ProfileManager1.RegisterProfile: a server's record is published and
     * BlueZ listens on a channel of its choice; a client's is what AHL_BT_PROFILE_CONNECT connects */
    AHL_BT_PROFILE_REGISTER = 20,
    /* request: u32 profile. ProfileManager1.UnregisterProfile. BlueZ closes the connections it gave with the profile
     * (profile.c remove_ext): the caller keeps a profile while a connection of it is in use */
    AHL_BT_PROFILE_UNREGISTER = 21,
    /* request: u32 profile (a client's), address. Device1.ConnectProfile with the profile's UUID; the reply when BlueZ
     * answers, the socket as AHL_BT_PROFILE_CONNECTION. -ENOENT: no such device */
    AHL_BT_PROFILE_CONNECT = 22,
    /* event, with one descriptor: u32 profile, address. A connection of the profile with the device (Profile1.NewConnection):
     * the descriptor is its socket, and closing it ends the connection */
    AHL_BT_PROFILE_CONNECTION = 23,
    /* event: u32 profile, address. BlueZ asks to close the profile's connections with the device (Profile1.RequestDisconnection) */
    AHL_BT_PROFILE_DISCONNECT = 24,
    /* event: u32 profile. BlueZ has the profile no more (Profile1.Release) */
    AHL_BT_PROFILE_RELEASED = 25,
    /* request: u32 advertisement (the caller's number of it), u8 flags (AHL_BT_ADVERTISE_*), u16 timeout in s (0: none),
     * u32 shortest and u32 longest interval in ms (0: BlueZ's), i16 tx power in dBm (AHL_BT_NONE: BlueZ's), u8 secondary PHY
     * (AHL_BT_PHY_*; 0: a legacy advertisement), list of uuid (services), list of uuid (solicited services), list of
     * manufacturer data (u16 id, bytes), list of service data (uuid, bytes), list of other data (u8 type, bytes), list of
     * scan response data (u8 type, bytes: the AD structures' types and contents; each type once).
     * LEAdvertisingManager1.RegisterAdvertisement; the reply when BlueZ answers. -E2BIG: the data does not fit, -EUSERS: no
     * instance free */
    AHL_BT_ADVERTISE_REGISTER = 26,
    /* request: u32 advertisement. UnregisterAdvertisement */
    AHL_BT_ADVERTISE_UNREGISTER = 27,
    /* event: u32 advertisement. BlueZ has ended it (LEAdvertisement1.Release: its timeout) */
    AHL_BT_ADVERTISE_RELEASED = 28,
    /* request: u32 application (the caller's number of it), list of attribute: one service, its characteristics, their
     * descriptors, each after what it belongs to:
     *   u16 id (the caller's, unique in the session), u8 kind (enum ahl_bt_attribute), uuid,
     *   u16 flags (a characteristic's properties AHL_BT_PROPERTY_*; a service: 1 primary), u16 permissions (AHL_BT_PERMISSION_*)
     * GattManager1.RegisterApplication with the service as an application of its own (BlueZ takes an application as a
     * whole); the reply when BlueZ answers. The client characteristic configuration (0x2902) is BlueZ's own: such a
     * descriptor is not given to it, and what a device writes there comes as AHL_BT_GATT_SERVER_SUBSCRIBED */
    AHL_BT_GATT_SERVER_ADD = 29,
    /* request: u32 application. UnregisterApplication; the requests of it under way are answered as failed */
    AHL_BT_GATT_SERVER_REMOVE = 30,
    /* event: u32 request (the helper's number, for AHL_BT_GATT_SERVER_RESPOND), u16 id, address, u16 offset, u16 MTU of
     * the device's link. A device reads the attribute */
    AHL_BT_GATT_SERVER_READ = 31,
    /* event: as AHL_BT_GATT_SERVER_READ, then bytes value. A device writes the attribute. BlueZ does not tell a write
     * command from a request (it drops the answer to a command), and gives a queued write as one write when it is executed */
    AHL_BT_GATT_SERVER_WRITE = 32,
    /* request: u32 request, u8 ATT status (0: done), bytes value (a read's). The answer to a read or a write; BlueZ
     * passes 0x80..0x9f and the errors it has names for (0x02, 0x03, 0x06, 0x07, 0x08, 0x0d) on and turns any other into
     * 0x0e (unlikely error). -ENOENT: no such request (answered, or its application gone) */
    AHL_BT_GATT_SERVER_RESPOND = 33,
    /* event: u16 id of a characteristic, address, u8 enable, u16 MTU. A device subscribed to the characteristic's
     * notifications or indications (BlueZ's AcquireNotify for it), or does so no more (it wrote so, or its link went) */
    AHL_BT_GATT_SERVER_SUBSCRIBED = 34,
    /* request: u16 id of a characteristic, address, bytes value. A notification (an indication where the device asked for
     * those; BlueZ awaits its confirmation) to a device that subscribed. -ENOTCONN: the device has not subscribed */
    AHL_BT_GATT_SERVER_NOTIFY = 35,
};

enum ahl_bt_role { AHL_BT_ROLE_CLIENT = 0, AHL_BT_ROLE_SERVER = 1 };

#define AHL_BT_ADVERTISE_CONNECTABLE 1
#define AHL_BT_ADVERTISE_DISCOVERABLE 2
#define AHL_BT_ADVERTISE_NAME 4       /* the adapter's name (BlueZ puts it into the scan response) */
#define AHL_BT_ADVERTISE_TX_POWER 8   /* the tx power */

/* an attribute's permissions, as Android's BluetoothGattCharacteristic.PERMISSION_* */
#define AHL_BT_PERMISSION_READ 0x01
#define AHL_BT_PERMISSION_READ_ENCRYPTED 0x02
#define AHL_BT_PERMISSION_READ_ENCRYPTED_MITM 0x04
#define AHL_BT_PERMISSION_WRITE 0x10
#define AHL_BT_PERMISSION_WRITE_ENCRYPTED 0x20
#define AHL_BT_PERMISSION_WRITE_ENCRYPTED_MITM 0x40

enum ahl_bt_attribute { AHL_BT_SERVICE = 1, AHL_BT_CHARACTERISTIC = 2, AHL_BT_DESCRIPTOR = 3 };

#define AHL_BT_PROPERTY_BROADCAST 0x01
#define AHL_BT_PROPERTY_READ 0x02
#define AHL_BT_PROPERTY_WRITE_WITHOUT_RESPONSE 0x04
#define AHL_BT_PROPERTY_WRITE 0x08
#define AHL_BT_PROPERTY_NOTIFY 0x10
#define AHL_BT_PROPERTY_INDICATE 0x20
#define AHL_BT_PROPERTY_SIGNED_WRITE 0x40
#define AHL_BT_PROPERTY_EXTENDED 0x80

#define AHL_BT_ATT_ERROR 0x85   /* a failure BlueZ gives no error of the attribute protocol for (Android's GATT_ERROR) */

enum ahl_bt_address_type { AHL_BT_ADDRESS_BREDR = 0, AHL_BT_ADDRESS_LE_PUBLIC = 1, AHL_BT_ADDRESS_LE_RANDOM = 2 };
enum ahl_bt_transport { AHL_BT_TRANSPORT_AUTO = 0, AHL_BT_TRANSPORT_BREDR = 1, AHL_BT_TRANSPORT_LE = 2 };

#define AHL_BT_ROLE_CENTRAL 1      /* the adapter's roles */
#define AHL_BT_ROLE_PERIPHERAL 2

#define AHL_BT_PHY_1M 1
#define AHL_BT_PHY_2M 2
#define AHL_BT_PHY_CODED 4

#define AHL_BT_DEVICE_PAIRED 1
#define AHL_BT_DEVICE_BONDED 2
#define AHL_BT_DEVICE_CONNECTED 4
#define AHL_BT_DEVICE_SERVICES_RESOLVED 8
#define AHL_BT_DEVICE_LEGACY_PAIRING 16
#define AHL_BT_DEVICE_BREDR 32
#define AHL_BT_DEVICE_LE 64
/* the device has an A2DP stream with the desktop's sound server (a media transport of BlueZ whose end here is the
 * source); the sound server plays into it now (the transport is active) */
#define AHL_BT_DEVICE_A2DP 128
#define AHL_BT_DEVICE_A2DP_PLAYING 256

#define AHL_BT_NONE INT16_MIN

#endif

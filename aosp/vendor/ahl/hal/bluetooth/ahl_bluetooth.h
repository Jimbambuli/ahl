/*
 * The protocol between AHL's Bluetooth stack app (aosp/vendor/ahl/bluetooth, through the service ahl.bluetooth of this
 * directory) and the Bluetooth helper (native/bluetooth.c), which is the one process of the world on the desktop's BlueZ
 * (AHL 8.3 §8, named exception Bluetooth). The helper starts the service with one end of a SOCK_SEQPACKET socket pair at
 * AHL_BLUETOOTH_FD and serves the other end; it ends with the service. The service hands the stack app's messages on
 * unchanged, and the helper's to it.
 *
 * One message per packet, at most AHL_BT_MAX bytes: struct ahl_bt_header, then the body. All numbers little endian.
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
 *   - when the session ends (AHL_BT_HELLO anew, AHL_BT_BYE, the socket closes) its discovery ends;
 *   - without bluetoothd or its adapter: AHL_BT_ADAPTER with present 0, requests fail with -ENETDOWN, the helper stays.
 * BlueZ's errors (org.bluez.Error.*) as status: NotReady -ENETDOWN, InvalidArguments -EINVAL, NotSupported -EOPNOTSUPP,
 * NotAuthorized and NotPermitted -EPERM, AlreadyExists -EEXIST, DoesNotExist -ENOENT, InProgress -EINPROGRESS,
 * AuthenticationFailed and AuthenticationRejected -EACCES, AuthenticationCanceled -ECANCELED, AuthenticationTimeout
 * -ETIMEDOUT, ConnectionAttemptFailed -ECONNREFUSED, anything else -EIO.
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
};

enum ahl_bt_address_type { AHL_BT_ADDRESS_BREDR = 0, AHL_BT_ADDRESS_LE_PUBLIC = 1, AHL_BT_ADDRESS_LE_RANDOM = 2 };
enum ahl_bt_transport { AHL_BT_TRANSPORT_AUTO = 0, AHL_BT_TRANSPORT_BREDR = 1, AHL_BT_TRANSPORT_LE = 2 };

#define AHL_BT_ROLE_CENTRAL 1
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

#define AHL_BT_NONE INT16_MIN

#endif

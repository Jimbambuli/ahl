/*
 * ahl_bluetooth: the Bluetooth helper of AHL's Bluetooth stack (AHL 8.3 §8, named exception Bluetooth). Linux has the
 * adapter: the desktop's BlueZ runs it, with the desktop's devices, keys and pairing dialogs. The stack app of the Android
 * world (aosp/vendor/ahl/bluetooth) is in the sandbox of the system's packages without a bus; it reaches the desktop's
 * BlueZ through the service ahl.bluetooth (aosp/vendor/ahl/hal/bluetooth, bionic, a sandbox of its own) and this helper,
 * the one process of the world that talks to org.bluez on the system bus (protocol ahl_bluetooth.h, with the helper's
 * own rules towards the desktop). The pairings this world made are kept, one address per line, in the file the environment
 * names (AHL_BLUETOOTH_BONDS, box.sh); without it none is kept and so none is ever removed.
 * Named limits of this boundary to the desktop (decision of 16.12.2026: not built, BlueZ gives no means to tell):
 *   - a pairing of this world that the desktop removes and makes anew while no world runs stays in the list, and an app
 *     of the world could remove that pairing of the desktop (bonds_prune sees a change only while a helper runs);
 *   - a link this world made is closed with the world's last use of it, also when the desktop has come to use it
 *     meanwhile (BlueZ does not count the users of a device's link).
 *
 *   ahl_bluetooth                    prints what the desktop has now, one word per line: adapter (BlueZ has one), le
 *                                    (its role central), peripheral (its role peripheral), powered (it is on): what a
 *                                    world starts with (device-world.sh); nothing without the bus, bluetoothd or an adapter
 *   ahl_bluetooth FD PROGRAM ARG...  starts PROGRAM (box.sh hal: the service's sandbox) with one end of a socket pair at FD
 *                                    and serves the other end until PROGRAM's side closes
 *
 * The adapter is BlueZ's first (the lowest object path with org.bluez.Adapter1). Without the system bus or the name
 * org.bluez (in a Flatpak: without the right to talk to it) there is no adapter.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <unistd.h>

#include <gio/gio.h>
#include <gio/gunixfdlist.h>
#include <glib-unix.h>

#include "ahl_bluetooth.h"

#define SERVICE "org.bluez"
#define SERVICE_PATH "/org/bluez"
#define ADAPTER SERVICE ".Adapter1"
#define DEVICE SERVICE ".Device1"
#define ADVERTISING SERVICE ".LEAdvertisingManager1"
#define BATTERY SERVICE ".Battery1"
#define BEARER_BREDR SERVICE ".Bearer.BREDR1"
#define BEARER_LE SERVICE ".Bearer.LE1"
#define MEDIA_TRANSPORT SERVICE ".MediaTransport1"
#define A2DP_SOURCE_UUID "0000110a-0000-1000-8000-00805f9b34fb"
#define GATT_SERVICE SERVICE ".GattService1"
#define GATT_CHARACTERISTIC SERVICE ".GattCharacteristic1"
#define GATT_DESCRIPTOR SERVICE ".GattDescriptor1"

static int32_t sock = -1;
static GMainLoop* loop;
static GDBusObjectManager* manager;   /* NULL: no system bus */
static gchar* adapter_path;           /* the adapter of the last AHL_BT_ADAPTER, NULL: none */
static bool session;                  /* AHL_BT_HELLO has come */
static bool discovering;              /* the session's discovery runs */
static uint32_t generation;           /* counts the sessions: what BlueZ answers to an earlier one is not this one's */
static GHashTable* connecting;        /* the devices (object paths) the session's Device1.Connect is under way for */
static GHashTable* linked;            /* the devices the session connected: its links to disconnect */
static GHashTable* subscribed;        /* the characteristics the session has StartNotify on */
static GHashTable* reading;           /* the characteristics a ReadValue of the session is under way for (struct reading) */
static gchar* pairing;                /* the device the session's Device1.Pair is under way for, NULL: none */
static GHashTable* bonds;             /* the addresses ("AA:BB:CC:DD:EE:FF") of the pairings this world made */

/* ---- a message: the header, then the body as it is written field by field */
struct message {
    uint8_t data[AHL_BT_MAX];
    uint32_t length;
    bool over;   /* a field did not fit: the message is not sent */
};

static void message_begin(struct message* m) { m->length = sizeof(struct ahl_bt_header); m->over = false; }

static void put(struct message* m, const void* p, size_t n) {
    if (m->over || n > sizeof m->data - m->length) { m->over = true; return; }
    memcpy(m->data + m->length, p, n);
    m->length += (uint32_t)n;
}
static void put_u8(struct message* m, uint8_t v) { put(m, &v, 1); }
static void put_u16(struct message* m, uint16_t v) { const uint8_t b[2] = {(uint8_t)v, (uint8_t)(v >> 8)}; put(m, b, 2); }
static void put_u32(struct message* m, uint32_t v) {
    const uint8_t b[4] = {(uint8_t)v, (uint8_t)(v >> 8), (uint8_t)(v >> 16), (uint8_t)(v >> 24)};
    put(m, b, 4);
}
static void put_bytes(struct message* m, const void* p, size_t n) {
    if (n > UINT16_MAX) { m->over = true; return; }
    put_u16(m, (uint16_t)n);
    put(m, p, n);
}
static void put_string(struct message* m, const char* s) { put_bytes(m, s, s == NULL ? 0 : strlen(s)); }

/* "AA:BB:CC:DD:EE:FF" as 6 bytes; false: no address */
static bool parse_address(const char* s, uint8_t address[6]) {
    unsigned int b[6];
    if (s == NULL || sscanf(s, "%2x:%2x:%2x:%2x:%2x:%2x", &b[0], &b[1], &b[2], &b[3], &b[4], &b[5]) != 6) return false;
    for (uint32_t i = 0; i < 6; i++) address[i] = (uint8_t)b[i];
    return true;
}

/* "0000180d-0000-1000-8000-00805f9b34fb" as 16 bytes; false: no UUID */
static bool parse_uuid(const char* s, uint8_t uuid[16]) {
    uint32_t n = 0;
    for (; *s != '\0'; s++) {
        if (*s == '-') continue;
        if (!g_ascii_isxdigit(s[0]) || !g_ascii_isxdigit(s[1]) || n == 16) return false;
        uuid[n++] = (uint8_t)(g_ascii_xdigit_value(s[0]) << 4 | g_ascii_xdigit_value(s[1]));
        s++;
    }
    return n == 16;
}

/* fd: a descriptor that goes with the message, -1: none */
static void send_message_fd(struct message* m, uint32_t type, uint32_t seq, int32_t status, int32_t fd) {
    if (m->over) { fprintf(stderr, "ahl_bluetooth: message %u too long, not sent\n", type); return; }
    const struct ahl_bt_header h = {.type = GUINT32_TO_LE(type), .seq = GUINT32_TO_LE(seq), .status = GINT32_TO_LE(status),
                                    .length = GUINT32_TO_LE(m->length - (uint32_t)sizeof h)};
    memcpy(m->data, &h, sizeof h);
    struct iovec iov = {.iov_base = m->data, .iov_len = m->length};
    union { struct cmsghdr header; char space[CMSG_SPACE(sizeof fd)]; } control = {0};
    struct msghdr message = {.msg_iov = &iov, .msg_iovlen = 1};
    if (fd >= 0) {
        message.msg_control = &control;
        message.msg_controllen = sizeof control.space;
        control.header.cmsg_level = SOL_SOCKET;
        control.header.cmsg_type = SCM_RIGHTS;
        control.header.cmsg_len = CMSG_LEN(sizeof fd);
        memcpy(CMSG_DATA(&control.header), &fd, sizeof fd);
    }
    if (sendmsg(sock, &message, MSG_NOSIGNAL) != (ssize_t)m->length) perror("ahl_bluetooth: send");
}

static void send_message(struct message* m, uint32_t type, uint32_t seq, int32_t status) { send_message_fd(m, type, seq, status, -1); }

static void reply(uint32_t type, uint32_t seq, int32_t status) {
    struct message m;
    message_begin(&m);
    send_message(&m, type, seq, status);
}

/* ---- BlueZ's objects */
static GVariant* property(GDBusObject* object, const char* interface, const char* name, const GVariantType* type) {
    if (object == NULL) return NULL;
    g_autoptr(GDBusInterface) i = g_dbus_object_get_interface(object, interface);
    if (i == NULL) return NULL;
    GVariant* v = g_dbus_proxy_get_cached_property(G_DBUS_PROXY(i), name);
    if (v != NULL && !g_variant_is_of_type(v, type)) g_clear_pointer(&v, g_variant_unref);
    return v;
}
static bool property_bool(GDBusObject* object, const char* interface, const char* name) {
    g_autoptr(GVariant) v = property(object, interface, name, G_VARIANT_TYPE_BOOLEAN);
    return v != NULL && g_variant_get_boolean(v);
}
static bool has_interface(GDBusObject* object, const char* interface) {
    g_autoptr(GDBusInterface) i = g_dbus_object_get_interface(object, interface);
    return i != NULL;
}

/* bluetoothd is on the bus */
static bool owned(void) {
    if (manager == NULL) return false;
    g_autofree gchar* owner = g_dbus_object_manager_client_get_name_owner(G_DBUS_OBJECT_MANAGER_CLIENT(manager));
    return owner != NULL;
}

/* BlueZ's first adapter (a reference), NULL: none */
static GDBusObject* find_adapter(void) {
    if (!owned()) return NULL;
    GDBusObject* found = NULL;
    GList* objects = g_dbus_object_manager_get_objects(manager);
    for (GList* l = objects; l != NULL; l = l->next) {
        GDBusObject* o = l->data;
        if (!has_interface(o, ADAPTER)) continue;
        if (found == NULL || strcmp(g_dbus_object_get_object_path(o), g_dbus_object_get_object_path(found)) < 0) found = o;
    }
    if (found != NULL) g_object_ref(found);
    g_list_free_full(objects, g_object_unref);
    return found;
}

static uint8_t roles(GDBusObject* adapter) {
    g_autoptr(GVariant) v = property(adapter, ADAPTER, "Roles", G_VARIANT_TYPE_STRING_ARRAY);
    if (v == NULL) return 0;
    g_autofree const gchar** names = g_variant_get_strv(v, NULL);
    return (uint8_t)((g_strv_contains(names, "central") ? AHL_BT_ROLE_CENTRAL : 0) | (g_strv_contains(names, "peripheral") ? AHL_BT_ROLE_PERIPHERAL : 0));
}

static void put_uuids(struct message* m, GVariant* uuids) {
    uint8_t list[256][16];
    uint16_t n = 0;
    if (uuids != NULL) {
        g_autofree const gchar** names = g_variant_get_strv(uuids, NULL);
        for (uint32_t i = 0; names[i] != NULL && n < G_N_ELEMENTS(list); i++)
            if (parse_uuid(names[i], list[n])) n++;
    }
    put_u16(m, n);
    put(m, list, (size_t)n * 16);
}

static void put_address(struct message* m, const char* address, uint8_t type) {
    uint8_t a[6] = {0};
    parse_address(address, a);
    put(m, a, 6);
    put_u8(m, type);
}

/* the body of AHL_BT_ADAPTER; adapter NULL: none */
static void put_adapter(struct message* m, GDBusObject* adapter) {
    g_autoptr(GVariant) address = property(adapter, ADAPTER, "Address", G_VARIANT_TYPE_STRING);
    g_autoptr(GVariant) address_type = property(adapter, ADAPTER, "AddressType", G_VARIANT_TYPE_STRING);
    g_autoptr(GVariant) alias = property(adapter, ADAPTER, "Alias", G_VARIANT_TYPE_STRING);
    g_autoptr(GVariant) class = property(adapter, ADAPTER, "Class", G_VARIANT_TYPE_UINT32);
    g_autoptr(GVariant) timeout = property(adapter, ADAPTER, "DiscoverableTimeout", G_VARIANT_TYPE_UINT32);
    g_autoptr(GVariant) connectable = property(adapter, ADAPTER, "Connectable", G_VARIANT_TYPE_BOOLEAN);
    g_autoptr(GVariant) uuids = property(adapter, ADAPTER, "UUIDs", G_VARIANT_TYPE_STRING_ARRAY);
    g_autoptr(GVariant) instances = property(adapter, ADVERTISING, "SupportedInstances", G_VARIANT_TYPE_BYTE);
    g_autoptr(GVariant) channels = property(adapter, ADVERTISING, "SupportedSecondaryChannels", G_VARIANT_TYPE_STRING_ARRAY);
    g_autoptr(GVariant) capabilities = property(adapter, ADVERTISING, "SupportedCapabilities", G_VARIANT_TYPE_VARDICT);
    const bool powered = property_bool(adapter, ADAPTER, "Powered");
    uint8_t phys = 0, longest = 0;
    if (channels != NULL) {
        g_autofree const gchar** names = g_variant_get_strv(channels, NULL);
        phys = (uint8_t)((g_strv_contains(names, "1M") ? AHL_BT_PHY_1M : 0) | (g_strv_contains(names, "2M") ? AHL_BT_PHY_2M : 0) |
                         (g_strv_contains(names, "Coded") ? AHL_BT_PHY_CODED : 0));
    }
    if (capabilities != NULL) g_variant_lookup(capabilities, "MaxAdvLen", "y", &longest);
    put_u8(m, adapter != NULL);
    put_u8(m, powered);
    put_u8(m, roles(adapter));
    put_u8(m, property_bool(adapter, ADAPTER, "Discoverable"));
    put_u8(m, connectable != NULL ? g_variant_get_boolean(connectable) : powered);
    put_u8(m, instances != NULL ? g_variant_get_byte(instances) : 0);
    put_u8(m, longest);
    put_u8(m, phys);
    put_u32(m, class != NULL ? g_variant_get_uint32(class) : 0);
    put_u32(m, timeout != NULL ? g_variant_get_uint32(timeout) : 0);
    put_address(m, address != NULL ? g_variant_get_string(address, NULL) : NULL,
                address_type != NULL && strcmp(g_variant_get_string(address_type, NULL), "random") == 0 ? AHL_BT_ADDRESS_LE_RANDOM : AHL_BT_ADDRESS_BREDR);
    put_string(m, alias != NULL ? g_variant_get_string(alias, NULL) : NULL);
    put_uuids(m, uuids);
}

/* a device of the adapter told last */
static bool is_device(GDBusObject* object) {
    const char* path = g_dbus_object_get_object_path(object);
    return adapter_path != NULL && g_str_has_prefix(path, adapter_path) && path[strlen(adapter_path)] == '/' && has_interface(object, DEVICE);
}

/* the device's address as the protocol's: BR/EDR and LE as BlueZ's bearers tell them, else a device with a class is a
 * BR/EDR one, one with a random address or without a class an LE one */
static uint16_t put_device_address(struct message* m, GDBusObject* device) {
    g_autoptr(GVariant) address = property(device, DEVICE, "Address", G_VARIANT_TYPE_STRING);
    g_autoptr(GVariant) address_type = property(device, DEVICE, "AddressType", G_VARIANT_TYPE_STRING);
    g_autoptr(GVariant) class = property(device, DEVICE, "Class", G_VARIANT_TYPE_UINT32);
    const bool random = address_type != NULL && strcmp(g_variant_get_string(address_type, NULL), "random") == 0;
    const bool bredr = has_interface(device, BEARER_BREDR) || class != NULL;
    const bool le = has_interface(device, BEARER_LE) || random || !bredr;
    put_address(m, address != NULL ? g_variant_get_string(address, NULL) : NULL,
                random ? AHL_BT_ADDRESS_LE_RANDOM : le && !bredr ? AHL_BT_ADDRESS_LE_PUBLIC : AHL_BT_ADDRESS_BREDR);
    return (uint16_t)((bredr ? AHL_BT_DEVICE_BREDR : 0) | (le ? AHL_BT_DEVICE_LE : 0));
}

/* The device's A2DP stream with the desktop's sound server, as BlueZ shows it: a media transport of the device whose
 * end here is the source (the device is the sink). BlueZ makes the transport when the stream is configured with the
 * sound server's endpoint and marks it active while the sound server plays into it. Only read: the transport is the
 * sound server's. */
static uint16_t a2dp_flags(GDBusObject* device) {
    const char* path = g_dbus_object_get_object_path(device);
    uint16_t flags = 0;
    GList* objects = g_dbus_object_manager_get_objects(manager);
    for (GList* l = objects; l != NULL; l = l->next) {
        g_autoptr(GVariant) of = property(l->data, MEDIA_TRANSPORT, "Device", G_VARIANT_TYPE_OBJECT_PATH);
        g_autoptr(GVariant) uuid = property(l->data, MEDIA_TRANSPORT, "UUID", G_VARIANT_TYPE_STRING);
        g_autoptr(GVariant) state = property(l->data, MEDIA_TRANSPORT, "State", G_VARIANT_TYPE_STRING);
        if (of == NULL || uuid == NULL || strcmp(g_variant_get_string(of, NULL), path) != 0) continue;
        if (g_ascii_strcasecmp(g_variant_get_string(uuid, NULL), A2DP_SOURCE_UUID) != 0) continue;
        flags |= AHL_BT_DEVICE_A2DP;
        if (state != NULL && strcmp(g_variant_get_string(state, NULL), "active") == 0) flags |= AHL_BT_DEVICE_A2DP_PLAYING;
    }
    g_list_free_full(objects, g_object_unref);
    return flags;
}

static void send_device(GDBusObject* device) {
    static struct message m;
    message_begin(&m);
    uint16_t flags = put_device_address(&m, device) | a2dp_flags(device);
    static const struct { const char* name; uint16_t flag; } bits[] = {
        {"Paired", AHL_BT_DEVICE_PAIRED}, {"Bonded", AHL_BT_DEVICE_BONDED}, {"Connected", AHL_BT_DEVICE_CONNECTED},
        {"ServicesResolved", AHL_BT_DEVICE_SERVICES_RESOLVED}, {"LegacyPairing", AHL_BT_DEVICE_LEGACY_PAIRING}};
    for (uint32_t i = 0; i < G_N_ELEMENTS(bits); i++)
        if (property_bool(device, DEVICE, bits[i].name)) flags |= bits[i].flag;
    g_autoptr(GVariant) class = property(device, DEVICE, "Class", G_VARIANT_TYPE_UINT32);
    g_autoptr(GVariant) appearance = property(device, DEVICE, "Appearance", G_VARIANT_TYPE_UINT16);
    g_autoptr(GVariant) rssi = property(device, DEVICE, "RSSI", G_VARIANT_TYPE_INT16);
    g_autoptr(GVariant) tx_power = property(device, DEVICE, "TxPower", G_VARIANT_TYPE_INT16);
    g_autoptr(GVariant) battery = property(device, BATTERY, "Percentage", G_VARIANT_TYPE_BYTE);
    g_autoptr(GVariant) name = property(device, DEVICE, "Name", G_VARIANT_TYPE_STRING);
    g_autoptr(GVariant) alias = property(device, DEVICE, "Alias", G_VARIANT_TYPE_STRING);
    g_autoptr(GVariant) uuids = property(device, DEVICE, "UUIDs", G_VARIANT_TYPE_STRING_ARRAY);
    g_autoptr(GVariant) manufacturer = property(device, DEVICE, "ManufacturerData", G_VARIANT_TYPE("a{qv}"));
    g_autoptr(GVariant) service = property(device, DEVICE, "ServiceData", G_VARIANT_TYPE("a{sv}"));
    g_autoptr(GVariant) advertising_flags = property(device, DEVICE, "AdvertisingFlags", G_VARIANT_TYPE_BYTESTRING);
    g_autoptr(GVariant) advertising = property(device, DEVICE, "AdvertisingData", G_VARIANT_TYPE("a{yv}"));
    put_u16(&m, flags);
    put_u32(&m, class != NULL ? g_variant_get_uint32(class) : 0);
    put_u16(&m, appearance != NULL ? g_variant_get_uint16(appearance) : 0);
    put_u16(&m, (uint16_t)(rssi != NULL ? g_variant_get_int16(rssi) : AHL_BT_NONE));
    put_u16(&m, (uint16_t)(tx_power != NULL ? g_variant_get_int16(tx_power) : AHL_BT_NONE));
    put_u8(&m, battery != NULL ? g_variant_get_byte(battery) : 255);
    put_string(&m, name != NULL ? g_variant_get_string(name, NULL) : NULL);
    put_string(&m, alias != NULL ? g_variant_get_string(alias, NULL) : NULL);
    put_uuids(&m, uuids);
    /* the entries whose value is a byte array, counted first */
    uint16_t count = 0;
    GVariantIter iter;
    GVariant* value;
    guint16 id;
    const gchar* uuid_text;
    uint8_t uuid[16];
    if (manufacturer != NULL) {
        g_variant_iter_init(&iter, manufacturer);
        while (g_variant_iter_next(&iter, "{qv}", &id, &value)) { count += g_variant_is_of_type(value, G_VARIANT_TYPE_BYTESTRING); g_variant_unref(value); }
    }
    put_u16(&m, count);
    if (manufacturer != NULL) {
        g_variant_iter_init(&iter, manufacturer);
        while (g_variant_iter_next(&iter, "{qv}", &id, &value)) {
            if (g_variant_is_of_type(value, G_VARIANT_TYPE_BYTESTRING)) {
                gsize n;
                const void* p = g_variant_get_fixed_array(value, &n, 1);
                put_u16(&m, id);
                put_bytes(&m, p, n);
            }
            g_variant_unref(value);
        }
    }
    count = 0;
    if (service != NULL) {
        g_variant_iter_init(&iter, service);
        while (g_variant_iter_next(&iter, "{&sv}", &uuid_text, &value)) {
            count += g_variant_is_of_type(value, G_VARIANT_TYPE_BYTESTRING) && parse_uuid(uuid_text, uuid);
            g_variant_unref(value);
        }
    }
    put_u16(&m, count);
    if (service != NULL) {
        g_variant_iter_init(&iter, service);
        while (g_variant_iter_next(&iter, "{&sv}", &uuid_text, &value)) {
            if (g_variant_is_of_type(value, G_VARIANT_TYPE_BYTESTRING) && parse_uuid(uuid_text, uuid)) {
                gsize n;
                const void* p = g_variant_get_fixed_array(value, &n, 1);
                put(&m, uuid, 16);
                put_bytes(&m, p, n);
            }
            g_variant_unref(value);
        }
    }
    gsize n = 0;
    const void* p = advertising_flags != NULL ? g_variant_get_fixed_array(advertising_flags, &n, 1) : NULL;
    put_bytes(&m, p, n);
    count = 0;
    guint8 type;
    if (advertising != NULL) {
        g_variant_iter_init(&iter, advertising);
        while (g_variant_iter_next(&iter, "{yv}", &type, &value)) { count += g_variant_is_of_type(value, G_VARIANT_TYPE_BYTESTRING); g_variant_unref(value); }
    }
    put_u16(&m, count);
    if (advertising != NULL) {
        g_variant_iter_init(&iter, advertising);
        while (g_variant_iter_next(&iter, "{yv}", &type, &value)) {
            if (g_variant_is_of_type(value, G_VARIANT_TYPE_BYTESTRING)) {
                p = g_variant_get_fixed_array(value, &n, 1);
                put_u8(&m, type);
                put_bytes(&m, p, n);
            }
            g_variant_unref(value);
        }
    }
    send_message(&m, AHL_BT_DEVICE, 0, 0);
}

/* ---- requests */
static int32_t status_of(const GError* error) {
    static const struct { const char* name; int32_t status; } map[] = {
        {"NotReady", -ENETDOWN}, {"InvalidArguments", -EINVAL}, {"NotSupported", -EOPNOTSUPP}, {"NotAuthorized", -EPERM}, {"NotPermitted", -EPERM},
        {"AlreadyExists", -EEXIST}, {"DoesNotExist", -ENOENT}, {"InProgress", -EINPROGRESS}, {"AuthenticationFailed", -EKEYREJECTED},
        {"AuthenticationRejected", -EACCES}, {"AuthenticationCanceled", -ECANCELED}, {"AuthenticationTimeout", -ETIMEDOUT},
        {"ConnectionAttemptFailed", -ECONNREFUSED}, {"InvalidLength", -E2BIG}};
    if (!owned() || adapter_path == NULL) return -ENETDOWN;
    g_autofree gchar* remote = g_dbus_error_get_remote_error(error);
    if (remote != NULL && g_str_has_prefix(remote, SERVICE ".Error."))
        for (uint32_t i = 0; i < G_N_ELEMENTS(map); i++)
            if (strcmp(remote + strlen(SERVICE ".Error."), map[i].name) == 0) return map[i].status;
    return -EIO;
}

/* a request BlueZ is asked for: the session it is of, the object asked */
typedef struct { uint32_t type; uint32_t seq; uint32_t generation; gchar* path; bool write; uint32_t number; } Request;

static void request_free(Request* r) { g_free(r->path); g_free(r); }
G_DEFINE_AUTOPTR_CLEANUP_FUNC(Request, request_free)

static GDBusConnection* connection(void) { return g_dbus_object_manager_client_get_connection(G_DBUS_OBJECT_MANAGER_CLIENT(manager)); }

/* A call of BlueZ for the request type, seq; done gets the request (to free). patient: BlueZ may take as long as it
 * needs (a connection, a pairing with the desktop's dialog), else D-Bus' usual time */
static Request* call_for(const char* path, const char* interface, const char* method, GVariant* parameters, GAsyncReadyCallback done, uint32_t type,
                                uint32_t seq, bool patient) {
    Request* r = g_new0(Request, 1);
    *r = (Request){.type = type, .seq = seq, .generation = generation, .path = g_strdup(path)};
    g_dbus_connection_call(connection(), SERVICE, path, interface, method, parameters, NULL, G_DBUS_CALL_FLAGS_NO_AUTO_START, patient ? G_MAXINT : -1, NULL, done, r);
    return r;
}

static Request* call(const char* path, const char* interface, const char* method, GVariant* parameters, GAsyncReadyCallback done, uint32_t type, uint32_t seq) {
    return call_for(path, interface, method, parameters, done, type, seq, false);
}

/* a call nobody waits for */
static void call_quietly(const char* path, const char* interface, const char* method, GVariant* parameters) {
    g_dbus_connection_call(connection(), SERVICE, path, interface, method, parameters, NULL, G_DBUS_CALL_FLAGS_NO_AUTO_START, -1, NULL, NULL, NULL);
}

/* the call's result is the request's */
static void on_done(GObject* source, GAsyncResult* result, gpointer data) {
    g_autoptr(Request) r = data;
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) v = g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), result, &error);
    if (v == NULL) fprintf(stderr, "ahl_bluetooth: request %u: %s\n", r->type, error->message);
    if (r->generation != generation) return;
    if (r->type == AHL_BT_DISCOVERY_START && v != NULL) discovering = true;
    if (r->seq != 0) reply(r->type, r->seq, v != NULL ? 0 : status_of(error));
}

/* the filter is set: the discovery starts, if the session has none yet */
static void on_filter(GObject* source, GAsyncResult* result, gpointer data) {
    g_autoptr(Request) r = data;
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) v = g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), result, &error);
    if (r->generation != generation) return;
    if (v == NULL) { fprintf(stderr, "ahl_bluetooth: SetDiscoveryFilter: %s\n", error->message); reply(r->type, r->seq, status_of(error)); return; }
    if (discovering || adapter_path == NULL) { reply(r->type, r->seq, adapter_path == NULL ? -ENETDOWN : 0); return; }
    call(adapter_path, ADAPTER, "StartDiscovery", NULL, on_done, r->type, r->seq);
}

/* ---- the pairings of this world (AHL_BLUETOOTH_BONDS) */
static void bonds_load(void) {
    bonds = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
    const char* file = g_getenv("AHL_BLUETOOTH_BONDS");
    g_autofree gchar* text = NULL;
    if (file == NULL || !g_file_get_contents(file, &text, NULL, NULL)) return;
    g_auto(GStrv) lines = g_strsplit(text, "\n", -1);
    uint8_t address[6];
    for (uint32_t i = 0; lines[i] != NULL; i++)
        if (strlen(lines[i]) == 17 && parse_address(lines[i], address)) g_hash_table_add(bonds, g_strdup(lines[i]));
}

static void bonds_save(void) {
    const char* file = g_getenv("AHL_BLUETOOTH_BONDS");
    if (file == NULL) return;
    g_autoptr(GString) text = g_string_new(NULL);
    GHashTableIter i;
    gpointer address;
    g_hash_table_iter_init(&i, bonds);
    while (g_hash_table_iter_next(&i, &address, NULL)) g_string_append_printf(text, "%s\n", (const char*)address);
    g_autoptr(GError) error = NULL;
    if (!g_file_set_contents(file, text->str, -1, &error)) fprintf(stderr, "ahl_bluetooth: %s\n", error->message);
}

/* the device's address as the pairings are kept by ("AA:BB:CC:DD:EE:FF"); NULL: none */
static gchar* address_text(GDBusObject* device) {
    g_autoptr(GVariant) address = property(device, DEVICE, "Address", G_VARIANT_TYPE_STRING);
    return address != NULL ? g_ascii_strup(g_variant_get_string(address, NULL), -1) : NULL;
}

/* the object path of an address of the adapter told last */
static gchar* device_path(const char* address) {
    gchar* path = g_strdup_printf("%s/dev_%s", adapter_path, address);
    g_strdelimit(path + strlen(adapter_path), ":", '_');
    return path;
}

/* What BlueZ has paired no more is no pairing of this world any more: whoever pairs that device again, it is not this world's
 * to remove. Only while BlueZ and its adapter are there to tell. */
static void bonds_prune(void) {
    if (!owned() || adapter_path == NULL) return;
    GHashTableIter i;
    gpointer address;
    bool changed = false;
    g_hash_table_iter_init(&i, bonds);
    while (g_hash_table_iter_next(&i, &address, NULL)) {
        g_autofree gchar* path = device_path(address);
        g_autoptr(GDBusObject) device = g_dbus_object_manager_get_object(manager, path);
        if (device != NULL && property_bool(device, DEVICE, "Paired")) continue;
        fprintf(stderr, "ahl_bluetooth: the pairing with %s is gone\n", (const char*)address);
        g_hash_table_iter_remove(&i);
        changed = true;
    }
    if (changed) bonds_save();
}

/* ---- the devices' links and GATT servers */
/* the device a request's body begins with (a reference); NULL: BlueZ has none */
static GDBusObject* device_of(const uint8_t* body) {
    g_autofree gchar* address = g_strdup_printf("%02X:%02X:%02X:%02X:%02X:%02X", body[0], body[1], body[2], body[3], body[4], body[5]);
    g_autofree gchar* path = device_path(address);
    GDBusObject* device = g_dbus_object_manager_get_object(manager, path);
    if (device != NULL && !has_interface(device, DEVICE)) g_clear_object(&device);
    return device;
}

/* the handle in an attribute's object path (.../service0010/char0011/desc0013: its last four digits); 0: none */
static uint16_t handle_of(const char* path) {
    const size_t n = path != NULL ? strlen(path) : 0;
    if (n < 4) return 0;
    for (uint32_t i = 1; i <= 4; i++) if (!g_ascii_isxdigit(path[n - i])) return 0;
    return (uint16_t)g_ascii_strtoull(path + n - 4, NULL, 16);
}

static const char* attribute_interface(uint8_t kind) {
    return kind == AHL_BT_SERVICE ? GATT_SERVICE : kind == AHL_BT_CHARACTERISTIC ? GATT_CHARACTERISTIC : kind == AHL_BT_DESCRIPTOR ? GATT_DESCRIPTOR : NULL;
}

/* the attributes BlueZ has of a device: its objects below the device's (references; g_list_free_full with g_object_unref) */
static GList* attributes(GDBusObject* device) {
    const char* path = g_dbus_object_get_object_path(device);
    const size_t n = strlen(path);
    GList* objects = g_dbus_object_manager_get_objects(manager), *found = NULL;
    for (GList* l = objects; l != NULL; l = l->next) {
        const char* p = g_dbus_object_get_object_path(l->data);
        if (strncmp(p, path, n) == 0 && p[n] == '/') found = g_list_prepend(found, g_object_ref(l->data));
    }
    g_list_free_full(objects, g_object_unref);
    return found;
}

/* the object path of a device's characteristic or descriptor; NULL: none */
static gchar* attribute_path(GDBusObject* device, uint8_t kind, uint16_t handle) {
    const char* interface = attribute_interface(kind);
    gchar* path = NULL;
    if (interface == NULL || kind == AHL_BT_SERVICE || handle == 0) return NULL;
    GList* all = attributes(device);
    for (GList* l = all; l != NULL && path == NULL; l = l->next)
        if (has_interface(l->data, interface) && handle_of(g_dbus_object_get_object_path(l->data)) == handle) path = g_strdup(g_dbus_object_get_object_path(l->data));
    g_list_free_full(all, g_object_unref);
    return path;
}

static uint16_t handle_property(GDBusObject* object, const char* interface, const char* name) {
    g_autoptr(GVariant) v = property(object, interface, name, G_VARIANT_TYPE_OBJECT_PATH);
    return v != NULL ? handle_of(g_variant_get_string(v, NULL)) : 0;
}

static void put_uuid_property(struct message* m, GDBusObject* object, const char* interface) {
    g_autoptr(GVariant) v = property(object, interface, "UUID", G_VARIANT_TYPE_STRING);
    uint8_t uuid[16] = {0};
    if (v != NULL) parse_uuid(g_variant_get_string(v, NULL), uuid);
    put(m, uuid, 16);
}

/* the reply to AHL_BT_GATT_DATABASE */
static void reply_database(GDBusObject* device, uint32_t type, uint32_t seq) {
    static const struct { const char* name; uint16_t bit; } properties[] = {
        {"broadcast", AHL_BT_PROPERTY_BROADCAST}, {"read", AHL_BT_PROPERTY_READ}, {"write-without-response", AHL_BT_PROPERTY_WRITE_WITHOUT_RESPONSE},
        {"write", AHL_BT_PROPERTY_WRITE}, {"notify", AHL_BT_PROPERTY_NOTIFY}, {"indicate", AHL_BT_PROPERTY_INDICATE},
        {"authenticated-signed-writes", AHL_BT_PROPERTY_SIGNED_WRITE}, {"extended-properties", AHL_BT_PROPERTY_EXTENDED}};
    static struct message m;
    GList* all = attributes(device);
    uint16_t mtu = 0, count = 0, includes = 0;
    for (GList* l = all; l != NULL; l = l->next) {
        g_autoptr(GVariant) v = property(l->data, GATT_CHARACTERISTIC, "MTU", G_VARIANT_TYPE_UINT16);
        g_autoptr(GVariant) included = property(l->data, GATT_SERVICE, "Includes", G_VARIANT_TYPE_OBJECT_PATH_ARRAY);
        if (v != NULL && mtu == 0) mtu = g_variant_get_uint16(v);
        if (included != NULL) includes += (uint16_t)g_variant_n_children(included);
        count += has_interface(l->data, GATT_SERVICE) || has_interface(l->data, GATT_CHARACTERISTIC) || has_interface(l->data, GATT_DESCRIPTOR);
    }
    message_begin(&m);
    put_u16(&m, mtu);
    put_u16(&m, count);
    for (GList* l = all; l != NULL; l = l->next) {
        GDBusObject* o = l->data;
        const uint16_t handle = handle_of(g_dbus_object_get_object_path(o));
        if (has_interface(o, GATT_SERVICE)) {
            put_u16(&m, handle); put_u16(&m, 0); put_u8(&m, AHL_BT_SERVICE);
            put_uuid_property(&m, o, GATT_SERVICE);
            put_u16(&m, property_bool(o, GATT_SERVICE, "Primary"));
        } else if (has_interface(o, GATT_CHARACTERISTIC)) {
            g_autoptr(GVariant) flags = property(o, GATT_CHARACTERISTIC, "Flags", G_VARIANT_TYPE_STRING_ARRAY);
            uint16_t bits = 0;
            if (flags != NULL) {
                g_autofree const gchar** names = g_variant_get_strv(flags, NULL);
                for (uint32_t i = 0; i < G_N_ELEMENTS(properties); i++) if (g_strv_contains(names, properties[i].name)) bits |= properties[i].bit;
            }
            put_u16(&m, handle); put_u16(&m, handle_property(o, GATT_CHARACTERISTIC, "Service")); put_u8(&m, AHL_BT_CHARACTERISTIC);
            put_uuid_property(&m, o, GATT_CHARACTERISTIC);
            put_u16(&m, bits);
        } else if (has_interface(o, GATT_DESCRIPTOR)) {
            put_u16(&m, handle); put_u16(&m, handle_property(o, GATT_DESCRIPTOR, "Characteristic")); put_u8(&m, AHL_BT_DESCRIPTOR);
            put_uuid_property(&m, o, GATT_DESCRIPTOR);
            put_u16(&m, 0);
        }
    }
    put_u16(&m, includes);
    for (GList* l = all; l != NULL; l = l->next) {
        g_autoptr(GVariant) included = property(l->data, GATT_SERVICE, "Includes", G_VARIANT_TYPE_OBJECT_PATH_ARRAY);
        if (included == NULL) continue;
        g_autofree const gchar** paths = g_variant_get_objv(included, NULL);
        for (uint32_t i = 0; paths[i] != NULL; i++) { put_u16(&m, handle_of(g_dbus_object_get_object_path(l->data))); put_u16(&m, handle_of(paths[i])); }
    }
    g_list_free_full(all, g_object_unref);
    send_message(&m, type, seq, 0);
}

/* What BlueZ answers a read or a write with, as the attribute protocol's status (gatt-client.c create_gatt_dbus_error
 * turns the protocol's errors into these D-Bus errors) */
static uint8_t att_status(const GError* error, bool write) {
    if (error == NULL) return 0;
    g_autofree gchar* remote = g_dbus_error_get_remote_error(error);
    const char* name = remote != NULL && g_str_has_prefix(remote, SERVICE ".Error.") ? remote + strlen(SERVICE ".Error.") : "";
    const char* code = strstr(error->message, "ATT error: 0x");
    if (code != NULL) return (uint8_t)g_ascii_strtoull(code + strlen("ATT error: 0x"), NULL, 16);
    if (strcmp(name, "NotPermitted") == 0) return strstr(error->message, "Not paired") != NULL ? 0x05 : write ? 0x03 : 0x02;
    if (strcmp(name, "NotAuthorized") == 0) return 0x08;
    if (strcmp(name, "NotSupported") == 0) return 0x06;
    if (strcmp(name, "InvalidArguments") == 0) return strstr(error->message, "ffset") != NULL ? 0x07 : 0x0d;
    if (strcmp(name, "InvalidOffset") == 0) return 0x07;
    if (strcmp(name, "InvalidValueLength") == 0) return 0x0d;
    return AHL_BT_ATT_ERROR;
}

static void reply_att(const Request* r, uint8_t status, GVariant* value) {
    struct message m;
    gsize n = 0;
    const void* p = value != NULL ? g_variant_get_fixed_array(value, &n, 1) : NULL;
    message_begin(&m);
    put_u8(&m, status);
    if (r->type == AHL_BT_GATT_READ) put_bytes(&m, p, n);
    send_message(&m, r->type, r->seq, 0);
}

static void send_value(const char* path, GVariant* value) {
    g_autofree gchar* above = g_path_get_dirname(path);
    *strrchr(above, '/') = '\0';   /* .../dev_X/serviceN/charM: the device is two above */
    g_autoptr(GDBusObject) device = g_dbus_object_manager_get_object(manager, above);
    if (device == NULL) return;
    struct message m;
    gsize n;
    const void* p = g_variant_get_fixed_array(value, &n, 1);
    message_begin(&m);
    put_device_address(&m, device);
    put_u16(&m, handle_of(path));
    put_bytes(&m, p, n);
    send_message(&m, AHL_BT_GATT_VALUE, 0, 0);
}

/* A characteristic's ReadValue under way. BlueZ tells a value it has read as a change of the property Value, as it tells
 * a notification, and then answers the read (gatt-client.c chrc_read_cb): the last change before the answer, with the
 * answer's value, is the read's own and no notification. It is held until the answer, or the next change, tells. */
struct reading { uint32_t count; GVariant* held; };

static void reading_free(gpointer data) { struct reading* r = data; g_clear_pointer(&r->held, g_variant_unref); g_free(r); }

/* the property Value of a characteristic the session subscribed to has changed */
static void on_value(const char* path, GVariant* value) {
    struct reading* r = g_hash_table_lookup(reading, path);
    if (r == NULL) { send_value(path, value); return; }
    if (r->held != NULL) { send_value(path, r->held); g_variant_unref(r->held); }
    r->held = g_variant_ref(value);
}

static void on_gatt(GObject* source, GAsyncResult* result, gpointer data) {
    g_autoptr(Request) r = data;
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) v = g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), result, &error);
    g_autoptr(GVariant) value = v != NULL && r->type == AHL_BT_GATT_READ ? g_variant_get_child_value(v, 0) : NULL;
    if (r->generation != generation) {
        if (r->type == AHL_BT_GATT_SUBSCRIBE && r->write && v != NULL && owned()) call_quietly(r->path, GATT_CHARACTERISTIC, "StopNotify", NULL);
        return;
    }
    struct reading* reading_now = r->type == AHL_BT_GATT_READ ? g_hash_table_lookup(reading, r->path) : NULL;
    if (reading_now != NULL) {
        if (reading_now->held != NULL && (value == NULL || !g_variant_equal(reading_now->held, value))) send_value(r->path, reading_now->held);
        g_clear_pointer(&reading_now->held, g_variant_unref);
        if (--reading_now->count == 0) g_hash_table_remove(reading, r->path);
    }
    if (r->type == AHL_BT_GATT_SUBSCRIBE && r->write) {   /* StartNotify; "InProgress": BlueZ notifies this client already */
        g_autofree gchar* remote = error != NULL ? g_dbus_error_get_remote_error(error) : NULL;
        if (v != NULL || g_strcmp0(remote, SERVICE ".Error.InProgress") == 0) { g_hash_table_add(subscribed, g_strdup(r->path)); g_clear_error(&error); }
    }
    if (error != NULL && (!owned() || adapter_path == NULL)) { reply(r->type, r->seq, -ENETDOWN); return; }
    if (error != NULL) fprintf(stderr, "ahl_bluetooth: request %u %s: %s\n", r->type, r->path, error->message);
    reply_att(r, att_status(error, r->write), value);
}

static void on_connect(GObject* source, GAsyncResult* result, gpointer data) {
    g_autoptr(Request) r = data;
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) v = g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), result, &error);
    /* a link nobody waits for any more (the session ended, or it asked for AHL_BT_DISCONNECT meanwhile) is closed again */
    if (r->generation != generation || !g_hash_table_remove(connecting, r->path)) {
        if (v != NULL) call_quietly(r->path, DEVICE, "Disconnect", NULL);
        if (r->generation == generation) reply(r->type, r->seq, -ECANCELED);
        return;
    }
    if (v == NULL) fprintf(stderr, "ahl_bluetooth: Connect %s: %s\n", r->path, error->message);
    else g_hash_table_add(linked, g_strdup(r->path));
    reply(r->type, r->seq, v != NULL ? 0 : status_of(error));
}

static void on_pair(GObject* source, GAsyncResult* result, gpointer data) {
    g_autoptr(Request) r = data;
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) v = g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), result, &error);
    g_autoptr(GDBusObject) device = g_dbus_object_manager_get_object(manager, r->path);
    g_autofree gchar* address = device != NULL ? address_text(device) : NULL;
    if (g_strcmp0(pairing, r->path) == 0) g_clear_pointer(&pairing, g_free);
    if (v == NULL) fprintf(stderr, "ahl_bluetooth: Pair %s: %s\n", r->path, error->message);
    else if (address != NULL) {   /* this world's pairing, whatever became of its session */
        fprintf(stderr, "ahl_bluetooth: paired with %s\n", address);
        g_hash_table_add(bonds, g_steal_pointer(&address));
        bonds_save();
    }
    if (r->generation == generation) reply(r->type, r->seq, v != NULL ? 0 : status_of(error));
}

static void on_remove(GObject* source, GAsyncResult* result, gpointer data) {
    g_autoptr(Request) r = data;
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) v = g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), result, &error);
    if (v == NULL) fprintf(stderr, "ahl_bluetooth: RemoveDevice %s: %s\n", r->path, error->message);
    else bonds_prune();
    if (r->generation == generation) reply(r->type, r->seq, v != NULL ? 0 : status_of(error));
}

/* ---- what the world offers at BlueZ: RFCOMM profiles, advertisements, GATT services. Each is an object of this process
 * on the bus that BlueZ calls; only BlueZ's calls are taken. */
#define OWN_PATH "/io/github/jimbambuli/ahl"
#define PROFILE_MANAGER SERVICE ".ProfileManager1"
#define GATT_MANAGER SERVICE ".GattManager1"
#define UUID_CONFIGURATION "00002902-0000-1000-8000-00805f9b34fb"   /* client characteristic configuration */

/* a request's body, read field by field; bad: a field was not there */
struct reader { const uint8_t* p; uint32_t left; bool bad; };

static const uint8_t* get(struct reader* r, uint32_t n) {
    static const uint8_t zero[16];
    if (r->bad || n > r->left) { r->bad = true; return zero; }
    const uint8_t* p = r->p;
    r->p += n; r->left -= n;
    return p;
}
static uint8_t get_u8(struct reader* r) { return get(r, 1)[0]; }
static uint16_t get_u16(struct reader* r) { const uint8_t* p = get(r, 2); return (uint16_t)(p[0] | p[1] << 8); }
static uint32_t get_u32(struct reader* r) { const uint8_t* p = get(r, 4); return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }
static gchar* get_uuid(struct reader* r) {
    const uint8_t* u = get(r, 16);
    return g_strdup_printf("%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x", u[0], u[1], u[2], u[3], u[4], u[5], u[6], u[7], u[8], u[9],
                           u[10], u[11], u[12], u[13], u[14], u[15]);
}
static GVariant* get_bytes(struct reader* r) {
    const uint16_t n = get_u16(r);
    return g_variant_new_fixed_array(G_VARIANT_TYPE_BYTE, get(r, n), r->bad ? 0 : n, 1);
}
static gchar* get_string(struct reader* r) { const uint16_t n = get_u16(r); return g_strndup((const char*)get(r, n), r->bad ? 0 : n); }
/* the object path of the device a body names next (address, type) */
static gchar* get_device(struct reader* r) {
    const uint8_t* a = get(r, 7);
    g_autofree gchar* address = g_strdup_printf("%02X:%02X:%02X:%02X:%02X:%02X", a[0], a[1], a[2], a[3], a[4], a[5]);
    return device_path(address);
}

/* the address of a device BlueZ names by its object path: the device's if BlueZ shows it, else the path's */
static void put_path_address(struct message* m, const char* path) {
    g_autoptr(GDBusObject) device = g_dbus_object_manager_get_object(manager, path);
    if (device != NULL && has_interface(device, DEVICE)) { put_device_address(m, device); return; }
    const char* name = strrchr(path, '/');
    g_autofree gchar* address = g_strdelimit(g_strdup(name != NULL && g_str_has_prefix(name, "/dev_") ? name + 5 : ""), "_", ':');
    put_address(m, address, AHL_BT_ADDRESS_BREDR);
}

static bool from_bluez(GDBusMethodInvocation* invocation) {
    g_autofree gchar* owner = g_dbus_object_manager_client_get_name_owner(G_DBUS_OBJECT_MANAGER_CLIENT(manager));
    if (g_strcmp0(owner, g_dbus_method_invocation_get_sender(invocation)) == 0) return true;
    g_dbus_method_invocation_return_dbus_error(invocation, SERVICE ".Error.NotPermitted", "not BlueZ");
    return false;
}

/* An object of this process on the bus: one interface with the methods given and the properties of a dictionary, as
 * BlueZ reads them (an object has only the properties it means to have, so its description is made for it) */
typedef struct {
    gchar* path;
    gchar* interface;
    GVariant* properties;   /* a{sv} */
    GDBusNodeInfo* info;
    guint registration;
    GDBusInterfaceMethodCallFunc call;
    gpointer data;   /* call's */
} Exported;

static void exported_call(GDBusConnection* c, const gchar* sender, const gchar* path, const gchar* interface, const gchar* method, GVariant* parameters,
                          GDBusMethodInvocation* invocation, gpointer data) {
    const Exported* e = data;
    e->call(c, sender, path, interface, method, parameters, invocation, e->data);
}

static GVariant* exported_property(GDBusConnection* c, const gchar* sender, const gchar* path, const gchar* interface, const gchar* name, GError** error,
                                   gpointer data) {
    const Exported* e = data;
    GVariant* v = g_variant_lookup_value(e->properties, name, NULL);
    if (v == NULL) g_set_error(error, G_DBUS_ERROR, G_DBUS_ERROR_UNKNOWN_PROPERTY, "no property %s", name);
    return v;
}

/* properties: a floating a{sv}; call: its methods (NULL: none). NULL: not exported */
static Exported* export_object(const char* path, const char* interface, const char* methods, GVariant* properties, GDBusInterfaceMethodCallFunc call,
                               gpointer data) {
    const GDBusInterfaceVTable vtable = {.method_call = exported_call, .get_property = exported_property};   /* copied by GIO */
    Exported* e = g_new0(Exported, 1);
    e->call = call;
    e->data = data;
    e->path = g_strdup(path);
    e->interface = g_strdup(interface);
    e->properties = g_variant_ref_sink(properties);
    g_autoptr(GString) xml = g_string_new(NULL);
    g_string_append_printf(xml, "<node><interface name='%s'>%s", interface, methods);
    GVariantIter i;
    const gchar* name;
    GVariant* value;
    g_variant_iter_init(&i, e->properties);
    while (g_variant_iter_next(&i, "{&sv}", &name, &value)) {
        g_string_append_printf(xml, "<property name='%s' type='%s' access='read'/>", name, g_variant_get_type_string(value));
        g_variant_unref(value);
    }
    g_string_append(xml, "</interface></node>");
    g_autoptr(GError) error = NULL;
    e->info = g_dbus_node_info_new_for_xml(xml->str, &error);
    if (e->info != NULL) e->registration = g_dbus_connection_register_object(connection(), path, e->info->interfaces[0], &vtable, e, NULL, &error);
    if (e->registration != 0) return e;
    fprintf(stderr, "ahl_bluetooth: %s: %s\n", path, error->message);
    g_variant_unref(e->properties); g_clear_pointer(&e->info, g_dbus_node_info_unref); g_free(e->path); g_free(e->interface); g_free(e);
    return NULL;
}

static void unexport(Exported* e) {
    if (e == NULL) return;
    g_dbus_connection_unregister_object(connection(), e->registration);
    g_variant_unref(e->properties); g_dbus_node_info_unref(e->info); g_free(e->path); g_free(e->interface); g_free(e);
}

/* -- RFCOMM by a service's UUID: org.bluez.Profile1 */
typedef struct { uint32_t id; gchar* uuid; Exported* object; } Profile;
static GHashTable* profiles;   /* the session's: number -> Profile */

static void profile_free(gpointer data) { Profile* p = data; unexport(p->object); g_free(p->uuid); g_free(p); }

static void on_profile_call(GDBusConnection* c, const gchar* sender, const gchar* path, const gchar* interface, const gchar* method, GVariant* parameters,
                            GDBusMethodInvocation* invocation, gpointer data) {
    if (!from_bluez(invocation)) return;
    const uint32_t id = GPOINTER_TO_UINT(data);
    struct message m;
    message_begin(&m);
    put_u32(&m, id);
    if (strcmp(method, "Release") == 0) {
        g_hash_table_remove(profiles, GUINT_TO_POINTER(id));
        send_message(&m, AHL_BT_PROFILE_RELEASED, 0, 0);
    } else if (strcmp(method, "RequestDisconnection") == 0) {
        const gchar* device;
        g_variant_get(parameters, "(&o)", &device);
        put_path_address(&m, device);
        send_message(&m, AHL_BT_PROFILE_DISCONNECT, 0, 0);
    } else {   /* NewConnection */
        const gchar* device;
        gint32 index;
        g_variant_get(parameters, "(&oh@a{sv})", &device, &index, NULL);
        GUnixFDList* list = g_dbus_message_get_unix_fd_list(g_dbus_method_invocation_get_message(invocation));
        const int32_t fd = list != NULL ? g_unix_fd_list_get(list, index, NULL) : -1;
        if (fd < 0) { g_dbus_method_invocation_return_dbus_error(invocation, SERVICE ".Error.Rejected", "no socket"); return; }
        fprintf(stderr, "ahl_bluetooth: profile %u: a connection with %s\n", id, device);
        put_path_address(&m, device);
        send_message_fd(&m, AHL_BT_PROFILE_CONNECTION, 0, 0, fd);
        close(fd);
    }
    g_dbus_method_invocation_return_value(invocation, NULL);
}

/* -- an advertisement: org.bluez.LEAdvertisement1 */
typedef struct { uint32_t id; Exported* object; } Advertisement;
static GHashTable* advertisements;   /* the session's: number -> Advertisement */

static void advertisement_free(gpointer data) { Advertisement* a = data; unexport(a->object); g_free(a); }

static void on_advertisement_call(GDBusConnection* c, const gchar* sender, const gchar* path, const gchar* interface, const gchar* method,
                                  GVariant* parameters, GDBusMethodInvocation* invocation, gpointer data) {
    if (!from_bluez(invocation)) return;
    const uint32_t id = GPOINTER_TO_UINT(data);   /* Release */
    struct message m;
    message_begin(&m);
    put_u32(&m, id);
    g_hash_table_remove(advertisements, GUINT_TO_POINTER(id));
    send_message(&m, AHL_BT_ADVERTISE_RELEASED, 0, 0);
    g_dbus_method_invocation_return_value(invocation, NULL);
}

/* AD structures by type, as BlueZ takes them (Data, ScanResponseData); NULL: a type twice */
static GVariant* get_data(struct reader* r) {
    GVariantBuilder b;
    bool seen[256] = {false}, twice = false;
    g_variant_builder_init(&b, G_VARIANT_TYPE("a{yv}"));
    for (uint16_t n = get_u16(r); n > 0 && !r->bad; n--) {
        const uint8_t type = get_u8(r);
        twice |= seen[type];
        seen[type] = true;
        g_variant_builder_add(&b, "{yv}", type, get_bytes(r));
    }
    GVariant* v = g_variant_builder_end(&b);
    if (!twice) return v;
    g_variant_unref(g_variant_ref_sink(v));
    return NULL;
}

/* the properties of the advertisement a body describes after its number; NULL: no such body */
static GVariant* advertisement_properties(struct reader* r) {
    static const char* const phys[] = {[AHL_BT_PHY_1M] = "1M", [AHL_BT_PHY_2M] = "2M", [AHL_BT_PHY_CODED] = "Coded"};
    GVariantBuilder b, list;
    g_variant_builder_init(&b, G_VARIANT_TYPE_VARDICT);
    const uint8_t flags = get_u8(r);
    const uint16_t timeout = get_u16(r);
    const uint32_t shortest = get_u32(r), longest = get_u32(r);
    const int16_t power = (int16_t)get_u16(r);
    const uint8_t phy = get_u8(r);
    g_variant_builder_add(&b, "{sv}", "Type", g_variant_new_string(flags & AHL_BT_ADVERTISE_CONNECTABLE ? "peripheral" : "broadcast"));
    g_variant_builder_add(&b, "{sv}", "Discoverable", g_variant_new_boolean((flags & AHL_BT_ADVERTISE_DISCOVERABLE) != 0));
    g_variant_builder_init(&list, G_VARIANT_TYPE_STRING_ARRAY);
    if (flags & AHL_BT_ADVERTISE_NAME) g_variant_builder_add(&list, "s", "local-name");
    if (flags & AHL_BT_ADVERTISE_TX_POWER) g_variant_builder_add(&list, "s", "tx-power");
    g_variant_builder_add(&b, "{sv}", "Includes", g_variant_builder_end(&list));
    if (timeout != 0) g_variant_builder_add(&b, "{sv}", "Timeout", g_variant_new_uint16(timeout));
    if (shortest != 0) g_variant_builder_add(&b, "{sv}", "MinInterval", g_variant_new_uint32(shortest));
    if (longest != 0) g_variant_builder_add(&b, "{sv}", "MaxInterval", g_variant_new_uint32(longest));
    if (power != AHL_BT_NONE) g_variant_builder_add(&b, "{sv}", "TxPower", g_variant_new_int16(power));
    if (phy < G_N_ELEMENTS(phys) && phys[phy] != NULL) g_variant_builder_add(&b, "{sv}", "SecondaryChannel", g_variant_new_string(phys[phy]));
    for (uint32_t k = 0; k < 2; k++) {   /* the services, the solicited services */
        g_variant_builder_init(&list, G_VARIANT_TYPE_STRING_ARRAY);
        for (uint16_t n = get_u16(r); n > 0 && !r->bad; n--) { g_autofree gchar* uuid = get_uuid(r); g_variant_builder_add(&list, "s", uuid); }
        g_variant_builder_add(&b, "{sv}", k == 0 ? "ServiceUUIDs" : "SolicitUUIDs", g_variant_builder_end(&list));
    }
    g_variant_builder_init(&list, G_VARIANT_TYPE("a{qv}"));
    for (uint16_t n = get_u16(r); n > 0 && !r->bad; n--) { const uint16_t id = get_u16(r); g_variant_builder_add(&list, "{qv}", id, get_bytes(r)); }
    g_variant_builder_add(&b, "{sv}", "ManufacturerData", g_variant_builder_end(&list));
    g_variant_builder_init(&list, G_VARIANT_TYPE("a{sv}"));
    for (uint16_t n = get_u16(r); n > 0 && !r->bad; n--) { g_autofree gchar* uuid = get_uuid(r); g_variant_builder_add(&list, "{sv}", uuid, get_bytes(r)); }
    g_variant_builder_add(&b, "{sv}", "ServiceData", g_variant_builder_end(&list));
    GVariant* data = get_data(r), *scan = get_data(r);
    if (data != NULL) g_variant_builder_add(&b, "{sv}", "Data", data);
    if (scan != NULL) g_variant_builder_add(&b, "{sv}", "ScanResponseData", scan);
    GVariant* properties = g_variant_builder_end(&b);
    if (data != NULL && scan != NULL && !r->bad && r->left == 0) return properties;
    g_variant_unref(g_variant_ref_sink(properties));
    return NULL;
}

/* -- a GATT service: an application of its own at org.bluez.GattManager1 */
typedef struct Application Application;
typedef struct {
    Application* application;
    uint16_t id;
    Exported* object;
    GHashTable* subscribers;   /* a characteristic's: device (object path) -> Subscriber */
} Attribute;
struct Application { uint32_t id; gchar* root; guint manager; GPtrArray* attributes; };
typedef struct { Attribute* attribute; gchar* device; int32_t fd; guint source; } Subscriber;
/* a device's read or write BlueZ waits for the answer to */
typedef struct { uint32_t application; GDBusMethodInvocation* invocation; bool read; } ServerRequest;

static GHashTable* applications;      /* the session's: number -> Application */
static GHashTable* served;            /* the attributes of them: id -> Attribute */
static GHashTable* server_requests;   /* number -> ServerRequest */
static uint32_t server_request;

static void tell_subscribed(const Subscriber* s, bool enable, uint16_t mtu) {
    struct message m;
    message_begin(&m);
    put_u16(&m, s->attribute->id);
    put_path_address(&m, s->device);
    put_u8(&m, enable);
    put_u16(&m, mtu);
    send_message(&m, AHL_BT_GATT_SERVER_SUBSCRIBED, 0, 0);
}

static void subscriber_free(gpointer data) {
    Subscriber* s = data;
    g_source_remove(s->source);
    close(s->fd);
    g_free(s->device); g_free(s);
}

/* BlueZ closed its end: the device subscribes no more */
static gboolean on_unsubscribed(gint fd, GIOCondition condition, gpointer data) {
    Subscriber* s = data;
    if (session) tell_subscribed(s, false, 0);
    g_hash_table_remove(s->attribute->subscribers, s->device);
    return G_SOURCE_CONTINUE;   /* removed with the subscriber */
}

static void attribute_free(gpointer data) {
    Attribute* a = data;
    g_hash_table_remove(served, GUINT_TO_POINTER(a->id));
    g_clear_pointer(&a->subscribers, g_hash_table_unref);
    unexport(a->object);
    g_free(a);
}

static void server_request_free(gpointer data) {
    ServerRequest* r = data;
    g_dbus_method_invocation_return_dbus_error(r->invocation, SERVICE ".Error.Failed", "not answered");
    g_free(r);
}

static gboolean of_application(gpointer key, gpointer value, gpointer data) { return ((ServerRequest*)value)->application == GPOINTER_TO_UINT(data); }

static void application_free(gpointer data) {
    Application* a = data;
    g_hash_table_foreach_remove(server_requests, of_application, GUINT_TO_POINTER(a->id));
    g_ptr_array_unref(a->attributes);
    if (a->manager != 0) g_dbus_connection_unregister_object(connection(), a->manager);
    g_free(a->root); g_free(a);
}

/* org.freedesktop.DBus.ObjectManager of an application: BlueZ reads its service from it */
static void on_application_call(GDBusConnection* c, const gchar* sender, const gchar* path, const gchar* interface, const gchar* method, GVariant* parameters,
                                GDBusMethodInvocation* invocation, gpointer data) {
    const Application* a = data;
    GVariantBuilder objects;
    g_variant_builder_init(&objects, G_VARIANT_TYPE("a{oa{sa{sv}}}"));
    for (uint32_t i = 0; i < a->attributes->len; i++) {
        const Exported* e = ((Attribute*)g_ptr_array_index(a->attributes, i))->object;
        GVariantBuilder interfaces;
        g_variant_builder_init(&interfaces, G_VARIANT_TYPE("a{sa{sv}}"));
        g_variant_builder_add(&interfaces, "{s@a{sv}}", e->interface, e->properties);
        g_variant_builder_add(&objects, "{oa{sa{sv}}}", e->path, &interfaces);
    }
    g_dbus_method_invocation_return_value(invocation, g_variant_new("(a{oa{sa{sv}}})", &objects));
}

static void on_attribute_call(GDBusConnection* c, const gchar* sender, const gchar* path, const gchar* interface, const gchar* method, GVariant* parameters,
                              GDBusMethodInvocation* invocation, gpointer data) {
    if (!from_bluez(invocation)) return;
    Attribute* a = data;
    const bool read = strcmp(method, "ReadValue") == 0, write = strcmp(method, "WriteValue") == 0;
    if (!read && !write && strcmp(method, "AcquireNotify") != 0) {   /* StartNotify, StopNotify: notifications go through AcquireNotify alone */
        g_dbus_method_invocation_return_dbus_error(invocation, SERVICE ".Error.NotSupported", method);
        return;
    }
    g_autoptr(GVariant) options = g_variant_get_child_value(parameters, write ? 1 : 0);
    const gchar* device = NULL;
    guint16 offset = 0, mtu = 0;
    g_variant_lookup(options, "device", "&o", &device);
    g_variant_lookup(options, "offset", "q", &offset);
    g_variant_lookup(options, "mtu", "q", &mtu);
    if (device == NULL || !session) { g_dbus_method_invocation_return_dbus_error(invocation, SERVICE ".Error.Failed", "no device"); return; }
    if (!read && !write) {
        int32_t sv[2];
        if (g_hash_table_contains(a->subscribers, device) || socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sv) != 0) {
            g_dbus_method_invocation_return_dbus_error(invocation, SERVICE ".Error.Failed", "no socket");
            return;
        }
        fcntl(sv[0], F_SETFL, O_NONBLOCK);   /* a device that does not take its notifications does not hold the helper */
        Subscriber* s = g_new0(Subscriber, 1);
        *s = (Subscriber){.attribute = a, .device = g_strdup(device), .fd = sv[0]};
        s->source = g_unix_fd_add(sv[0], G_IO_HUP | G_IO_ERR, on_unsubscribed, s);
        g_hash_table_insert(a->subscribers, s->device, s);
        g_autoptr(GUnixFDList) list = g_unix_fd_list_new_from_array(&sv[1], 1);   /* takes the descriptor */
        g_dbus_method_invocation_return_value_with_unix_fd_list(invocation, g_variant_new("(hq)", 0, mtu), list);
        tell_subscribed(s, true, mtu);
        return;
    }
    static struct message m;
    ServerRequest* r = g_new0(ServerRequest, 1);
    *r = (ServerRequest){.application = a->application->id, .invocation = invocation, .read = read};
    if (++server_request == 0) server_request = 1;
    g_hash_table_insert(server_requests, GUINT_TO_POINTER(server_request), r);
    message_begin(&m);
    put_u32(&m, server_request);
    put_u16(&m, a->id);
    put_path_address(&m, device);
    put_u16(&m, offset);
    put_u16(&m, mtu);
    if (write) {
        g_autoptr(GVariant) value = g_variant_get_child_value(parameters, 0);
        gsize n;
        const void* p = g_variant_get_fixed_array(value, &n, 1);
        put_bytes(&m, p, n);
    }
    send_message(&m, read ? AHL_BT_GATT_SERVER_READ : AHL_BT_GATT_SERVER_WRITE, 0, 0);
}

/* the answer to a device's read or write as BlueZ takes it (gatt-database.c dbus_error_to_att_ecode) */
static void server_respond(ServerRequest* r, uint8_t status, GVariant* value) {
    static const struct { uint8_t status; const char* name; } errors[] = {
        {0x02, "NotPermitted"}, {0x03, "NotPermitted"}, {0x06, "NotSupported"}, {0x07, "InvalidOffset"}, {0x08, "NotAuthorized"}, {0x0d, "InvalidValueLength"}};
    GDBusMethodInvocation* invocation = r->invocation;
    const bool read = r->read;
    g_free(r);
    if (status == 0) {
        if (read) g_dbus_method_invocation_return_value(invocation, g_variant_new("(@ay)", value));
        else { g_variant_unref(g_variant_ref_sink(value)); g_dbus_method_invocation_return_value(invocation, NULL); }
        return;
    }
    g_variant_unref(g_variant_ref_sink(value));
    for (uint32_t i = 0; i < G_N_ELEMENTS(errors); i++) {
        if (errors[i].status != status) continue;
        g_autofree gchar* name = g_strconcat(SERVICE ".Error.", errors[i].name, NULL);
        g_dbus_method_invocation_return_dbus_error(invocation, name, errors[i].name);
        return;
    }
    g_autofree gchar* code = g_strdup_printf("0x%02x", status);
    g_dbus_method_invocation_return_dbus_error(invocation, status >= 0x80 && status <= 0x9f ? SERVICE ".Error.Failed" : SERVICE ".Error.Rejected", code);
}

/* an attribute's flags as BlueZ names them, of its properties (a characteristic's) and permissions */
static GVariant* attribute_flags(uint16_t properties, uint16_t permissions, bool characteristic) {
    GVariantBuilder b;
    g_variant_builder_init(&b, G_VARIANT_TYPE_STRING_ARRAY);
    const char* read = permissions & AHL_BT_PERMISSION_READ_ENCRYPTED_MITM ? "encrypt-authenticated-read" : permissions & AHL_BT_PERMISSION_READ_ENCRYPTED ? "encrypt-read"
                       : permissions & AHL_BT_PERMISSION_READ ? "read" : NULL;
    const char* write = permissions & AHL_BT_PERMISSION_WRITE_ENCRYPTED_MITM ? "encrypt-authenticated-write" : permissions & AHL_BT_PERMISSION_WRITE_ENCRYPTED ? "encrypt-write"
                        : permissions & AHL_BT_PERMISSION_WRITE ? "write" : NULL;
    if (read != NULL && (!characteristic || properties & AHL_BT_PROPERTY_READ)) g_variant_builder_add(&b, "s", read);
    if (write != NULL && (!characteristic || properties & AHL_BT_PROPERTY_WRITE)) g_variant_builder_add(&b, "s", write);
    if (characteristic) {
        if (write != NULL && properties & AHL_BT_PROPERTY_WRITE_WITHOUT_RESPONSE) g_variant_builder_add(&b, "s", "write-without-response");
        if (write != NULL && properties & AHL_BT_PROPERTY_SIGNED_WRITE) g_variant_builder_add(&b, "s", "authenticated-signed-writes");
        if (properties & AHL_BT_PROPERTY_BROADCAST) g_variant_builder_add(&b, "s", "broadcast");
        if (properties & AHL_BT_PROPERTY_NOTIFY) g_variant_builder_add(&b, "s", "notify");
        if (properties & AHL_BT_PROPERTY_INDICATE) g_variant_builder_add(&b, "s", "indicate");
    }
    return g_variant_builder_end(&b);
}

/* The application a body describes after its number: its objects on the bus. NULL: no such body */
static Application* application_new(uint32_t id, struct reader* r) {
    static const char* const om = "<node><interface name='org.freedesktop.DBus.ObjectManager'><method name='GetManagedObjects'>"
                                  "<arg type='a{oa{sa{sv}}}' direction='out'/></method></interface></node>";
    static const char* const value_methods = "<method name='ReadValue'><arg type='a{sv}' direction='in'/><arg type='ay' direction='out'/></method>"
                                             "<method name='WriteValue'><arg type='ay' direction='in'/><arg type='a{sv}' direction='in'/></method>";
    static const char* const notify_methods = "<method name='AcquireNotify'><arg type='a{sv}' direction='in'/><arg type='h' direction='out'/>"
                                              "<arg type='q' direction='out'/></method><method name='StartNotify'/><method name='StopNotify'/>";
    static GDBusNodeInfo* om_info;
    static const GDBusInterfaceVTable om_vtable = {.method_call = on_application_call};
    if (om_info == NULL) om_info = g_dbus_node_info_new_for_xml(om, NULL);
    Application* a = g_new0(Application, 1);
    *a = (Application){.id = id, .root = g_strdup_printf(OWN_PATH "/gatt%u", id), .attributes = g_ptr_array_new_with_free_func(attribute_free)};
    g_autofree gchar* service = g_strdup_printf("%s/service", a->root);
    g_autofree gchar* characteristic = NULL;
    bool ok = true;
    for (uint16_t n = get_u16(r); n > 0 && ok && !r->bad; n--) {
        const uint16_t attribute = get_u16(r);
        const uint8_t kind = get_u8(r);
        g_autofree gchar* uuid = get_uuid(r);
        const uint16_t flags = get_u16(r), permissions = get_u16(r);
        const bool first = a->attributes->len == 0;
        if (r->bad || first != (kind == AHL_BT_SERVICE) || (kind == AHL_BT_DESCRIPTOR && characteristic == NULL) || kind < AHL_BT_SERVICE || kind > AHL_BT_DESCRIPTOR ||
            g_hash_table_contains(served, GUINT_TO_POINTER(attribute))) { ok = false; break; }
        if (kind == AHL_BT_DESCRIPTOR && strcmp(uuid, UUID_CONFIGURATION) == 0) continue;   /* BlueZ's own */
        Attribute* x = g_new0(Attribute, 1);
        *x = (Attribute){.application = a, .id = attribute};
        GVariantBuilder b;
        g_variant_builder_init(&b, G_VARIANT_TYPE_VARDICT);
        g_variant_builder_add(&b, "{sv}", "UUID", g_variant_new_string(uuid));
        if (kind == AHL_BT_SERVICE) {
            g_variant_builder_add(&b, "{sv}", "Primary", g_variant_new_boolean(flags & 1));
            x->object = export_object(service, GATT_SERVICE, "", g_variant_builder_end(&b), NULL, NULL);
        } else if (kind == AHL_BT_CHARACTERISTIC) {
            const bool notifies = (flags & (AHL_BT_PROPERTY_NOTIFY | AHL_BT_PROPERTY_INDICATE)) != 0;
            g_free(characteristic);
            characteristic = g_strdup_printf("%s/char%04x", service, attribute);
            g_variant_builder_add(&b, "{sv}", "Service", g_variant_new_object_path(service));
            g_variant_builder_add(&b, "{sv}", "Flags", attribute_flags(flags, permissions, true));
            if (notifies) g_variant_builder_add(&b, "{sv}", "NotifyAcquired", g_variant_new_boolean(FALSE));
            g_autofree gchar* methods = g_strconcat(value_methods, notifies ? notify_methods : "", NULL);
            x->subscribers = g_hash_table_new_full(g_str_hash, g_str_equal, NULL, subscriber_free);
            x->object = export_object(characteristic, GATT_CHARACTERISTIC, methods, g_variant_builder_end(&b), on_attribute_call, x);
        } else {
            g_autofree gchar* path = g_strdup_printf("%s/desc%04x", characteristic, attribute);
            g_variant_builder_add(&b, "{sv}", "Characteristic", g_variant_new_object_path(characteristic));
            g_variant_builder_add(&b, "{sv}", "Flags", attribute_flags(0, permissions, false));
            x->object = export_object(path, GATT_DESCRIPTOR, value_methods, g_variant_builder_end(&b), on_attribute_call, x);
        }
        if (x->object == NULL) { g_clear_pointer(&x->subscribers, g_hash_table_unref); g_free(x); ok = false; break; }
        g_hash_table_insert(served, GUINT_TO_POINTER(attribute), x);
        g_ptr_array_add(a->attributes, x);
    }
    if (ok && !r->bad && r->left == 0 && a->attributes->len > 0)
        a->manager = g_dbus_connection_register_object(connection(), a->root, om_info->interfaces[0], &om_vtable, a, NULL, NULL);
    if (a->manager != 0) return a;
    application_free(a);
    return NULL;
}

/* BlueZ answered the registration of a profile, an advertisement or an application: one it refused is none */
static void on_registered(GObject* source, GAsyncResult* result, gpointer data) {
    g_autoptr(Request) r = data;
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) v = g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), result, &error);
    if (r->generation != generation) return;   /* the session's end unregistered it */
    int32_t status = v != NULL ? 0 : status_of(error);
    if (v == NULL) {
        fprintf(stderr, "ahl_bluetooth: request %u %s: %s\n", r->type, r->path, error->message);
        if (r->type == AHL_BT_ADVERTISE_REGISTER && status == -EPERM) status = -EUSERS;   /* "Maximum advertisements reached" */
        g_hash_table_remove(r->type == AHL_BT_PROFILE_REGISTER ? profiles : r->type == AHL_BT_ADVERTISE_REGISTER ? advertisements : applications,
                            GUINT_TO_POINTER(r->number));
    }
    reply(r->type, r->seq, status);
}

/* a request for what the world offers; the body after its first number */
static void offer(uint32_t type, uint32_t seq, uint32_t number, struct reader* r) {
    static const char* const profile_methods = "<method name='Release'/><method name='NewConnection'><arg type='o' direction='in'/><arg type='h' direction='in'/>"
                                               "<arg type='a{sv}' direction='in'/></method><method name='RequestDisconnection'><arg type='o' direction='in'/></method>";
    const gpointer key = GUINT_TO_POINTER(number);
    GVariantBuilder options;
    g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
    switch (type) {
        case AHL_BT_PROFILE_REGISTER: {
            g_autofree gchar* uuid = get_uuid(r);
            const uint8_t role = get_u8(r), authentication = get_u8(r);
            g_autofree gchar* name = get_string(r);
            g_autofree gchar* path = g_strdup_printf(OWN_PATH "/profile%u", number);
            if (r->bad || r->left != 0 || role > AHL_BT_ROLE_SERVER) { reply(type, seq, -EINVAL); break; }
            if (g_hash_table_contains(profiles, key)) { reply(type, seq, -EEXIST); break; }
            Profile* p = g_new0(Profile, 1);
            *p = (Profile){.id = number, .uuid = g_strdup(uuid)};
            p->object = export_object(path, SERVICE ".Profile1", profile_methods, g_variant_new("a{sv}", NULL), on_profile_call, key);
            if (p->object == NULL) { profile_free(p); reply(type, seq, -EIO); break; }
            g_hash_table_insert(profiles, key, p);
            g_variant_builder_add(&options, "{sv}", "Role", g_variant_new_string(role == AHL_BT_ROLE_SERVER ? "server" : "client"));
            g_variant_builder_add(&options, "{sv}", "RequireAuthentication", g_variant_new_boolean(authentication != 0));
            g_variant_builder_add(&options, "{sv}", "RequireAuthorization", g_variant_new_boolean(FALSE));
            g_variant_builder_add(&options, "{sv}", "AutoConnect", g_variant_new_boolean(FALSE));
            if (role == AHL_BT_ROLE_SERVER) {   /* a channel of BlueZ's choice (profile.c: 0 is BTD_PROFILE_CHAN_AUTO; without it no server) */
                g_variant_builder_add(&options, "{sv}", "Channel", g_variant_new_uint16(0));
                if (name[0] != '\0') g_variant_builder_add(&options, "{sv}", "Name", g_variant_new_string(name));
            }
            call(SERVICE_PATH, PROFILE_MANAGER, "RegisterProfile", g_variant_new("(osa{sv})", path, uuid, &options), on_registered, type, seq)->number = number;
            return;
        }
        case AHL_BT_PROFILE_UNREGISTER: {
            const Profile* p = g_hash_table_lookup(profiles, key);
            if (p == NULL) { reply(type, seq, -ENOENT); break; }
            call(SERVICE_PATH, PROFILE_MANAGER, "UnregisterProfile", g_variant_new("(o)", p->object->path), on_done, type, seq);
            g_hash_table_remove(profiles, key);
            break;
        }
        case AHL_BT_PROFILE_CONNECT: {
            const Profile* p = g_hash_table_lookup(profiles, key);
            g_autofree gchar* device = get_device(r);
            g_autoptr(GDBusObject) object = r->bad ? NULL : g_dbus_object_manager_get_object(manager, device);
            if (p == NULL || object == NULL || !has_interface(object, DEVICE)) { reply(type, seq, r->bad ? -EINVAL : -ENOENT); break; }
            call_for(device, DEVICE, "ConnectProfile", g_variant_new("(s)", p->uuid), on_done, type, seq, true);
            break;
        }
        case AHL_BT_ADVERTISE_REGISTER: {
            g_autofree gchar* path = g_strdup_printf(OWN_PATH "/advertisement%u", number);
            GVariant* properties = advertisement_properties(r);
            if (properties == NULL) { reply(type, seq, -EINVAL); break; }
            if (g_hash_table_contains(advertisements, key)) { g_variant_unref(g_variant_ref_sink(properties)); reply(type, seq, -EEXIST); break; }
            Advertisement* a = g_new0(Advertisement, 1);
            a->id = number;
            a->object = export_object(path, SERVICE ".LEAdvertisement1", "<method name='Release'/>", properties, on_advertisement_call, key);
            if (a->object == NULL) { advertisement_free(a); reply(type, seq, -EIO); break; }
            g_hash_table_insert(advertisements, key, a);
            call(adapter_path, ADVERTISING, "RegisterAdvertisement", g_variant_new("(oa{sv})", path, &options), on_registered, type, seq)->number = number;
            return;
        }
        case AHL_BT_ADVERTISE_UNREGISTER: {
            const Advertisement* a = g_hash_table_lookup(advertisements, key);
            if (a == NULL) { reply(type, seq, -ENOENT); break; }
            call(adapter_path, ADVERTISING, "UnregisterAdvertisement", g_variant_new("(o)", a->object->path), on_done, type, seq);
            g_hash_table_remove(advertisements, key);
            break;
        }
        case AHL_BT_GATT_SERVER_ADD: {
            if (g_hash_table_contains(applications, key)) { reply(type, seq, -EEXIST); break; }
            Application* a = application_new(number, r);
            if (a == NULL) { reply(type, seq, -EINVAL); break; }
            g_hash_table_insert(applications, key, a);
            call(adapter_path, GATT_MANAGER, "RegisterApplication", g_variant_new("(oa{sv})", a->root, &options), on_registered, type, seq)->number = number;
            return;
        }
        case AHL_BT_GATT_SERVER_REMOVE: {
            const Application* a = g_hash_table_lookup(applications, key);
            if (a == NULL) { reply(type, seq, -ENOENT); break; }
            call(adapter_path, GATT_MANAGER, "UnregisterApplication", g_variant_new("(o)", a->root), on_done, type, seq);
            g_hash_table_remove(applications, key);
            break;
        }
        case AHL_BT_GATT_SERVER_RESPOND: {
            const uint8_t status = get_u8(r);
            GVariant* value = get_bytes(r);
            ServerRequest* request = NULL;
            if (r->bad || r->left != 0 || !g_hash_table_steal_extended(server_requests, key, NULL, (gpointer*)&request)) {
                g_variant_unref(g_variant_ref_sink(value));
                reply(type, seq, r->bad || r->left != 0 ? -EINVAL : -ENOENT);
                break;
            }
            server_respond(request, status, value);
            reply(type, seq, 0);
            break;
        }
    }
    g_variant_builder_clear(&options);
}

/* AHL_BT_GATT_SERVER_NOTIFY: the value to the device, through the socket BlueZ acquired for it */
static void server_notify(uint32_t seq, struct reader* r) {
    const Attribute* a = g_hash_table_lookup(served, GUINT_TO_POINTER((uint32_t)get_u16(r)));
    g_autofree gchar* device = get_device(r);
    const uint16_t n = get_u16(r);
    const uint8_t* value = get(r, n);
    if (r->bad || r->left != 0) { reply(AHL_BT_GATT_SERVER_NOTIFY, seq, -EINVAL); return; }
    const Subscriber* s = a != NULL && a->subscribers != NULL ? g_hash_table_lookup(a->subscribers, device) : NULL;
    if (s == NULL) { reply(AHL_BT_GATT_SERVER_NOTIFY, seq, -ENOTCONN); return; }
    reply(AHL_BT_GATT_SERVER_NOTIFY, seq, send(s->fd, value, n, MSG_NOSIGNAL) == (ssize_t)n ? 0 : -errno);
}

/* what the session offers at BlueZ ends */
static void withdraw(void) {
    GHashTableIter i;
    gpointer value;
    if (owned()) {
        g_hash_table_iter_init(&i, profiles);
        while (g_hash_table_iter_next(&i, NULL, &value))
            call_quietly(SERVICE_PATH, PROFILE_MANAGER, "UnregisterProfile", g_variant_new("(o)", ((Profile*)value)->object->path));
    }
    if (owned() && adapter_path != NULL) {
        g_hash_table_iter_init(&i, advertisements);
        while (g_hash_table_iter_next(&i, NULL, &value))
            call_quietly(adapter_path, ADVERTISING, "UnregisterAdvertisement", g_variant_new("(o)", ((Advertisement*)value)->object->path));
        g_hash_table_iter_init(&i, applications);
        while (g_hash_table_iter_next(&i, NULL, &value))
            call_quietly(adapter_path, GATT_MANAGER, "UnregisterApplication", g_variant_new("(o)", ((Application*)value)->root));
    }
    g_hash_table_remove_all(profiles); g_hash_table_remove_all(advertisements); g_hash_table_remove_all(applications);
}

/* what the session has at BlueZ besides its discovery ends: what it offers, its notifications, its pairing under way, its links */
static void release(bool wait) {
    GHashTableIter i;
    gpointer path;
    GHashTable* links[] = {connecting, linked};
    withdraw();
    if (owned() && adapter_path != NULL) {
        g_hash_table_iter_init(&i, subscribed);
        while (g_hash_table_iter_next(&i, &path, NULL)) call_quietly(path, GATT_CHARACTERISTIC, "StopNotify", NULL);
        if (pairing != NULL) call_quietly(pairing, DEVICE, "CancelPairing", NULL);
        for (uint32_t t = 0; t < G_N_ELEMENTS(links); t++) {
            g_hash_table_iter_init(&i, links[t]);
            while (g_hash_table_iter_next(&i, &path, NULL)) {
                fprintf(stderr, "ahl_bluetooth: disconnecting %s\n", (const char*)path);
                if (wait) { g_autoptr(GVariant) v = g_dbus_connection_call_sync(connection(), SERVICE, path, DEVICE, "Disconnect", NULL, NULL, G_DBUS_CALL_FLAGS_NO_AUTO_START, 2000, NULL, NULL); }
                else call_quietly(path, DEVICE, "Disconnect", NULL);
            }
        }
        if (wait) g_dbus_connection_flush_sync(connection(), NULL, NULL);
    }
    g_hash_table_remove_all(subscribed); g_hash_table_remove_all(reading); g_hash_table_remove_all(connecting); g_hash_table_remove_all(linked);
    g_clear_pointer(&pairing, g_free);
}

/* the session's end: its discovery ends (the desktop's own, and any other client's, goes on: BlueZ counts them per client),
 * and what else it has at BlueZ */
static void end_session(bool wait) {
    session = false;
    generation++;
    release(wait);
    if (!discovering || adapter_path == NULL || !owned()) { discovering = false; return; }
    discovering = false;
    GDBusConnection* c = connection();
    if (wait) {   /* the helper ends after it */
        g_autoptr(GVariant) v = g_dbus_connection_call_sync(c, SERVICE, adapter_path, ADAPTER, "StopDiscovery", NULL, NULL, G_DBUS_CALL_FLAGS_NO_AUTO_START, 2000, NULL, NULL);
    } else {
        g_dbus_connection_call(c, SERVICE, adapter_path, ADAPTER, "StopDiscovery", NULL, NULL, G_DBUS_CALL_FLAGS_NO_AUTO_START, -1, NULL, NULL, NULL);
    }
}

/* ---- BlueZ's changes */
/* The adapter as it is now: told as an event when it differs from what was told last (seq 0), or as the reply to the
 * request type (seq). An adapter that went takes the session's discovery, links and notifications with it. */
static void tell_adapter(uint32_t type, uint32_t seq) {
    static struct message last, m;
    g_autoptr(GDBusObject) adapter = find_adapter();
    const char* path = adapter != NULL ? g_dbus_object_get_object_path(adapter) : NULL;
    if (g_strcmp0(path, adapter_path) != 0) {
        discovering = false;
        g_free(adapter_path);
        adapter_path = NULL;
        if (linked != NULL) release(false);
        adapter_path = g_strdup(path);
        fprintf(stderr, "ahl_bluetooth: adapter %s\n", path != NULL ? path : "gone");
    }
    message_begin(&m);
    put_adapter(&m, adapter);
    if (seq == 0 && m.length == last.length &&
        memcmp(m.data + sizeof(struct ahl_bt_header), last.data + sizeof(struct ahl_bt_header), m.length - sizeof(struct ahl_bt_header)) == 0) return;
    send_message(&m, type, seq, 0);
    last = m;
}

/* a media transport came, went or changed: its device is told again */
static void transport_changed(GDBusObject* transport) {
    g_autoptr(GVariant) of = property(transport, MEDIA_TRANSPORT, "Device", G_VARIANT_TYPE_OBJECT_PATH);
    if (!session || of == NULL) return;
    g_autoptr(GDBusObject) device = g_dbus_object_manager_get_object(manager, g_variant_get_string(of, NULL));
    if (device != NULL && is_device(device)) send_device(device);
}

static void on_object_added(GDBusObjectManager* om, GDBusObject* object, gpointer data) {
    tell_adapter(AHL_BT_ADAPTER, 0);
    if (session && is_device(object)) send_device(object);
    transport_changed(object);
}

static void on_object_removed(GDBusObjectManager* om, GDBusObject* object, gpointer data) {
    const char* path = g_dbus_object_get_object_path(object);
    g_hash_table_remove(linked, path); g_hash_table_remove(connecting, path); g_hash_table_remove(subscribed, path); g_hash_table_remove(reading, path);
    if (g_strcmp0(pairing, path) == 0) g_clear_pointer(&pairing, g_free);
    if (is_device(object)) bonds_prune();
    if (session && is_device(object)) {
        struct message m;
        message_begin(&m);
        put_device_address(&m, object);
        send_message(&m, AHL_BT_DEVICE_GONE, 0, 0);
    }
    transport_changed(object);
    tell_adapter(AHL_BT_ADAPTER, 0);
}

static void on_interface(GDBusObjectManager* om, GDBusObject* object, GDBusInterface* interface, gpointer data) {
    tell_adapter(AHL_BT_ADAPTER, 0);
    if (session && is_device(object)) send_device(object);
    transport_changed(object);
}

static void on_properties(GDBusObjectManagerClient* om, GDBusObjectProxy* object, GDBusProxy* interface, GVariant* changed, const gchar* const* invalidated,
                          gpointer data) {
    const char* name = g_dbus_proxy_get_interface_name(interface), *path = g_dbus_object_get_object_path(G_DBUS_OBJECT(object));
    if (strcmp(name, DEVICE) == 0) {
        if (!property_bool(G_DBUS_OBJECT(object), DEVICE, "Connected")) g_hash_table_remove(linked, path);   /* the link is gone, whoever makes the next */
        bonds_prune();
    }
    if (strcmp(name, GATT_CHARACTERISTIC) == 0) {
        g_autoptr(GVariant) value = g_variant_lookup_value(changed, "Value", G_VARIANT_TYPE_BYTESTRING);
        if (value != NULL && session && g_hash_table_contains(subscribed, path)) on_value(path, value);
        return;
    }
    if (strcmp(name, MEDIA_TRANSPORT) == 0) { transport_changed(G_DBUS_OBJECT(object)); return; }
    if (strcmp(name, ADAPTER) == 0 || strcmp(name, ADVERTISING) == 0) tell_adapter(AHL_BT_ADAPTER, 0);
    else if (session && (strcmp(name, DEVICE) == 0 || strcmp(name, BATTERY) == 0) && is_device(G_DBUS_OBJECT(object))) send_device(G_DBUS_OBJECT(object));
}

static void on_owner(GObject* om, GParamSpec* spec, gpointer data) {
    fprintf(stderr, "ahl_bluetooth: bluetoothd %s\n", owned() ? "there" : "gone");
    tell_adapter(AHL_BT_ADAPTER, 0);
}

static gboolean on_request(gint fd, GIOCondition condition, gpointer data) {
    static uint8_t packet[AHL_BT_MAX];
    const ssize_t n = recv(sock, packet, sizeof packet, MSG_DONTWAIT);
    struct ahl_bt_header h;
    if (n < (ssize_t)sizeof h) { end_session(true); g_main_loop_quit(loop); return G_SOURCE_REMOVE; }   /* the service ended */
    memcpy(&h, packet, sizeof h);
    const uint32_t type = GUINT32_FROM_LE(h.type), seq = GUINT32_FROM_LE(h.seq), length = GUINT32_FROM_LE(h.length);
    const uint8_t* body = packet + sizeof h;
    if (length != (size_t)n - sizeof h) { reply(type, seq, -EINVAL); return G_SOURCE_CONTINUE; }
    if (type == AHL_BT_HELLO) {
        if (length != 4 || (body[0] | body[1] << 8 | body[2] << 16 | (uint32_t)body[3] << 24) != AHL_BT_VERSION) { reply(type, seq, -EPROTO); return G_SOURCE_CONTINUE; }
        end_session(false);
        session = true;
        tell_adapter(type, seq);
        bonds_prune();
        return G_SOURCE_CONTINUE;
    }
    if (type == AHL_BT_ADAPTER) { tell_adapter(type, seq); return G_SOURCE_CONTINUE; }
    if (type == AHL_BT_BYE) { end_session(false); return G_SOURCE_CONTINUE; }
    if (!session) { reply(type, seq, -EPROTO); return G_SOURCE_CONTINUE; }
    if (adapter_path == NULL || !owned()) { reply(type, seq, -ENETDOWN); return G_SOURCE_CONTINUE; }
    switch (type) {
        case AHL_BT_POWER_ON:
            call(adapter_path, "org.freedesktop.DBus.Properties", "Set", g_variant_new("(ssv)", ADAPTER, "Powered", g_variant_new_boolean(TRUE)), on_done, type, seq);
            break;
        case AHL_BT_DISCOVERY_START: {
            static const char* const transports[] = {[AHL_BT_TRANSPORT_AUTO] = "auto", [AHL_BT_TRANSPORT_BREDR] = "bredr", [AHL_BT_TRANSPORT_LE] = "le"};
            if (length != 2 || body[0] >= G_N_ELEMENTS(transports)) { reply(type, seq, -EINVAL); break; }
            GVariantBuilder filter;
            g_variant_builder_init(&filter, G_VARIANT_TYPE_VARDICT);
            g_variant_builder_add(&filter, "{sv}", "Transport", g_variant_new_string(transports[body[0]]));
            g_variant_builder_add(&filter, "{sv}", "DuplicateData", g_variant_new_boolean(body[1] != 0));
            call(adapter_path, ADAPTER, "SetDiscoveryFilter", g_variant_new("(a{sv})", &filter), on_filter, type, seq);
            break;
        }
        case AHL_BT_DISCOVERY_STOP:
            if (!discovering) { reply(type, seq, 0); break; }
            discovering = false;
            call(adapter_path, ADAPTER, "StopDiscovery", NULL, on_done, type, seq);
            break;
        case AHL_BT_DEVICE_LIST: {
            GList* objects = g_dbus_object_manager_get_objects(manager);
            for (GList* l = objects; l != NULL; l = l->next)
                if (is_device(l->data)) send_device(l->data);
            g_list_free_full(objects, g_object_unref);
            reply(type, seq, 0);
            break;
        }
        case AHL_BT_PAIR: case AHL_BT_PAIR_CANCEL: case AHL_BT_REMOVE: case AHL_BT_CONNECT: case AHL_BT_DISCONNECT: case AHL_BT_GATT_DATABASE:
        case AHL_BT_GATT_READ: case AHL_BT_GATT_WRITE: case AHL_BT_GATT_SUBSCRIBE: {
            if (length < 7) { reply(type, seq, -EINVAL); break; }
            g_autoptr(GDBusObject) device = device_of(body);
            if (device == NULL) { reply(type, seq, -ENOENT); break; }
            const char* path = g_dbus_object_get_object_path(device);
            const uint8_t* rest = body + 7;
            const uint32_t n = length - 7;
            if (type == AHL_BT_PAIR) {
                if (pairing != NULL) { reply(type, seq, -EINPROGRESS); break; }
                pairing = g_strdup(path);
                call_for(path, DEVICE, "Pair", NULL, on_pair, type, seq, true);
            } else if (type == AHL_BT_PAIR_CANCEL) {
                call(path, DEVICE, "CancelPairing", NULL, on_done, type, seq);
            } else if (type == AHL_BT_REMOVE) {
                g_autofree gchar* address = address_text(device);
                if (address == NULL || !g_hash_table_contains(bonds, address)) { reply(type, seq, -EPERM); break; }   /* the desktop's pairing */
                call(adapter_path, ADAPTER, "RemoveDevice", g_variant_new("(o)", path), on_remove, type, seq);
            } else if (type == AHL_BT_CONNECT) {
                if (g_hash_table_contains(connecting, path)) { reply(type, seq, -EINPROGRESS); break; }
                if (g_hash_table_contains(linked, path) || property_bool(device, DEVICE, "Connected")) { reply(type, seq, 0); break; }
                g_hash_table_add(connecting, g_strdup(path));
                call_for(path, DEVICE, "Connect", NULL, on_connect, type, seq, true);
            } else if (type == AHL_BT_DISCONNECT) {
                const bool was_connecting = g_hash_table_remove(connecting, path), was_linked = g_hash_table_remove(linked, path);
                if (was_connecting || was_linked) call(path, DEVICE, "Disconnect", NULL, on_done, type, seq);
                else reply(type, seq, 0);
            } else if (type == AHL_BT_GATT_DATABASE) {
                if (!property_bool(device, DEVICE, "ServicesResolved")) { reply(type, seq, -EAGAIN); break; }
                reply_database(device, type, seq);
            } else {
                const uint32_t fixed = type == AHL_BT_GATT_READ ? 3 : type == AHL_BT_GATT_WRITE ? 6 : 3;
                if (n < fixed || (type != AHL_BT_GATT_WRITE && n != fixed)) { reply(type, seq, -EINVAL); break; }
                const uint16_t handle = (uint16_t)(rest[0] | rest[1] << 8);
                const uint8_t kind = type == AHL_BT_GATT_SUBSCRIBE ? AHL_BT_CHARACTERISTIC : rest[2];
                g_autofree gchar* attribute = attribute_path(device, kind, handle);
                if (attribute == NULL) { reply(type, seq, -ENOENT); break; }
                const char* interface = attribute_interface(kind);
                GVariantBuilder options;
                g_variant_builder_init(&options, G_VARIANT_TYPE_VARDICT);
                if (type == AHL_BT_GATT_READ) {
                    if (kind == AHL_BT_CHARACTERISTIC) {
                        struct reading* r = g_hash_table_lookup(reading, attribute);
                        if (r == NULL) { r = g_new0(struct reading, 1); g_hash_table_insert(reading, g_strdup(attribute), r); }
                        r->count++;
                    }
                    call(attribute, interface, "ReadValue", g_variant_new("(a{sv})", &options), on_gatt, type, seq);
                } else if (type == AHL_BT_GATT_WRITE) {
                    const uint32_t size = rest[4] | rest[5] << 8;
                    if (n != fixed + size) { g_variant_builder_clear(&options); reply(type, seq, -EINVAL); break; }
                    if (kind == AHL_BT_CHARACTERISTIC) g_variant_builder_add(&options, "{sv}", "type", g_variant_new_string(rest[3] != 0 ? "request" : "command"));
                    GVariant* value = g_variant_new_fixed_array(G_VARIANT_TYPE_BYTE, rest + 6, size, 1);
                    call_for(attribute, interface, "WriteValue", g_variant_new("(@aya{sv})", value, &options), on_gatt, type, seq, false)->write = true;
                } else {
                    g_variant_builder_clear(&options);
                    const bool enable = rest[2] != 0, has = g_hash_table_contains(subscribed, attribute);
                    if (enable == has) { const Request done = {.type = type, .seq = seq}; reply_att(&done, 0, NULL); break; }
                    if (!enable) g_hash_table_remove(subscribed, attribute);
                    call_for(attribute, interface, enable ? "StartNotify" : "StopNotify", NULL, on_gatt, type, seq, false)->write = enable;
                }
            }
            break;
        }
        case AHL_BT_PROFILE_REGISTER: case AHL_BT_PROFILE_UNREGISTER: case AHL_BT_PROFILE_CONNECT: case AHL_BT_ADVERTISE_REGISTER:
        case AHL_BT_ADVERTISE_UNREGISTER: case AHL_BT_GATT_SERVER_ADD: case AHL_BT_GATT_SERVER_REMOVE: case AHL_BT_GATT_SERVER_RESPOND: {
            struct reader r = {.p = body, .left = length};
            const uint32_t number = get_u32(&r);
            if (r.bad) reply(type, seq, -EINVAL);
            else offer(type, seq, number, &r);
            break;
        }
        case AHL_BT_GATT_SERVER_NOTIFY: {
            struct reader r = {.p = body, .left = length};
            server_notify(seq, &r);
            break;
        }
        default:
            reply(type, seq, -EOPNOTSUPP);
    }
    return G_SOURCE_CONTINUE;
}

/* BlueZ's objects on the system bus; NULL: no bus. Never started by this (a machine with Bluetooth runs bluetoothd) */
static GDBusObjectManager* bluez(void) {
    g_autoptr(GError) error = NULL;
    GDBusObjectManager* om = g_dbus_object_manager_client_new_for_bus_sync(G_BUS_TYPE_SYSTEM, G_DBUS_OBJECT_MANAGER_CLIENT_FLAGS_DO_NOT_AUTO_START, SERVICE, "/",
                                                                           NULL, NULL, NULL, NULL, &error);
    if (om == NULL) { fprintf(stderr, "ahl_bluetooth: %s\n", error->message); return NULL; }
    g_dbus_connection_set_exit_on_close(g_dbus_object_manager_client_get_connection(G_DBUS_OBJECT_MANAGER_CLIENT(om)), FALSE);
    return om;
}

static void serve(void) {
    loop = g_main_loop_new(NULL, FALSE);
    connecting = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
    linked = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
    subscribed = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
    reading = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, reading_free);
    profiles = g_hash_table_new_full(NULL, NULL, NULL, profile_free);
    advertisements = g_hash_table_new_full(NULL, NULL, NULL, advertisement_free);
    served = g_hash_table_new(NULL, NULL);
    server_requests = g_hash_table_new_full(NULL, NULL, NULL, server_request_free);
    applications = g_hash_table_new_full(NULL, NULL, NULL, application_free);
    bonds_load();
    manager = bluez();
    if (manager != NULL) {
        g_signal_connect(manager, "object-added", G_CALLBACK(on_object_added), NULL);
        g_signal_connect(manager, "object-removed", G_CALLBACK(on_object_removed), NULL);
        g_signal_connect(manager, "interface-added", G_CALLBACK(on_interface), NULL);
        g_signal_connect(manager, "interface-removed", G_CALLBACK(on_interface), NULL);
        g_signal_connect(manager, "interface-proxy-properties-changed", G_CALLBACK(on_properties), NULL);
        g_signal_connect(manager, "notify::name-owner", G_CALLBACK(on_owner), NULL);
    }
    g_unix_fd_add(sock, G_IO_IN | G_IO_HUP | G_IO_ERR, on_request, NULL);
    g_main_loop_run(loop);
}

int main(int argc, char** argv) {
    if (argc == 1) {
        manager = bluez();
        g_autoptr(GDBusObject) adapter = find_adapter();
        if (adapter == NULL) return 0;
        puts("adapter");
        if (roles(adapter) & AHL_BT_ROLE_CENTRAL) puts("le");
        if (roles(adapter) & AHL_BT_ROLE_PERIPHERAL) puts("peripheral");
        if (property_bool(adapter, ADAPTER, "Powered")) puts("powered");
        return 0;
    }
    if (argc < 3) { fprintf(stderr, "usage: ahl_bluetooth [FD PROGRAM ARG...]\n"); return 2; }
    const int32_t fd = atoi(argv[1]);
    int32_t sv[2];
    if (fd < 3 || socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sv) != 0) { perror("ahl_bluetooth"); return 1; }
    const pid_t service = getpid(), child = fork();
    if (child < 0) { perror("ahl_bluetooth: fork"); return 1; }
    if (child == 0) {   /* the helper: ends with the service (the process that goes on as PROGRAM) */
        close(sv[0]);
        prctl(PR_SET_PDEATHSIG, SIGKILL);
        if (getppid() != service) _exit(0);
        sock = sv[1];
        serve();
        _exit(0);
    }
    close(sv[1]);
    if (dup2(sv[0], fd) < 0) { perror("ahl_bluetooth: dup2"); return 1; }   /* the copy at FD is not close-on-exec */
    if (sv[0] != fd) close(sv[0]);
    else fcntl(fd, F_SETFD, 0);
    execvp(argv[2], argv + 2);
    perror("ahl_bluetooth: exec");
    return 127;
}

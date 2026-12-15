/*
 * ahl_bluetooth: the Bluetooth helper of AHL's Bluetooth stack (AHL 8.3 §8, named exception Bluetooth). Linux has the
 * adapter: the desktop's BlueZ runs it, with the desktop's devices, keys and pairing dialogs. The stack app of the Android
 * world (aosp/vendor/ahl/bluetooth) is in the sandbox of the system's packages without a bus; it reaches the desktop's
 * BlueZ through the service ahl.bluetooth (aosp/vendor/ahl/hal/bluetooth, bionic, a sandbox of its own) and this helper,
 * the one process of the world that talks to org.bluez on the system bus (protocol ahl_bluetooth.h, with the helper's
 * own rules towards the desktop).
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
#include <glib-unix.h>

#include "ahl_bluetooth.h"

#define SERVICE "org.bluez"
#define ADAPTER SERVICE ".Adapter1"
#define DEVICE SERVICE ".Device1"
#define ADVERTISING SERVICE ".LEAdvertisingManager1"
#define BATTERY SERVICE ".Battery1"
#define BEARER_BREDR SERVICE ".Bearer.BREDR1"
#define BEARER_LE SERVICE ".Bearer.LE1"

static int32_t sock = -1;
static GMainLoop* loop;
static GDBusObjectManager* manager;   /* NULL: no system bus */
static gchar* adapter_path;           /* the adapter of the last AHL_BT_ADAPTER, NULL: none */
static bool session;                  /* AHL_BT_HELLO has come */
static bool discovering;              /* the session's discovery runs */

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

static void send_message(struct message* m, uint32_t type, uint32_t seq, int32_t status) {
    if (m->over) { fprintf(stderr, "ahl_bluetooth: message %u too long, not sent\n", type); return; }
    const struct ahl_bt_header h = {.type = GUINT32_TO_LE(type), .seq = GUINT32_TO_LE(seq), .status = GINT32_TO_LE(status),
                                    .length = GUINT32_TO_LE(m->length - (uint32_t)sizeof h)};
    memcpy(m->data, &h, sizeof h);
    if (send(sock, m->data, m->length, MSG_NOSIGNAL) != (ssize_t)m->length) perror("ahl_bluetooth: send");
}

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

static void send_device(GDBusObject* device) {
    static struct message m;
    message_begin(&m);
    uint16_t flags = put_device_address(&m, device);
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

/* The adapter as it is now: told as an event when it differs from what was told last (seq 0), or as the reply to the
 * request type (seq). An adapter that went takes the session's discovery with it. */
static void tell_adapter(uint32_t type, uint32_t seq) {
    static struct message last, m;
    g_autoptr(GDBusObject) adapter = find_adapter();
    const char* path = adapter != NULL ? g_dbus_object_get_object_path(adapter) : NULL;
    if (g_strcmp0(path, adapter_path) != 0) {
        discovering = false;
        g_free(adapter_path);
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

static void on_object_added(GDBusObjectManager* om, GDBusObject* object, gpointer data) {
    tell_adapter(AHL_BT_ADAPTER, 0);
    if (session && is_device(object)) send_device(object);
}

static void on_object_removed(GDBusObjectManager* om, GDBusObject* object, gpointer data) {
    if (session && is_device(object)) {
        struct message m;
        message_begin(&m);
        put_device_address(&m, object);
        send_message(&m, AHL_BT_DEVICE_GONE, 0, 0);
    }
    tell_adapter(AHL_BT_ADAPTER, 0);
}

static void on_interface(GDBusObjectManager* om, GDBusObject* object, GDBusInterface* interface, gpointer data) {
    tell_adapter(AHL_BT_ADAPTER, 0);
    if (session && is_device(object)) send_device(object);
}

static void on_properties(GDBusObjectManagerClient* om, GDBusObjectProxy* object, GDBusProxy* interface, GVariant* changed, const gchar* const* invalidated,
                          gpointer data) {
    const char* name = g_dbus_proxy_get_interface_name(interface);
    if (strcmp(name, ADAPTER) == 0 || strcmp(name, ADVERTISING) == 0) tell_adapter(AHL_BT_ADAPTER, 0);
    else if (session && (strcmp(name, DEVICE) == 0 || strcmp(name, BATTERY) == 0) && is_device(G_DBUS_OBJECT(object))) send_device(G_DBUS_OBJECT(object));
}

static void on_owner(GObject* om, GParamSpec* spec, gpointer data) {
    fprintf(stderr, "ahl_bluetooth: bluetoothd %s\n", owned() ? "there" : "gone");
    tell_adapter(AHL_BT_ADAPTER, 0);
}

/* ---- requests */
static int32_t status_of(const GError* error) {
    static const struct { const char* name; int32_t status; } map[] = {
        {"NotReady", -ENETDOWN}, {"InvalidArguments", -EINVAL}, {"NotSupported", -EOPNOTSUPP}, {"NotAuthorized", -EPERM}, {"NotPermitted", -EPERM},
        {"AlreadyExists", -EEXIST}, {"DoesNotExist", -ENOENT}, {"InProgress", -EINPROGRESS}, {"AuthenticationFailed", -EACCES},
        {"AuthenticationRejected", -EACCES}, {"AuthenticationCanceled", -ECANCELED}, {"AuthenticationTimeout", -ETIMEDOUT},
        {"ConnectionAttemptFailed", -ECONNREFUSED}};
    if (!owned() || adapter_path == NULL) return -ENETDOWN;
    g_autofree gchar* remote = g_dbus_error_get_remote_error(error);
    if (remote != NULL && g_str_has_prefix(remote, SERVICE ".Error."))
        for (uint32_t i = 0; i < G_N_ELEMENTS(map); i++)
            if (strcmp(remote + strlen(SERVICE ".Error."), map[i].name) == 0) return map[i].status;
    return -EIO;
}

struct request { uint32_t type; uint32_t seq; };

static void call(const char* path, const char* interface, const char* method, GVariant* parameters, GAsyncReadyCallback done, uint32_t type, uint32_t seq) {
    struct request* r = g_new(struct request, 1);
    *r = (struct request){type, seq};
    g_dbus_connection_call(g_dbus_object_manager_client_get_connection(G_DBUS_OBJECT_MANAGER_CLIENT(manager)), SERVICE, path, interface, method, parameters,
                           NULL, G_DBUS_CALL_FLAGS_NO_AUTO_START, -1, NULL, done, r);
}

/* the call's result is the request's */
static void on_done(GObject* source, GAsyncResult* result, gpointer data) {
    g_autofree struct request* r = data;
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) v = g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), result, &error);
    if (v == NULL) fprintf(stderr, "ahl_bluetooth: request %u: %s\n", r->type, error->message);
    if (r->type == AHL_BT_DISCOVERY_START && v != NULL) discovering = true;
    if (r->seq != 0) reply(r->type, r->seq, v != NULL ? 0 : status_of(error));
}

/* the filter is set: the discovery starts, if the session has none yet */
static void on_filter(GObject* source, GAsyncResult* result, gpointer data) {
    g_autofree struct request* r = data;
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) v = g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), result, &error);
    if (v == NULL) { fprintf(stderr, "ahl_bluetooth: SetDiscoveryFilter: %s\n", error->message); reply(r->type, r->seq, status_of(error)); return; }
    if (discovering || adapter_path == NULL) { reply(r->type, r->seq, adapter_path == NULL ? -ENETDOWN : 0); return; }
    call(adapter_path, ADAPTER, "StartDiscovery", NULL, on_done, r->type, r->seq);
}

/* the session's end: its discovery ends (the desktop's own, and any other client's, goes on: BlueZ counts them per client) */
static void end_session(bool wait) {
    session = false;
    if (!discovering || adapter_path == NULL || !owned()) { discovering = false; return; }
    discovering = false;
    GDBusConnection* c = g_dbus_object_manager_client_get_connection(G_DBUS_OBJECT_MANAGER_CLIENT(manager));
    if (wait) {   /* the helper ends after it */
        g_autoptr(GVariant) v = g_dbus_connection_call_sync(c, SERVICE, adapter_path, ADAPTER, "StopDiscovery", NULL, NULL, G_DBUS_CALL_FLAGS_NO_AUTO_START, 2000, NULL, NULL);
    } else {
        g_dbus_connection_call(c, SERVICE, adapter_path, ADAPTER, "StopDiscovery", NULL, NULL, G_DBUS_CALL_FLAGS_NO_AUTO_START, -1, NULL, NULL, NULL);
    }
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

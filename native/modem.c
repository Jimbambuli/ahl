/*
 * ahl_modem: the modem helper of AHL's radio HAL (AHL 8.3 §8 Hardware: ModemManager). The HAL is AHL's own implementation of
 * AOSP's radio HAL interfaces in a sandbox of its own (bionic, no bus: aosp/vendor/ahl/hal/radio/Radio.cpp); it gets what the
 * desktop's ModemManager has of its modem from this helper over a socket (protocol ahl_modem.h).
 *
 *   ahl_modem                    prints "modem" if the desktop's ModemManager (org.freedesktop.ModemManager1 on the system
 *                                bus) has a modem now: the hardware feature a world starts with (device-world.sh)
 *   ahl_modem FD PROGRAM ARG...  starts PROGRAM (box.sh hal: the HAL's sandbox) with one end of a socket pair at FD and
 *                                serves the other end until PROGRAM's side closes
 *
 * The first of ModemManager's modems is the world's (one SIM slot). The helper never switches the modem, never enters a PIN
 * and never changes ModemManager's settings (its signal measurements are used where the desktop has them on); what it
 * changes are messages: it sends the SMS Android sends (Modem.Messaging Create, Sms.Send; the SMS object deleted when sent,
 * or once its status report is final) and hands the HAL those ModemManager receives while it runs (Messaging's signal
 * Added), which stay ModemManager's (the desktop's: its SMS app keeps or deletes them). ModemManager asks polkit for
 * org.freedesktop.ModemManager1.Messaging (by default allowed to the active session's user). ModemManager is not started
 * for it (no activation): without it, or in a Flatpak without the right to talk to it, there is no modem. No number, name,
 * text or identity of the SIM in a log.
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

#include "ahl_modem.h"

#define MM "org.freedesktop.ModemManager1"
#define MM_PATH "/org/freedesktop/ModemManager1"
#define MODEM MM ".Modem"
#define MODEM3GPP MM ".Modem.Modem3gpp"
#define SIGNAL MM ".Modem.Signal"
#define SIM MM ".Sim"
#define MESSAGING MM ".Modem.Messaging"
#define SMS MM ".Sms"

static int32_t sock = -1;
static GMainLoop* loop;
static GDBusConnection* bus;
static GDBusObjectManager* manager;
static GDBusProxy* sim;          /* the modem's SIM (Modem.Sim), NULL: none */
static gchar* sim_path;
static gchar* last;              /* the state sent last */

static GDBusConnection* system_bus(void) {
    g_autoptr(GError) error = NULL;
    GDBusConnection* b = g_bus_get_sync(G_BUS_TYPE_SYSTEM, NULL, &error);
    if (b == NULL) { fprintf(stderr, "ahl_modem: no system bus: %s\n", error->message); return NULL; }
    g_dbus_connection_set_exit_on_close(b, FALSE);
    return b;
}

/* the first modem: the object with the Modem interface whose path sorts first (ModemManager numbers them as they come) */
static GDBusObject* first_modem(void) {
    if (manager == NULL) return NULL;
    GList* objects = g_dbus_object_manager_get_objects(manager);
    GDBusObject* best = NULL;
    for (GList* o = objects; o != NULL; o = o->next) {
        g_autoptr(GDBusInterface) m = g_dbus_object_get_interface(o->data, MODEM);
        if (m == NULL) continue;
        if (best == NULL || strcmp(g_dbus_object_get_object_path(o->data), g_dbus_object_get_object_path(best)) < 0) best = o->data;
    }
    if (best != NULL) g_object_ref(best);
    g_list_free_full(objects, g_object_unref);
    return best;
}

static GVariant* prop(GDBusObject* o, const char* itf, const char* name) {
    g_autoptr(GDBusInterface) i = g_dbus_object_get_interface(o, itf);
    return i == NULL ? NULL : g_dbus_proxy_get_cached_property(G_DBUS_PROXY(i), name);
}

/* "KEY=VALUE\n" of a property, if it is there (a string's newlines left out: one line each) */
static void put(GString* s, const char* key, GVariant* v) {
    if (v == NULL) return;
    if (g_variant_is_of_type(v, G_VARIANT_TYPE_STRING)) {
        g_autofree gchar* t = g_strdelimit(g_strdup(g_variant_get_string(v, NULL)), "\n\r", ' ');
        g_string_append_printf(s, "%s=%s\n", key, t);
    } else if (g_variant_is_of_type(v, G_VARIANT_TYPE_INT32)) g_string_append_printf(s, "%s=%d\n", key, g_variant_get_int32(v));
    else if (g_variant_is_of_type(v, G_VARIANT_TYPE_UINT32)) g_string_append_printf(s, "%s=%u\n", key, g_variant_get_uint32(v));
    g_variant_unref(v);
}

/* the values of one of Modem.Signal's dictionaries (Gsm, Umts, Lte, Nr5g) */
static void signal_values(GString* s, GDBusObject* m, const char* dict, const char* prefix, const char* const* keys) {
    g_autoptr(GVariant) d = prop(m, SIGNAL, dict);
    if (d == NULL || !g_variant_is_of_type(d, G_VARIANT_TYPE_VARDICT)) return;
    for (; *keys != NULL; keys++) {
        double v;
        if (g_variant_lookup(d, *keys, "d", &v)) g_string_append_printf(s, "%s.%s=%.1f\n", prefix, *keys, v);
    }
}

static void on_sim_changed(GDBusProxy* p, GVariant* changed, GStrv invalidated, gpointer data);

/* the SIM's proxy follows the modem's Sim */
static void follow_sim(const char* path) {
    if (g_strcmp0(path, sim_path) == 0) return;
    g_clear_object(&sim);
    g_clear_pointer(&sim_path, g_free);
    if (path == NULL || strcmp(path, "/") == 0) return;
    g_autoptr(GError) error = NULL;
    sim_path = g_strdup(path);
    sim = g_dbus_proxy_new_sync(bus, G_DBUS_PROXY_FLAGS_DO_NOT_AUTO_START, NULL, MM, path, SIM, NULL, &error);
    if (sim == NULL) { fprintf(stderr, "ahl_modem: the SIM: %s\n", error->message); return; }
    g_signal_connect(sim, "g-properties-changed", G_CALLBACK(on_sim_changed), NULL);
}

static void send_state(void) {
    g_autoptr(GString) s = g_string_new("state\n");
    g_autoptr(GDBusObject) m = first_modem();
    if (m == NULL) {
        follow_sim(NULL);
        g_string_append(s, "modem=0\n");
    } else {
        g_string_append(s, "modem=1\n");
        put(s, "state", prop(m, MODEM, "State"));
        put(s, "unlock", prop(m, MODEM, "UnlockRequired"));
        put(s, "caps", prop(m, MODEM, "CurrentCapabilities"));
        put(s, "manufacturer", prop(m, MODEM, "Manufacturer"));
        put(s, "model", prop(m, MODEM, "Model"));
        put(s, "revision", prop(m, MODEM, "Revision"));
        put(s, "tech", prop(m, MODEM, "AccessTechnologies"));
        g_autoptr(GVariant) q = prop(m, MODEM, "SignalQuality");
        if (q != NULL && g_variant_is_of_type(q, G_VARIANT_TYPE("(ub)"))) {
            guint32 percent; gboolean recent;
            g_variant_get(q, "(ub)", &percent, &recent);
            g_string_append_printf(s, "quality=%u\n", percent);
        }
        g_autoptr(GVariant) own = prop(m, MODEM, "OwnNumbers");
        if (own != NULL && g_variant_is_of_type(own, G_VARIANT_TYPE_STRING_ARRAY) && g_variant_n_children(own) > 0)
            put(s, "own", g_variant_get_child_value(own, 0));
        put(s, "imei", prop(m, MODEM3GPP, "Imei"));
        put(s, "reg", prop(m, MODEM3GPP, "RegistrationState"));
        put(s, "opcode", prop(m, MODEM3GPP, "OperatorCode"));
        put(s, "opname", prop(m, MODEM3GPP, "OperatorName"));
        static const char* const gsm[] = {"rssi", NULL}, * const umts[] = {"rssi", "rscp", "ecio", NULL},
                                 * const lte[] = {"rssi", "rsrp", "rsrq", "snr", NULL}, * const nr[] = {"rsrp", "rsrq", "snr", NULL};
        signal_values(s, m, "Gsm", "gsm", gsm);
        signal_values(s, m, "Umts", "umts", umts);
        signal_values(s, m, "Lte", "lte", lte);
        signal_values(s, m, "Nr5g", "nr", nr);
        g_autoptr(GVariant) path = prop(m, MODEM, "Sim");
        follow_sim(path != NULL && g_variant_is_of_type(path, G_VARIANT_TYPE_OBJECT_PATH) ? g_variant_get_string(path, NULL) : NULL);
        g_string_append_printf(s, "sim=%d\n", sim != NULL);
        if (sim != NULL) {
            put(s, "iccid", g_dbus_proxy_get_cached_property(sim, "SimIdentifier"));
            put(s, "imsi", g_dbus_proxy_get_cached_property(sim, "Imsi"));
            put(s, "simop", g_dbus_proxy_get_cached_property(sim, "OperatorIdentifier"));
            put(s, "simopname", g_dbus_proxy_get_cached_property(sim, "OperatorName"));
            g_autoptr(GVariant) e = g_dbus_proxy_get_cached_property(sim, "EmergencyNumbers");
            if (e != NULL && g_variant_is_of_type(e, G_VARIANT_TYPE_STRING_ARRAY)) {
                g_autofree const gchar** n = g_variant_get_strv(e, NULL);
                g_autofree gchar* j = g_strjoinv(",", (gchar**)n);
                g_string_append_printf(s, "emergency=%s\n", j);
            }
        }
    }
    if (s->len > AHL_MODEM_MAX) g_string_truncate(s, AHL_MODEM_MAX);
    if (g_strcmp0(s->str, last) == 0) return;
    g_free(last);
    last = g_strdup(s->str);
    if (send(sock, s->str, s->len, MSG_NOSIGNAL) != (ssize_t)s->len) perror("ahl_modem: send");
    fprintf(stderr, "ahl_modem: state: modem %d sim %d\n", m != NULL, sim != NULL);   /* nothing of the SIM itself */
}

static void on_sim_changed(GDBusProxy* p, GVariant* changed, GStrv invalidated, gpointer data) { send_state(); }

/* ---- messages (ahl_modem.h: send, sent, report, sms) */

static void packet(GString* s) {
    if (s->len > AHL_MODEM_MAX) { fprintf(stderr, "ahl_modem: a %s too long for the HAL (%zu bytes)\n", strtok(s->str, "\n"), s->len); return; }
    if (send(sock, s->str, s->len, MSG_NOSIGNAL) != (ssize_t)s->len) perror("ahl_modem: send");
}

static void put_hex(GString* s, const char* key, const guint8* b, gsize n) {
    g_string_append_printf(s, "%s=", key);
    for (gsize i = 0; i < n; i++) g_string_append_printf(s, "%02x", b[i]);
    g_string_append_c(s, '\n');
}

/* a string property of an SMS object as "KEY=VALUE" (newlines left out) */
static void put_sms(GString* s, const char* key, GDBusProxy* p, const char* name) { put(s, key, g_dbus_proxy_get_cached_property(p, name)); }

/* ModemManager's MMSmsState received (the message complete), MMSmsPduType status-report */
#define MM_SMS_STATE_RECEIVED 3
#define MM_SMS_PDU_TYPE_STATUS_REPORT 3

static GHashTable* received;   /* the SMS objects received while the helper runs: handed over, or waited for */

static guint32 sms_uint(GDBusProxy* p, const char* name, guint32 otherwise) {
    g_autoptr(GVariant) v = g_dbus_proxy_get_cached_property(p, name);
    return v != NULL && g_variant_is_of_type(v, G_VARIANT_TYPE_UINT32) ? g_variant_get_uint32(v) : otherwise;
}

/* a received SMS to the HAL ("sms"), once it is complete; true when handed over */
static gboolean hand_over(GDBusProxy* p) {
    if (sms_uint(p, "State", 0) != MM_SMS_STATE_RECEIVED) return FALSE;
    g_autoptr(GString) s = g_string_new("sms\n");
    put_sms(s, "number", p, "Number");
    put_sms(s, "smsc", p, "SMSC");
    put_sms(s, "time", p, "Timestamp");
    g_autoptr(GVariant) c = g_dbus_proxy_get_cached_property(p, "Class");
    g_string_append_printf(s, "class=%d\n", c != NULL && g_variant_is_of_type(c, G_VARIANT_TYPE_INT32) ? g_variant_get_int32(c) : -1);
    g_autoptr(GVariant) text = g_dbus_proxy_get_cached_property(p, "Text");
    g_autoptr(GVariant) data = g_dbus_proxy_get_cached_property(p, "Data");
    gsize n = 0;
    const char* t = text != NULL && g_variant_is_of_type(text, G_VARIANT_TYPE_STRING) ? g_variant_get_string(text, &n) : "";
    if (n == 0 && data != NULL && g_variant_is_of_type(data, G_VARIANT_TYPE_BYTESTRING)) {
        const guint8* b = g_variant_get_fixed_array(data, &n, 1);
        put_hex(s, "data", b, n);
    } else put_hex(s, "text", (const guint8*)t, n);
    packet(s);
    fprintf(stderr, "ahl_modem: an SMS received\n");
    return TRUE;
}

static void on_received_changed(GDBusProxy* p, GVariant* changed, GStrv invalidated, gpointer data) {
    if (hand_over(p)) g_object_unref(p);   /* (its signal goes with it) */
}

/* Messaging's Added: a message received from the network (not one added locally) whose parts may still come */
static void on_added(const char* path, gboolean from_network) {
    if (!from_network || g_hash_table_contains(received, path)) return;
    g_hash_table_add(received, g_strdup(path));
    g_autoptr(GError) error = NULL;
    GDBusProxy* p = g_dbus_proxy_new_sync(bus, G_DBUS_PROXY_FLAGS_DO_NOT_AUTO_START, NULL, MM, path, SMS, NULL, &error);
    if (p == NULL) { fprintf(stderr, "ahl_modem: a received SMS: %s\n", error->message); return; }
    if (sms_uint(p, "PduType", 0) == MM_SMS_PDU_TYPE_STATUS_REPORT || hand_over(p)) { g_object_unref(p); return; }   /* a status report: its SMS's DeliveryState */
    g_signal_connect(p, "g-properties-changed", G_CALLBACK(on_received_changed), NULL);
}

static void on_signal(GDBusObjectManagerClient* c, GDBusObjectProxy* o, GDBusProxy* i, const gchar* sender, const gchar* name,
                      GVariant* parameters, gpointer data) {
    if (strcmp(g_dbus_proxy_get_interface_name(i), MESSAGING) != 0 || strcmp(name, "Added") != 0 ||
        !g_variant_is_of_type(parameters, G_VARIANT_TYPE("(ob)")))
        return;
    const char* path;
    gboolean from_network;
    g_variant_get(parameters, "(&ob)", &path, &from_network);
    on_added(path, from_network);
}

/* one SMS Android sends: its id (the HAL's), its modem, its object */
struct outgoing {
    guint32 id;
    gboolean report;
    gchar* modem;
    gchar* path;
    GDBusProxy* sms;   /* its DeliveryState, while a status report is awaited */
    guint32 state;     /* the DeliveryState reported last */
};

static void outgoing_done(struct outgoing* o) {   /* the SMS object deleted (ModemManager keeps a created one until then) */
    if (o->path != NULL)
        g_dbus_connection_call(bus, MM, o->modem, MESSAGING, "Delete", g_variant_new("(o)", o->path), NULL,
                               G_DBUS_CALL_FLAGS_NO_AUTO_START, -1, NULL, NULL, NULL);
    if (o->sms != NULL) g_object_unref(o->sms);
    g_free(o->modem);
    g_free(o->path);
    g_free(o);
}

static void sent(struct outgoing* o, const GError* error) {
    g_autoptr(GString) s = g_string_new("sent\n");
    g_string_append_printf(s, "id=%u\nresult=%d\n", o->id, error != NULL);
    if (error != NULL) {
        g_autofree gchar* name = g_dbus_error_get_remote_error(error);
        g_string_append_printf(s, "error=%s\n", name != NULL ? name : "none");
        fprintf(stderr, "ahl_modem: SMS %u not sent: %s\n", o->id, name != NULL ? name : error->message);
    } else fprintf(stderr, "ahl_modem: SMS %u sent\n", o->id);
    packet(s);
}

/* the status report: the sent SMS's DeliveryState (MMSmsDeliveryState, unknown 0x100), until it is final (TS 23.040
 * 9.2.3.15: below 0x20 done, 0x40 and above failed; 0x20..0x3F the SMSC still tries) */
static void delivery(struct outgoing* o) {
    GDBusProxy* p = o->sms;
    const guint32 state = sms_uint(p, "DeliveryState", 0x100);
    if (state >= 0x100 || state == o->state) return;
    o->state = state;
    g_autoptr(GString) s = g_string_new("report\n");
    g_string_append_printf(s, "id=%u\nstatus=%u\n", o->id, state);
    put_sms(s, "number", p, "Number");
    put_sms(s, "time", p, "Timestamp");
    put_sms(s, "discharge", p, "DischargeTimestamp");
    packet(s);
    fprintf(stderr, "ahl_modem: SMS %u status report %u\n", o->id, state);
    if (state < 0x20 || state >= 0x40) outgoing_done(o);
}

static void on_delivery(GDBusProxy* p, GVariant* changed, GStrv invalidated, gpointer data) { delivery(data); }

static void on_send(GObject* src, GAsyncResult* res, gpointer data) {
    struct outgoing* o = data;
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) r = g_dbus_connection_call_finish(bus, res, &error);
    sent(o, error);
    if (error != NULL || !o->report) { outgoing_done(o); return; }
    o->sms = g_dbus_proxy_new_sync(bus, G_DBUS_PROXY_FLAGS_DO_NOT_AUTO_START, NULL, MM, o->path, SMS, NULL, NULL);
    if (o->sms == NULL) { outgoing_done(o); return; }
    o->state = 0x100;
    g_signal_connect(o->sms, "g-properties-changed", G_CALLBACK(on_delivery), o);
    delivery(o);   /* a report that came before */
}

static void on_create(GObject* src, GAsyncResult* res, gpointer data) {
    struct outgoing* o = data;
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) r = g_dbus_connection_call_finish(bus, res, &error);
    if (r == NULL) { sent(o, error); outgoing_done(o); return; }
    g_variant_get(r, "(o)", &o->path);
    /* sending takes as long as the network does: ModemManager's own limits apply */
    g_dbus_connection_call(bus, MM, o->path, SMS, "Send", NULL, NULL, G_DBUS_CALL_FLAGS_NO_AUTO_START, 300000, NULL, on_send, o);
}

/* hex to bytes; NULL if it is none */
static GBytes* unhex(const char* h) {
    const size_t n = strlen(h);
    if (n % 2) return NULL;
    guint8* b = g_malloc(n / 2 + 1);
    for (size_t i = 0; i < n / 2; i++) {
        const int32_t hi = g_ascii_xdigit_value(h[2 * i]), lo = g_ascii_xdigit_value(h[2 * i + 1]);
        if (hi < 0 || lo < 0) { g_free(b); return NULL; }
        b[i] = (guint8)(hi << 4 | lo);
    }
    b[n / 2] = 0;
    return g_bytes_new_take(b, n / 2);
}

static const char* value(GHashTable* v, const char* key) {
    const char* s = g_hash_table_lookup(v, key);
    return s != NULL ? s : "";
}

/* the HAL's "send": Messaging.Create on the first modem, then Sms.Send */
static void send_sms(GHashTable* v) {
    struct outgoing* o = g_new0(struct outgoing, 1);
    o->id = (guint32)g_ascii_strtoull(value(v, "id"), NULL, 10);
    o->report = g_strcmp0(g_hash_table_lookup(v, "report"), "1") == 0;
    g_autoptr(GDBusObject) m = first_modem();
    if (m == NULL) {
        g_autoptr(GError) e = g_error_new_literal(G_DBUS_ERROR, G_DBUS_ERROR_SERVICE_UNKNOWN, "no modem");
        sent(o, e); outgoing_done(o); return;
    }
    o->modem = g_strdup(g_dbus_object_get_object_path(m));
    GVariantBuilder b;
    g_variant_builder_init(&b, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&b, "{sv}", "number", g_variant_new_string(value(v, "number")));
    const char* text = g_hash_table_lookup(v, "text"), * data = g_hash_table_lookup(v, "data"), * smsc = g_hash_table_lookup(v, "smsc");
    g_autoptr(GBytes) body = unhex(text != NULL ? text : data != NULL ? data : "");
    if (body == NULL) {
        g_autoptr(GError) e = g_error_new_literal(G_DBUS_ERROR, G_DBUS_ERROR_INVALID_ARGS, "no text");
        sent(o, e); outgoing_done(o); return;
    }
    gsize n;
    const char* bytes = g_bytes_get_data(body, &n);
    if (text != NULL) g_variant_builder_add(&b, "{sv}", "text", g_variant_new_string(g_utf8_validate(bytes, n, NULL) ? bytes : ""));
    else g_variant_builder_add(&b, "{sv}", "data", g_variant_new_fixed_array(G_VARIANT_TYPE_BYTE, bytes, n, 1));
    if (smsc != NULL && *smsc != '\0') g_variant_builder_add(&b, "{sv}", "smsc", g_variant_new_string(smsc));
    if (o->report) g_variant_builder_add(&b, "{sv}", "delivery-report-request", g_variant_new_boolean(TRUE));
    g_dbus_connection_call(bus, MM, o->modem, MESSAGING, "Create", g_variant_new("(a{sv})", &b), G_VARIANT_TYPE("(o)"),
                           G_DBUS_CALL_FLAGS_NO_AUTO_START, 30000, NULL, on_create, o);
}
static void on_changed(GDBusObjectManagerClient* c, GDBusObjectProxy* o, GDBusProxy* i, GVariant* changed, GStrv invalidated, gpointer data) { send_state(); }
static void on_object(GDBusObjectManager* c, GDBusObject* o, gpointer data) { send_state(); }
static void on_owner(GObject* o, GParamSpec* p, gpointer data) { send_state(); }

static gboolean on_hal(gint fd, GIOCondition condition, gpointer data) {
    static char b[AHL_MODEM_MAX + 1];
    const ssize_t n = recv(sock, b, AHL_MODEM_MAX, MSG_DONTWAIT);
    if (n < 0 && errno == EAGAIN) return G_SOURCE_CONTINUE;
    if (n <= 0) { g_main_loop_quit(loop); return G_SOURCE_REMOVE; }   /* the HAL ended */
    b[n] = '\0';
    g_auto(GStrv) lines = g_strsplit(b, "\n", -1);
    g_autoptr(GHashTable) v = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, g_free);
    for (gchar** l = lines + 1; *l != NULL; l++) {
        gchar* eq = strchr(*l, '=');
        if (eq != NULL) g_hash_table_insert(v, g_strndup(*l, eq - *l), g_strdup(eq + 1));
    }
    if (strcmp(lines[0], "send") == 0) send_sms(v);
    return G_SOURCE_CONTINUE;
}

static GDBusObjectManager* modems(GDBusConnection* b, GError** error) {
    return g_dbus_object_manager_client_new_sync(b, G_DBUS_OBJECT_MANAGER_CLIENT_FLAGS_DO_NOT_AUTO_START, MM, MM_PATH, NULL, NULL, NULL,
                                                 NULL, error);
}

int main(int argc, char** argv) {
    if (argc == 1) {   /* ModemManager has a modem now */
        g_autoptr(GDBusConnection) b = system_bus();
        if (b == NULL) return 0;
        g_autoptr(GError) error = NULL;
        g_autoptr(GVariant) v = g_dbus_connection_call_sync(b, MM, MM_PATH, "org.freedesktop.DBus.ObjectManager", "GetManagedObjects",
                                                            NULL, G_VARIANT_TYPE("(a{oa{sa{sv}}})"), G_DBUS_CALL_FLAGS_NO_AUTO_START,
                                                            5000, NULL, &error);
        if (v == NULL) { fprintf(stderr, "ahl_modem: no ModemManager: %s\n", error->message); return 0; }
        g_autoptr(GVariant) objects = g_variant_get_child_value(v, 0);
        GVariantIter i;
        GVariant* itfs;
        g_variant_iter_init(&i, objects);
        bool found = false;
        while (g_variant_iter_next(&i, "{&o@a{sa{sv}}}", NULL, &itfs)) {
            g_autoptr(GVariant) m = g_variant_lookup_value(itfs, MODEM, NULL);
            found = found || m != NULL;
            g_variant_unref(itfs);
        }
        if (found) puts("modem");
        else fprintf(stderr, "ahl_modem: ModemManager has no modem\n");
        return 0;
    }
    if (argc < 3) { fprintf(stderr, "usage: ahl_modem [FD PROGRAM ARG...]\n"); return 2; }
    const int32_t fd = atoi(argv[1]);
    int32_t sv[2];
    if (fd < 3 || socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sv) != 0) { perror("ahl_modem"); return 1; }
    const pid_t hal = getpid(), child = fork();
    if (child < 0) { perror("ahl_modem: fork"); return 1; }
    if (child == 0) {   /* the helper: ends with the HAL (the process that goes on as PROGRAM) */
        close(sv[0]);
        prctl(PR_SET_PDEATHSIG, SIGKILL);
        if (getppid() != hal) _exit(0);
        sock = sv[1];
        loop = g_main_loop_new(NULL, FALSE);
        received = g_hash_table_new_full(g_str_hash, g_str_equal, g_free, NULL);
        bus = system_bus();
        if (bus != NULL) {
            g_autoptr(GError) error = NULL;
            manager = modems(bus, &error);
            if (manager == NULL) fprintf(stderr, "ahl_modem: ModemManager: %s\n", error->message);
            else {
                g_signal_connect(manager, "interface-proxy-properties-changed", G_CALLBACK(on_changed), NULL);
                g_signal_connect(manager, "object-added", G_CALLBACK(on_object), NULL);
                g_signal_connect(manager, "object-removed", G_CALLBACK(on_object), NULL);
                g_signal_connect(manager, "notify::name-owner", G_CALLBACK(on_owner), NULL);
                g_signal_connect(manager, "interface-proxy-signal", G_CALLBACK(on_signal), NULL);
            }
        }
        send_state();
        g_unix_fd_add(sock, G_IO_IN | G_IO_HUP | G_IO_ERR, on_hal, NULL);
        g_main_loop_run(loop);
        _exit(0);
    }
    close(sv[1]);
    if (dup2(sv[0], fd) < 0) { perror("ahl_modem: dup2"); return 1; }   /* the copy at FD is not close-on-exec */
    if (sv[0] != fd) close(sv[0]);
    else fcntl(fd, F_SETFD, 0);
    execvp(argv[2], argv + 2);
    perror("ahl_modem: exec");
    return 127;
}

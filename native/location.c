/*
 * ahl_location: the location helper of AHL's GNSS HAL (AHL 8.3 §8 Hardware: GeoClue; decision F-R26 of 19.12.2026). The HAL
 * is AHL's own implementation of AOSP's GNSS HAL interface in a sandbox of its own (bionic, no bus:
 * aosp/vendor/ahl/hal/gnss/Gnss.cpp); it gets its locations from this helper over a socket (protocol ahl_location.h).
 *
 *   ahl_location FD PROGRAM ARG...  starts PROGRAM (box.sh hal: the HAL's sandbox) with one end of a socket pair at FD and
 *                                   serves the other end until PROGRAM's side closes
 *
 The world has the GNSS HAL (the GPS) only when it is its GPS (device-world.sh, ahl.Hals): AHL Settings' choice "place
 * set by hand, also as GPS" (mode gps), or "desktop location" (mode desktop) with a satellite receiver of the desktop. What it
 * reports, as the broker keeps it in /data/system/ahl-location (ahl.HostLocation, AHL_LOCATION_CONF; read again while the HAL
 * wants locations, so a change acts at once):
 *  - mode gps (and a place): the place set by hand, its altitude, a receiver's accuracy (AHL_LOCATION_GPS_ACCURACY), at the
 *    HAL's interval: the same place as the world's network provider (owner's decision of 19.12.2026), never the desktop's;
 *  - mode manual: nothing (the place is the network provider's alone: the network's place and the GPS's never differ);
 *  - mode desktop: the desktop's satellite locations: GeoClue's through xdg-desktop-portal's location portal (a session while the HAL
 *    wants locations, its interval as GeoClue's time threshold, exact accuracy asked; the portal asks a Flatpak's user at the
 *    first use and keeps the answer), only those GeoClue made of a receiver's sentences (Description "GPS GGA", "GPS RMC",
 *    "GPS GGA+RMC": geoclue's gclue_location_create_from_nmeas, sources modem GPS and NMEA); GeoClue's others (Wi-Fi, IP, a
 *    static place) are the network provider's, not a receiver's.
 * Never the place in a log.
 */
#define _GNU_SOURCE
#include <fcntl.h>
#include <float.h>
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

#include "ahl_location.h"

#define PORTAL "org.freedesktop.portal.Desktop"
#define OBJECT "/org/freedesktop/portal/desktop"
#define LOCATION "org.freedesktop.portal.Location"

static int32_t sock = -1;
static GMainLoop* loop;
static GDBusConnection* bus;
static bool wanted;          /* the HAL wants locations */
static uint32_t interval;    /* its interval, ms */
static gchar* session;       /* the portal's session (NULL: none) */
static uint32_t started;     /* the interval of the session that runs */
static guint fixes, response;   /* signal subscriptions */
static uint32_t serial;      /* for the tokens */
static guint tick, check;    /* the place's timer (mode gps), the file's check while wanted */
enum { DESKTOP, MANUAL, GPS };
static int32_t mode = -1;    /* the source: the desktop's receiver, none (the place is the network provider's alone), the place */
static struct ahl_location_msg place;   /* the place set by hand, as a fix */

/* the broker's file: mode gps with a place: the place set by hand is the GPS's (place); manual: none; else the desktop's */
static int32_t read_conf(void) {
    g_autofree gchar* text = NULL;
    const char* conf = getenv("AHL_LOCATION_CONF");   /* box.sh: the world's /data/system/ahl-location */
    if (conf == NULL || !g_file_get_contents(conf, &text, NULL, NULL)) return DESKTOP;
    int32_t m = DESKTOP;
    bool lat = false, lon = false;
    struct ahl_location_msg p = {.type = AHL_LOCATION_FIX, .accuracy = AHL_LOCATION_GPS_ACCURACY};
    g_auto(GStrv) lines = g_strsplit(text, "\n", -1);
    for (gchar** l = lines; *l != NULL; l++) {
        if (strcmp(*l, "mode gps") == 0) m = GPS;
        else if (strcmp(*l, "mode manual") == 0) m = MANUAL;
        else if (g_str_has_prefix(*l, "lat ")) { p.latitude = g_ascii_strtod(*l + 4, NULL); lat = true; }
        else if (g_str_has_prefix(*l, "lon ")) { p.longitude = g_ascii_strtod(*l + 4, NULL); lon = true; }
        else if (g_str_has_prefix(*l, "alt ")) { p.altitude = g_ascii_strtod(*l + 4, NULL); p.has |= AHL_LOCATION_HAS_ALTITUDE; }
    }
    if (m != DESKTOP && !(lat && lon)) return MANUAL;   /* no place: none */
    place = p;
    return m;
}

static void send_msg(const struct ahl_location_msg* m) {
    if (send(sock, m, sizeof *m, MSG_NOSIGNAL) != (ssize_t)sizeof *m) perror("ahl_location: send");
}

static void state(uint32_t s) {
    const struct ahl_location_msg m = {.type = AHL_LOCATION_STATE, .interval = s};
    send_msg(&m);
}

static void on_fix(GDBusConnection* c, const gchar* sender, const gchar* path, const gchar* itf, const gchar* signal, GVariant* params, gpointer data) {
    const gchar* s;
    g_autoptr(GVariant) l = NULL;
    g_variant_get(params, "(&o@a{sv})", &s, &l);
    if (session == NULL || strcmp(s, session) != 0) return;
    struct ahl_location_msg m = {.type = AHL_LOCATION_FIX};
    double v;
    guint64 sec = 0, usec = 0;
    if (!g_variant_lookup(l, "Latitude", "d", &m.latitude) || !g_variant_lookup(l, "Longitude", "d", &m.longitude)) return;
    const gchar* d = NULL;
    if (!g_variant_lookup(l, "Description", "&s", &d) || !g_str_has_prefix(d, "GPS ")) {   /* not a receiver's: the network provider's */
        fprintf(stderr, "ahl_location: a location of the desktop not of a satellite receiver: not the GPS's\n");
        return;
    }
    if (!g_variant_lookup(l, "Accuracy", "d", &m.accuracy)) m.accuracy = 0;
    if (g_variant_lookup(l, "Altitude", "d", &v) && v != -DBL_MAX) { m.altitude = v; m.has |= AHL_LOCATION_HAS_ALTITUDE; }   /* GeoClue's unknown: -G_MAXDOUBLE */
    if (g_variant_lookup(l, "Speed", "d", &v) && v >= 0) { m.speed = v; m.has |= AHL_LOCATION_HAS_SPEED; }                     /* unknown: -1 */
    if (g_variant_lookup(l, "Heading", "d", &v) && v >= 0) { m.bearing = v; m.has |= AHL_LOCATION_HAS_BEARING; }
    if (g_variant_lookup(l, "Timestamp", "(tt)", &sec, &usec)) m.time_ms = (int64_t)(sec * 1000 + usec / 1000);
    else m.time_ms = g_get_real_time() / 1000;
    fprintf(stderr, "ahl_location: fix (accuracy %.0f m)\n", m.accuracy);   /* never the place itself in a log */
    send_msg(&m);
}

static void unsubscribe(guint* id) { if (*id) { g_dbus_connection_signal_unsubscribe(bus, *id); *id = 0; } }

static void close_session(void) {
    unsubscribe(&fixes); unsubscribe(&response);
    if (session == NULL) return;
    g_dbus_connection_call(bus, PORTAL, session, "org.freedesktop.portal.Session", "Close", NULL, NULL, G_DBUS_CALL_FLAGS_NONE, -1, NULL, NULL, NULL);
    fprintf(stderr, "ahl_location: session closed\n");
    g_clear_pointer(&session, g_free);
}

static void on_response(GDBusConnection* c, const gchar* sender, const gchar* path, const gchar* itf, const gchar* signal, GVariant* params, gpointer data) {
    guint32 r = 2;
    g_variant_get(params, "(u@a{sv})", &r, NULL);
    unsubscribe(&response);
    fprintf(stderr, "ahl_location: start %s\n", r == 0 ? "allowed" : r == 1 ? "refused" : "failed");
    if (r != 0) close_session();
    state(r == 0 ? 1 : r == 1 ? 0 : 2);
}

/* the request object of a call with the token: /org/freedesktop/portal/desktop/request/SENDER/TOKEN */
static gchar* request_path(const char* token) {
    g_autofree gchar* sender = g_strdup(g_dbus_connection_get_unique_name(bus) + 1);
    for (gchar* p = sender; *p; p++) if (*p == '.') *p = '_';
    return g_strdup_printf(OBJECT "/request/%s/%s", sender, token);
}

static void start_session(void);

static void on_started(GObject* source, GAsyncResult* result, gpointer data) {
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) reply = g_dbus_connection_call_finish(bus, result, &error);
    if (reply == NULL) { fprintf(stderr, "ahl_location: Start: %s\n", error->message); close_session(); state(2); }
}

static void on_created(GObject* source, GAsyncResult* result, gpointer data) {
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) reply = g_dbus_connection_call_finish(bus, result, &error);
    if (reply == NULL) {   /* no portal, or the desktop's location services are off (the portal's lockdown: not allowed) */
        g_autofree gchar* name = g_dbus_error_get_remote_error(error);
        fprintf(stderr, "ahl_location: CreateSession: %s\n", error->message);
        state(name != NULL && strcmp(name, "org.freedesktop.portal.Error.NotAllowed") == 0 ? 0 : 2);
        return;
    }
    g_variant_get(reply, "(o)", &session);
    if (!wanted || started != interval) { close_session(); if (wanted) start_session(); return; }   /* changed meanwhile */
    fixes = g_dbus_connection_signal_subscribe(bus, PORTAL, LOCATION, "LocationUpdated", OBJECT, NULL, G_DBUS_SIGNAL_FLAGS_NONE, on_fix, NULL, NULL);
    g_autofree gchar* token = g_strdup_printf("ahl%u", ++serial);
    g_autofree gchar* req = request_path(token);
    response = g_dbus_connection_signal_subscribe(bus, PORTAL, "org.freedesktop.portal.Request", "Response", req, NULL, G_DBUS_SIGNAL_FLAGS_NONE, on_response, NULL, NULL);
    GVariantBuilder o;
    g_variant_builder_init(&o, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&o, "{sv}", "handle_token", g_variant_new_string(token));
    g_dbus_connection_call(bus, PORTAL, OBJECT, LOCATION, "Start", g_variant_new("(osa{sv})", session, "", &o), G_VARIANT_TYPE("(o)"),
                           G_DBUS_CALL_FLAGS_NONE, G_MAXINT, NULL, on_started, NULL);
}

static void start_session(void) {
    GVariantBuilder o;
    g_autofree gchar* token = g_strdup_printf("ahl%u", ++serial);
    started = interval;
    g_variant_builder_init(&o, G_VARIANT_TYPE_VARDICT);
    g_variant_builder_add(&o, "{sv}", "session_handle_token", g_variant_new_string(token));
    g_variant_builder_add(&o, "{sv}", "distance-threshold", g_variant_new_uint32(0));
    g_variant_builder_add(&o, "{sv}", "time-threshold", g_variant_new_uint32(interval / 1000));   /* GeoClue's: seconds */
    g_variant_builder_add(&o, "{sv}", "accuracy", g_variant_new_uint32(5));                      /* exact */
    g_dbus_connection_call(bus, PORTAL, OBJECT, LOCATION, "CreateSession", g_variant_new("(a{sv})", &o), G_VARIANT_TYPE("(o)"),
                           G_DBUS_CALL_FLAGS_NONE, -1, NULL, on_created, NULL);
    fprintf(stderr, "ahl_location: session asked (interval %u ms)\n", interval);
}

/* the portal went (its sessions with it) or came: a session that is wanted is asked for anew */
static void on_portal_gone(GDBusConnection* c, const gchar* name, gpointer data) {
    unsubscribe(&fixes); unsubscribe(&response);
    if (session != NULL) fprintf(stderr, "ahl_location: the portal went\n");
    g_clear_pointer(&session, g_free);
}
static void on_portal(GDBusConnection* c, const gchar* name, const gchar* owner, gpointer data) {
    if (wanted && mode == DESKTOP && session == NULL) start_session();
}

static gboolean on_tick(gpointer data) {
    place.time_ms = g_get_real_time() / 1000;
    fprintf(stderr, "ahl_location: the place set by hand (accuracy %.0f m)\n", place.accuracy);
    send_msg(&place);
    return G_SOURCE_CONTINUE;
}

static void stop_tick(void) { if (tick) { g_source_remove(tick); tick = 0; } }

/* the source the file says while the HAL wants locations: the place at the HAL's interval, none, or the portal's session */
static void apply(void) {
    const int32_t was = mode;
    mode = read_conf();
    if (mode != DESKTOP) close_session();
    if (mode == GPS) {
        if (tick == 0 || was != GPS) { stop_tick(); state(1); on_tick(NULL); tick = g_timeout_add(interval < 1000 ? 1000 : interval, on_tick, NULL); }
        return;
    }
    stop_tick();
    if (mode == MANUAL) { if (was != MANUAL) fprintf(stderr, "ahl_location: the place set by hand is the network provider's alone: no GPS location\n"); return; }
    if (bus == NULL) state(2);
    else if (session == NULL) start_session();
    else if (started != interval) { close_session(); start_session(); }
}

static gboolean on_check(gpointer data) {
    const int32_t was = mode;
    const struct ahl_location_msg old = place;
    const int32_t now = read_conf();
    if (now != was || (now == GPS && (old.latitude != place.latitude || old.longitude != place.longitude || old.altitude != place.altitude || old.has != place.has))) {
        stop_tick(); mode = -1; apply();   /* another source or another place: from anew */
    }
    return G_SOURCE_CONTINUE;
}

static gboolean on_hal(gint fd, GIOCondition condition, gpointer data) {
    struct ahl_location_msg m;
    const ssize_t n = recv(sock, &m, sizeof m, MSG_DONTWAIT);
    if (n != (ssize_t)sizeof m) { g_main_loop_quit(loop); return G_SOURCE_REMOVE; }   /* the HAL ended */
    if (m.type == AHL_LOCATION_START) {
        const bool restart = interval != m.interval;
        wanted = true; interval = m.interval;
        if (restart) stop_tick();
        apply();
        if (check == 0) check = g_timeout_add_seconds(2, on_check, NULL);
    } else if (m.type == AHL_LOCATION_STOP) {
        wanted = false;
        stop_tick();
        if (check) { g_source_remove(check); check = 0; }
        if (bus != NULL) close_session();
    }
    return G_SOURCE_CONTINUE;
}

static GDBusConnection* session_bus(void) {
    g_autoptr(GError) error = NULL;
    GDBusConnection* b = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, &error);
    if (b == NULL) { fprintf(stderr, "ahl_location: no session bus: %s\n", error->message); return NULL; }
    g_dbus_connection_set_exit_on_close(b, FALSE);
    return b;
}

int main(int argc, char** argv) {
    if (argc < 3) { fprintf(stderr, "usage: ahl_location FD PROGRAM ARG...\n"); return 2; }
    const int32_t fd = atoi(argv[1]);
    int32_t sv[2];
    if (fd < 3 || socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sv) != 0) { perror("ahl_location"); return 1; }
    const pid_t hal = getpid(), child = fork();
    if (child < 0) { perror("ahl_location: fork"); return 1; }
    if (child == 0) {   /* the helper: ends with the HAL (the process that goes on as PROGRAM) */
        close(sv[0]);
        prctl(PR_SET_PDEATHSIG, SIGKILL);
        if (getppid() != hal) _exit(0);
        sock = sv[1];
        loop = g_main_loop_new(NULL, FALSE);
        bus = session_bus();
        if (bus != NULL) g_bus_watch_name_on_connection(bus, PORTAL, G_BUS_NAME_WATCHER_FLAGS_NONE, on_portal, on_portal_gone, NULL, NULL);
        g_unix_fd_add(sock, G_IO_IN | G_IO_HUP | G_IO_ERR, on_hal, NULL);
        g_main_loop_run(loop);
        _exit(0);
    }
    close(sv[1]);
    if (dup2(sv[0], fd) < 0) { perror("ahl_location: dup2"); return 1; }   /* the copy at FD is not close-on-exec */
    if (sv[0] != fd) close(sv[0]);
    else fcntl(fd, F_SETFD, 0);
    execvp(argv[2], argv + 2);
    perror("ahl_location: exec");
    return 127;
}

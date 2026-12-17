/*
 * ahl_location: the location helper of AHL's GNSS HAL (AHL 8.3 §8 Hardware: GeoClue). The HAL is AHL's own implementation of
 * AOSP's GNSS HAL interface in a sandbox of its own (bionic, no bus: aosp/vendor/ahl/hal/gnss/Gnss.cpp); it gets the
 * desktop's location from this helper over a socket (protocol ahl_location.h).
 *
 *   ahl_location                    prints "location" if the desktop has a location portal (org.freedesktop.portal.Location
 *                                   on the session bus): the hardware feature a world starts with (device-world.sh)
 *   ahl_location FD PROGRAM ARG...  starts PROGRAM (box.sh hal: the HAL's sandbox) with one end of a socket pair at FD and
 *                                   serves the other end until PROGRAM's side closes
 *
 * The desktop's location is GeoClue's, through xdg-desktop-portal's location portal, natively and in a Flatpak alike (the
 * portal asks the user for a Flatpak's first use and keeps the answer; a program of the host gets it without a question): a
 * session of the portal while the HAL wants locations (CreateSession with the HAL's interval as GeoClue's time threshold,
 * Start, every LocationUpdated a fix), closed when it wants none (GeoClue stops). Accuracy is asked as exact; the portal
 * lowers it to what the user allowed. No location of its own: without the portal, GeoClue or the user's yes there is none.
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
    fixes = g_dbus_connection_signal_subscribe(bus, PORTAL, LOCATION, "LocationUpdated", OBJECT, session, G_DBUS_SIGNAL_FLAGS_NONE, on_fix, NULL, NULL);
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
    if (wanted && session == NULL) start_session();
}

static gboolean on_hal(gint fd, GIOCondition condition, gpointer data) {
    struct ahl_location_msg m;
    const ssize_t n = recv(sock, &m, sizeof m, MSG_DONTWAIT);
    if (n != (ssize_t)sizeof m) { g_main_loop_quit(loop); return G_SOURCE_REMOVE; }   /* the HAL ended */
    if (m.type == AHL_LOCATION_START) {
        wanted = true; interval = m.interval;
        if (bus == NULL) state(2);
        else if (session == NULL) start_session();
        else if (started != interval) { close_session(); start_session(); }
    } else if (m.type == AHL_LOCATION_STOP) {
        wanted = false;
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
    if (argc == 1) {   /* the portal's version: it has the interface (activated as by any client) */
        g_autoptr(GDBusConnection) b = session_bus();
        if (b == NULL) return 0;
        g_autoptr(GError) error = NULL;
        g_autoptr(GVariant) v = g_dbus_connection_call_sync(b, PORTAL, OBJECT, "org.freedesktop.DBus.Properties", "Get",
                                                            g_variant_new("(ss)", LOCATION, "version"), G_VARIANT_TYPE("(v)"),
                                                            G_DBUS_CALL_FLAGS_NONE, 5000, NULL, &error);
        if (v != NULL) puts("location");
        else fprintf(stderr, "ahl_location: no location portal: %s\n", error->message);
        return 0;
    }
    if (argc < 3) { fprintf(stderr, "usage: ahl_location [FD PROGRAM ARG...]\n"); return 2; }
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

/*
 * ahl_sensors: the sensors helper of AHL's sensors HAL (AHL 8.3 §8 Hardware: sensors). The HAL is AOSP's sensors multi-HAL
 * with AHL's sub-HAL in a sandbox of its own (bionic, no bus); the sub-HAL (aosp/vendor/ahl/hal/sensors/SubHal.cpp) gets the
 * desktop's sensors from this helper over a socket (protocol ahl_sensors.h).
 *
 *   ahl_sensors                         prints the sensors the desktop has now, one name per line (light, proximity,
 *                                       orientation): the sensors a world starts with (device-world.sh)
 *   ahl_sensors FD BOOT PROGRAM ARG...  starts PROGRAM (box.sh hal: the HAL's sandbox) with one end of a socket pair at FD
 *                                       and serves the other end until PROGRAM's side closes; BOOT: the names the world
 *                                       started with, separated by spaces
 *
 * The desktop's sensors are those of iio-sensor-proxy (net.hadess.SensorProxy on the system bus), as a desktop's shell reads
 * them:
 *   HasAmbientLight with LightLevelUnit "lux": LightLevel         the light in lux (a "vendor" unit is no lux: no sensor)
 *   HasProximity: ProximityNear                                    near or not
 *   HasAccelerometer: AccelerometerOrientation                     the side that is up: normal, right-up, bottom-up, left-up
 * The service updates a reading only while a client has claimed the sensor: a sensor is claimed while the HAL has it
 * active, and released after. A claim the service refuses (polkit: no active session) is the answer to the HAL's
 * activation: the sensor is not activated, as a device's sensor that cannot be enabled (the app's registerListener is
 * false), and the reason is in the HAL's log. Its compass is GeoClue's alone and its heading alone is no Android sensor: not read.
 * Without the system bus or the service's name (in a Flatpak: without the right to talk to it) there is no sensor.
 */
#define _GNU_SOURCE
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

#include "ahl_sensors.h"

#define SERVICE "net.hadess.SensorProxy"
#define OBJECT "/net/hadess/SensorProxy"

struct kind {
    const char* name;       /* in BOOT and the list printed */
    const char* has;        /* the service's properties and methods */
    const char* reading;
    const char* claim;
    const char* release;
};
static const struct kind kinds[AHL_SENSOR_COUNT] = {
    [AHL_SENSOR_LIGHT] = {"light", "HasAmbientLight", "LightLevel", "ClaimLight", "ReleaseLight"},
    [AHL_SENSOR_PROXIMITY] = {"proximity", "HasProximity", "ProximityNear", "ClaimProximity", "ReleaseProximity"},
    [AHL_SENSOR_ORIENTATION] = {"orientation", "HasAccelerometer", "AccelerometerOrientation", "ClaimAccelerometer", "ReleaseAccelerometer"},
};

struct sensor {
    bool present;    /* as told to the HAL */
    bool wanted;     /* the HAL has it active */
    bool claiming;   /* a claim is on its way */
    bool claimed;
    bool answer;     /* the HAL waits for the answer to its activation */
};

static int32_t sock = -1;
static GMainLoop* loop;
static GDBusProxy* proxy;
static bool started;   /* the HAL's START has come */
static struct sensor sensors[AHL_SENSOR_COUNT];

static void send_msg(uint32_t type, uint32_t sensor, double value) {
    const struct ahl_sensors_msg m = {.type = type, .sensor = sensor, .value = value};
    if (send(sock, &m, sizeof m, MSG_NOSIGNAL) != (ssize_t)sizeof m) perror("ahl_sensors: send");
}

/* the desktop has the sensor now */
static bool has(GDBusProxy* p, uint32_t k) {
    if (p == NULL) return false;
    g_autofree gchar* owner = g_dbus_proxy_get_name_owner(p);
    if (owner == NULL) return false;
    g_autoptr(GVariant) v = g_dbus_proxy_get_cached_property(p, kinds[k].has);
    if (v == NULL || !g_variant_is_of_type(v, G_VARIANT_TYPE_BOOLEAN) || !g_variant_get_boolean(v)) return false;
    if (k == AHL_SENSOR_LIGHT) {
        g_autoptr(GVariant) unit = g_dbus_proxy_get_cached_property(p, "LightLevelUnit");
        return unit != NULL && g_variant_is_of_type(unit, G_VARIANT_TYPE_STRING) && strcmp(g_variant_get_string(unit, NULL), "lux") == 0;
    }
    return true;
}

/* a reading of the service as the protocol's value; false: none (an orientation that is not known) */
static bool reading(uint32_t k, GVariant* v, double* value) {
    if (k == AHL_SENSOR_LIGHT && g_variant_is_of_type(v, G_VARIANT_TYPE_DOUBLE)) { *value = g_variant_get_double(v); return true; }
    if (k == AHL_SENSOR_PROXIMITY && g_variant_is_of_type(v, G_VARIANT_TYPE_BOOLEAN)) { *value = g_variant_get_boolean(v) ? 1 : 0; return true; }
    if (k == AHL_SENSOR_ORIENTATION && g_variant_is_of_type(v, G_VARIANT_TYPE_STRING)) {
        static const char* const sides[] = {"normal", "right-up", "bottom-up", "left-up"};
        for (uint32_t i = 0; i < G_N_ELEMENTS(sides); i++)
            if (strcmp(g_variant_get_string(v, NULL), sides[i]) == 0) { *value = i; return true; }
    }
    return false;
}

static void send_reading(uint32_t k, GVariant* v) {
    double value;
    if (sensors[k].claimed && sensors[k].wanted && reading(k, v, &value)) send_msg(AHL_SENSORS_VALUE, k, value);
}

/* the answer to the HAL's activation, if it waits for one */
static void answered(uint32_t k, bool active) {
    if (!sensors[k].answer) return;
    sensors[k].answer = false;
    send_msg(AHL_SENSORS_ACTIVATED, k, active ? 1 : 0);
}

static void release(uint32_t k) {
    sensors[k].claimed = false;
    g_dbus_proxy_call(proxy, kinds[k].release, NULL, G_DBUS_CALL_FLAGS_NONE, -1, NULL, NULL, NULL);
}

/* the reading of now, asked from the service itself: the proxy's copy is as old as the last change it was sent */
static void on_got(GObject* source, GAsyncResult* result, gpointer data) {
    const uint32_t k = GPOINTER_TO_UINT(data);
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) reply = g_dbus_connection_call_finish(G_DBUS_CONNECTION(source), result, &error);
    if (reply == NULL) { fprintf(stderr, "ahl_sensors: %s: %s\n", kinds[k].reading, error->message); return; }
    g_autoptr(GVariant) v = NULL;
    g_variant_get(reply, "(v)", &v);
    send_reading(k, v);
}

static void on_claimed(GObject* source, GAsyncResult* result, gpointer data) {
    const uint32_t k = GPOINTER_TO_UINT(data);
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) reply = g_dbus_proxy_call_finish(G_DBUS_PROXY(source), result, &error);
    sensors[k].claiming = false;
    if (reply == NULL) {   /* refused: an activation that waits fails; one before stays silent until the next activation */
        fprintf(stderr, "ahl_sensors: %s: %s%s\n", kinds[k].claim, error->message, sensors[k].answer ? ": the sensor is not activated" : "");
        if (sensors[k].answer) sensors[k].wanted = false;
        answered(k, false);
        return;
    }
    sensors[k].claimed = true;
    answered(k, true);
    if (!sensors[k].wanted || !sensors[k].present) { release(k); return; }
    fprintf(stderr, "ahl_sensors: %s claimed\n", kinds[k].name);
    g_dbus_connection_call(g_dbus_proxy_get_connection(proxy), SERVICE, OBJECT, "org.freedesktop.DBus.Properties", "Get",
                           g_variant_new("(ss)", SERVICE, kinds[k].reading), G_VARIANT_TYPE("(v)"), G_DBUS_CALL_FLAGS_NONE, -1, NULL,
                           on_got, GUINT_TO_POINTER(k));
}

/* what the desktop has, told to the HAL; a wanted sensor that is there is claimed */
static void update(void) {
    if (!started) return;
    for (uint32_t k = 0; k < AHL_SENSOR_COUNT; k++) {
        struct sensor* s = &sensors[k];
        const bool present = has(proxy, k);
        if (present != s->present) {
            s->present = present;
            if (!present) s->claimed = false;   /* the service is gone, or its sensor: so is the claim */
            fprintf(stderr, "ahl_sensors: %s %s\n", kinds[k].name, present ? "there" : "gone");
            send_msg(AHL_SENSORS_PRESENT, k, present ? 1 : 0);
        }
        if (present && s->wanted && !s->claimed && !s->claiming) {
            s->claiming = true;
            g_dbus_proxy_call(proxy, kinds[k].claim, NULL, G_DBUS_CALL_FLAGS_NONE, -1, NULL, on_claimed, GUINT_TO_POINTER(k));
        }
    }
}

static void on_properties(GDBusProxy* p, GVariant* changed, GStrv invalidated, gpointer data) {
    update();
    for (uint32_t k = 0; k < AHL_SENSOR_COUNT; k++) {
        g_autoptr(GVariant) v = g_variant_lookup_value(changed, kinds[k].reading, NULL);
        if (v != NULL) send_reading(k, v);
    }
}

static void on_owner(GObject* p, GParamSpec* spec, gpointer data) { update(); }

static gboolean on_hal(gint fd, GIOCondition condition, gpointer data) {
    struct ahl_sensors_msg m;
    const ssize_t n = recv(sock, &m, sizeof m, MSG_DONTWAIT);
    if (n != (ssize_t)sizeof m) { g_main_loop_quit(loop); return G_SOURCE_REMOVE; }   /* the HAL ended */
    if (m.type == AHL_SENSORS_START) {
        for (uint32_t k = 0; k < AHL_SENSOR_COUNT; k++) {
            if (sensors[k].claimed) release(k);
            sensors[k].wanted = sensors[k].present = false;
        }
        started = true;
        update();
    } else if (m.type == AHL_SENSORS_ACTIVATE && m.sensor < AHL_SENSOR_COUNT) {
        struct sensor* s = &sensors[m.sensor];
        s->wanted = m.value != 0;
        if (s->wanted) {
            s->answer = true;
            update();
            if (!s->claiming) answered(m.sensor, true);   /* claimed already, or not there: silent until it is */
        } else if (s->claimed) { release(m.sensor); fprintf(stderr, "ahl_sensors: %s released\n", kinds[m.sensor].name); }
    }
    return G_SOURCE_CONTINUE;
}

/* the service on the system bus; NULL: no bus. Never started by this (a machine with sensors runs it) */
static GDBusProxy* service(void) {
    g_autoptr(GError) error = NULL;
    g_autoptr(GDBusConnection) bus = g_bus_get_sync(G_BUS_TYPE_SYSTEM, NULL, &error);
    if (bus == NULL) { fprintf(stderr, "ahl_sensors: no system bus: %s\n", error->message); return NULL; }
    g_dbus_connection_set_exit_on_close(bus, FALSE);
    GDBusProxy* p = g_dbus_proxy_new_sync(bus, G_DBUS_PROXY_FLAGS_DO_NOT_AUTO_START, NULL, SERVICE, OBJECT, SERVICE, NULL, &error);
    if (p == NULL) fprintf(stderr, "ahl_sensors: %s: %s\n", SERVICE, error->message);
    return p;
}

static void serve(const char* boot) {
    g_auto(GStrv) names = g_strsplit_set(boot, " ,\n", -1);
    for (uint32_t k = 0; k < AHL_SENSOR_COUNT; k++)
        if (g_strv_contains((const gchar* const*)names, kinds[k].name)) send_msg(AHL_SENSORS_BOOT, k, 0);
    send_msg(AHL_SENSORS_READY, 0, 0);
    loop = g_main_loop_new(NULL, FALSE);
    g_unix_fd_add(sock, G_IO_IN | G_IO_HUP | G_IO_ERR, on_hal, NULL);
    proxy = service();
    if (proxy != NULL) {
        g_signal_connect(proxy, "g-properties-changed", G_CALLBACK(on_properties), NULL);
        g_signal_connect(proxy, "notify::g-name-owner", G_CALLBACK(on_owner), NULL);
    }
    g_main_loop_run(loop);
}

int main(int argc, char** argv) {
    if (argc == 1) {
        g_autoptr(GDBusProxy) p = service();
        for (uint32_t k = 0; k < AHL_SENSOR_COUNT; k++)
            if (has(p, k)) puts(kinds[k].name);
        return 0;
    }
    if (argc < 4) { fprintf(stderr, "usage: ahl_sensors [FD BOOT PROGRAM ARG...]\n"); return 2; }
    const int32_t fd = atoi(argv[1]);
    int32_t sv[2];
    if (fd < 3 || socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sv) != 0) { perror("ahl_sensors"); return 1; }
    const pid_t hal = getpid(), child = fork();
    if (child < 0) { perror("ahl_sensors: fork"); return 1; }
    if (child == 0) {   /* the helper: ends with the HAL (the process that goes on as PROGRAM) */
        close(sv[0]);
        prctl(PR_SET_PDEATHSIG, SIGKILL);
        if (getppid() != hal) _exit(0);
        sock = sv[1];
        serve(argv[2]);
        _exit(0);
    }
    close(sv[1]);
    if (dup2(sv[0], fd) < 0) { perror("ahl_sensors: dup2"); return 1; }   /* the copy at FD is not close-on-exec */
    if (sv[0] != fd) close(sv[0]);
    else fcntl(fd, F_SETFD, 0);
    execvp(argv[3], argv + 3);
    perror("ahl_sensors: exec");
    return 127;
}

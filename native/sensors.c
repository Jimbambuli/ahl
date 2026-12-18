/*
 * ahl_sensors: the sensors helper of AHL's sensors HAL (AHL 8.3 §8 Hardware: sensors). The HAL is AOSP's sensors multi-HAL
 * with AHL's sub-HAL in a sandbox of its own (bionic, no bus); the sub-HAL (aosp/vendor/ahl/hal/sensors/SubHal.cpp) gets the
 * desktop's sensors from this helper over a socket (protocol ahl_sensors.h).
 *
 *   ahl_sensors                         prints the sensors the desktop has now, one name per line (light, proximity,
 *                                       orientation, magnetic_field, magnetic_field_uncalibrated): the sensors a world starts
 *                                       with (device-world.sh)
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
 *
 * The magnetometer is SensorFW's (sensord: com.nokia.SensorService on the system bus, where a Linux phone's desktop runs it), as
 * waydroid-sensors reads it; iio-sensor-proxy has none (its compass is a heading alone). sensord's interface
 * (sailfishos/sensorfw: core/sensormanager_a.h, core/abstractsensor_a.h, core/sockethandler.cpp):
 *   /SensorManager local.SensorManager: loadPlugin("magnetometersensor"), requestSensor(id, pid) -> a session (-1: refused),
 *     releaseSensor(id, session, pid)
 *   /SensorManager/magnetometersensor local.MagnetometerSensor: start, stop, setInterval (ms), getAvailableIntervals (ms),
 *     getAvailableDataRanges (nT)
 *   the session's samples on its data socket /run/sensord.sock (SENSORFW_SOCKET_PATH instead, as waydroid-sensors has it): the
 *     client writes its session, sensord a byte; then frames of a count and CalibratedMagneticFieldData (a timestamp in us of
 *     CLOCK_MONOTONIC, the calibrated and the raw field in nT, the calibration level 0..3)
 * The service has the magnetometer when it loads its plugin and names its intervals and data range (the sensors' minimum and
 * maximum period, range and resolution; asked with a session of their own, released at once). Both of Android's magnetic field
 * sensors are that one magnetometer: a session runs while one of them is active, at the shorter period wanted; a sample is the
 * calibrated field with the level as the accuracy and the raw field with the bias between them, in µT, at the time SensorFW
 * measured it (CLOCK_BOOTTIME, Android's elapsedRealtimeNanos). A session the service refuses fails the activation. Without
 * the service's name or its socket (in a Flatpak: without the right to talk to it or to the socket) there is no magnetometer.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <sys/un.h>
#include <time.h>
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
#define FW_SERVICE "com.nokia.SensorService"
#define FW_MANAGER "/SensorManager"
#define FW_MANAGER_ITF "local.SensorManager"
#define FW_PLUGIN "magnetometersensor"
#define FW_OBJECT "/SensorManager/magnetometersensor"
#define FW_ITF "local.MagnetometerSensor"
#define FW_SOCKET "/run/sensord.sock"

/* a sample of SensorFW's magnetometer on its data socket (datatypes/orientationdata.h: CalibratedMagneticFieldData) */
struct fw_sample {
    uint64_t timestamp;   /* us of CLOCK_MONOTONIC */
    int32_t x, y, z;      /* calibrated, nT */
    int32_t rx, ry, rz;   /* raw, nT */
    int32_t level;        /* calibration level 0..3 */
};
_Static_assert(sizeof(struct fw_sample) == 40, "sensord's CalibratedMagneticFieldData");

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
    [AHL_SENSOR_MAGNETIC_FIELD] = {"magnetic_field"},                              /* SensorFW's */
    [AHL_SENSOR_MAGNETIC_FIELD_UNCALIBRATED] = {"magnetic_field_uncalibrated"},
};
static bool sensorfw(uint32_t k) { return k == AHL_SENSOR_MAGNETIC_FIELD || k == AHL_SENSOR_MAGNETIC_FIELD_UNCALIBRATED; }

struct sensor {
    bool present;    /* as told to the HAL */
    bool wanted;     /* the HAL has it active */
    bool claiming;   /* a claim is on its way */
    bool claimed;
    bool answer;     /* the HAL waits for the answer to its activation */
};

/* SensorFW's magnetometer */
static struct {
    bool there;                  /* the service has it (and named its info) */
    int32_t min_us, max_us;      /* its fastest and slowest period */
    float range, resolution;     /* µT */
    int32_t session;             /* -1: none */
    int32_t sock;                /* the session's data socket */
    guint watch;
    int32_t interval_ms;         /* asked of the session, 0: not yet */
} fw = {.session = -1, .sock = -1};
static int64_t rate_us[AHL_SENSOR_COUNT];   /* the period the HAL wants of a continuous sensor */

static int32_t sock = -1;
static GMainLoop* loop;
static GDBusConnection* sysbus;
static GDBusProxy* proxy;
static bool started;   /* the HAL's START has come */
static struct sensor sensors[AHL_SENSOR_COUNT];

static void send_whole(const struct ahl_sensors_msg* m) {
    if (send(sock, m, sizeof *m, MSG_NOSIGNAL) != (ssize_t)sizeof *m) perror("ahl_sensors: send");
}

static void send_msg(uint32_t type, uint32_t sensor, double value) {
    struct ahl_sensors_msg m = {.type = type, .sensor = sensor, .value = value};
    if (sensorfw(sensor) && (type == AHL_SENSORS_BOOT || (type == AHL_SENSORS_PRESENT && value != 0))) {   /* its info */
        m.min_delay_us = fw.min_us; m.max_delay_us = fw.max_us; m.max_range = fw.range; m.resolution = fw.resolution;
    }
    send_whole(&m);
}

/* the desktop has the sensor now */
static bool has(GDBusProxy* p, uint32_t k) {
    if (sensorfw(k)) return fw.there;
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

static void update(void);

/* ---- SensorFW's magnetometer */

/* a call of sensord, NULL: failed (the reason in the log) */
static GVariant* fw_call(const char* path, const char* itf, const char* method, GVariant* args, const char* type) {
    g_autoptr(GError) error = NULL;
    GVariant* r = g_dbus_connection_call_sync(sysbus, FW_SERVICE, path, itf, method, args, type ? G_VARIANT_TYPE(type) : NULL,
                                              G_DBUS_CALL_FLAGS_NO_AUTO_START, 3000, NULL, &error);
    if (r == NULL) fprintf(stderr, "ahl_sensors: SensorFW %s: %s\n", method, error->message);
    return r;
}

static void fw_call_async(const char* path, const char* itf, const char* method, GVariant* args) {
    g_dbus_connection_call(sysbus, FW_SERVICE, path, itf, method, args, NULL, G_DBUS_CALL_FLAGS_NO_AUTO_START, 3000, NULL, NULL, NULL);
}

/* a session of the magnetometer, -1: refused */
static int32_t fw_request(void) {
    g_autoptr(GVariant) r = fw_call(FW_MANAGER, FW_MANAGER_ITF, "requestSensor", g_variant_new("(sx)", FW_PLUGIN, (gint64)getpid()), "(i)");
    int32_t session = -1;
    if (r != NULL) g_variant_get(r, "(i)", &session);
    return session;
}

static void fw_release(int32_t session) {
    fw_call_async(FW_MANAGER, FW_MANAGER_ITF, "releaseSensor", g_variant_new("(six)", FW_PLUGIN, session, (gint64)getpid()));
}

/* the extremes of a list of DataRange (min, max, resolution) */
static bool fw_ranges(const char* method, double* lo, double* hi, double* resolution) {
    g_autoptr(GVariant) r = fw_call(FW_OBJECT, FW_ITF, method, NULL, "(a(ddd))");
    if (r == NULL) return false;
    g_autoptr(GVariantIter) it = NULL;
    double a, b, c;
    bool any = false;
    g_variant_get(r, "(a(ddd))", &it);
    while (g_variant_iter_next(it, "(ddd)", &a, &b, &c)) {
        if (!any || a < *lo) *lo = a;
        if (!any || b > *hi) *hi = b;
        if (!any || (c > 0 && (c < *resolution || *resolution <= 0))) *resolution = c;
        any = true;
    }
    return any;
}

/* whether the service has the magnetometer, with its info (fw.there) */
static void fw_probe(void) {
    fw.there = false;
    if (sysbus == NULL) return;
    g_autoptr(GVariant) loaded = fw_call(FW_MANAGER, FW_MANAGER_ITF, "loadPlugin", g_variant_new("(s)", FW_PLUGIN), "(b)");
    gboolean ok = FALSE;
    if (loaded != NULL) g_variant_get(loaded, "(b)", &ok);
    if (!ok) { if (loaded != NULL) fprintf(stderr, "ahl_sensors: SensorFW has no magnetometer\n"); return; }
    const int32_t session = fw_request();
    if (session < 0) { fprintf(stderr, "ahl_sensors: SensorFW gives no session of its magnetometer\n"); return; }
    double imin = 0, imax = 0, ires = 0, rmin = 0, rmax = 0, rres = 0;
    const bool intervals = fw_ranges("getAvailableIntervals", &imin, &imax, &ires);
    const bool ranges = fw_ranges("getAvailableDataRanges", &rmin, &rmax, &rres);
    fw_release(session);
    if (!intervals || !ranges || imin <= 0 || imax < imin || (rmin == 0 && rmax == 0)) {
        fprintf(stderr, "ahl_sensors: SensorFW names no intervals or range of its magnetometer: not used\n");
        return;
    }
    fw.min_us = (int32_t)(imin * 1000);
    fw.max_us = (int32_t)(imax * 1000);
    fw.range = (float)(MAX(-rmin, rmax) / 1000);
    fw.resolution = (float)(rres > 0 ? rres / 1000 : 0.001);   /* without one: the unit of its samples, 1 nT */
    fw.there = true;
}

static void fw_rate(void) {
    int64_t us = 0;
    for (uint32_t k = 0; k < AHL_SENSOR_COUNT; k++)
        if (sensorfw(k) && sensors[k].wanted && rate_us[k] > 0 && (us == 0 || rate_us[k] < us)) us = rate_us[k];
    if (us == 0) return;
    if (us < fw.min_us) us = fw.min_us;
    const int32_t ms = (int32_t)MAX(1, (us + 500) / 1000);
    if (ms == fw.interval_ms) return;
    fw.interval_ms = ms;
    fw_call_async(FW_OBJECT, FW_ITF, "setInterval", g_variant_new("(ii)", fw.session, ms));
}

/* the session ends; calls: tell the service (not when it is gone) */
static void fw_end(bool calls) {
    if (fw.session < 0) return;
    if (calls) {
        fw_call_async(FW_OBJECT, FW_ITF, "stop", g_variant_new("(i)", fw.session));
        fw_release(fw.session);
    }
    if (fw.watch != 0) g_source_remove(fw.watch);
    if (fw.sock >= 0) close(fw.sock);
    fw.watch = 0; fw.sock = -1; fw.session = -1; fw.interval_ms = 0;
    for (uint32_t k = 0; k < AHL_SENSOR_COUNT; k++)
        if (sensorfw(k)) sensors[k].claimed = false;
    fprintf(stderr, "ahl_sensors: SensorFW's magnetometer released\n");
}

static bool recv_all(int32_t fd, void* buffer, size_t size) {
    return recv(fd, buffer, size, MSG_WAITALL) == (ssize_t)size;
}

/* the session's samples */
static gboolean on_fw_data(gint fd, GIOCondition condition, gpointer data) {
    uint32_t count;
    if (!recv_all(fw.sock, &count, sizeof count) || count > 1000) {
        fprintf(stderr, "ahl_sensors: SensorFW's data socket ended\n");
        fw.watch = 0;
        fw_end(false);
        return G_SOURCE_REMOVE;
    }
    struct timespec mono, boot;
    clock_gettime(CLOCK_MONOTONIC, &mono);
    clock_gettime(CLOCK_BOOTTIME, &boot);
    const int64_t offset = (boot.tv_sec - mono.tv_sec) * 1000000000LL + (boot.tv_nsec - mono.tv_nsec);
    for (uint32_t i = 0; i < count; i++) {
        struct fw_sample f;
        if (!recv_all(fw.sock, &f, sizeof f)) break;
        const int64_t time = (int64_t)f.timestamp * 1000 + offset;
        if (sensors[AHL_SENSOR_MAGNETIC_FIELD].claimed && sensors[AHL_SENSOR_MAGNETIC_FIELD].wanted) {
            struct ahl_sensors_msg m = {.type = AHL_SENSORS_VALUE, .sensor = AHL_SENSOR_MAGNETIC_FIELD, .time = time,
                                        .vec = {f.x / 1000.0f, f.y / 1000.0f, f.z / 1000.0f}, .accuracy = CLAMP(f.level, 0, 3)};
            send_whole(&m);
        }
        if (sensors[AHL_SENSOR_MAGNETIC_FIELD_UNCALIBRATED].claimed && sensors[AHL_SENSOR_MAGNETIC_FIELD_UNCALIBRATED].wanted) {
            struct ahl_sensors_msg m = {.type = AHL_SENSORS_VALUE, .sensor = AHL_SENSOR_MAGNETIC_FIELD_UNCALIBRATED, .time = time,
                                        .vec = {f.rx / 1000.0f, f.ry / 1000.0f, f.rz / 1000.0f, (f.rx - f.x) / 1000.0f,
                                                (f.ry - f.y) / 1000.0f, (f.rz - f.z) / 1000.0f},
                                        .accuracy = CLAMP(f.level, 0, 3)};
            send_whole(&m);
        }
    }
    return G_SOURCE_CONTINUE;
}

/* the session's data socket: its session written, sensord's byte read; -1: none */
static int32_t fw_connect(int32_t session) {
    const char* path = getenv("SENSORFW_SOCKET_PATH");
    if (path == NULL || path[0] == 0) path = FW_SOCKET;
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    if (strlen(path) >= sizeof a.sun_path) return -1;
    strcpy(a.sun_path, path);
    const int32_t fd = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    const struct timeval limit = {.tv_sec = 3};
    char tag;
    if (fd < 0 || setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof limit) != 0 || connect(fd, (struct sockaddr*)&a, sizeof a) != 0 ||
        send(fd, &session, sizeof session, MSG_NOSIGNAL) != (ssize_t)sizeof session || recv(fd, &tag, 1, 0) != 1) {
        fprintf(stderr, "ahl_sensors: SensorFW's data socket %s: %s\n", path, strerror(errno));
        if (fd >= 0) close(fd);
        return -1;
    }
    const struct timeval none = {0};
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &none, sizeof none);
    return fd;
}

/* a session runs while a magnetic field sensor is wanted and the service has the magnetometer; the HAL's activations answered */
static void fw_update(void) {
    const uint32_t mine[] = {AHL_SENSOR_MAGNETIC_FIELD, AHL_SENSOR_MAGNETIC_FIELD_UNCALIBRATED};
    bool wanted = false;
    for (uint32_t i = 0; i < G_N_ELEMENTS(mine); i++) wanted |= sensors[mine[i]].wanted;
    if (!wanted || !fw.there) { fw_end(fw.there); return; }
    if (fw.session < 0) {
        const int32_t session = fw_request();
        const int32_t fd = session < 0 ? -1 : fw_connect(session);
        if (fd < 0) {   /* refused: the activations that wait fail */
            if (session >= 0) fw_release(session);
            fprintf(stderr, "ahl_sensors: SensorFW refused a session of its magnetometer: the sensor is not activated\n");
            for (uint32_t i = 0; i < G_N_ELEMENTS(mine); i++)
                if (sensors[mine[i]].answer) { sensors[mine[i]].wanted = false; answered(mine[i], false); }
            return;
        }
        fw.session = session;
        fw.sock = fd;
        fw.watch = g_unix_fd_add(fd, G_IO_IN | G_IO_HUP | G_IO_ERR, on_fw_data, NULL);
        fw_rate();
        fw_call_async(FW_OBJECT, FW_ITF, "start", g_variant_new("(i)", session));
        fprintf(stderr, "ahl_sensors: SensorFW's magnetometer: session %d\n", session);
    } else {
        fw_rate();
    }
    for (uint32_t i = 0; i < G_N_ELEMENTS(mine); i++)
        if (sensors[mine[i]].wanted) { sensors[mine[i]].claimed = true; answered(mine[i], true); }
}

static void on_fw_appeared(GDBusConnection* c, const gchar* name, const gchar* owner, gpointer data) {
    if (!fw.there) fw_probe();
    update();
}

static void on_fw_vanished(GDBusConnection* c, const gchar* name, gpointer data) {
    fw_end(false);
    fw.there = false;
    update();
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
        if (!sensorfw(k) && present && s->wanted && !s->claimed && !s->claiming) {
            s->claiming = true;
            g_dbus_proxy_call(proxy, kinds[k].claim, NULL, G_DBUS_CALL_FLAGS_NONE, -1, NULL, on_claimed, GUINT_TO_POINTER(k));
        }
    }
    fw_update();
}

static void on_properties(GDBusProxy* p, GVariant* changed, GStrv invalidated, gpointer data) {
    update();
    for (uint32_t k = 0; k < AHL_SENSOR_COUNT; k++) {
        if (sensorfw(k)) continue;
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
            if (sensors[k].claimed && !sensorfw(k)) release(k);
            sensors[k].wanted = sensors[k].present = false;
            rate_us[k] = 0;
        }
        fw_end(true);
        started = true;
        update();
    } else if (m.type == AHL_SENSORS_ACTIVATE && m.sensor < AHL_SENSOR_COUNT) {
        struct sensor* s = &sensors[m.sensor];
        s->wanted = m.value != 0;
        if (s->wanted) {
            s->answer = true;
            update();
            if (!s->claiming) answered(m.sensor, true);   /* claimed already, or not there: silent until it is */
        } else if (sensorfw(m.sensor)) update();
        else if (s->claimed) { release(m.sensor); fprintf(stderr, "ahl_sensors: %s released\n", kinds[m.sensor].name); }
    } else if (m.type == AHL_SENSORS_RATE && sensorfw(m.sensor)) {
        rate_us[m.sensor] = (int64_t)m.value;
        if (fw.session >= 0) fw_rate();
    }
    return G_SOURCE_CONTINUE;
}

/* the service on the system bus; NULL: no bus. Never started by this (a machine with sensors runs it) */
static GDBusProxy* service(void) {
    g_autoptr(GError) error = NULL;
    GDBusConnection* bus = sysbus = g_bus_get_sync(G_BUS_TYPE_SYSTEM, NULL, &error);
    if (bus == NULL) { fprintf(stderr, "ahl_sensors: no system bus: %s\n", error->message); return NULL; }
    g_dbus_connection_set_exit_on_close(bus, FALSE);
    GDBusProxy* p = g_dbus_proxy_new_sync(bus, G_DBUS_PROXY_FLAGS_DO_NOT_AUTO_START, NULL, SERVICE, OBJECT, SERVICE, NULL, &error);
    if (p == NULL) fprintf(stderr, "ahl_sensors: %s: %s\n", SERVICE, error->message);
    return p;
}

/* SensorFW runs (never started by this) */
static bool fw_owned(void) {
    if (sysbus == NULL) return false;
    g_autoptr(GVariant) r = g_dbus_connection_call_sync(sysbus, "org.freedesktop.DBus", "/org/freedesktop/DBus", "org.freedesktop.DBus",
                                                        "NameHasOwner", g_variant_new("(s)", FW_SERVICE), G_VARIANT_TYPE("(b)"),
                                                        G_DBUS_CALL_FLAGS_NONE, 3000, NULL, NULL);
    gboolean owned = FALSE;
    if (r != NULL) g_variant_get(r, "(b)", &owned);
    return owned;
}

static void serve(const char* boot) {
    g_auto(GStrv) names = g_strsplit_set(boot, " ,\n", -1);
    proxy = service();
    /* a continuous sensor of the list names its info: SensorFW's, asked now */
    if (g_strv_contains((const gchar* const*)names, kinds[AHL_SENSOR_MAGNETIC_FIELD].name) && fw_owned()) fw_probe();
    for (uint32_t k = 0; k < AHL_SENSOR_COUNT; k++)
        if (g_strv_contains((const gchar* const*)names, kinds[k].name) && (!sensorfw(k) || fw.there)) send_msg(AHL_SENSORS_BOOT, k, 0);
    send_msg(AHL_SENSORS_READY, 0, 0);
    loop = g_main_loop_new(NULL, FALSE);
    g_unix_fd_add(sock, G_IO_IN | G_IO_HUP | G_IO_ERR, on_hal, NULL);
    if (proxy != NULL) {
        g_signal_connect(proxy, "g-properties-changed", G_CALLBACK(on_properties), NULL);
        g_signal_connect(proxy, "notify::g-name-owner", G_CALLBACK(on_owner), NULL);
    }
    if (sysbus != NULL)
        g_bus_watch_name_on_connection(sysbus, FW_SERVICE, G_BUS_NAME_WATCHER_FLAGS_NONE, on_fw_appeared, on_fw_vanished, NULL, NULL);
    g_main_loop_run(loop);
}

int main(int argc, char** argv) {
    if (argc == 1) {
        g_autoptr(GDBusProxy) p = service();
        if (fw_owned()) fw_probe();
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

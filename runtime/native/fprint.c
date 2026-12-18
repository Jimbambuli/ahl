/*
 * ahl_fprint: the fingerprint helper of AHL's fingerprint HAL (AHL 8.3 §8 Hardware: fprintd). The HAL is AHL's own
 * implementation of AOSP's fingerprint HAL interface in a sandbox of its own (bionic, no bus:
 * aosp/vendor/ahl/hal/fingerprint/Fingerprint.cpp); it gets what the desktop's fprintd has of the user's fingers and its
 * verifications from this helper over a socket (protocol ahl_fprint.h).
 *
 *   ahl_fprint                    prints "fingerprint" if the desktop's fprintd (net.reactivated.Fprint on the system bus) has
 *                                 a device now: the hardware feature a world starts with (device-world.sh)
 *   ahl_fprint FD PROGRAM ARG...  starts PROGRAM (box.sh hal: the HAL's sandbox) with one end of a socket pair at FD and
 *                                 serves the other end until PROGRAM's side closes
 *
 * fprintd's default device is the world's, its fingers those of the desktop's user (fprintd's "" user: the caller's). The
 * fingers are enrolled at the desktop: the helper never enrolls and never deletes a print (owner's decision F1 of
 * 18.12.2026). While Android verifies, the device is claimed (Device.Claim): the desktop cannot use it meanwhile, and a
 * device another program holds is busy for Android (owner's decision F3). fprintd is started by the bus when it is not
 * running (it ends itself when idle); without it, a device, or in a Flatpak without the right to talk to it there is no
 * reader. The helper never ends before the HAL: a missing bus or fprintd is an answer, not an exit.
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

#include "ahl_fprint.h"

#define FP "net.reactivated.Fprint"
#define MANAGER FP ".Manager"
#define DEVICE FP ".Device"
#define TIMEOUT 10000   /* ms, a call of fprintd */

static const char* const FINGERS[AHL_FPRINT_NFINGERS] = AHL_FPRINT_NAMES;
static int32_t sock = -1;
static GMainLoop* loop;
static GDBusConnection* bus;

/* the verification in progress: the HAL's op, fprintd's device, its signals, fprintd's name */
static bool active;
static uint32_t op, finger;
static gchar* device;
static guint signals, watch;

static GDBusConnection* system_bus(void) {
    g_autoptr(GError) error = NULL;
    GDBusConnection* b = g_bus_get_sync(G_BUS_TYPE_SYSTEM, NULL, &error);
    if (b == NULL) { fprintf(stderr, "ahl_fprint: no system bus: %s\n", error->message); return NULL; }
    g_dbus_connection_set_exit_on_close(b, FALSE);
    return b;
}

static void put(uint32_t type, uint32_t o, uint32_t value, uint32_t status, uint32_t f) {
    const struct ahl_fprint_msg m = {.type = type, .op = o, .value = value, .status = status, .finger = f};
    if (send(sock, &m, sizeof m, MSG_NOSIGNAL) != (ssize_t)sizeof m) perror("ahl_fprint: send");
}

/* an error of fprintd (or of the bus) as the protocol's status */
static uint32_t status_of(const GError* error) {
    g_autofree gchar* name = g_dbus_error_get_remote_error(error);
    if (name == NULL) return AHL_FPRINT_FAILED;
    if (strcmp(name, FP ".Error.AlreadyInUse") == 0) return AHL_FPRINT_BUSY;
    if (strcmp(name, FP ".Error.PermissionDenied") == 0) return AHL_FPRINT_DENIED;
    if (strcmp(name, FP ".Error.NoEnrolledPrints") == 0) return AHL_FPRINT_NONE;
    if (strcmp(name, FP ".Error.NoSuchDevice") == 0 || strcmp(name, "org.freedesktop.DBus.Error.ServiceUnknown") == 0 ||
        strcmp(name, "org.freedesktop.DBus.Error.NameHasNoOwner") == 0 || strcmp(name, "org.freedesktop.DBus.Error.UnknownObject") == 0 ||
        strcmp(name, "org.freedesktop.DBus.Error.UnknownMethod") == 0 || strcmp(name, "org.freedesktop.DBus.Error.AccessDenied") == 0)
        return AHL_FPRINT_NO_DEVICE;   /* AccessDenied: a Flatpak without the right (its bus proxy) */
    return AHL_FPRINT_FAILED;
}

/* a call of fprintd; fprintd is started by the bus if it does not run */
static GVariant* call(const char* path, const char* itf, const char* method, GVariant* args, const GVariantType* reply, GError** error) {
    return g_dbus_connection_call_sync(bus, FP, path, itf, method, args, reply, G_DBUS_CALL_FLAGS_NONE, TIMEOUT, NULL, error);
}

/* a call of the device whose error does not matter (fprintd may have ended the verification, or be gone) */
static void quiet(const char* method) {
    GVariant* v = call(device, DEVICE, method, NULL, NULL, NULL);
    if (v != NULL) g_variant_unref(v);
}

/* fprintd's default device (its object path), NULL with the status in *status */
static gchar* default_device(uint32_t* status) {
    if (bus == NULL) { *status = AHL_FPRINT_NO_DEVICE; return NULL; }
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) v = call("/net/reactivated/Fprint/Manager", MANAGER, "GetDefaultDevice", NULL, G_VARIANT_TYPE("(o)"), &error);
    if (v == NULL) { *status = status_of(error); fprintf(stderr, "ahl_fprint: no device: %s\n", error->message); return NULL; }
    gchar* path;
    g_variant_get(v, "(o)", &path);
    return path;
}

static void list(void) {
    uint32_t status = AHL_FPRINT_OK, mask = 0;
    g_autofree gchar* dev = default_device(&status);
    if (dev != NULL) {
        g_autoptr(GError) error = NULL;
        g_autoptr(GVariant) v = call(dev, DEVICE, "ListEnrolledFingers", g_variant_new("(s)", ""), G_VARIANT_TYPE("(as)"), &error);
        if (v == NULL) {
            status = status_of(error);
            if (status == AHL_FPRINT_NONE) status = AHL_FPRINT_OK;   /* none enrolled: an empty list */
            else fprintf(stderr, "ahl_fprint: the fingers: %s\n", error->message);
        } else {
            g_autoptr(GVariantIter) i = NULL;
            const gchar* name;
            g_variant_get(v, "(as)", &i);
            while (g_variant_iter_next(i, "&s", &name))
                for (uint32_t f = 0; f < AHL_FPRINT_NFINGERS; f++) if (strcmp(name, FINGERS[f]) == 0) mask |= 1u << f;
        }
    }
    fprintf(stderr, "ahl_fprint: fingers 0x%03x status %u\n", mask, status);
    put(AHL_FPRINT_FINGERS, 0, mask, status, 0);
}

/* the verification ends: its signals and the name's watch go; with release the device is released (VerifyStop, Release:
 * errors ignored, fprintd may have ended the verification or be gone) */
static void end(bool release) {
    if (!active) return;
    active = false;
    if (signals != 0) g_dbus_connection_signal_unsubscribe(bus, signals);
    if (watch != 0) g_bus_unwatch_name(watch);
    signals = watch = 0;
    if (release) { quiet("VerifyStop"); quiet("Release"); }
    g_clear_pointer(&device, g_free);
    fprintf(stderr, "ahl_fprint: released (op %u)\n", op);
}

static bool verify_start(void) {
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) v = call(device, DEVICE, "VerifyStart", g_variant_new("(s)", "any"), NULL, &error);
    if (v != NULL) return true;
    fprintf(stderr, "ahl_fprint: VerifyStart: %s\n", error->message);
    put(AHL_FPRINT_RESULT, op, AHL_FPRINT_R_ERROR, status_of(error), 0);
    end(true);
    return false;
}

static const struct { const char* name; uint32_t result; } RESULTS[] = {
    {"verify-match", AHL_FPRINT_R_MATCH}, {"verify-no-match", AHL_FPRINT_R_NO_MATCH}, {"verify-retry-scan", AHL_FPRINT_R_RETRY_SCAN},
    {"verify-swipe-too-short", AHL_FPRINT_R_SWIPE_TOO_SHORT}, {"verify-finger-not-centered", AHL_FPRINT_R_NOT_CENTERED},
    {"verify-remove-and-retry", AHL_FPRINT_R_REMOVE_AND_RETRY}, {"verify-disconnected", AHL_FPRINT_R_DISCONNECTED},
};

static void on_signal(GDBusConnection* c, const gchar* sender, const gchar* path, const gchar* itf, const gchar* name, GVariant* args, gpointer data) {
    if (!active) return;
    if (strcmp(name, "VerifyFingerSelected") == 0 && g_variant_is_of_type(args, G_VARIANT_TYPE("(s)"))) {
        const gchar* f;
        g_variant_get(args, "(&s)", &f);
        finger = 0;   /* "any": the device identifies among all of them */
        for (uint32_t i = 0; i < AHL_FPRINT_NFINGERS; i++) if (strcmp(f, FINGERS[i]) == 0) finger = i + 1;
        return;
    }
    if (strcmp(name, "VerifyStatus") != 0 || !g_variant_is_of_type(args, G_VARIANT_TYPE("(sb)"))) return;
    const gchar* status;
    gboolean done;
    g_variant_get(args, "(&sb)", &status, &done);
    uint32_t r = AHL_FPRINT_R_UNKNOWN_ERROR;
    for (size_t i = 0; i < G_N_ELEMENTS(RESULTS); i++) if (strcmp(status, RESULTS[i].name) == 0) r = RESULTS[i].result;
    fprintf(stderr, "ahl_fprint: %s%s (op %u)\n", status, done ? ", done" : "", op);
    put(AHL_FPRINT_RESULT, op, r, AHL_FPRINT_OK, finger);
    if (!done) return;
    if (r == AHL_FPRINT_R_NO_MATCH) {   /* again: Android goes on until a match, a cancel or its lockout (STOP) */
        quiet("VerifyStop");
        verify_start();
        return;
    }
    end(true);
}

static void on_vanished(GDBusConnection* c, const gchar* name, gpointer data) {
    if (!active) return;
    fprintf(stderr, "ahl_fprint: fprintd gone while verifying (op %u)\n", op);
    put(AHL_FPRINT_RESULT, op, AHL_FPRINT_R_DISCONNECTED, AHL_FPRINT_OK, 0);
    end(false);
}

static void verify(uint32_t o) {
    end(true);   /* one that runs still (the HAL starts anew) */
    op = o; finger = 0;
    uint32_t status = AHL_FPRINT_OK;
    device = default_device(&status);
    if (device == NULL) { put(AHL_FPRINT_RESULT, op, AHL_FPRINT_R_ERROR, status, 0); return; }
    g_autoptr(GError) error = NULL;
    g_autoptr(GVariant) v = call(device, DEVICE, "Claim", g_variant_new("(s)", ""), NULL, &error);
    if (v == NULL) {
        fprintf(stderr, "ahl_fprint: Claim: %s\n", error->message);
        put(AHL_FPRINT_RESULT, op, AHL_FPRINT_R_ERROR, status_of(error), 0);
        g_clear_pointer(&device, g_free);
        return;
    }
    active = true;
    signals = g_dbus_connection_signal_subscribe(bus, FP, DEVICE, NULL, device, NULL, G_DBUS_SIGNAL_FLAGS_NONE, on_signal, NULL, NULL);
    watch = g_bus_watch_name_on_connection(bus, FP, G_BUS_NAME_WATCHER_FLAGS_NONE, NULL, on_vanished, NULL, NULL);
    fprintf(stderr, "ahl_fprint: verify (op %u)\n", op);
    verify_start();
}

static gboolean on_hal(gint fd, GIOCondition condition, gpointer data) {
    struct ahl_fprint_msg m;
    const ssize_t n = recv(sock, &m, sizeof m, MSG_DONTWAIT);
    if (n == 0 || (n < 0 && (condition & (G_IO_HUP | G_IO_ERR)))) { g_main_loop_quit(loop); return G_SOURCE_REMOVE; }   /* the HAL ended */
    if (n != (ssize_t)sizeof m) return G_SOURCE_CONTINUE;
    if (m.type == AHL_FPRINT_LIST) list();
    else if (m.type == AHL_FPRINT_VERIFY) verify(m.op);
    else if (m.type == AHL_FPRINT_STOP && active && m.op == op) end(true);
    return G_SOURCE_CONTINUE;
}

int main(int argc, char** argv) {
    if (argc == 1) {   /* fprintd has a device now */
        g_autoptr(GDBusConnection) b = system_bus();
        if (b == NULL) return 0;
        g_autoptr(GError) error = NULL;
        g_autoptr(GVariant) v = g_dbus_connection_call_sync(b, FP, "/net/reactivated/Fprint/Manager", MANAGER, "GetDevices", NULL,
                                                            G_VARIANT_TYPE("(ao)"), G_DBUS_CALL_FLAGS_NONE, TIMEOUT, NULL, &error);
        if (v == NULL) { fprintf(stderr, "ahl_fprint: no fprintd: %s\n", error->message); return 0; }
        g_autoptr(GVariant) devices = g_variant_get_child_value(v, 0);
        if (g_variant_n_children(devices) > 0) puts("fingerprint");
        else fprintf(stderr, "ahl_fprint: fprintd has no device\n");
        return 0;
    }
    if (argc < 3) { fprintf(stderr, "usage: ahl_fprint [FD PROGRAM ARG...]\n"); return 2; }
    const int32_t fd = atoi(argv[1]);
    int32_t sv[2];
    if (fd < 3 || socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sv) != 0) { perror("ahl_fprint"); return 1; }
    const pid_t hal = getpid(), child = fork();
    if (child < 0) { perror("ahl_fprint: fork"); return 1; }
    if (child == 0) {   /* the helper: ends with the HAL (the process that goes on as PROGRAM) */
        close(sv[0]);
        prctl(PR_SET_PDEATHSIG, SIGKILL);
        if (getppid() != hal) _exit(0);
        sock = sv[1];
        loop = g_main_loop_new(NULL, FALSE);
        bus = system_bus();
        g_unix_fd_add(sock, G_IO_IN | G_IO_HUP | G_IO_ERR, on_hal, NULL);
        g_main_loop_run(loop);
        _exit(0);
    }
    close(sv[1]);
    if (dup2(sv[0], fd) < 0) { perror("ahl_fprint: dup2"); return 1; }   /* the copy at FD is not close-on-exec */
    if (sv[0] != fd) close(sv[0]);
    else fcntl(fd, F_SETFD, 0);
    execvp(argv[2], argv + 2);
    perror("ahl_fprint: exec");
    return 127;
}

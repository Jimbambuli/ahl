/*
 * ahl_seat: what the desktop's seats have now (wl_seat capabilities), for the hardware features a world starts with
 * (device-world.sh): prints "touch" if a seat has touch. Without a Wayland display it prints nothing.
 * Mutter gives a seat touch only after the first touch since the session started; KWin while a touch device is there.
 */
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <wayland-client.h>

static uint32_t caps;

static void seat_caps(void* data, struct wl_seat* s, uint32_t c) { (void)data; (void)s; caps |= c; }
static void seat_name(void* data, struct wl_seat* s, const char* n) { (void)data; (void)s; (void)n; }
static const struct wl_seat_listener seat_listener = {seat_caps, seat_name};

static void global(void* data, struct wl_registry* r, uint32_t name, const char* iface, uint32_t version) {
    (void)data;
    if (strcmp(iface, wl_seat_interface.name) != 0) return;
    struct wl_seat* s = wl_registry_bind(r, name, &wl_seat_interface, version < 2 ? version : 2);
    wl_seat_add_listener(s, &seat_listener, NULL);
}
static void global_remove(void* data, struct wl_registry* r, uint32_t name) { (void)data; (void)r; (void)name; }
static const struct wl_registry_listener registry_listener = {global, global_remove};

int main(void) {
    struct wl_display* d = wl_display_connect(NULL);
    if (d == NULL) return 0;
    struct wl_registry* r = wl_display_get_registry(d);
    wl_registry_add_listener(r, &registry_listener, NULL);
    // the globals, then the seats' capabilities
    if (wl_display_roundtrip(d) < 0 || wl_display_roundtrip(d) < 0) { wl_display_disconnect(d); return 1; }
    if (caps & WL_SEAT_CAPABILITY_TOUCH) puts("touch");
    wl_display_disconnect(d);
    return 0;
}

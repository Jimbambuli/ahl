/*
 * ahl_seat: what the desktop's seats, its first output and its buffers have now, for what a world starts with (device-world.sh,
 * ahl.DesktopDensity, ahl.DesktopBuffers): prints "touch" if a seat has touch, "scale N", the first output's pixels per logical
 * pixel in 1/120 (as the composer HAL finds it), and "dmabuf FOURCC MODIFIER...", the DRM format modifiers (hexadecimal) it takes
 * for each format of an Android window. Without a Wayland display it prints nothing.
 * Mutter gives a seat touch only after the first touch since the session started; KWin while a touch device is there.
 */
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <wayland-client.h>
#include "linux-dmabuf-v1-client-protocol.h"
#include "xdg-output-unstable-v1-client-protocol.h"

static uint32_t caps;
static struct wl_output* output;
static struct zxdg_output_manager_v1* outputs;
static struct { const char* fourcc; uint32_t count; uint64_t modifiers[64]; } formats[] = {
    {.fourcc = "AB24"}, {.fourcc = "XB24"}, {.fourcc = "AR24"}, {.fourcc = "XR24"}, {.fourcc = "RG16"}, {.fourcc = "AB30"}, {.fourcc = "AB4H"}};
static int32_t width, height, factor = 1, logicalWidth, logicalHeight;

static void seat_caps(void* data, struct wl_seat* s, uint32_t c) { (void)data; (void)s; caps |= c; }
static void seat_name(void* data, struct wl_seat* s, const char* n) { (void)data; (void)s; (void)n; }
static const struct wl_seat_listener seat_listener = {seat_caps, seat_name};

static void geometry(void* data, struct wl_output* o, int32_t x, int32_t y, int32_t w, int32_t h, int32_t sub, const char* make, const char* model, int32_t t) {
    (void)data; (void)o; (void)x; (void)y; (void)w; (void)h; (void)sub; (void)make; (void)model; (void)t;
}
static void mode(void* data, struct wl_output* o, uint32_t flags, int32_t w, int32_t h, int32_t mhz) {
    (void)data; (void)o; (void)mhz;
    if (flags & WL_OUTPUT_MODE_CURRENT) { width = w; height = h; }
}
static void output_done(void* data, struct wl_output* o) { (void)data; (void)o; }
static void scale(void* data, struct wl_output* o, int32_t f) { (void)data; (void)o; if (f > 0) factor = f; }
static const struct wl_output_listener output_listener = {.geometry = geometry, .mode = mode, .done = output_done, .scale = scale};

static void position(void* data, struct zxdg_output_v1* o, int32_t x, int32_t y) { (void)data; (void)o; (void)x; (void)y; }
static void logical(void* data, struct zxdg_output_v1* o, int32_t w, int32_t h) { (void)data; (void)o; logicalWidth = w; logicalHeight = h; }
static void xdg_done(void* data, struct zxdg_output_v1* o) { (void)data; (void)o; }
static void xdg_text(void* data, struct zxdg_output_v1* o, const char* t) { (void)data; (void)o; (void)t; }
static const struct zxdg_output_v1_listener xdg_listener = {position, logical, xdg_done, xdg_text, xdg_text};

static void format(void* data, struct zwp_linux_dmabuf_v1* d, uint32_t f) { (void)data; (void)d; (void)f; }
static void modifier(void* data, struct zwp_linux_dmabuf_v1* d, uint32_t f, uint32_t hi, uint32_t lo) {
    (void)data; (void)d;
    for (size_t i = 0; i < sizeof(formats) / sizeof(*formats); i++)
        if (memcmp(formats[i].fourcc, &f, sizeof(f)) == 0 && formats[i].count < sizeof(formats[i].modifiers) / sizeof(*formats[i].modifiers))
            formats[i].modifiers[formats[i].count++] = (uint64_t)hi << 32 | lo;
}
static const struct zwp_linux_dmabuf_v1_listener dmabuf_listener = {.format = format, .modifier = modifier};

static void global(void* data, struct wl_registry* r, uint32_t name, const char* iface, uint32_t version) {
    (void)data;
    if (strcmp(iface, wl_seat_interface.name) == 0) {
        struct wl_seat* s = wl_registry_bind(r, name, &wl_seat_interface, version < 2 ? version : 2);
        wl_seat_add_listener(s, &seat_listener, NULL);
    } else if (strcmp(iface, wl_output_interface.name) == 0 && output == NULL) {
        output = wl_registry_bind(r, name, &wl_output_interface, version < 2 ? version : 2);
        wl_output_add_listener(output, &output_listener, NULL);
    } else if (strcmp(iface, zxdg_output_manager_v1_interface.name) == 0) {
        outputs = wl_registry_bind(r, name, &zxdg_output_manager_v1_interface, version < 2 ? version : 2);
    } else if (strcmp(iface, zwp_linux_dmabuf_v1_interface.name) == 0 && version >= 3) {   // (from 4 on another way tells them)
        zwp_linux_dmabuf_v1_add_listener(wl_registry_bind(r, name, &zwp_linux_dmabuf_v1_interface, 3), &dmabuf_listener, NULL);
    }
}
static void global_remove(void* data, struct wl_registry* r, uint32_t name) { (void)data; (void)r; (void)name; }
static const struct wl_registry_listener registry_listener = {global, global_remove};

static int32_t longer(int32_t a, int32_t b) { return a > b ? a : b; }

int main(void) {
    struct wl_display* d = wl_display_connect(NULL);
    if (d == NULL) return 0;
    struct wl_registry* r = wl_display_get_registry(d);
    wl_registry_add_listener(r, &registry_listener, NULL);
    if (wl_display_roundtrip(d) < 0) { wl_display_disconnect(d); return 1; }   // the globals
    if (output != NULL && outputs != NULL)
        zxdg_output_v1_add_listener(zxdg_output_manager_v1_get_xdg_output(outputs, output), &xdg_listener, NULL);
    // the seats' capabilities, the output's mode and size, the buffers' formats
    if (wl_display_roundtrip(d) < 0) { wl_display_disconnect(d); return 1; }
    if (caps & WL_SEAT_CAPABILITY_TOUCH) puts("touch");
    if (width > 0 && height > 0)
        printf("scale %d\n", logicalWidth > 0 ? (int)(120.0 * longer(width, height) / longer(logicalWidth, logicalHeight) + 0.5) : 120 * factor);
    for (size_t i = 0; i < sizeof(formats) / sizeof(*formats); i++) {
        if (formats[i].count == 0) continue;
        printf("dmabuf %s", formats[i].fourcc);
        for (uint32_t m = 0; m < formats[i].count; m++) printf(" %" PRIx64, formats[i].modifiers[m]);
        putchar('\n');
    }
    wl_display_disconnect(d);
    return 0;
}

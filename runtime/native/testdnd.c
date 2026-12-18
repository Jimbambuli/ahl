// Test drag source for W10 (drag and drop from the desktop): a second Wayland client, as a file manager or text editor
// would be. A 100x100 toplevel (app_id testdnd, brown); a left button press on it starts a drag (wl_data_device.start_drag)
// that offers TEXT as text/plain;charset=utf-8 and text/plain, copy; TEXT file://PATH: a file, as a file manager offers it,
// also as text/uri-list (the URI and CRLF); TEXT https://...: a link, also as text/uri-list. Logs what the target does with
// it. Also a drop target, as a file manager or a text editor: of what is dropped on it it takes a FileTransfer (with --ft:
// its files retrieved from the document portal, the first one's content logged, "received transfer CONTENT"), else links
// (text/uri-list: a file:// one's content logged, "received file CONTENT", others "received links URIS"), else text
// ("received TEXT"), as a copy. --ft first: the files also as a FileTransfer of the document portal on the session bus
// (application/vnd.portal.filetransfer, its key), as Dolphin or Nautilus offer them. --move first (after --ft): its drags
// offer copy and move and its drops ask for move first, as a file manager's with Shift; the action the other side leaves
// it is logged ("action N" as the source, "drop action N" as the target: 1 copy, 2 move).
// A press on its right part (x >= 60) moves its window instead (the tests place it beside an app's window that way).
// --clip first: a program with the clipboard, as a text editor (tests/smoke/clipboard.sh; a drag on it moves its window, no drag
// and drop): when it gets the keyboard it makes
// TEXT the selection (text/plain;charset=utf-8, text/plain, UTF8_STRING; text/html as <i>TEXT</i>), with the serial of that
// focus, and whenever it has the keyboard it logs the selection of another program it gets ("selection text TEXT", "selection
// html HTML", "selection none"); of an image (image/png) its size and kind ("selection image/png N bytes png"), of links
// the first one, a file:// one with its first line ("selection uris URI (LINE)"), of a FileTransfer (with --ft) its files
// ("received transfer ..."). --clip --image FILE: its selection is the PNG FILE (image/png) instead of TEXT; --clip --file
// FILE: the file (text/uri-list, with --ft first also as a FileTransfer).
// usage: testdnd [--ft] [--move] TEXT | testdnd [--ft] --clip [--image|--file] TEXT   (log to stderr)
#define _GNU_SOURCE
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>
#include <wayland-client.h>
#include "xdg-shell-client-protocol.h"
#ifdef WITH_GIO
#include <fcntl.h>
#include <gio/gio.h>
#include <gio/gunixfdlist.h>
#endif

static struct wl_compositor *comp;
static struct wl_shm *shm;
static struct wl_seat *seat;
static struct xdg_wm_base *wm;
static struct wl_data_device_manager *ddm;
static struct wl_data_device *dd;
static struct wl_surface *surf;
static const char *text;
static int32_t configured, ft, move_mode;

static double now_ms(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e3 + t.tv_nsec / 1e6; }
#define LOG(...) do { fprintf(stderr, "testdnd %.1f ", now_ms()); fprintf(stderr, __VA_ARGS__); fputc('\n', stderr); fflush(stderr); } while (0)

static char *ft_key;   // the FileTransfer of the files (--ft)
static void file_line(const char *path, char *out, size_t sz);
#ifdef WITH_GIO
static GDBusConnection *bus;   // kept: the transfer lives as long as its connection
static void ft_start(void) {
    GError *e = NULL;
    bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, &e);
    GVariant *r = bus ? g_dbus_connection_call_sync(bus, "org.freedesktop.portal.Documents", "/org/freedesktop/portal/documents",
        "org.freedesktop.portal.FileTransfer", "StartTransfer", g_variant_new_parsed("({'autostop': <false>},)"), G_VARIANT_TYPE("(s)"),
        G_DBUS_CALL_FLAGS_NONE, 5000, NULL, &e) : NULL;
    if (!r) { LOG("filetransfer: %s", e ? e->message : "no bus"); return; }
    g_variant_get(r, "(s)", &ft_key); g_variant_unref(r);
    GUnixFDList *fl = g_unix_fd_list_new();
    GVariantBuilder fds; g_variant_builder_init(&fds, G_VARIANT_TYPE("ah"));
    char *all = strdup(text);
    for (char *t = strtok(all, " "); t; t = strtok(NULL, " ")) {
        if (strncmp(t, "file://", 7)) continue;
        int32_t fd = open(t + 7, O_PATH | O_CLOEXEC);
        if (fd < 0) { LOG("filetransfer: %s not there", t + 7); continue; }
        g_variant_builder_add(&fds, "h", g_unix_fd_list_append(fl, fd, NULL)); close(fd);
    }
    free(all);
    r = g_dbus_connection_call_with_unix_fd_list_sync(bus, "org.freedesktop.portal.Documents", "/org/freedesktop/portal/documents",
        "org.freedesktop.portal.FileTransfer", "AddFiles", g_variant_new("(saha{sv})", ft_key, &fds, NULL), NULL,
        G_DBUS_CALL_FLAGS_NONE, 5000, fl, NULL, NULL, &e);
    g_object_unref(fl);
    if (!r) { LOG("filetransfer: AddFiles: %s", e->message); free(ft_key); ft_key = NULL; return; }
    g_variant_unref(r);
    LOG("filetransfer key %s", ft_key);
}
// a FileTransfer dropped on it: its files retrieved, the first one's first line logged
static void ft_retrieve(const char *key) {
    GError *e = NULL;
    if (!bus) bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, &e);
    GVariant *r = bus ? g_dbus_connection_call_sync(bus, "org.freedesktop.portal.Documents", "/org/freedesktop/portal/documents",
        "org.freedesktop.portal.FileTransfer", "RetrieveFiles", g_variant_new_parsed("(%s, @a{sv} {})", key), G_VARIANT_TYPE("(as)"),
        G_DBUS_CALL_FLAGS_NONE, 5000, NULL, &e) : NULL;
    if (!r) { LOG("filetransfer: RetrieveFiles: %s", e ? e->message : "no bus"); return; }
    const char **files = NULL;
    g_variant_get(r, "(^a&s)", &files);
    char l[256] = "";
    if (files && files[0]) file_line(files[0], l, sizeof l);
    LOG("received transfer %s (%u files, %s)", l, files ? g_strv_length((char **)files) : 0, files && files[0] ? files[0] : "none");
    g_free(files); g_variant_unref(r);
}
#else
static void ft_start(void) { LOG("filetransfer: built without gio"); }
static void ft_retrieve(const char *key) { (void)key; LOG("filetransfer: built without gio"); }
#endif

static void s_target(void *d, struct wl_data_source *s, const char *m) { (void)d; (void)s; LOG("target accepts %s", m ? m : "nothing"); }
static void s_send(void *d, struct wl_data_source *s, const char *mime, int32_t fd) {
    (void)d; (void)s;
    char buf[4096];
    const char *t = text;
    if (!strcmp(mime, "application/vnd.portal.filetransfer")) t = ft_key;
    else if (!strcmp(mime, "text/uri-list")) {   // one URI per line; spaces in TEXT part them
        size_t k = 0;
        for (const char *c = text; *c && k + 3 < sizeof buf; c++) if (*c == ' ') { buf[k++] = '\r'; buf[k++] = '\n'; } else buf[k++] = *c;
        buf[k++] = '\r'; buf[k++] = '\n'; buf[k] = 0; t = buf;
    }
    size_t n = strlen(t), off = 0;
    while (off < n) { ssize_t w = write(fd, t + off, n - off); if (w <= 0) break; off += (size_t)w; }
    close(fd);
    LOG("sent %zu bytes as %s", off, mime);
}
static void s_cancelled(void *d, struct wl_data_source *s) { (void)d; LOG("cancelled"); wl_data_source_destroy(s); }
static uint32_t src_action;   // the action the target left the drag (the latest)
static void s_performed(void *d, struct wl_data_source *s) { (void)d; (void)s; LOG("dropped, action %u", src_action); }
static void s_finished(void *d, struct wl_data_source *s) { (void)d; LOG("finished"); wl_data_source_destroy(s); }
static void s_action(void *d, struct wl_data_source *s, uint32_t a) { (void)d; (void)s; src_action = a; LOG("action %u", a); }
static const struct wl_data_source_listener src_l = {s_target, s_send, s_cancelled, s_performed, s_finished, s_action};

// as a target: the offer over us, whether it has text/plain;charset=utf-8 (and text/html: a selection's)
static struct wl_data_offer *in_offer;
static int32_t in_text, in_html, in_uris, in_ft, in_png;
static uint32_t in_action;
static void o_offer(void *d, struct wl_data_offer *o, const char *m) {
    (void)d;
    if (o != in_offer && in_offer) return;
    if (!strcmp(m, "text/plain;charset=utf-8")) in_text = 1;
    if (!strcmp(m, "text/html")) in_html = 1;
    if (!strcmp(m, "text/uri-list")) in_uris = 1;
    if (!strcmp(m, "application/vnd.portal.filetransfer")) in_ft = 1;
    if (!strcmp(m, "image/png")) in_png = 1;
}
static void o_actions(void *d, struct wl_data_offer *o, uint32_t a) { (void)d; (void)o; (void)a; }
static void o_action(void *d, struct wl_data_offer *o, uint32_t a) { (void)d; (void)o; in_action = a; }
static const struct wl_data_offer_listener off_l = {o_offer, o_actions, o_action};
static void d_offer(void *d, struct wl_data_device *dv, struct wl_data_offer *o) { (void)d; (void)dv; in_offer = o; in_text = in_html = in_uris = in_ft = in_png = 0; in_action = 0; wl_data_offer_add_listener(o, &off_l, NULL); }
// the type it takes of the offer over it: a transfer (--ft), links, text
static const char *in_type(void) { return ft && in_ft ? "application/vnd.portal.filetransfer" : in_uris ? "text/uri-list" : in_text ? "text/plain;charset=utf-8" : NULL; }
static void d_enter(void *d, struct wl_data_device *dv, uint32_t s, struct wl_surface *sf, wl_fixed_t x, wl_fixed_t y, struct wl_data_offer *o) {
    (void)d; (void)dv; (void)sf; (void)x; (void)y;
    if (!o) return;
    const char *t = in_type();
    uint32_t c = WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY, m = WL_DATA_DEVICE_MANAGER_DND_ACTION_MOVE;
    wl_data_offer_accept(o, s, t);
    wl_data_offer_set_actions(o, t ? (move_mode ? c | m : c) : 0, move_mode ? m : c);
    LOG("drag enters, text %s, taken as %s", in_text ? "offered" : "not offered", t ? t : "nothing");
}
static void d_leave(void *d, struct wl_data_device *dv) { (void)d; (void)dv; }
static void d_motion(void *d, struct wl_data_device *dv, uint32_t t, wl_fixed_t x, wl_fixed_t y) { (void)d; (void)dv; (void)t; (void)x; (void)y; }
static struct wl_display *dpy;
static void ft_retrieve(const char *key);
// the first line of the file at PATH (at most 255 bytes)
static void file_line(const char *path, char *out, size_t sz) {
    FILE *f = fopen(path, "r");
    out[0] = 0;
    if (!f) { snprintf(out, sz, "(%s: not readable)", path); return; }
    if (!fgets(out, (int)sz, f)) out[0] = 0;
    fclose(f);
    out[strcspn(out, "\r\n")] = 0;
}
static void d_drop(void *d, struct wl_data_device *dv) {
    (void)d; (void)dv;
    const char *t = in_offer ? in_type() : NULL;
    if (!t) { LOG("drop without text"); return; }
    int32_t p[2];
    if (pipe(p)) return;
    wl_data_offer_receive(in_offer, t, p[1]);
    close(p[1]);
    wl_display_flush(dpy);
    char b[1024]; size_t n = 0; ssize_t r;
    while (n + 1 < sizeof b && (r = read(p[0], b + n, sizeof b - 1 - n)) > 0) n += (size_t)r;
    close(p[0]); b[n] = 0;
    LOG("drop action %u", in_action);
    if (!strcmp(t, "application/vnd.portal.filetransfer")) ft_retrieve(b);
    else if (!strcmp(t, "text/uri-list")) {
        b[strcspn(b, "\r\n")] = 0;
        if (!strncmp(b, "file://", 7)) { char l[256]; file_line(b + 7, l, sizeof l); LOG("received file %s (%s)", l, b); }
        else LOG("received links %s", b);
    } else LOG("received %s", b);
    if (in_action) wl_data_offer_finish(in_offer);
}
// --clip: the selection's TYPE from the offer, read to its end (its source writes it from another process)
static struct wl_data_source *clip_src;   // our own selection, while it is the selection
static int32_t clip_mode, clip_image, clip_file;
static char clip_buf[1 << 22];   // what was read of the selection last
static size_t clip_bytes(struct wl_data_offer *o, const char *type) {
    int32_t p[2];
    if (pipe(p)) return 0;
    wl_data_offer_receive(o, type, p[1]);
    close(p[1]);
    wl_display_flush(dpy);
    size_t n = 0; ssize_t r;
    while (n + 1 < sizeof clip_buf && (r = read(p[0], clip_buf + n, sizeof clip_buf - 1 - n)) > 0) n += (size_t)r;
    close(p[0]); clip_buf[n] = 0;
    return n;
}
static void clip_read(struct wl_data_offer *o, const char *type, const char *what) {
    clip_bytes(o, type);
    LOG("selection %s %s", what, clip_buf);
}
static void d_selection(void *d, struct wl_data_device *dv, struct wl_data_offer *o) {
    (void)d; (void)dv;
    if (!clip_mode) return;
    if (!o) { LOG("selection none"); return; }
    if (clip_src) { wl_data_offer_destroy(o); return; }   // our own
    if (o != in_offer) { LOG("selection of unknown types"); wl_data_offer_destroy(o); return; }
    if (in_text) clip_read(o, "text/plain;charset=utf-8", "text");
    if (in_html) clip_read(o, "text/html", "html");
    if (in_png) { size_t n = clip_bytes(o, "image/png"); LOG("selection image/png %zu bytes %s", n, n > 8 && !memcmp(clip_buf, "\x89PNG\r\n\x1a\n", 8) ? "png" : "no png"); }
    if (in_uris) {
        clip_bytes(o, "text/uri-list");
        clip_buf[strcspn(clip_buf, "\r\n")] = 0;
        char l[256] = "", u[1024];
        snprintf(u, sizeof u, "%s", clip_buf);
        if (!strncmp(u, "file://", 7)) file_line(u + 7, l, sizeof l);
        LOG("selection uris %s (%s)", u, l);
    }
    if (ft && in_ft) { clip_bytes(o, "application/vnd.portal.filetransfer"); ft_retrieve(clip_buf); }
    if (!in_text && !in_html && !in_png && !in_uris) LOG("selection without text");
    wl_data_offer_destroy(o);
    in_offer = NULL;
}
static const struct wl_data_device_listener dd_l = {d_offer, d_enter, d_leave, d_motion, d_drop, d_selection};

static void c_send(void *d, struct wl_data_source *s, const char *mime, int32_t fd) {
    (void)d; (void)s;
    char html[4200];
    const char *t = text;
    if (!strcmp(mime, "image/png")) {   // the file's bytes
        FILE *f = fopen(text, "rb");
        size_t n = f ? fread(clip_buf, 1, sizeof clip_buf, f) : 0, off = 0;
        if (f) fclose(f);
        while (off < n) { ssize_t w = write(fd, clip_buf + off, n - off); if (w <= 0) break; off += (size_t)w; }
        close(fd);
        LOG("selection read as %s: %zu bytes", mime, off);
        return;
    }
    if (!strcmp(mime, "text/uri-list")) { snprintf(html, sizeof html, "file://%s\r\n", text); t = html; }
    else if (!strcmp(mime, "application/vnd.portal.filetransfer")) t = ft_key ? ft_key : "";
    else if (!strcmp(mime, "text/html")) { snprintf(html, sizeof html, "<i>%s</i>", text); t = html; }
    size_t n = strlen(t), off = 0;
    while (off < n) { ssize_t w = write(fd, t + off, n - off); if (w <= 0) break; off += (size_t)w; }
    close(fd);
    LOG("selection read as %s", mime);
}
static void c_cancelled(void *d, struct wl_data_source *s) { (void)d; if (s == clip_src) clip_src = NULL; LOG("selection replaced"); wl_data_source_destroy(s); }
static const struct wl_data_source_listener clip_l = {s_target, c_send, c_cancelled, s_performed, s_finished, s_action};
static int32_t clip_set;   // made the selection once
static void k_keymap(void *d, struct wl_keyboard *k, uint32_t f, int32_t fd, uint32_t sz) { (void)d; (void)k; (void)f; (void)sz; close(fd); }
static void k_enter(void *d, struct wl_keyboard *k, uint32_t serial, struct wl_surface *sf, struct wl_array *keys) {
    (void)d; (void)k; (void)sf; (void)keys;
    LOG("keyboard");
    if (!clip_mode || clip_set) return;
    clip_set = 1;
    clip_src = wl_data_device_manager_create_data_source(ddm);
    wl_data_source_add_listener(clip_src, &clip_l, NULL);
    if (clip_image) wl_data_source_offer(clip_src, "image/png");
    else if (clip_file) {
        wl_data_source_offer(clip_src, "text/uri-list");
        if (ft_key) wl_data_source_offer(clip_src, "application/vnd.portal.filetransfer");
    } else {
        wl_data_source_offer(clip_src, "text/plain;charset=utf-8");
        wl_data_source_offer(clip_src, "text/plain");
        wl_data_source_offer(clip_src, "UTF8_STRING");
        wl_data_source_offer(clip_src, "text/html");
    }
    wl_data_device_set_selection(dd, clip_src, serial);
    LOG("selection set %s", text);
}
static void k_leave(void *d, struct wl_keyboard *k, uint32_t serial, struct wl_surface *sf) { (void)d; (void)k; (void)serial; (void)sf; LOG("keyboard gone"); }
static void k_key(void *d, struct wl_keyboard *k, uint32_t serial, uint32_t t, uint32_t key, uint32_t st) { (void)d; (void)k; (void)serial; (void)t; (void)key; (void)st; }
static void k_mods(void *d, struct wl_keyboard *k, uint32_t serial, uint32_t a, uint32_t b, uint32_t c, uint32_t g) { (void)d; (void)k; (void)serial; (void)a; (void)b; (void)c; (void)g; }
static const struct wl_keyboard_listener kbd_l = {k_keymap, k_enter, k_leave, k_key, k_mods, NULL};   // wl_seat version 1

static double p_x;   // the pointer's x on the window
static void p_enter(void *d, struct wl_pointer *p, uint32_t s, struct wl_surface *sf, wl_fixed_t x, wl_fixed_t y) { (void)d; (void)p; (void)s; (void)sf; (void)y; p_x = wl_fixed_to_double(x); }
static void p_leave(void *d, struct wl_pointer *p, uint32_t s, struct wl_surface *sf) { (void)d; (void)p; (void)s; (void)sf; }
static void p_motion(void *d, struct wl_pointer *p, uint32_t t, wl_fixed_t x, wl_fixed_t y) { (void)d; (void)p; (void)t; (void)y; p_x = wl_fixed_to_double(x); }
static struct xdg_toplevel *tl;
static void p_button(void *d, struct wl_pointer *p, uint32_t serial, uint32_t t, uint32_t b, uint32_t st) {
    (void)d; (void)p; (void)t;
    if (b == 0x110 && st && (clip_mode || p_x >= 60) && tl) { xdg_toplevel_move(tl, seat, serial); LOG("move"); return; }   // --clip, the right part: a drag moves the window
    if (b != 0x110 || !st || !dd || clip_mode) return;   // BTN_LEFT pressed: the drag starts (its implicit grab; --clip: none)
    struct wl_data_source *src = wl_data_device_manager_create_data_source(ddm);
    wl_data_source_add_listener(src, &src_l, NULL);
    if (ft_key) wl_data_source_offer(src, "application/vnd.portal.filetransfer");
    if (!strncmp(text, "file://", 7) || !strncmp(text, "https://", 8)) wl_data_source_offer(src, "text/uri-list");
    wl_data_source_offer(src, "text/plain;charset=utf-8");
    wl_data_source_offer(src, "text/plain");
    wl_data_source_set_actions(src, move_mode ? WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY | WL_DATA_DEVICE_MANAGER_DND_ACTION_MOVE : WL_DATA_DEVICE_MANAGER_DND_ACTION_COPY);
    wl_data_device_start_drag(dd, src, surf, NULL, serial);
    LOG("drag started");
}
static void p_axis(void *d, struct wl_pointer *p, uint32_t t, uint32_t a, wl_fixed_t v) { (void)d; (void)p; (void)t; (void)a; (void)v; }
static const struct wl_pointer_listener ptr_l = {p_enter, p_leave, p_motion, p_button, p_axis};   // wl_seat version 1: no frame events

static void seat_caps(void *d, struct wl_seat *s, uint32_t caps) {
    (void)d; static struct wl_pointer *ptr;
    if ((caps & WL_SEAT_CAPABILITY_POINTER) && !ptr) { ptr = wl_seat_get_pointer(s); wl_pointer_add_listener(ptr, &ptr_l, NULL); }
    static struct wl_keyboard *kbd;
    if ((caps & WL_SEAT_CAPABILITY_KEYBOARD) && !kbd) { kbd = wl_seat_get_keyboard(s); wl_keyboard_add_listener(kbd, &kbd_l, NULL); }
}
static void seat_name(void *d, struct wl_seat *s, const char *n) { (void)d; (void)s; (void)n; }
static const struct wl_seat_listener seat_l = {seat_caps, seat_name};
static void wm_ping(void *d, struct xdg_wm_base *w, uint32_t s) { (void)d; xdg_wm_base_pong(w, s); }
static const struct xdg_wm_base_listener wm_l = {wm_ping};

static void reg_global(void *d, struct wl_registry *r, uint32_t name, const char *ifc, uint32_t v) {
    (void)d;
    if (!strcmp(ifc, "wl_compositor")) comp = wl_registry_bind(r, name, &wl_compositor_interface, 4);
    else if (!strcmp(ifc, "wl_shm")) shm = wl_registry_bind(r, name, &wl_shm_interface, 1);
    else if (!strcmp(ifc, "wl_seat") && !seat) { seat = wl_registry_bind(r, name, &wl_seat_interface, 1); (void)v; wl_seat_add_listener(seat, &seat_l, NULL); }
    else if (!strcmp(ifc, "xdg_wm_base")) { wm = wl_registry_bind(r, name, &xdg_wm_base_interface, 1); xdg_wm_base_add_listener(wm, &wm_l, NULL); }
    else if (!strcmp(ifc, "wl_data_device_manager")) ddm = wl_registry_bind(r, name, &wl_data_device_manager_interface, 3);
}
static void reg_remove(void *d, struct wl_registry *r, uint32_t n) { (void)d; (void)r; (void)n; }
static const struct wl_registry_listener reg_l = {reg_global, reg_remove};

static void xs_configure(void *d, struct xdg_surface *x, uint32_t s) {
    (void)d; xdg_surface_ack_configure(x, s);
    if (configured++) { wl_surface_commit(surf); return; }
    int32_t w = 100, h = 100, fd = memfd_create("testdnd", MFD_CLOEXEC);
    if (fd < 0 || ftruncate(fd, w * h * 4)) return;
    uint32_t *px = mmap(NULL, (size_t)(w * h * 4), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    for (int32_t i = 0; i < w * h; i++) px[i] = 0xff7f3f1f;   // a color no test app shows
    struct wl_shm_pool *pool = wl_shm_create_pool(shm, fd, w * h * 4);
    struct wl_buffer *b = wl_shm_pool_create_buffer(pool, 0, w, h, w * 4, WL_SHM_FORMAT_XRGB8888);
    wl_surface_attach(surf, b, 0, 0);
    wl_surface_damage(surf, 0, 0, w, h);
    wl_surface_commit(surf);
    LOG("shown");
}
static const struct xdg_surface_listener xs_l = {xs_configure};
static void tl_configure(void *d, struct xdg_toplevel *t, int32_t w, int32_t h, struct wl_array *s) { (void)d; (void)t; (void)w; (void)h; (void)s; }
static void tl_close(void *d, struct xdg_toplevel *t) { (void)d; (void)t; exit(0); }
static const struct xdg_toplevel_listener tl_l = {tl_configure, tl_close, NULL, NULL};

int main(int argc, char **argv) {
    ft = argc > 1 && !strcmp(argv[1], "--ft");
    if (ft) { argv++; argc--; }
    move_mode = argc > 1 && !strcmp(argv[1], "--move");
    if (move_mode) { argv++; argc--; }
    clip_mode = argc > 1 && !strcmp(argv[1], "--clip");
    if (clip_mode) { argv++; argc--; }
    clip_image = clip_mode && argc > 1 && !strcmp(argv[1], "--image");
    clip_file = clip_mode && argc > 1 && !strcmp(argv[1], "--file");
    if (clip_image || clip_file) { argv++; argc--; }
    text = argc > 1 ? argv[1] : "testdnd";
    static char all[4096];   // several arguments: one text, parted by spaces
    for (int32_t i = 2; i < argc && strlen(text) + strlen(argv[i]) + 2 < sizeof all; i++) { if (text != all) { snprintf(all, sizeof all, "%s", text); text = all; } strcat(all, " "); strcat(all, argv[i]); }
    static char ftext[4200];   // --clip --file: the FileTransfer of file://FILE
    if (ft && clip_file) { const char *f = text; snprintf(ftext, sizeof ftext, "file://%s", f); text = ftext; ft_start(); text = f; }
    else if (ft) ft_start();
    dpy = wl_display_connect(NULL);
    if (!dpy) { LOG("no display"); return 1; }
    wl_registry_add_listener(wl_display_get_registry(dpy), &reg_l, NULL);
    wl_display_roundtrip(dpy); wl_display_roundtrip(dpy);
    if (!comp || !shm || !wm || !ddm || !seat) { LOG("globals missing"); return 2; }
    dd = wl_data_device_manager_get_data_device(ddm, seat);
    wl_data_device_add_listener(dd, &dd_l, NULL);
    surf = wl_compositor_create_surface(comp);
    struct xdg_surface *xs = xdg_wm_base_get_xdg_surface(wm, surf);
    xdg_surface_add_listener(xs, &xs_l, NULL);
    tl = xdg_surface_get_toplevel(xs);
    xdg_toplevel_add_listener(tl, &tl_l, NULL);
    xdg_toplevel_set_app_id(tl, "testdnd");
    xdg_toplevel_set_title(tl, "testdnd");
    wl_surface_commit(surf);
    while (wl_display_dispatch(dpy) != -1) {}
    return 0;
}

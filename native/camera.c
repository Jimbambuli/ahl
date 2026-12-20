/*
 * ahl_camera: the camera helper of AHL's camera HAL (AHL 8.3 §8 camera: PipeWire and the camera portal). The HAL is AOSP's
 * external camera HAL in a sandbox of its own (bionic, no PipeWire); its capture devices (aosp/vendor/ahl/hal/camera/
 * v4l2.c) get the desktop's cameras from this helper over a socket (protocol ahl_camera.h).
 *
 *   ahl_camera FD PROGRAM ARG...   starts PROGRAM (box.sh hal: the HAL's sandbox) with one end of a socket pair at FD and
 *                                  serves the other end until PROGRAM's side closes
 *
 * - A camera is a node of the desktop's PipeWire (PIPEWIRE_REMOTE, named by the launcher) with media.class Video/Source
 *   and media.role Camera, as xdg-desktop-portal defines one. Its modes are the sizes and frame rates of its formats
 *   (Motion-JPEG and the raw formats below). Cameras that come and go are named as they do.
 * - Devices: the first camera is the device's camera on the back and on the front, two devices (0 and 1) of one camera
 *   (apps ask for a camera by where it faces; a desktop's camera serves as either). Every further camera is an external
 *   one. The first camera is the desktop's default camera, as PipeWire names it (the metadata "default", its key
 *   default.video.source, which the session manager keeps: the user's choice, else its own); without one, or before it
 *   is there, the one that came first. When the first camera goes, the default one or the oldest of the others takes its
 *   place: its external device goes, it comes as the two. When the default changes, the cameras change places as soon as
 *   neither of the two streams (a stream is not taken from an app).
 * - The desktop's PipeWire ends (a restart of the desktop's sound and video): its cameras go, the helper connects anew
 *   every second until it is back, and names its cameras as they come.
 * - Without a camera of the desktop the placeholder is the first camera (round R33, hal/README.md); a camera that comes
 *   takes its place.
 * - A stream takes the camera's Motion-JPEG frames as they are, where it has the mode in that format; else raw frames,
 *   which are encoded here (libjpeg), since Motion-JPEG is what the HAL reads from a camera.
 * - Consent: listing the cameras needs none (as an Android app lists cameras without a permission). In a Flatpak a stream
 *   starts only with the user's consent through the camera portal (AccessCamera: the desktop's dialog, asked once and
 *   kept by the desktop), on the PipeWire connection the portal hands out (OpenPipeWireRemote). A program of the host has
 *   the desktop's PipeWire itself; nothing is asked there. A refusal of the portal (the user's no, or the one the desktop
 *   kept) is told to the user once as a desktop notification (Notification portal), in the desktop's language as far as
 *   the starter app has it, until a stream is allowed again: then the next refusal is a new no (decision of 17.12.2026).
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <math.h>
#include <pthread.h>
#include <setjmp.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#include <gio/gio.h>
#include <gio/gunixfdlist.h>
#include <jpeglib.h>
#include <pango/pangocairo.h>
#include <pipewire/extensions/metadata.h>
#include <pipewire/pipewire.h>
#include <spa/param/video/format-utils.h>
#include <spa/utils/json.h>

#include "ahl_camera.h"

#define MAX_MODES 2048u
#define MAX_CAMERAS (AHL_CAMERA_MAX - 2u)   /* the first camera has two devices */
#define START_SECONDS 10   /* a stream that neither runs nor fails within this time has failed */
#define RECONNECT_SECONDS 1   /* the desktop's PipeWire ended: the next try to connect after this time */
#define DEFAULT_KEY "default.video.source"

struct mode { uint32_t subtype, format, width, height, fps_num, fps_den; bool rate; };   /* rate: the camera names frame rates */

struct camera {
    bool used, announced;
    uint64_t arrival;          /* its place in the order the cameras came in */
    uint32_t id;               /* the node's global id */
    char serial[32], name[32], node_name[128];
    struct pw_proxy* node;
    struct spa_hook node_listener;
    int32_t sync;              /* the core sync after which its modes are complete */
    struct mode* modes;
    uint32_t n_modes;
    /* the stream */
    struct pw_stream* stream;
    uint32_t device;           /* the device it streams for */
    struct spa_hook stream_listener;
    struct mode streaming;     /* the mode asked for */
    struct spa_video_info_raw raw;   /* the raw format negotiated */
    bool failed;
    uint8_t* map; size_t map_size;
    uint8_t* row;              /* a line of a raw frame as the encoder takes it */
    uint32_t n_buffers, buffer_size;
    uint32_t queued;           /* bit i: buffer i is ours (frames_lock) */
    /* the placeholder's stream */
    struct spa_source* timer;
    uint8_t* still; size_t still_size;
};

static int32_t sock = -1;
static struct pw_thread_loop* loop;
static struct pw_context* context;
static struct pw_core* core;           /* the desktop's PipeWire: the cameras */
static struct pw_core* stream_core;    /* the connection streams are made on: core, in a Flatpak the portal's */
static struct spa_hook core_listener, stream_core_listener, registry_listener;
static struct pw_registry* registry;
static struct pw_proxy* metadata;      /* PipeWire's metadata "default": the default camera */
static struct spa_hook metadata_listener;
static char default_name[128];         /* the node name of the desktop's default camera, or "" */
static struct spa_source* retry;       /* the timer of the next connection to the desktop's PipeWire */
static bool core_lost;                 /* the desktop's PipeWire ended: the connection is made anew */
static bool stream_core_lost;          /* a Flatpak's stream connection (the portal's) ended: a new one is asked for */
static struct camera cameras[MAX_CAMERAS + 1];   /* the last one: the placeholder */
#define PLACEHOLDER (&cameras[MAX_CAMERAS])
static struct camera* first;           /* the camera of the devices 0 (back) and 1 (front); set in the loop thread with frames_lock */
static uint64_t arrivals;              /* counts the cameras as they come */
static int32_t first_round = -1;       /* answered: the desktop's cameras are known */
static bool desktop_known;             /* else the placeholder waits */
static pthread_mutex_t frames_lock = PTHREAD_MUTEX_INITIALIZER;
static uint8_t expand_luma[256], expand_chroma[256];   /* limited range (16..235, 16..240) to JPEG's full range */

static const uint32_t raw_formats[] = {SPA_VIDEO_FORMAT_YUY2, SPA_VIDEO_FORMAT_UYVY, SPA_VIDEO_FORMAT_I420, SPA_VIDEO_FORMAT_NV12,
        SPA_VIDEO_FORMAT_RGB, SPA_VIDEO_FORMAT_BGR, SPA_VIDEO_FORMAT_RGBx, SPA_VIDEO_FORMAT_BGRx, SPA_VIDEO_FORMAT_RGBA, SPA_VIDEO_FORMAT_BGRA};

static void send_msg(const struct ahl_camera_msg* m) {
    if (send(sock, m, sizeof *m, MSG_NOSIGNAL) != (ssize_t)sizeof *m && errno != EPIPE) perror("ahl_camera: send");
}

/* ---- cameras: the registry's nodes and their formats (loop thread) ---- */

static bool raw_format_known(uint32_t format) {
    for (uint32_t i = 0; i < SPA_N_ELEMENTS(raw_formats); i++) if (raw_formats[i] == format) return true;
    return false;
}

/* the values a property offers: the one of a plain value, the alternatives of an enumeration, the default of a range */
static const void* values_of(const struct spa_pod_prop* prop, uint32_t type, uint32_t* n) {
    uint32_t choice;
    const struct spa_pod* v = spa_pod_get_values(&prop->value, n, &choice);
    if (v->type != type || *n == 0) { *n = 0; return NULL; }
    const uint8_t* body = SPA_POD_BODY_CONST(v);
    if (choice == SPA_CHOICE_Enum && *n > 1) { *n -= 1; return body + v->size; }   /* after the default: the alternatives */
    *n = 1;
    return body;
}

static void on_node_param(void* data, int seq, uint32_t id, uint32_t index, uint32_t next, const struct spa_pod* param) {
    struct camera* c = data;
    uint32_t type, subtype, n_formats = 1, n_sizes = 0, n_rates = 0;
    if (id != SPA_PARAM_EnumFormat || param == NULL || spa_format_parse(param, &type, &subtype) < 0 || type != SPA_MEDIA_TYPE_video) return;
    if (subtype != SPA_MEDIA_SUBTYPE_mjpg && subtype != SPA_MEDIA_SUBTYPE_raw) return;
    const uint32_t none = SPA_VIDEO_FORMAT_UNKNOWN;
    const uint32_t* formats = &none;
    const struct spa_pod_prop* p;
    if (subtype == SPA_MEDIA_SUBTYPE_raw) {
        if ((p = spa_pod_find_prop(param, NULL, SPA_FORMAT_VIDEO_format)) == NULL) return;
        formats = values_of(p, SPA_TYPE_Id, &n_formats);
    }
    if ((p = spa_pod_find_prop(param, NULL, SPA_FORMAT_VIDEO_size)) == NULL) return;
    const struct spa_rectangle* sizes = values_of(p, SPA_TYPE_Rectangle, &n_sizes);
    const struct spa_fraction thirty = SPA_FRACTION(30, 1);   /* a camera that names no rates: assumed, and not asked for */
    const struct spa_fraction* rates = &thirty;
    const bool rate = (p = spa_pod_find_prop(param, NULL, SPA_FORMAT_VIDEO_framerate)) != NULL;
    if (rate) rates = values_of(p, SPA_TYPE_Fraction, &n_rates); else n_rates = 1;
    for (uint32_t f = 0; f < n_formats; f++) {
        if (subtype == SPA_MEDIA_SUBTYPE_raw && !raw_format_known(formats[f])) continue;
        for (uint32_t s = 0; s < n_sizes; s++) for (uint32_t r = 0; r < n_rates; r++) {
            if (sizes[s].width == 0 || sizes[s].height == 0 || rates[r].num == 0 || rates[r].denom == 0 || c->n_modes == MAX_MODES) continue;
            c->modes[c->n_modes++] = (struct mode){subtype, formats[f], sizes[s].width, sizes[s].height, rates[r].num, rates[r].denom, rate};
        }
    }
}

static const struct pw_node_events node_events = {PW_VERSION_NODE_EVENTS, .param = on_node_param};

static void stop_stream(struct camera* c);

/* the external device of a camera that is not the first */
static uint32_t external_device(const struct camera* c) { return (uint32_t)(c - cameras) + 2; }

/* the camera of a device, or NULL (loop thread, or with the loop's lock or frames_lock) */
static struct camera* camera_of(uint32_t device) {
    if (device < 2) return first;
    return device < AHL_CAMERA_MAX && &cameras[device - 2] != first ? &cameras[device - 2] : NULL;
}

/* a device of the camera, named to the HAL's side with the camera's modes, each size and rate once */
static void add_device(const struct camera* c, uint32_t device, uint32_t location) {
    struct ahl_camera_msg m = {.type = AHL_CAMERA_ADDED, .camera = device, .location = location, .index = (uint32_t)(c - cameras)};
    memcpy(m.name, c->name, sizeof m.name);
    send_msg(&m);
    uint32_t sent = 0;
    for (uint32_t j = 0; j < c->n_modes && sent < AHL_CAMERA_MODES; j++) {
        const struct mode* a = &c->modes[j];
        bool seen = false;
        for (uint32_t k = 0; k < j && !seen; k++) {
            const struct mode* b = &c->modes[k];
            seen = a->width == b->width && a->height == b->height && (uint64_t)a->fps_num * b->fps_den == (uint64_t)b->fps_num * a->fps_den;
        }
        if (seen) continue;
        send_msg(&(struct ahl_camera_msg){.type = AHL_CAMERA_MODE, .camera = device, .width = a->width, .height = a->height, .fps_num = a->fps_num, .fps_den = a->fps_den});
        sent++;
    }
    send_msg(&(struct ahl_camera_msg){.type = AHL_CAMERA_READY, .camera = device});
    char node[32] = "the placeholder";
    if (c != PLACEHOLDER) snprintf(node, sizeof node, "node %u", c->id);
    fprintf(stderr, "ahl_camera: camera %u: %s (%s), %u modes%s\n", device, c->name, node, sent,
            location == AHL_CAMERA_BACK ? ", back" : location == AHL_CAMERA_FRONT ? ", front" : "");
}

static void withdraw(struct camera* c);

/* the camera's devices: those of the first camera if there is none (or the placeholder is it), else its external one */
static void announce(struct camera* c) {
    if (c != PLACEHOLDER && first == PLACEHOLDER) withdraw(PLACEHOLDER);
    if (first == NULL) {
        pthread_mutex_lock(&frames_lock);
        first = c;
        pthread_mutex_unlock(&frames_lock);
        add_device(c, 0, AHL_CAMERA_BACK);
        add_device(c, 1, AHL_CAMERA_FRONT);
    } else add_device(c, external_device(c), AHL_CAMERA_EXTERNAL);
    c->announced = true;
}

/* the camera's devices go, and its stream with them */
static void withdraw(struct camera* c) {
    stop_stream(c);
    if (!c->announced) return;
    if (c == first) {
        pthread_mutex_lock(&frames_lock);
        first = NULL;
        pthread_mutex_unlock(&frames_lock);
        send_msg(&(struct ahl_camera_msg){.type = AHL_CAMERA_REMOVED, .camera = 0});
        send_msg(&(struct ahl_camera_msg){.type = AHL_CAMERA_REMOVED, .camera = 1});
    } else send_msg(&(struct ahl_camera_msg){.type = AHL_CAMERA_REMOVED, .camera = external_device(c)});
    c->announced = false;
}

/* the desktop's default camera if it is one of the cameras named, or NULL */
static struct camera* default_camera(void) {
    for (uint32_t i = 0; i < MAX_CAMERAS && default_name[0] != 0; i++)
        if (cameras[i].announced && strcmp(cameras[i].node_name, default_name) == 0) return &cameras[i];
    return NULL;
}

/* the placeholder as the first camera, unless a camera is there or still being asked for its modes */
static void show_placeholder(void) {
    if (first != NULL || !desktop_known) return;
    for (uint32_t i = 0; i < MAX_CAMERAS; i++) if (cameras[i].used && !cameras[i].announced && cameras[i].sync != -1) return;
    announce(PLACEHOLDER);
}

static void forget(struct camera* c) {
    const bool was_first = c == first;
    withdraw(c);
    spa_hook_remove(&c->node_listener);
    pw_proxy_destroy(c->node);
    free(c->modes);
    memset(c, 0, sizeof *c);
    if (was_first) {
        struct camera* next = default_camera();   /* the default camera, else the oldest of the others is the first camera now */
        if (next == NULL)
            for (uint32_t i = 0; i < MAX_CAMERAS; i++)
                if (cameras[i].announced && (next == NULL || cameras[i].arrival < next->arrival)) next = &cameras[i];
        if (next != NULL) { withdraw(next); announce(next); }
    }
    show_placeholder();
}

/* The default camera becomes the first where it is not: it and the first change places, unless one of them streams (then
   again when the stream ends) */
static void settle(void) {
    struct camera* want = default_camera();
    if (want == NULL || want == first || want->stream != NULL || (first != NULL && first->stream != NULL)) return;
    struct camera* old = first;
    withdraw(want);
    if (old != NULL) withdraw(old);
    announce(want);
    if (old != NULL) announce(old);
    fprintf(stderr, "ahl_camera: the desktop's default camera %s is the first\n", want->name);
}

/* PipeWire's metadata "default": the desktop's default camera, {"name": NODE-NAME} at the key default.video.source */
static int on_metadata_property(void* data, uint32_t subject, const char* key, const char* type, const char* value) {
    if (subject != PW_ID_CORE || (key != NULL && strcmp(key, DEFAULT_KEY) != 0)) return 0;
    char name[sizeof default_name] = "", k[16];
    struct spa_json it[2];
    if (key != NULL && value != NULL) {
        spa_json_init(&it[0], value, strlen(value));
        if (spa_json_enter_object(&it[0], &it[1]) > 0)
            while (spa_json_get_string(&it[1], k, sizeof k) > 0) {
                const char* v;
                if (strcmp(k, "name") == 0) { if (spa_json_get_string(&it[1], name, sizeof name) <= 0) name[0] = 0; break; }
                if (spa_json_next(&it[1], &v) <= 0) break;
            }
    }
    if (strcmp(name, default_name) == 0) return 0;
    snprintf(default_name, sizeof default_name, "%s", name);
    fprintf(stderr, "ahl_camera: the desktop's default camera: %s\n", name[0] != 0 ? name : "none");
    settle();
    return 0;
}

static const struct pw_metadata_events metadata_events = {PW_VERSION_METADATA_EVENTS, .property = on_metadata_property};

static void on_global(void* data, uint32_t id, uint32_t permissions, const char* type, uint32_t version, const struct spa_dict* props) {
    if (strcmp(type, PW_TYPE_INTERFACE_Metadata) == 0 && props != NULL && metadata == NULL) {
        const char* name = spa_dict_lookup(props, PW_KEY_METADATA_NAME);
        if (name == NULL || strcmp(name, "default") != 0 || (metadata = pw_registry_bind(registry, id, type, PW_VERSION_METADATA, 0)) == NULL) return;
        pw_metadata_add_listener((struct pw_metadata*)metadata, &metadata_listener, &metadata_events, NULL);
        /* cameras not named yet wait for the default: their modes and the metadata's properties come before this sync */
        const int32_t seq = pw_core_sync(core, PW_ID_CORE, 0);
        for (uint32_t i = 0; i < MAX_CAMERAS; i++) if (cameras[i].used && !cameras[i].announced && cameras[i].sync != -1) cameras[i].sync = seq;
        return;
    }
    if (strcmp(type, PW_TYPE_INTERFACE_Node) != 0 || props == NULL) return;
    const char* class = spa_dict_lookup(props, PW_KEY_MEDIA_CLASS);
    const char* role = spa_dict_lookup(props, PW_KEY_MEDIA_ROLE);
    const char* serial = spa_dict_lookup(props, PW_KEY_OBJECT_SERIAL);
    if (class == NULL || role == NULL || serial == NULL || strcmp(class, "Video/Source") != 0 || strcmp(role, "Camera") != 0) return;
    struct camera* c = NULL;
    for (uint32_t i = 0; i < MAX_CAMERAS && c == NULL; i++) if (!cameras[i].used) c = &cameras[i];
    if (c == NULL) { fprintf(stderr, "ahl_camera: more than %u cameras: node %u left out\n", MAX_CAMERAS, id); return; }
    const char* name = spa_dict_lookup(props, PW_KEY_NODE_DESCRIPTION);
    const char* node_name = spa_dict_lookup(props, PW_KEY_NODE_NAME);
    if (name == NULL) name = spa_dict_lookup(props, PW_KEY_NODE_NICK);
    if (name == NULL) name = node_name;
    c->modes = calloc(MAX_MODES, sizeof *c->modes);
    c->node = c->modes == NULL ? NULL : pw_registry_bind(registry, id, type, PW_VERSION_NODE, 0);
    if (c->node == NULL) { free(c->modes); c->modes = NULL; return; }
    c->used = true; c->id = id; c->arrival = ++arrivals;
    snprintf(c->serial, sizeof c->serial, "%s", serial);
    snprintf(c->name, sizeof c->name, "%s", name != NULL ? name : "Camera");
    snprintf(c->node_name, sizeof c->node_name, "%s", node_name != NULL ? node_name : "");
    pw_proxy_add_object_listener(c->node, &c->node_listener, &node_events, c);
    pw_node_enum_params((struct pw_node*)c->node, 0, SPA_PARAM_EnumFormat, 0, UINT32_MAX, NULL);
    c->sync = pw_core_sync(core, PW_ID_CORE, 0);
}

static void on_global_remove(void* data, uint32_t id) {
    for (uint32_t i = 0; i < MAX_CAMERAS; i++) if (cameras[i].used && cameras[i].id == id) forget(&cameras[i]);
    if (metadata != NULL && pw_proxy_get_bound_id(metadata) == id) { spa_hook_remove(&metadata_listener); pw_proxy_destroy(metadata); metadata = NULL; }
}

static const struct pw_registry_events registry_events = {PW_VERSION_REGISTRY_EVENTS, .global = on_global, .global_remove = on_global_remove};

/* a camera's modes are complete: its devices are named */
static void on_core_done(void* data, uint32_t id, int seq) {
    for (uint32_t i = 0; i < 2 * MAX_CAMERAS; i++) {   /* the default camera first: it is the first camera */
        struct camera* c = &cameras[i % MAX_CAMERAS];
        if (!c->used || c->announced || c->sync != seq || (i < MAX_CAMERAS && strcmp(c->node_name, default_name) != 0)) continue;
        c->sync = -1;   /* asked once: a camera that takes the first one's place is announced by forget() */
        if (c->n_modes == 0) { fprintf(stderr, "ahl_camera: %s: no format this helper reads, left out\n", c->name); continue; }
        announce(c);
    }
    if (seq == first_round) desktop_known = true;
    show_placeholder();
    settle();
}

/* the next try to connect to the desktop's PipeWire, after seconds (0: at once) */
static void again(uint32_t seconds) {
    struct timespec value = {.tv_sec = seconds, .tv_nsec = seconds == 0 ? 1 : 0};
    pw_loop_update_timer(pw_thread_loop_get_loop(loop), retry, &value, NULL, false);
}

/* the desktop's PipeWire ended: its cameras are gone, the helper connects anew */
static void on_core_error(void* data, uint32_t id, int seq, int res, const char* message) {
    fprintf(stderr, "ahl_camera: PipeWire: %s (object %u)\n", message, id);
    if (id != PW_ID_CORE || res != -EPIPE) return;
    desktop_known = true;
    for (uint32_t i = 0; i < MAX_CAMERAS; i++) if (cameras[i].used) forget(&cameras[i]);
    show_placeholder();
    if (retry == NULL) return;
    core_lost = true;
    again(0);
}

static const struct pw_core_events core_events = {PW_VERSION_CORE_EVENTS, .done = on_core_done, .error = on_core_error};

/* ---- a stream (loop thread, but start_stream and stop_stream: with the loop's lock) ---- */

struct jpeg_out { struct jpeg_destination_mgr mgr; uint8_t* data; size_t size; bool full; };
struct jpeg_fail { struct jpeg_error_mgr mgr; jmp_buf jump; };

static void jpeg_out_init(j_compress_ptr j) { struct jpeg_out* o = (struct jpeg_out*)j->dest; o->mgr.next_output_byte = o->data; o->mgr.free_in_buffer = o->size; }
static boolean jpeg_out_empty(j_compress_ptr j) {   /* the buffer is full: the frame is dropped, the rest of it written over */
    struct jpeg_out* o = (struct jpeg_out*)j->dest;
    o->full = true; o->mgr.next_output_byte = o->data; o->mgr.free_in_buffer = o->size;
    return TRUE;
}
static void jpeg_out_term(j_compress_ptr j) { }
static void jpeg_failed(j_common_ptr j) { longjmp(((struct jpeg_fail*)j->err)->jump, 1); }

struct plane { const uint8_t* data; uint32_t stride; };

/* A raw frame as JPEG into out; its size, or 0 if it does not fit or fails */
static size_t encode(const struct spa_video_info_raw* info, const struct plane* planes, uint8_t* out, size_t out_size, uint8_t* row) {
    const uint32_t w = info->size.width, h = info->size.height;
    const bool limited = info->color_range != SPA_VIDEO_COLOR_RANGE_0_255;   /* cameras' YUV: 16..235 where they do not say */
    struct jpeg_compress_struct j;
    struct jpeg_fail fail;
    struct jpeg_out dest = {.data = out, .size = out_size};
    j.err = jpeg_std_error(&fail.mgr);
    fail.mgr.error_exit = jpeg_failed;
    if (setjmp(fail.jump)) { jpeg_destroy_compress(&j); return 0; }
    jpeg_create_compress(&j);
    dest.mgr.init_destination = jpeg_out_init; dest.mgr.empty_output_buffer = jpeg_out_empty; dest.mgr.term_destination = jpeg_out_term;
    j.dest = &dest.mgr;
    j.image_width = w; j.image_height = h; j.input_components = 3; j.in_color_space = JCS_YCbCr;
    switch (info->format) {
        case SPA_VIDEO_FORMAT_RGB: j.in_color_space = JCS_EXT_RGB; break;
        case SPA_VIDEO_FORMAT_BGR: j.in_color_space = JCS_EXT_BGR; break;
        case SPA_VIDEO_FORMAT_RGBx: case SPA_VIDEO_FORMAT_RGBA: j.in_color_space = JCS_EXT_RGBX; j.input_components = 4; break;
        case SPA_VIDEO_FORMAT_BGRx: case SPA_VIDEO_FORMAT_BGRA: j.in_color_space = JCS_EXT_BGRX; j.input_components = 4; break;
        default: break;
    }
    jpeg_set_defaults(&j);
    jpeg_set_quality(&j, 90, TRUE);
    jpeg_start_compress(&j, TRUE);
    for (uint32_t y = 0; y < h; y++) {
        JSAMPROW line = row;
        const uint8_t* p = planes[0].data + (size_t)y * planes[0].stride;
        switch (info->format) {
            case SPA_VIDEO_FORMAT_YUY2: case SPA_VIDEO_FORMAT_UYVY: {
                const uint32_t luma = info->format == SPA_VIDEO_FORMAT_YUY2 ? 0 : 1, chroma = 1 - luma;
                for (uint32_t x = 0; x < w; x++) {
                    const uint8_t* q = p + (x & ~1u) * 2;
                    row[x * 3] = p[x * 2 + luma]; row[x * 3 + 1] = q[chroma]; row[x * 3 + 2] = q[chroma + 2];
                }
                break;
            }
            case SPA_VIDEO_FORMAT_I420: {
                const uint8_t* u = planes[1].data + (size_t)(y / 2) * planes[1].stride;
                const uint8_t* v = planes[2].data + (size_t)(y / 2) * planes[2].stride;
                for (uint32_t x = 0; x < w; x++) { row[x * 3] = p[x]; row[x * 3 + 1] = u[x / 2]; row[x * 3 + 2] = v[x / 2]; }
                break;
            }
            case SPA_VIDEO_FORMAT_NV12: {
                const uint8_t* uv = planes[1].data + (size_t)(y / 2) * planes[1].stride;
                for (uint32_t x = 0; x < w; x++) { row[x * 3] = p[x]; row[x * 3 + 1] = uv[x & ~1u]; row[x * 3 + 2] = uv[(x & ~1u) + 1]; }
                break;
            }
            default: line = (JSAMPROW)p; break;   /* RGB: the frame's own line */
        }
        if (line == row && limited)
            for (uint32_t x = 0; x < w; x++) { row[x * 3] = expand_luma[row[x * 3]]; row[x * 3 + 1] = expand_chroma[row[x * 3 + 1]]; row[x * 3 + 2] = expand_chroma[row[x * 3 + 2]]; }
        jpeg_write_scanlines(&j, &line, 1);
    }
    jpeg_finish_compress(&j);
    const size_t size = dest.full ? 0 : out_size - dest.mgr.free_in_buffer;
    jpeg_destroy_compress(&j);
    return size;
}

/* the planes of a raw frame: one block of memory per plane, or all planes in one block, one after the other */
static bool planes_of(const struct spa_video_info_raw* info, const struct spa_buffer* b, struct plane* planes) {
    const uint32_t h = info->size.height, n = info->format == SPA_VIDEO_FORMAT_I420 ? 3 : info->format == SPA_VIDEO_FORMAT_NV12 ? 2 : 1;
    const struct spa_data* d = &b->datas[0];
    if (d->data == NULL || d->chunk->stride <= 0) return false;
    const uint32_t stride = (uint32_t)d->chunk->stride;
    const uint32_t strides[3] = {stride, n == 3 ? stride / 2 : stride, stride / 2}, rows[3] = {h, (h + 1) / 2, (h + 1) / 2};
    size_t offset = d->chunk->offset;
    for (uint32_t i = 0; i < n; i++) {
        if (b->n_datas >= n) {
            d = &b->datas[i];
            if (d->data == NULL || d->chunk->stride <= 0 || (size_t)d->chunk->offset + (size_t)d->chunk->stride * rows[i] > d->maxsize) return false;
            planes[i] = (struct plane){(const uint8_t*)d->data + d->chunk->offset, (uint32_t)d->chunk->stride};
        } else {
            if (offset + (size_t)strides[i] * rows[i] > d->maxsize) return false;
            planes[i] = (struct plane){(const uint8_t*)d->data + offset, strides[i]};
            offset += (size_t)strides[i] * rows[i];
        }
    }
    return true;
}

static void on_process(void* data) {
    struct camera* c = data;
    struct pw_buffer* b = NULL;
    for (struct pw_buffer* next; (next = pw_stream_dequeue_buffer(c->stream)) != NULL; b = next)   /* the newest frame */
        if (b != NULL) pw_stream_queue_buffer(c->stream, b);
    if (b == NULL) return;
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    const struct spa_data* d = &b->buffer->datas[0];
    pthread_mutex_lock(&frames_lock);
    const uint32_t index = c->queued != 0 ? (uint32_t)__builtin_ctz(c->queued) : UINT32_MAX;
    if (index != UINT32_MAX) c->queued &= ~(1u << index);
    pthread_mutex_unlock(&frames_lock);
    size_t size = 0;
    if (index != UINT32_MAX && b->buffer->n_datas > 0 && d->data != NULL && !(d->chunk->flags & SPA_CHUNK_FLAG_CORRUPTED)) {
        uint8_t* out = c->map + (size_t)index * c->buffer_size;
        if (c->streaming.subtype == SPA_MEDIA_SUBTYPE_mjpg) {
            if (d->chunk->size <= c->buffer_size && (size_t)d->chunk->offset + d->chunk->size <= d->maxsize) {
                size = d->chunk->size;
                memcpy(out, (const uint8_t*)d->data + d->chunk->offset, size);
            }
        } else if (c->raw.size.width == c->streaming.width && c->raw.size.height == c->streaming.height) {
            struct plane planes[3];
            if (planes_of(&c->raw, b->buffer, planes)) size = encode(&c->raw, planes, out, c->buffer_size, c->row);
        }
    }
    pw_stream_queue_buffer(c->stream, b);
    if (size != 0)
        send_msg(&(struct ahl_camera_msg){.type = AHL_CAMERA_FRAME, .camera = c->device, .index = index, .size = (uint32_t)size,
                .timestamp = (uint64_t)now.tv_sec * 1000000000u + (uint64_t)now.tv_nsec});
    else if (index != UINT32_MAX) {   /* no frame written: the buffer stays ours */
        pthread_mutex_lock(&frames_lock);
        c->queued |= 1u << index;
        pthread_mutex_unlock(&frames_lock);
    }
}

static void on_stream_param(void* data, uint32_t id, const struct spa_pod* param) {
    struct camera* c = data;
    uint32_t type, subtype;
    if (id != SPA_PARAM_Format || param == NULL || spa_format_parse(param, &type, &subtype) < 0) return;
    if (subtype == SPA_MEDIA_SUBTYPE_raw && spa_format_video_raw_parse(param, &c->raw) < 0) memset(&c->raw, 0, sizeof c->raw);
    uint8_t buffer[256];
    struct spa_pod_builder b = SPA_POD_BUILDER_INIT(buffer, sizeof buffer);
    const struct spa_pod* params[1] = {spa_pod_builder_add_object(&b, SPA_TYPE_OBJECT_ParamBuffers, SPA_PARAM_Buffers,   /* memory we can read */
            SPA_PARAM_BUFFERS_dataType, SPA_POD_CHOICE_FLAGS_Int((1 << SPA_DATA_MemPtr) | (1 << SPA_DATA_MemFd)))};
    pw_stream_update_params(c->stream, params, 1);
}

static void on_stream_state(void* data, enum pw_stream_state old, enum pw_stream_state state, const char* error) {
    struct camera* c = data;
    if (state == PW_STREAM_STATE_ERROR) { fprintf(stderr, "ahl_camera: %s: stream: %s\n", c->name, error); c->failed = true; }
    pw_thread_loop_signal(loop, false);
}

static const struct pw_stream_events stream_events = {PW_VERSION_STREAM_EVENTS, .state_changed = on_stream_state, .param_changed = on_stream_param, .process = on_process};

static void stop_stream(struct camera* c) {
    if (c->stream != NULL) { spa_hook_remove(&c->stream_listener); pw_stream_destroy(c->stream); c->stream = NULL; }
    if (c->timer != NULL) { pw_loop_destroy_source(pw_thread_loop_get_loop(loop), c->timer); c->timer = NULL; }
    free(c->still); c->still = NULL;
    if (c->map != NULL) { munmap(c->map, c->map_size); c->map = NULL; }
    free(c->row); c->row = NULL;
    pthread_mutex_lock(&frames_lock);
    c->queued = 0;
    pthread_mutex_unlock(&frames_lock);
}

/* the camera's mode of that size and rate to stream in: its Motion-JPEG one, else the first of raw_formats it has */
static const struct mode* stream_mode(const struct camera* c, const struct ahl_camera_msg* m) {
    const struct mode* best = NULL;
    uint32_t best_rank = UINT32_MAX;
    for (uint32_t j = 0; j < c->n_modes; j++) {
        const struct mode* a = &c->modes[j];
        if (a->width != m->width || a->height != m->height || (uint64_t)a->fps_num * m->fps_den != (uint64_t)m->fps_num * a->fps_den) continue;
        uint32_t rank = 0;
        if (a->subtype != SPA_MEDIA_SUBTYPE_mjpg) for (rank = 1; raw_formats[rank - 1] != a->format; rank++) { }
        if (rank < best_rank) { best = a; best_rank = rank; }
    }
    return best;
}

/* ---- the desktop's language ---- */

/* The notification of a refusal: title and text in the languages of the starter app (its values-*), English otherwise */
static const struct { const char *lang, *title, *body; } refused_texts[] = {
    {"en", "Camera not allowed", "The desktop refuses AHL access to the camera. It can be allowed again in the desktop's privacy settings."},
    {"cs", "Kamera není povolena", "Pracovní prostředí odepírá AHL přístup ke kameře. Lze jej znovu povolit v nastavení soukromí pracovního prostředí."},
    {"de", "Kamera nicht erlaubt", "Der Desktop verweigert AHL den Zugriff auf die Kamera. Er lässt sich in den Datenschutz-Einstellungen des Desktops wieder erlauben."},
    {"es", "Cámara no permitida", "El escritorio deniega a AHL el acceso a la cámara. Se puede volver a permitir en la configuración de privacidad del escritorio."},
    {"fr", "Caméra non autorisée", "Le bureau refuse à AHL l'accès à la caméra. Il peut être autorisé à nouveau dans les paramètres de confidentialité du bureau."},
    {"it", "Fotocamera non consentita", "Il desktop nega ad AHL l'accesso alla fotocamera. Può essere consentito di nuovo nelle impostazioni della privacy del desktop."},
    {"ja", "カメラは許可されていません", "デスクトップが AHL のカメラへのアクセスを拒否しています。デスクトップのプライバシー設定で再び許可できます。"},
    {"nl", "Camera niet toegestaan", "Het bureaublad weigert AHL toegang tot de camera. Dit kan opnieuw worden toegestaan in de privacyinstellingen van het bureaublad."},
    {"pl", "Kamera niedozwolona", "Pulpit odmawia AHL dostępu do kamery. Dostęp można ponownie włączyć w ustawieniach prywatności pulpitu."},
    {"pt", "Câmera não permitida", "A área de trabalho nega ao AHL o acesso à câmera. Ele pode ser permitido novamente nas configurações de privacidade da área de trabalho."},
    {"ru", "Камера не разрешена", "Рабочий стол запрещает AHL доступ к камере. Его можно снова разрешить в настройках конфиденциальности рабочего стола."},
    {"uk", "Камеру не дозволено", "Робочий стіл забороняє AHL доступ до камери. Його можна знову дозволити в налаштуваннях конфіденційності робочого столу."},
    {"zh", "未允许使用相机", "桌面拒绝了 AHL 访问相机。可以在桌面的隐私设置中重新允许。"},
};

/* the desktop's language, as the world takes it (device-world.sh): LANGUAGE's first entry where LC_ALL, LC_MESSAGES or LANG
   names a locale, else that locale; its language as the starter app has it (Portuguese: Brazil's, Chinese: simplified) */
static size_t desktop_language(void) {
    const char* l = getenv("LC_ALL");
    if (l == NULL || *l == 0) l = getenv("LC_MESSAGES");
    if (l == NULL || *l == 0) l = getenv("LANG");
    if (l == NULL || *l == 0 || strcmp(l, "C") == 0 || strncmp(l, "C.", 2) == 0 || strcmp(l, "POSIX") == 0) return 0;
    const char* list = getenv("LANGUAGE");
    if (list != NULL && *list != 0) l = list;
    for (size_t i = 1; i < sizeof(refused_texts) / sizeof(refused_texts[0]); i++) {
        const size_t n = strlen(refused_texts[i].lang);
        if (strncmp(l, refused_texts[i].lang, n) == 0 && (l[n] == 0 || l[n] == '_' || l[n] == '.' || l[n] == '@' || l[n] == ':')) {
            if (strcmp(refused_texts[i].lang, "zh") == 0 && strncmp(l, "zh_CN", 5) != 0 && strncmp(l, "zh_SG", 5) != 0 && l[2] != 0 && l[2] != ':') return 0;
            return i;
        }
    }
    return 0;
}

/* ---- the placeholder: the first camera of a desktop without one ---- */

/* 1920x1080: a back camera has 2 megapixels in CTS */
static struct mode placeholder_modes[] = {
    {SPA_MEDIA_SUBTYPE_mjpg, SPA_VIDEO_FORMAT_UNKNOWN, 1920, 1080, 30, 1, true},
    {SPA_MEDIA_SUBTYPE_mjpg, SPA_VIDEO_FORMAT_UNKNOWN, 1280, 720, 30, 1, true},
    {SPA_MEDIA_SUBTYPE_mjpg, SPA_VIDEO_FORMAT_UNKNOWN, 640, 480, 30, 1, true},
};

static void placeholder_init(void) {
    struct camera* p = PLACEHOLDER;
    p->used = true; p->sync = -1; p->modes = placeholder_modes; p->n_modes = SPA_N_ELEMENTS(placeholder_modes);
    snprintf(p->name, sizeof p->name, "AHL: no camera");
}

/* its text in the languages of the starter app, in the order of refused_texts */
static const char* const placeholder_texts[] = {"No camera on this computer", "V tomto počítači není kamera", "Keine Kamera an diesem Computer",
        "No hay ninguna cámara en este ordenador", "Aucune caméra sur cet ordinateur", "Nessuna fotocamera su questo computer",
        "このコンピューターにはカメラがありません", "Geen camera op deze computer", "Brak kamery w tym komputerze", "Nenhuma câmera neste computador",
        "На этом компьютере нет камеры", "На цьому комп’ютері немає камери", "这台电脑没有摄像头"};
_Static_assert(SPA_N_ELEMENTS(placeholder_texts) == SPA_N_ELEMENTS(refused_texts), "a text in each language");

/* false: no font of the desktop has all its letters */
static bool set_text(PangoLayout* layout, size_t language, const char* lang) {
    pango_context_set_language(pango_layout_get_context(layout), pango_language_from_string(lang));
    pango_layout_context_changed(layout);
    pango_layout_set_text(layout, placeholder_texts[language], -1);
    return pango_layout_get_unknown_glyphs_count(layout) == 0;
}

/* the placeholder's picture as JPEG into out: its size, or 0 */
static size_t placeholder_picture(uint32_t w, uint32_t h, uint8_t* out, size_t out_size, uint8_t* row) {
    cairo_surface_t* s = cairo_image_surface_create(CAIRO_FORMAT_RGB24, (int)w, (int)h);
    cairo_t* cr = cairo_create(s);
    cairo_set_source_rgb(cr, 0x20 / 255.0, 0x22 / 255.0, 0x25 / 255.0);
    cairo_paint(cr);
    const double u = h / 14.0, x = w / 2.0, y = h * 0.4;
    cairo_set_source_rgb(cr, 0x9a / 255.0, 0xa0 / 255.0, 0xa6 / 255.0);
    cairo_set_line_width(cr, u * 0.16);
    cairo_set_line_cap(cr, CAIRO_LINE_CAP_ROUND);
    cairo_new_sub_path(cr);
    const double r = u * 0.3, l = x - 1.5 * u, t = y - u, rr = x + 1.5 * u, b = y + u;
    cairo_arc(cr, rr - r, t + r, r, -M_PI / 2, 0); cairo_arc(cr, rr - r, b - r, r, 0, M_PI / 2);
    cairo_arc(cr, l + r, b - r, r, M_PI / 2, M_PI); cairo_arc(cr, l + r, t + r, r, M_PI, 3 * M_PI / 2);
    cairo_close_path(cr);
    cairo_stroke(cr);
    cairo_arc(cr, x, y, u * 0.55, 0, 2 * M_PI);
    cairo_stroke(cr);
    cairo_move_to(cr, x - 2 * u, y - 1.5 * u); cairo_line_to(cr, x + 2 * u, y + 1.5 * u);
    cairo_stroke(cr);
    PangoLayout* layout = pango_cairo_create_layout(cr);
    PangoFontDescription* font = pango_font_description_from_string("Sans");
    pango_font_description_set_absolute_size(font, h / 20.0 * PANGO_SCALE);
    pango_layout_set_font_description(layout, font);
    pango_font_description_free(font);
    pango_layout_set_width(layout, (int)(w * 0.9 * PANGO_SCALE));
    pango_layout_set_wrap(layout, PANGO_WRAP_WORD_CHAR);
    pango_layout_set_alignment(layout, PANGO_ALIGN_CENTER);
    const size_t language = desktop_language();
    const char* lang = refused_texts[language].lang;
    if (!set_text(layout, language, lang)) {
        fprintf(stderr, "ahl_camera: the placeholder's text in English: no font of the desktop has the letters of %s\n", lang);
        set_text(layout, 0, "en");
    } else fprintf(stderr, "ahl_camera: the placeholder's text in %s\n", lang);
    int tw, th;
    pango_layout_get_pixel_size(layout, &tw, &th);
    cairo_set_source_rgb(cr, 0xe8 / 255.0, 0xea / 255.0, 0xed / 255.0);
    cairo_move_to(cr, w * 0.05, y + 2 * u);
    pango_cairo_show_layout(cr, layout);
    g_object_unref(layout);
    cairo_destroy(cr);
    cairo_surface_flush(s);
    /* RGB24 is a 32-bit word xRGB in the machine's byte order */
    const struct spa_video_info_raw info = {.format = __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__ ? SPA_VIDEO_FORMAT_BGRx : SPA_VIDEO_FORMAT_xRGB,
            .size = SPA_RECTANGLE(w, h), .color_range = SPA_VIDEO_COLOR_RANGE_0_255};
    const struct plane plane = {cairo_image_surface_get_data(s), (uint32_t)cairo_image_surface_get_stride(s)};
    const size_t size = cairo_surface_status(s) == CAIRO_STATUS_SUCCESS && plane.data != NULL ? encode(&info, &plane, out, out_size, row) : 0;
    cairo_surface_destroy(s);
    return size;
}

/* loop thread */
static void on_tick(void* data, uint64_t expirations) {
    struct camera* c = data;
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    pthread_mutex_lock(&frames_lock);
    const uint32_t index = c->queued != 0 ? (uint32_t)__builtin_ctz(c->queued) : UINT32_MAX;
    if (index != UINT32_MAX) c->queued &= ~(1u << index);
    pthread_mutex_unlock(&frames_lock);
    if (index == UINT32_MAX) return;   /* dropped, as a camera drops a frame */
    memcpy(c->map + (size_t)index * c->buffer_size, c->still, c->still_size);
    send_msg(&(struct ahl_camera_msg){.type = AHL_CAMERA_FRAME, .camera = c->device, .index = index, .size = (uint32_t)c->still_size,
            .timestamp = (uint64_t)now.tv_sec * 1000000000u + (uint64_t)now.tv_nsec});
}

static int32_t start_placeholder(struct camera* c, const struct mode* mode) {
    if ((c->still = malloc(c->buffer_size)) == NULL) return -ENOMEM;
    c->still_size = placeholder_picture(mode->width, mode->height, c->still, c->buffer_size, c->row);
    if (c->still_size == 0) { fprintf(stderr, "ahl_camera: the placeholder's picture of %ux%u not made\n", mode->width, mode->height); return -EIO; }
    struct pw_loop* l = pw_thread_loop_get_loop(loop);
    if ((c->timer = pw_loop_add_timer(l, on_tick, c)) == NULL) return -ENOMEM;
    const uint64_t period = SPA_NSEC_PER_SEC * mode->fps_den / mode->fps_num;
    struct timespec value = {0, 1}, interval = {(time_t)(period / SPA_NSEC_PER_SEC), (long)(period % SPA_NSEC_PER_SEC)};
    pw_loop_update_timer(l, c->timer, &value, &interval, false);
    fprintf(stderr, "ahl_camera: %s: streams %ux%u at %u/%u, a picture of %zu bytes\n", c->name, mode->width, mode->height, mode->fps_num, mode->fps_den, c->still_size);
    return 0;
}

static int32_t start_stream(struct camera* c, const struct ahl_camera_msg* m, int32_t fd) {
    if (!c->used || !c->announced) return -ENODEV;
    if (c->stream != NULL || c->timer != NULL) return -EBUSY;
    const struct mode* mode = stream_mode(c, m);
    if (mode == NULL || m->index == 0 || m->index > AHL_CAMERA_BUFFERS || m->size == 0 || fd < 0) return -EINVAL;
    c->map_size = (size_t)m->index * m->size;
    c->map = mmap(NULL, c->map_size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (c->map == MAP_FAILED) { c->map = NULL; return -ENOMEM; }
    if ((c->row = malloc((size_t)mode->width * 3)) == NULL) { stop_stream(c); return -ENOMEM; }
    c->n_buffers = m->index; c->buffer_size = m->size; c->streaming = *mode; c->failed = false; c->device = m->camera;
    memset(&c->raw, 0, sizeof c->raw);
    if (c == PLACEHOLDER) {
        const int32_t r = start_placeholder(c, mode);
        if (r != 0) stop_stream(c);
        return r;
    }
    uint8_t buffer[512];
    struct spa_pod_builder b = SPA_POD_BUILDER_INIT(buffer, sizeof buffer);
    struct spa_pod_frame frame;
    spa_pod_builder_push_object(&b, &frame, SPA_TYPE_OBJECT_Format, SPA_PARAM_EnumFormat);
    spa_pod_builder_add(&b, SPA_FORMAT_mediaType, SPA_POD_Id(SPA_MEDIA_TYPE_video), SPA_FORMAT_mediaSubtype, SPA_POD_Id(mode->subtype),
            SPA_FORMAT_VIDEO_size, SPA_POD_Rectangle(&SPA_RECTANGLE(mode->width, mode->height)), 0);
    if (mode->subtype == SPA_MEDIA_SUBTYPE_raw) spa_pod_builder_add(&b, SPA_FORMAT_VIDEO_format, SPA_POD_Id(mode->format), 0);
    if (mode->rate) spa_pod_builder_add(&b, SPA_FORMAT_VIDEO_framerate, SPA_POD_Fraction(&SPA_FRACTION(mode->fps_num, mode->fps_den)), 0);
    const struct spa_pod* params[1] = {spa_pod_builder_pop(&b, &frame)};
    /* the camera's node and no other: a stream whose camera goes ends, it does not move to another camera */
    c->stream = pw_stream_new(stream_core, "camera", pw_properties_new(PW_KEY_MEDIA_TYPE, "Video", PW_KEY_MEDIA_CATEGORY, "Capture",
            PW_KEY_MEDIA_ROLE, "Camera", PW_KEY_TARGET_OBJECT, c->serial, PW_KEY_NODE_DONT_RECONNECT, "true", NULL));
    if (c->stream == NULL) { stop_stream(c); return -ENOMEM; }
    pw_stream_add_listener(c->stream, &c->stream_listener, &stream_events, c);
    if (pw_stream_connect(c->stream, PW_DIRECTION_INPUT, PW_ID_ANY, PW_STREAM_FLAG_AUTOCONNECT | PW_STREAM_FLAG_MAP_BUFFERS, params, 1) < 0) {
        stop_stream(c); return -EIO;
    }
    struct timespec until;
    pw_thread_loop_get_time(loop, &until, (int64_t)START_SECONDS * SPA_NSEC_PER_SEC);
    while (!c->failed && pw_stream_get_state(c->stream, NULL) != PW_STREAM_STATE_STREAMING)
        if (pw_thread_loop_timed_wait_full(loop, &until) != 0) c->failed = true;
    if (c->failed) { stop_stream(c); return -EIO; }
    fprintf(stderr, "ahl_camera: %s: streams %ux%u at %u/%u as %s\n", c->name, mode->width, mode->height, mode->fps_num, mode->fps_den,
            mode->subtype == SPA_MEDIA_SUBTYPE_mjpg ? "Motion-JPEG" : "raw frames, encoded here");
    return 0;
}

/* ---- the user's consent (main thread) ---- */

static void on_stream_core_error(void* data, uint32_t id, int seq, int res, const char* message) {
    fprintf(stderr, "ahl_camera: the portal's PipeWire: %s (object %u)\n", message, id);
    if (id != PW_ID_CORE || res != -EPIPE || retry == NULL) return;
    stream_core_lost = true;   /* the next stream asks the portal for a connection anew */
    again(0);
}
static const struct pw_core_events stream_core_events = {PW_VERSION_CORE_EVENTS, .error = on_stream_core_error};

struct answer { const char* path; bool done; uint32_t response; };

static bool refusal_told;   /* the refusal since the last allowed stream is told (main thread) */

/* the portal refused: the user is told once (Notification portal, reachable from the Flatpak without a right) */
static void tell_refusal(GDBusConnection* bus) {
    if (refusal_told) return;
    refusal_told = true;
    const size_t t = desktop_language();
    GVariantBuilder o;
    g_variant_builder_init(&o, G_VARIANT_TYPE("a{sv}"));
    g_variant_builder_add(&o, "{sv}", "title", g_variant_new_string(refused_texts[t].title));
    g_variant_builder_add(&o, "{sv}", "body", g_variant_new_string(refused_texts[t].body));
    g_variant_builder_add(&o, "{sv}", "priority", g_variant_new_string("normal"));
    GError* error = NULL;
    GVariant* r = g_dbus_connection_call_sync(bus, "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", "org.freedesktop.portal.Notification",
            "AddNotification", g_variant_new("(sa{sv})", "camera-refused", &o), NULL, G_DBUS_CALL_FLAGS_NONE, 5000, NULL, &error);
    if (r != NULL) { g_variant_unref(r); fprintf(stderr, "ahl_camera: the refusal told on the desktop (%s)\n", refused_texts[t].lang); }
    else { fprintf(stderr, "ahl_camera: the refusal not told: %s\n", error->message); g_error_free(error); }
}

static void on_response(GDBusConnection* bus, const gchar* sender, const gchar* path, const gchar* interface, const gchar* signal, GVariant* args, gpointer data) {
    struct answer* a = data;
    if (strcmp(path, a->path) != 0) return;
    g_variant_get_child(args, 0, "u", &a->response);
    a->done = true;
}

/* In a Flatpak: the user's consent to the camera through the camera portal, and the portal's PipeWire connection for the
   streams. 0, or -EACCES: refused, or no portal to ask. */
static int32_t consent(void) {
    pw_thread_loop_lock(loop);
    const bool flatpak = access("/.flatpak-info", F_OK) == 0, have = stream_core != NULL;
    if (!have && !flatpak) stream_core = core;
    pw_thread_loop_unlock(loop);
    if (have || !flatpak) return 0;
    int32_t result = -EACCES, fd = -1;
    GError* error = NULL;
    GMainContext* ctx = g_main_context_new();
    g_main_context_push_thread_default(ctx);
    GDBusConnection* bus = g_bus_get_sync(G_BUS_TYPE_SESSION, NULL, &error);
    GVariant* reply = NULL;
    if (bus != NULL) {
        struct answer answer = {0};
        const guint sub = g_dbus_connection_signal_subscribe(bus, "org.freedesktop.portal.Desktop", "org.freedesktop.portal.Request", "Response",
                NULL, NULL, G_DBUS_SIGNAL_FLAGS_NONE, on_response, &answer, NULL);
        reply = g_dbus_connection_call_sync(bus, "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", "org.freedesktop.portal.Camera",
                "AccessCamera", g_variant_new("(a{sv})", NULL), G_VARIANT_TYPE("(o)"), G_DBUS_CALL_FLAGS_NONE, -1, NULL, &error);
        if (reply != NULL) {
            g_variant_get_child(reply, 0, "&o", &answer.path);
            while (!answer.done) g_main_context_iteration(ctx, TRUE);   /* the desktop's dialog, or its kept answer */
            if (answer.response == 0) {
                GUnixFDList* fds = NULL;
                GVariant* remote = g_dbus_connection_call_with_unix_fd_list_sync(bus, "org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop",
                        "org.freedesktop.portal.Camera", "OpenPipeWireRemote", g_variant_new("(a{sv})", NULL), G_VARIANT_TYPE("(h)"),
                        G_DBUS_CALL_FLAGS_NONE, -1, NULL, &fds, NULL, &error);
                if (remote != NULL) {
                    gint32 handle = 0;
                    g_variant_get_child(remote, 0, "h", &handle);
                    fd = g_unix_fd_list_get(fds, handle, &error);
                    g_variant_unref(remote);
                    g_object_unref(fds);
                }
            } else {
                fprintf(stderr, "ahl_camera: the camera portal: access refused (response %u)\n", answer.response);
                tell_refusal(bus);
            }
        }
        g_dbus_connection_signal_unsubscribe(bus, sub);
    }
    if (error != NULL) { fprintf(stderr, "ahl_camera: the camera portal: %s\n", error->message); g_error_free(error); }
    if (fd >= 0) {
        pw_thread_loop_lock(loop);
        stream_core = pw_context_connect_fd(context, fd, NULL, 0);   /* takes the descriptor */
        if (stream_core != NULL) { pw_core_add_listener(stream_core, &stream_core_listener, &stream_core_events, NULL); result = 0; refusal_told = false; }
        pw_thread_loop_unlock(loop);
    }
    if (reply != NULL) g_variant_unref(reply);
    if (bus != NULL) g_object_unref(bus);
    g_main_context_pop_thread_default(ctx);
    g_main_context_unref(ctx);
    return result;
}

/* ---- the device's requests (main thread) ---- */

/* a connection to the desktop's PipeWire and its registry (loop thread, or with the loop's lock); false: none */
static bool connect_desktop(void) {
    core = pw_context_connect(context, pw_properties_new(PW_KEY_APP_NAME, "AHL", NULL), 0);
    if (core == NULL) return false;
    pw_core_add_listener(core, &core_listener, &core_events, NULL);
    registry = pw_core_get_registry(core, PW_VERSION_REGISTRY, 0);
    pw_registry_add_listener(registry, &registry_listener, &registry_events, NULL);
    first_round = pw_core_sync(core, PW_ID_CORE, 0);
    return true;
}

/* the connections that ended are closed, the desktop's PipeWire is connected anew (loop thread) */
static void on_retry(void* data, uint64_t expirations) {
    if (stream_core_lost || (core_lost && stream_core == core)) {
        if (stream_core != NULL && stream_core != core) { spa_hook_remove(&stream_core_listener); pw_core_disconnect(stream_core); }
        stream_core = NULL;
        stream_core_lost = false;
    }
    if (core_lost) {
        if (metadata != NULL) { spa_hook_remove(&metadata_listener); metadata = NULL; }
        spa_hook_remove(&registry_listener);
        spa_hook_remove(&core_listener);
        pw_core_disconnect(core);   /* its proxies with it */
        core = NULL; registry = NULL; core_lost = false;
        fprintf(stderr, "ahl_camera: PipeWire ended: connecting anew\n");
    }
    if (core != NULL) return;
    if (connect_desktop()) fprintf(stderr, "ahl_camera: PipeWire connected anew\n");
    else again(RECONNECT_SECONDS);
}

/* the desktop's PipeWire and its cameras, as they come and go (core: NULL without) */
static void desktop(void) {
    pw_init(NULL, NULL);
    placeholder_init();
    loop = pw_thread_loop_new("ahl-camera", NULL);
    context = loop == NULL ? NULL : pw_context_new(pw_thread_loop_get_loop(loop), NULL, 0);
    if (context == NULL || pw_thread_loop_start(loop) != 0) { fprintf(stderr, "ahl_camera: no PipeWire loop: no camera\n"); context = NULL; return; }
    pw_thread_loop_lock(loop);
    if (getenv("PIPEWIRE_REMOTE") != NULL) {   /* the desktop's PipeWire the launcher names, never a guessed one */
        retry = pw_loop_add_timer(pw_thread_loop_get_loop(loop), on_retry, NULL);
        if (!connect_desktop()) {   /* none yet: cameras come with it */
            fprintf(stderr, "ahl_camera: no PipeWire at %s: no cameras until it is there\n", getenv("PIPEWIRE_REMOTE"));
            desktop_known = true;
            again(RECONNECT_SECONDS);
        }
    } else { fprintf(stderr, "ahl_camera: no PipeWire named: no cameras\n"); desktop_known = true; }
    show_placeholder();
    pw_thread_loop_unlock(loop);
}

static void serve(void) {
    for (uint32_t i = 0; i < 256; i++) {
        const int32_t y = ((int32_t)i - 16) * 255 / 219, c = ((int32_t)i - 128) * 255 / 224 + 128;
        expand_luma[i] = (uint8_t)(y < 0 ? 0 : y > 255 ? 255 : y); expand_chroma[i] = (uint8_t)(c < 0 ? 0 : c > 255 ? 255 : c);
    }
    desktop();
    for (;;) {
        struct ahl_camera_msg m;
        union { char buf[CMSG_SPACE(sizeof(int32_t))]; struct cmsghdr align; } u;
        struct iovec iov = {.iov_base = &m, .iov_len = sizeof m};
        struct msghdr h = {.msg_iov = &iov, .msg_iovlen = 1, .msg_control = u.buf, .msg_controllen = sizeof u.buf};
        const ssize_t n = recvmsg(sock, &h, MSG_CMSG_CLOEXEC);
        if (n < 0 && errno == EINTR) continue;
        if (n != (ssize_t)sizeof m) break;   /* the HAL ended */
        int32_t fd = -1;
        const struct cmsghdr* cm = CMSG_FIRSTHDR(&h);
        if (cm != NULL && cm->cmsg_level == SOL_SOCKET && cm->cmsg_type == SCM_RIGHTS) memcpy(&fd, CMSG_DATA(cm), sizeof fd);
        struct camera* c;   /* the device's camera; its stream is the device's if it runs for it */
        struct ahl_camera_msg done = {.type = AHL_CAMERA_DONE, .camera = m.camera, .status = -EINVAL};
        if (context != NULL) switch (m.type) {
            case AHL_CAMERA_START: {   /* the placeholder shows nothing of the desktop: no consent */
                pw_thread_loop_lock(loop);
                const bool placeholder = camera_of(m.camera) == PLACEHOLDER;
                pw_thread_loop_unlock(loop);
                done.status = placeholder ? 0 : consent();
                if (done.status == 0) {
                    pw_thread_loop_lock(loop);
                    c = camera_of(m.camera);   /* another camera meanwhile: the device went */
                    done.status = c != NULL && (c == PLACEHOLDER) == placeholder ? start_stream(c, &m, fd) : -ENODEV;
                    pw_thread_loop_unlock(loop);
                }
                break;
            }
            case AHL_CAMERA_QUEUE:
                pthread_mutex_lock(&frames_lock);
                c = camera_of(m.camera);
                if (c != NULL && c->map != NULL && c->device == m.camera && m.index < c->n_buffers) c->queued |= 1u << m.index;
                pthread_mutex_unlock(&frames_lock);
                break;
            case AHL_CAMERA_STOP:
                pw_thread_loop_lock(loop);
                c = camera_of(m.camera);
                if (c != NULL && c->device == m.camera) stop_stream(c);
                settle();   /* the default camera's place, if it waited for this stream */
                pw_thread_loop_unlock(loop);
                done.status = 0;
                break;
            default: break;
        }
        if (fd >= 0) close(fd);
        if (m.type != AHL_CAMERA_QUEUE) send_msg(&done);
    }
}

int main(int argc, char** argv) {
    if (argc < 3) { fprintf(stderr, "usage: ahl_camera FD PROGRAM ARG...\n"); return 2; }
    const int32_t fd = atoi(argv[1]);
    int32_t sv[2];
    if (fd < 3 || socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sv) != 0) { perror("ahl_camera"); return 1; }
    const pid_t hal = getpid(), child = fork();
    if (child < 0) { perror("ahl_camera: fork"); return 1; }
    if (child == 0) {   /* the helper: ends with the HAL (the process that goes on as PROGRAM) */
        close(sv[0]);
        prctl(PR_SET_PDEATHSIG, SIGKILL);
        if (getppid() != hal) _exit(0);
        sock = sv[1];
        serve();
        _exit(0);
    }
    close(sv[1]);
    if (dup2(sv[0], fd) < 0) { perror("ahl_camera: dup2"); return 1; }   /* the copy at FD is not close-on-exec */
    if (sv[0] != fd) close(sv[0]);
    else fcntl(fd, F_SETFD, 0);
    execvp(argv[2], argv + 2);
    perror("ahl_camera: exec");
    return 127;
}

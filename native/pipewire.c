// libahl_pipewire: the playback and capture streams of the desktop's PipeWire for the audio HAL (aosp/vendor/ahl/hal/audio,
// interface pipewire.h there): one client of the sound server per process, and one more per app whose stream is on an app bus,
// named as that app. The HAL's worker thread moves a stream's
// data through a ring buffer; PipeWire's process callback (its real-time thread) takes it out or puts it in, so the sound
// server's clock paces the HAL as an ALSA device's would. A capture stream that the graph does not run while the sound server
// has no source (a desktop without a microphone: the session manager links it to nothing, WirePlumber ends it with "no
// target node available") records silence, paced by the stream's own rate, and is connected anew once a source is there
// (round R27).
#include <errno.h>
#include <pthread.h>
#include <pipewire/extensions/metadata.h>
#include <pipewire/pipewire.h>
#include <spa/param/audio/format-utils.h>
#include <spa/utils/ringbuffer.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <time.h>

#include "pipewire.h"

#define EXPORT __attribute__((visibility("default")))

struct app_client;
struct ahl_pw_stream {
    struct pw_thread_loop* loop;   // the client's (one per process)
    struct app_client* app;        // the app's own client it is a stream of, NULL: the process' client
    struct pw_stream* stream;
    struct spa_hook listener;
    struct spa_ringbuffer ring;
    uint8_t* data;
    uint32_t size;      // bytes of data, a power of two
    uint32_t stride;    // bytes per frame
    uint32_t rate;
    uint8_t input;
    uint8_t streaming;  // the graph runs it (PW_STREAM_STATE_STREAMING): linked to a device
    int64_t quiet_ns;   // capture without a source: the time (CLOCK_MONOTONIC) up to which silence was given, 0: none
    int64_t retry_ns;   // capture: the time of its last connection anew
    uint8_t format[512];   // the stream's EnumFormat (a pod), for a connection anew
    int32_t error;      // -errno once the stream failed
};

static void on_process(void* d) {
    struct ahl_pw_stream* s = d;
    struct pw_buffer* b = pw_stream_dequeue_buffer(s->stream);
    if (b == NULL) return;
    struct spa_data* sd = &b->buffer->datas[0];
    if (sd->data == NULL) { pw_stream_queue_buffer(s->stream, b); return; }
    uint32_t index;
    if (s->input) {   // the graph's data into the ring, what does not fit is dropped (an overrun)
        uint32_t n = sd->chunk->size, offset = sd->chunk->offset % sd->maxsize;
        int32_t filled = spa_ringbuffer_get_write_index(&s->ring, &index);
        uint32_t room = s->size - (uint32_t)filled;
        if (n > room) n = room - room % s->stride;
        spa_ringbuffer_write_data(&s->ring, s->data, s->size, index % s->size, SPA_PTROFF(sd->data, offset, void), n);
        spa_ringbuffer_write_update(&s->ring, index + n);
    } else {          // the ring into the graph, silence where the HAL wrote nothing (an underrun)
        uint32_t want = sd->maxsize - sd->maxsize % s->stride;
        if (b->requested) { uint64_t r = b->requested * s->stride; if (r < want) want = (uint32_t)r; }
        int32_t avail = spa_ringbuffer_get_read_index(&s->ring, &index);
        uint32_t n = avail > 0 ? SPA_MIN((uint32_t)avail, want) : 0;
        spa_ringbuffer_read_data(&s->ring, s->data, s->size, index % s->size, sd->data, n);
        spa_ringbuffer_read_update(&s->ring, index + n);
        if (n < want) memset(SPA_PTROFF(sd->data, n, void), 0, want - n);
        sd->chunk->offset = 0;
        sd->chunk->stride = (int32_t)s->stride;
        sd->chunk->size = want;
    }
    pw_stream_queue_buffer(s->stream, b);
    pw_thread_loop_signal(s->loop, false);
}

static void on_state(void* d, enum pw_stream_state old, enum pw_stream_state state, const char* error) {
    struct ahl_pw_stream* s = d;
    (void)old;
    if (state == PW_STREAM_STATE_ERROR || state == PW_STREAM_STATE_UNCONNECTED) {
        if (error != NULL) pw_log_error("ahl stream: %s", error);
        s->error = -EPIPE;
    }
    s->streaming = state == PW_STREAM_STATE_STREAMING;
    pw_thread_loop_signal(s->loop, false);
}

static const struct pw_stream_events EVENTS = {
    PW_VERSION_STREAM_EVENTS,
    .state_changed = on_state,
    .process = on_process,
};

static enum spa_audio_format spa_format(uint32_t f) {
    switch (f) {
        case AHL_PW_S16: return SPA_AUDIO_FORMAT_S16;
        case AHL_PW_S24_PACKED: return SPA_AUDIO_FORMAT_S24;
        case AHL_PW_S32: return SPA_AUDIO_FORMAT_S32;
        case AHL_PW_F32: return SPA_AUDIO_FORMAT_F32;
        default: return SPA_AUDIO_FORMAT_UNKNOWN;
    }
}

// ---- the process's one client of the sound server, as a desktop program has one: a thread loop, its context and the
// connection, for every stream and for the graph's clock. The context loads PipeWire's client modules once; among them
// module-rt asks rtkit or the Realtime portal over D-Bus and waits for the answers (2 s each, three of them when the
// portal does not answer), which must not come again with each query of the period or each stream. Only the sound server
// that PIPEWIRE_REMOTE names is used (box.sh: the launcher's AHL_PIPEWIRE, never guessed): without one there is no client
// at all, as an audio HAL without its card.
static struct client {
    struct pw_thread_loop* loop;
    struct pw_context* context;
    struct pw_core* core;          // NULL: not connected
    struct pw_registry* registry;
    struct pw_metadata* metadata;  // "settings"
    struct spa_hook core_listener, registry_listener, metadata_listener;
    int32_t seq;
    uint8_t synced;                // the first round trip of the connection is done: the settings are known
    uint8_t broken;                // the connection failed (the sound server ended): connected again when next needed
    uint32_t quantum, force_quantum, rate, force_rate;
    void (*devices_changed)(void*);   // ahl_pw_watch_devices
    void* devices_arg;
    uint32_t sources[16];          // the registry's ids of the sound server's sources (media.class Audio/Source...), 0: free
} pw;

static void client_create(void) {
    if (getenv("PIPEWIRE_REMOTE") == NULL) return;
    pw_init(NULL, NULL);
    pw.loop = pw_thread_loop_new("ahl-pipewire", NULL);
    if (pw.loop != NULL) pw.context = pw_context_new(pw_thread_loop_get_loop(pw.loop), NULL, 0);
    if (pw.context == NULL || pw_thread_loop_start(pw.loop) != 0) pw.context = NULL;
}

// the client, created on first use: false without a sound server named, or if PipeWire could not set it up
static uint8_t client(void) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, client_create);
    return pw.context != NULL;
}

// the graph's clock: the sound server's settings (metadata "settings": clock.quantum and clock.rate, or their forced
// values), kept current while connected
static int on_setting(void* d, uint32_t subject, const char* key, const char* type, const char* value) {
    (void)d; (void)type;
    if (subject != PW_ID_CORE) return 0;
    if (key == NULL) { pw.quantum = pw.force_quantum = pw.rate = pw.force_rate = 0; return 0; }   // all removed
    const uint32_t v = value != NULL ? (uint32_t)strtoul(value, NULL, 10) : 0;
    if (strcmp(key, "clock.quantum") == 0) pw.quantum = v;
    else if (strcmp(key, "clock.force-quantum") == 0) pw.force_quantum = v;
    else if (strcmp(key, "clock.rate") == 0) pw.rate = v;
    else if (strcmp(key, "clock.force-rate") == 0) pw.force_rate = v;
    return 0;
}

static const struct pw_metadata_events SETTINGS_EVENTS = { PW_VERSION_METADATA_EVENTS, .property = on_setting };

// ---- the devices that come and go (ahl_pw_watch_devices): the sound server's sinks and sources (nodes Audio/Sink,
// Audio/Source) and its audio devices (Audio/Device, whose properties a node of theirs may not repeat), bound for their
// full properties. A node is a USB device's when it or its device (device.id) is on bus "usb" (device.bus), a headset's
// when its form factor (device.form-factor, PulseAudio's device.form_factor) says headset or headphone; an HDMI (or
// DisplayPort) sink when its ALSA profile or node name says hdmi. Others (the desktop's own card, Bluetooth, virtual
// sinks) are not reported: the attached speaker and microphone are the desktop's default ones.
#define AHL_PW_OBJECTS 64
static struct object {
    uint32_t id;          // the registry's, 0: a free entry
    uint32_t device;      // a node's device.id
    uint8_t is_node, is_input, usb, headset, hdmi;
    int32_t card, pcm;    // its ALSA card and PCM device, -1: none
    char bt[18];          // its Bluetooth device's address (api.bluez5.address), "" if none
    struct pw_proxy* proxy;
    struct spa_hook listener;
    char name[128], description[128];
} objects[AHL_PW_OBJECTS];

static void devices_changed(void) {
    if (pw.devices_changed != NULL) pw.devices_changed(pw.devices_arg);
}

static uint8_t has(const char* v, const char* what) { return v != NULL && strstr(v, what) != NULL; }

static void on_object_info(struct object* o, const struct spa_dict* props) {
    if (props == NULL) return;
    const char* v;
    if ((v = spa_dict_lookup(props, PW_KEY_DEVICE_ID)) != NULL) o->device = (uint32_t)strtoul(v, NULL, 10);
    v = spa_dict_lookup(props, PW_KEY_DEVICE_BUS);
    o->usb = v != NULL && strcmp(v, "usb") == 0;
    v = spa_dict_lookup(props, PW_KEY_DEVICE_FORM_FACTOR);
    if (v == NULL) v = spa_dict_lookup(props, "device.form_factor");
    o->headset = has(v, "headset") || has(v, "headphone");
    o->hdmi = has(spa_dict_lookup(props, "device.profile.name"), "hdmi") || has(spa_dict_lookup(props, PW_KEY_NODE_NAME), "hdmi");
    v = spa_dict_lookup(props, "alsa.card");
    if (v == NULL) v = spa_dict_lookup(props, "api.alsa.card");
    o->card = v != NULL ? (int32_t)strtol(v, NULL, 10) : -1;
    v = spa_dict_lookup(props, "alsa.device");
    if (v == NULL) v = spa_dict_lookup(props, "api.alsa.pcm.device");
    o->pcm = v != NULL ? (int32_t)strtol(v, NULL, 10) : -1;
    v = spa_dict_lookup(props, "api.bluez5.address");
    snprintf(o->bt, sizeof(o->bt), "%s", v != NULL ? v : "");
    const char* name = spa_dict_lookup(props, PW_KEY_NODE_NAME);
    const char* desc = spa_dict_lookup(props, PW_KEY_NODE_DESCRIPTION);
    if (desc == NULL) desc = spa_dict_lookup(props, PW_KEY_DEVICE_DESCRIPTION);
    if (desc == NULL) desc = spa_dict_lookup(props, PW_KEY_NODE_NICK);
    snprintf(o->name, sizeof(o->name), "%s", name != NULL ? name : "");
    snprintf(o->description, sizeof(o->description), "%s", desc != NULL ? desc : o->name);
    devices_changed();
}

// an info without PROPS in its change mask carries no properties (a state change): those known stay
static void on_node_info(void* d, const struct pw_node_info* info) {
    if (info->change_mask & PW_NODE_CHANGE_MASK_PROPS) on_object_info(d, info->props);
}
static void on_device_info(void* d, const struct pw_device_info* info) {
    if (info->change_mask & PW_DEVICE_CHANGE_MASK_PROPS) on_object_info(d, info->props);
}
static const struct pw_node_events NODE_EVENTS = { PW_VERSION_NODE_EVENTS, .info = on_node_info };
static const struct pw_device_events DEVICE_EVENTS = { PW_VERSION_DEVICE_EVENTS, .info = on_device_info };

static void object_drop(struct object* o) {
    spa_hook_remove(&o->listener);
    pw_proxy_destroy(o->proxy);
    memset(o, 0, sizeof(*o));
}

// a sink, a source or an audio device: bound, its properties come with its info
static void object_add(uint32_t id, const char* type, const struct spa_dict* props) {
    if (pw.devices_changed == NULL || props == NULL) return;
    const char* cls = spa_dict_lookup(props, PW_KEY_MEDIA_CLASS);
    const uint8_t node = strcmp(type, PW_TYPE_INTERFACE_Node) == 0;
    if (cls == NULL || (node ? strcmp(cls, "Audio/Sink") != 0 && strcmp(cls, "Audio/Source") != 0
                             : strcmp(type, PW_TYPE_INTERFACE_Device) != 0 || strcmp(cls, "Audio/Device") != 0)) return;
    struct object* o = NULL;
    for (uint32_t i = 0; i < AHL_PW_OBJECTS && o == NULL; i++) if (objects[i].id == 0) o = &objects[i];
    if (o == NULL) return;
    o->proxy = pw_registry_bind(pw.registry, id, type, node ? PW_VERSION_NODE : PW_VERSION_DEVICE, 0);
    if (o->proxy == NULL) return;
    o->id = id;
    o->is_node = node;
    o->is_input = node && strcmp(cls, "Audio/Source") == 0;
    if (node) pw_node_add_listener((struct pw_node*)o->proxy, &o->listener, &NODE_EVENTS, o);
    else pw_device_add_listener((struct pw_device*)o->proxy, &o->listener, &DEVICE_EVENTS, o);
}

static void on_global_remove(void* d, uint32_t id) {
    (void)d;
    for (uint32_t i = 0; i < SPA_N_ELEMENTS(pw.sources); i++) if (pw.sources[i] == id) pw.sources[i] = 0;
    for (uint32_t i = 0; i < AHL_PW_OBJECTS; i++) {
        if (objects[i].id == id) { object_drop(&objects[i]); devices_changed(); }
    }
}

static void on_global(void* d, uint32_t id, uint32_t permissions, const char* type, uint32_t version, const struct spa_dict* props) {
    (void)d; (void)permissions; (void)version;
    object_add(id, type, props);
    const char* cls = props != NULL ? spa_dict_lookup(props, PW_KEY_MEDIA_CLASS) : NULL;
    if (strcmp(type, PW_TYPE_INTERFACE_Node) == 0 && cls != NULL && strncmp(cls, "Audio/Source", 12) == 0) {
        for (uint32_t i = 0; i < SPA_N_ELEMENTS(pw.sources); i++) if (pw.sources[i] == 0) { pw.sources[i] = id; break; }
    }
    if (pw.metadata != NULL || strcmp(type, PW_TYPE_INTERFACE_Metadata) != 0) return;
    const char* name = props != NULL ? spa_dict_lookup(props, PW_KEY_METADATA_NAME) : NULL;
    if (name == NULL || strcmp(name, "settings") != 0) return;
    pw.metadata = pw_registry_bind(pw.registry, id, type, PW_VERSION_METADATA, 0);
    if (pw.metadata == NULL) return;
    pw_metadata_add_listener(pw.metadata, &pw.metadata_listener, &SETTINGS_EVENTS, NULL);
    pw.seq = pw_core_sync(pw.core, PW_ID_CORE, pw.seq);   // its properties come before this round trip ends
}

static const struct pw_registry_events REGISTRY_EVENTS = { PW_VERSION_REGISTRY_EVENTS, .global = on_global, .global_remove = on_global_remove };

static void on_done(void* d, uint32_t id, int seq) {
    (void)d;
    if (id != PW_ID_CORE || seq != pw.seq) return;
    if (!pw.synced) devices_changed();   // the registry's first listing is done
    pw.synced = 1;
    pw_thread_loop_signal(pw.loop, false);
}

static void on_core_error(void* d, uint32_t id, int seq, int res, const char* message) {
    (void)d; (void)seq; (void)message;
    if (id != PW_ID_CORE || res != -EPIPE) return;
    pw.broken = 1;
    pw_thread_loop_signal(pw.loop, false);
}

static const struct pw_core_events CORE_EVENTS = { PW_VERSION_CORE_EVENTS, .done = on_done, .error = on_core_error };

static void client_disconnect(void) {
    uint8_t had = 0;
    for (uint32_t i = 0; i < AHL_PW_OBJECTS; i++) if (objects[i].id != 0) { object_drop(&objects[i]); had = 1; }
    if (had) devices_changed();   // gone with the sound server
    if (pw.metadata != NULL) { spa_hook_remove(&pw.metadata_listener); pw_proxy_destroy((struct pw_proxy*)pw.metadata); }
    if (pw.registry != NULL) { spa_hook_remove(&pw.registry_listener); pw_proxy_destroy((struct pw_proxy*)pw.registry); }
    if (pw.core != NULL) { spa_hook_remove(&pw.core_listener); pw_core_disconnect(pw.core); }
    pw.metadata = NULL; pw.registry = NULL; pw.core = NULL;
    memset(pw.sources, 0, sizeof(pw.sources));
    pw.synced = pw.broken = 0;
    pw.quantum = pw.force_quantum = pw.rate = pw.force_rate = 0;
}

// connected and its settings known, with the loop's lock held: 0, or < 0 (-errno). A sound server that does not answer
// is not waited for: one second, as a stream's transfer gives it.
static int32_t client_connect(void) {
    if (pw.broken) client_disconnect();
    if (pw.core == NULL) {
        pw.core = pw_context_connect(pw.context, NULL, 0);
        if (pw.core == NULL) return -errno;
        pw_core_add_listener(pw.core, &pw.core_listener, &CORE_EVENTS, NULL);
        pw.registry = pw_core_get_registry(pw.core, PW_VERSION_REGISTRY, 0);
        pw_registry_add_listener(pw.registry, &pw.registry_listener, &REGISTRY_EVENTS, NULL);
        pw.seq = pw_core_sync(pw.core, PW_ID_CORE, 0);
    }
    struct timespec until;
    pw_thread_loop_get_time(pw.loop, &until, SPA_NSEC_PER_SEC);
    while (!pw.synced && !pw.broken) {
        if (pw_thread_loop_timed_wait_full(pw.loop, &until) != 0) break;
    }
    return pw.broken ? -EPIPE : pw.synced ? 0 : -ETIMEDOUT;
}

// An app's own client (connection) of the sound server, for its streams: the desktop's mixer lists streams by their client's
// application properties, and Plasma's task manager gives a window the streams whose client's application.name is the
// window's app's name (its desktop entry's Name; portal app id and pid do not tell the world's apps apart). Created with the
// app's first stream, ended with its last (with the loop's lock held).
#define AHL_PW_APPS 64
static struct app_client {
    char app[512];          // "UID:PACKAGE\nAPPID\nNAME\nICON" as the HAL gave it
    struct pw_core* core;
    struct spa_hook listener;
    uint32_t refs;
    uint8_t broken;
} apps[AHL_PW_APPS];

static void on_app_error(void* d, uint32_t id, int seq, int res, const char* message) {
    (void)seq; (void)message;
    if (id == PW_ID_CORE && res == -EPIPE) ((struct app_client*)d)->broken = 1;
}
static const struct pw_core_events APP_EVENTS = { PW_VERSION_CORE_EVENTS, .error = on_app_error };

static void app_unref(struct app_client* a) {
    if (a == NULL || --a->refs > 0) return;
    spa_hook_remove(&a->listener);
    pw_core_disconnect(a->core);
    memset(a, 0, sizeof(*a));
}

// the client of the app (uid, package, its names on the desktop: app id, name, icon), NULL if it could not be made
static struct app_client* app_ref(const char* app, const char* uid, int uid_len, const char* package, const char* id,
                                  const char* name, const char* icon) {
    struct app_client* free_slot = NULL;
    for (uint32_t i = 0; i < AHL_PW_APPS; i++) {
        if (apps[i].refs > 0 && !apps[i].broken && strcmp(apps[i].app, app) == 0) { apps[i].refs++; return &apps[i]; }
        if (apps[i].refs == 0 && free_slot == NULL) free_slot = &apps[i];
    }
    if (free_slot == NULL || strlen(app) >= sizeof(free_slot->app)) return NULL;
    struct pw_properties* props = pw_properties_new(PW_KEY_APP_NAME, name, PW_KEY_APP_ID, id, PW_KEY_APP_ICON_NAME, icon,
                                                    "application.icon_name", icon, NULL);   // (PulseAudio's key, read by the mixers)
    pw_properties_setf(props, "android.uid", "%.*s", uid_len, uid);
    pw_properties_set(props, "android.package", package);
    struct pw_core* core = pw_context_connect(pw.context, props, 0);
    if (core == NULL) return NULL;
    snprintf(free_slot->app, sizeof(free_slot->app), "%s", app);
    free_slot->core = core;
    free_slot->refs = 1;
    pw_core_add_listener(core, &free_slot->listener, &APP_EVENTS, free_slot);
    return free_slot;
}

EXPORT void ahl_pw_close(ahl_pw_stream* s) {
    if (s == NULL) return;
    if (s->stream != NULL || s->app != NULL) {
        pw_thread_loop_lock(s->loop);
        if (s->stream != NULL) pw_stream_destroy(s->stream);
        app_unref(s->app);
        pw_thread_loop_unlock(s->loop);
    }
    free(s->data);
    free(s);
}

EXPORT int32_t ahl_pw_clock(uint32_t* quantum, uint32_t* rate) {
    if (!client()) return -ECONNREFUSED;
    pw_thread_loop_lock(pw.loop);
    int32_t r = client_connect();
    *quantum = pw.force_quantum != 0 ? pw.force_quantum : pw.quantum;
    *rate = pw.force_rate != 0 ? pw.force_rate : pw.rate;
    pw_thread_loop_unlock(pw.loop);
    if (r < 0) return r;
    return *quantum != 0 && *rate != 0 ? 0 : -ENODATA;
}

// the node of the device with Android's address device (pipewire.h, ahl_pw_open) into node (with the loop's lock held):
// false if the sound server has none (then the stream goes where the desktop says)
static uint8_t device_node(const char* device, uint8_t is_input, char* node, size_t size) {
    int32_t card = -1, pcm = -1;
    const uint8_t alsa = sscanf(device, "card=%d;device=%d", &card, &pcm) == 2;
    unsigned b[6];
    const uint8_t mac = !alsa && strlen(device) == 17 &&
            sscanf(device, "%2x:%2x:%2x:%2x:%2x:%2x", &b[0], &b[1], &b[2], &b[3], &b[4], &b[5]) == 6;
    for (uint32_t i = 0; i < AHL_PW_OBJECTS; i++) {
        const struct object* o = &objects[i];
        if (o->id == 0 || !o->is_node || o->is_input != is_input || o->name[0] == '\0') continue;
        const struct object* dev = NULL;
        for (uint32_t j = 0; j < AHL_PW_OBJECTS && dev == NULL; j++) {
            if (objects[j].id != 0 && !objects[j].is_node && objects[j].id == o->device) dev = &objects[j];
        }
        uint8_t match;
        if (alsa) {
            const int32_t c = o->card >= 0 ? o->card : dev != NULL ? dev->card : -1;
            match = c == card && (o->pcm >= 0 ? o->pcm : 0) == pcm;
        } else if (mac) {
            const char* a = o->bt[0] != '\0' ? o->bt : dev != NULL ? dev->bt : "";
            match = strcasecmp(a, device) == 0;
        } else {
            match = strcmp(o->name, device) == 0;
        }
        if (match) { snprintf(node, size, "%s", o->name); return 1; }
    }
    return 0;
}

EXPORT ahl_pw_stream* ahl_pw_open(uint8_t is_input, uint32_t rate, uint32_t channels, uint32_t format,
                                  uint32_t buffer_frames, const char* name, const char* app, const char* device) {
    enum spa_audio_format f = spa_format(format);
    if (f == SPA_AUDIO_FORMAT_UNKNOWN || channels == 0 || channels > SPA_AUDIO_MAX_CHANNELS || rate == 0) return NULL;
    if (!client()) return NULL;
    struct ahl_pw_stream* s = calloc(1, sizeof(*s));
    if (s == NULL) return NULL;
    s->loop = pw.loop;
    s->input = is_input;
    s->rate = rate;
    s->stride = channels * (format == AHL_PW_S16 ? 2u : format == AHL_PW_S24_PACKED ? 3u : 4u);
    // room for two HAL buffers, so that a write of one never waits for more than the graph's next cycle
    uint64_t want = (uint64_t)buffer_frames * 2u * s->stride;
    for (s->size = 4096; s->size < want; s->size <<= 1) { }
    s->data = calloc(1, s->size);
    spa_ringbuffer_init(&s->ring);
    if (s->data == NULL) { ahl_pw_close(s); return NULL; }

    char latency[32];
    snprintf(latency, sizeof(latency), "%u/%u", buffer_frames, rate);
    // an app's stream (app bus): its own node and its own client, named as the app on the desktop where the HAL knows its
    // names (app: "UID:PACKAGE\nAPPID\nNAME\nICON"), else after the package; its session uid a property
    char copy[512] = "";
    const char *package = NULL, *id = NULL, *label = NULL, *icon = NULL;
    int uid_len = 0;
    if (app != NULL && strchr(app, ':') != NULL && strlen(app) < sizeof(copy)) {
        snprintf(copy, sizeof(copy), "%s", app);
        char* colon = strchr(copy, ':');
        uid_len = (int)(colon - copy);
        package = colon + 1;
        char* nl = strchr(colon, '\n');
        if (nl != NULL) {
            *nl = '\0'; id = nl + 1;
            if ((nl = strchr(id, '\n')) != NULL) { *nl = '\0'; label = nl + 1; }
            if (label != NULL && (nl = strchr(label, '\n')) != NULL) { *nl = '\0'; icon = nl + 1; }
            if (icon == NULL || *id == '\0' || *label == '\0') id = label = icon = NULL;
        }
    }
    char node[160];
    if (package != NULL) snprintf(node, sizeof(node), "android.app.%.*s", uid_len, copy);
    struct pw_properties* props = pw_properties_new(
            PW_KEY_MEDIA_TYPE, "Audio",
            PW_KEY_MEDIA_CATEGORY, is_input ? "Capture" : "Playback",
            PW_KEY_MEDIA_ROLE, "Music",
            PW_KEY_APP_NAME, label != NULL ? label : package != NULL && package[0] != '\0' ? package : "Android",
            PW_KEY_NODE_NAME, package != NULL ? node : is_input ? "android.input" : "android.output",
            PW_KEY_MEDIA_NAME, name,
            PW_KEY_NODE_LATENCY, latency,
            NULL);
    if (package != NULL) {
        pw_properties_setf(props, "android.uid", "%.*s", uid_len, copy);
        // the app's desktop entry (ahl.DesktopEntries: its id, and natively its icon's name in the icon theme); the icon's
        // name under PipeWire's key and under PulseAudio's, which the desktops' mixers read (through pipewire-pulse)
        if (id != NULL) {
            pw_properties_set(props, PW_KEY_APP_ID, id);
            pw_properties_set(props, PW_KEY_APP_ICON_NAME, icon);
            pw_properties_set(props, "application.icon_name", icon);
        } else {
            pw_properties_setf(props, PW_KEY_APP_ID, "io.github.Jimbambuli.AHL.%s", package);
            pw_properties_setf(props, PW_KEY_APP_ICON_NAME, "io.github.Jimbambuli.AHL.%s", package);
            pw_properties_setf(props, "application.icon_name", "io.github.Jimbambuli.AHL.%s", package);
        }
    }
    pw_thread_loop_lock(s->loop);
    int32_t r = client_connect();
    if (r < 0) { pw_thread_loop_unlock(s->loop); pw_properties_free(props); ahl_pw_close(s); return NULL; }
    // a device Android routes the stream to: its node, as the desktop's mixer moves a stream there (the session manager
    // keeps the target while the node is there, and moves the stream to the default one when it goes)
    char target[128];
    if (device != NULL && device[0] != '\0' && device_node(device, is_input, target, sizeof(target))) {
        pw_properties_set(props, PW_KEY_TARGET_OBJECT, target);
    }
    if (id != NULL) {
        s->app = app_ref(app, copy, uid_len, package, id, label, icon);
        if (s->app == NULL) { pw_thread_loop_unlock(s->loop); pw_properties_free(props); ahl_pw_close(s); return NULL; }
    }
    s->stream = pw_stream_new(s->app != NULL ? s->app->core : pw.core, name, props);
    if (s->stream != NULL) pw_stream_add_listener(s->stream, &s->listener, &EVENTS, s);
    uint8_t pod[1024];
    struct spa_pod_builder b = SPA_POD_BUILDER_INIT(pod, sizeof(pod));
    struct spa_audio_info_raw info = { .format = f, .rate = rate, .channels = channels };
    if (channels == 1) info.position[0] = SPA_AUDIO_CHANNEL_MONO;
    else if (channels == 2) { info.position[0] = SPA_AUDIO_CHANNEL_FL; info.position[1] = SPA_AUDIO_CHANNEL_FR; }
    else SPA_FLAG_SET(info.flags, SPA_AUDIO_FLAG_UNPOSITIONED);
    const struct spa_pod* params[1] = { spa_format_audio_raw_build(&b, SPA_PARAM_EnumFormat, &info) };
    if (params[0] != NULL && SPA_POD_SIZE(params[0]) <= sizeof(s->format)) memcpy(s->format, params[0], SPA_POD_SIZE(params[0]));
    r = s->stream == NULL ? -ENOMEM
            : pw_stream_connect(s->stream, is_input ? PW_DIRECTION_INPUT : PW_DIRECTION_OUTPUT, PW_ID_ANY,
                                PW_STREAM_FLAG_AUTOCONNECT | PW_STREAM_FLAG_MAP_BUFFERS | PW_STREAM_FLAG_RT_PROCESS, params, 1);
    pw_thread_loop_unlock(s->loop);
    if (r < 0) { ahl_pw_close(s); return NULL; }
    return s;
}

// the sound server has a source (with the loop's lock held)
static uint8_t has_source(void) {
    for (uint32_t i = 0; i < SPA_N_ELEMENTS(pw.sources); i++) if (pw.sources[i] != 0) return 1;
    return 0;
}

static int64_t monotonic_ns(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (int64_t)t.tv_sec * SPA_NSEC_PER_SEC + t.tv_nsec;
}

// A capture stream that the graph does not run (with the loop's lock held): unlinked or ended by the session manager, the
// sound server still there
static uint8_t unlinked(const struct ahl_pw_stream* s) {
    return s->input && !pw.broken && (s->error != 0 || (!s->streaming && !has_source()));
}

// a capture stream ended by the session manager (no target) while there is a source now: connected anew, at most once a second
static void reconnect(struct ahl_pw_stream* s, int64_t now) {
    if (s->error == 0 || !has_source() || now - s->retry_ns < (int64_t)SPA_NSEC_PER_SEC) return;
    s->retry_ns = now;
    const struct spa_pod* params[1] = { (const struct spa_pod*)s->format };
    pw_stream_disconnect(s->stream);
    s->error = pw_stream_connect(s->stream, PW_DIRECTION_INPUT, PW_ID_ANY,
                                 PW_STREAM_FLAG_AUTOCONNECT | PW_STREAM_FLAG_MAP_BUFFERS | PW_STREAM_FLAG_RT_PROCESS, params, 1) < 0 ? -EIO : 0;
    s->streaming = 0;
}

EXPORT int32_t ahl_pw_transfer(ahl_pw_stream* s, void* buf, uint32_t frames) {
    uint32_t bytes = frames * s->stride, done = 0, index, waits = 0;
    pw_thread_loop_lock(s->loop);
    while (done < bytes && (s->error == 0 || unlinked(s))) {
        int32_t filled = s->input ? spa_ringbuffer_get_read_index(&s->ring, &index) : spa_ringbuffer_get_write_index(&s->ring, &index);
        uint32_t n = s->input ? (uint32_t)SPA_MAX(filled, 0) : s->size - (uint32_t)filled;
        n = SPA_MIN(n, bytes - done);
        n -= n % s->stride;
        if (n == 0 && unlinked(s)) {
            // nothing to record from (a desktop without a microphone): silence at the stream's rate, as a device's
            // microphone that hears nothing; once a source is there the stream is connected anew and its data follow
            const int64_t now = monotonic_ns();
            reconnect(s, now);
            if (!unlinked(s)) continue;
            if (s->quiet_ns == 0 || now - s->quiet_ns > (int64_t)SPA_NSEC_PER_SEC) s->quiet_ns = now;
            const int64_t until = s->quiet_ns + (int64_t)((bytes - done) / s->stride) * (int64_t)SPA_NSEC_PER_SEC / s->rate;
            if (until > now) {   // not yet due: wait (a signal of the loop wakes earlier, then this is asked again)
                struct timespec t;
                pw_thread_loop_get_time(s->loop, &t, until - now);
                pw_thread_loop_timed_wait_full(s->loop, &t);
                continue;
            }
            memset((uint8_t*)buf + done, 0, bytes - done);
            s->quiet_ns = until;
            done = bytes;
            break;
        }
        if (n == 0) {   // wait for the graph's next cycle (its signal comes from the real-time thread without the
                        // loop's lock, so not longer than 10 ms at a time); a second without one: the sound server is gone
            struct timespec until;
            pw_thread_loop_get_time(s->loop, &until, 10 * SPA_NSEC_PER_MSEC);
            if (pw_thread_loop_timed_wait_full(s->loop, &until) != 0 && ++waits >= 100) s->error = -ETIMEDOUT;
            continue;
        }
        waits = 0;
        if (s->input) {
            s->quiet_ns = 0;
            spa_ringbuffer_read_data(&s->ring, s->data, s->size, index % s->size, (uint8_t*)buf + done, n);
            spa_ringbuffer_read_update(&s->ring, index + n);
        } else {
            spa_ringbuffer_write_data(&s->ring, s->data, s->size, index % s->size, (const uint8_t*)buf + done, n);
            spa_ringbuffer_write_update(&s->ring, index + n);
        }
        done += n;
    }
    int32_t e = unlinked(s) ? 0 : s->error;
    pw_thread_loop_unlock(s->loop);
    return done > 0 || e == 0 ? (int32_t)(done / s->stride) : e;
}

EXPORT int64_t ahl_pw_delay(ahl_pw_stream* s) {
    uint32_t index;
    struct pw_time t = { 0 };
    pw_thread_loop_lock(s->loop);
    int32_t filled = s->input ? spa_ringbuffer_get_read_index(&s->ring, &index) : spa_ringbuffer_get_write_index(&s->ring, &index);
    pw_stream_get_time_n(s->stream, &t, sizeof(t));
    pw_thread_loop_unlock(s->loop);
    int64_t graph = t.rate.denom != 0 ? t.delay * (int64_t)s->rate * t.rate.num / t.rate.denom : 0;
    return SPA_MAX(filled, 0) / (int64_t)s->stride + graph;
}

EXPORT int32_t ahl_pw_position(ahl_pw_stream* s, int64_t* pending, int64_t* now_ns) {
    uint32_t index;
    struct pw_time t = { 0 }, again = { 0 };
    int32_t filled = 0;
    // the ring's fill and the graph's time of the same cycle: its process callback runs without the loop's lock
    pw_thread_loop_lock(s->loop);
    for (uint8_t i = 0; i < 3; i++) {
        pw_stream_get_time_n(s->stream, &t, sizeof(t));
        filled = s->input ? spa_ringbuffer_get_read_index(&s->ring, &index) : spa_ringbuffer_get_write_index(&s->ring, &index);
        pw_stream_get_time_n(s->stream, &again, sizeof(again));
        if (again.now == t.now) break;
    }
    pw_thread_loop_unlock(s->loop);
    if (t.now == 0 || t.rate.denom == 0) return -EAGAIN;   // no cycle of the graph yet
    const int64_t delay = t.delay * (int64_t)s->rate * t.rate.num / t.rate.denom;
    *pending = SPA_MAX(filled, 0) / (int64_t)s->stride + (int64_t)(t.queued / s->stride) + (int64_t)t.buffered + delay;
    *now_ns = t.now;
    return 0;
}

EXPORT int32_t ahl_pw_set_active(ahl_pw_stream* s, uint8_t active) {
    pw_thread_loop_lock(s->loop);
    int32_t r = pw_stream_set_active(s->stream, active != 0);
    pw_thread_loop_unlock(s->loop);
    return r;
}

EXPORT void ahl_pw_flush(ahl_pw_stream* s) {
    pw_thread_loop_lock(s->loop);
    pw_stream_flush(s->stream, false);
    spa_ringbuffer_init(&s->ring);
    pw_thread_loop_unlock(s->loop);
}

EXPORT int32_t ahl_pw_watch_devices(void (*changed)(void*), void* arg) {
    if (!client()) return -ECONNREFUSED;
    pw_thread_loop_lock(pw.loop);
    pw.devices_arg = arg;
    pw.devices_changed = changed;
    int32_t r = 0;
    if (pw.registry != NULL && !pw.broken) {   // connected before: a new registry lists the objects again
        spa_hook_remove(&pw.registry_listener);
        pw_proxy_destroy((struct pw_proxy*)pw.registry);
        pw.registry = pw_core_get_registry(pw.core, PW_VERSION_REGISTRY, 0);
        pw_registry_add_listener(pw.registry, &pw.registry_listener, &REGISTRY_EVENTS, NULL);
        pw.seq = pw_core_sync(pw.core, PW_ID_CORE, pw.seq);
    } else {
        r = client_connect();
    }
    pw_thread_loop_unlock(pw.loop);
    return r;
}

EXPORT uint32_t ahl_pw_devices(ahl_pw_device* out, uint32_t max) {
    uint32_t n = 0;
    if (!client()) return 0;
    pw_thread_loop_lock(pw.loop);
    for (uint32_t i = 0; i < AHL_PW_OBJECTS && n < max; i++) {
        const struct object* o = &objects[i];
        if (o->id == 0 || !o->is_node || o->name[0] == '\0') continue;
        const struct object* dev = NULL;
        for (uint32_t j = 0; j < AHL_PW_OBJECTS && dev == NULL; j++) {
            if (objects[j].id != 0 && !objects[j].is_node && objects[j].id == o->device) dev = &objects[j];
        }
        const uint8_t usb = o->usb || (dev != NULL && dev->usb);
        const uint8_t headset = o->headset || (dev != NULL && dev->headset);
        const uint8_t hdmi = !o->is_input && (o->hdmi || (dev != NULL && dev->hdmi));
        const uint8_t kind = usb ? (headset ? AHL_PW_USB_HEADSET : AHL_PW_USB) : hdmi ? AHL_PW_HDMI : 0;
        const int32_t card = o->card >= 0 ? o->card : dev != NULL ? dev->card : -1;
        if (kind == 0 || (usb && card < 0)) continue;   // a USB device is known by its ALSA card
        out[n].is_input = o->is_input;
        out[n].kind = kind;
        snprintf(out[n].name, sizeof(out[n].name), "%s", o->name);
        if (usb) snprintf(out[n].address, sizeof(out[n].address), "card=%d;device=%d", card, o->pcm >= 0 ? o->pcm : 0);
        else snprintf(out[n].address, sizeof(out[n].address), "%s", o->name);
        snprintf(out[n].description, sizeof(out[n].description), "%s", o->description);
        n++;
    }
    pw_thread_loop_unlock(pw.loop);
    return n;
}

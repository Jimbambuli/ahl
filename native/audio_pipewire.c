/*
 * ahl_audio_pipewire: the audio helper of AHL's audio HAL. The HAL (aosp/vendor/ahl/hal/audio) is in a bionic sandbox without the sound
 * server; its streams are here streams of the desktop's PipeWire (audio_common.h).
 *
 * One client of the sound server per process, one more per app whose stream is on an app bus. PipeWire's real-time process callback
 * drains or fills a stream's ring in shared memory and wakes the HAL. Only the server PIPEWIRE_REMOTE names is used (the
 * launcher's AHL_PIPEWIRE, never guessed): without one there is no client, as an audio HAL without its card.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <pipewire/extensions/metadata.h>
#include <pipewire/pipewire.h>
#include <pthread.h>
#include <sched.h>
#include <spa/param/audio/format-utils.h>
#include <spa/support/thread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "audio_common.h"

struct app_client;
struct stream {
    struct app_client* app;        // the app's own client it is a stream of, NULL: the process' client
    struct pw_stream* stream;
    struct spa_hook listener;
    struct ring ring;
    uint32_t rate;
    uint8_t streaming;  // the graph runs it (PW_STREAM_STATE_STREAMING): linked to a device
    uint8_t failed;     // PipeWire ended the stream
    uint8_t format[512];   // the stream's EnumFormat (a pod), for a connection anew
};
const char* const server_env[] = { "PIPEWIRE_REMOTE", NULL };

// the cycle's time and delays, as the graph has them
static void publish(struct stream* s) {
    struct pw_time t = { 0 };
    pw_stream_get_time_n(s->stream, &t, sizeof(t));
    if (t.now == 0 || t.rate.denom == 0) return;
    ring_cycle(&s->ring, t.now, t.delay * (int64_t)s->rate * t.rate.num / t.rate.denom, (int64_t)(t.queued / s->ring.stride) + (int64_t)t.buffered);
}

static void on_process(void* d) {
    struct stream* s = d;
    struct pw_buffer* b = pw_stream_dequeue_buffer(s->stream);
    if (b == NULL) return;
    struct spa_data* sd = &b->buffer->datas[0];
    if (sd->data == NULL) { pw_stream_queue_buffer(s->stream, b); return; }
    if (s->ring.input) {   // the graph's data into the ring, what does not fit is dropped (an overrun)
        const uint32_t offset = sd->chunk->offset % sd->maxsize;
        ring_put(&s->ring, SPA_PTROFF(sd->data, offset, void), SPA_MIN(sd->chunk->size, sd->maxsize - offset));
    } else {               // the ring into the graph, silence where the HAL wrote nothing (an underrun)
        const uint32_t stride = s->ring.stride;
        uint32_t want = sd->maxsize - sd->maxsize % stride;
        if (b->requested) { uint64_t r = b->requested * stride; if (r < want) want = (uint32_t)r; }
        const uint32_t n = ring_take(&s->ring, sd->data, want);
        if (n < want) memset(SPA_PTROFF(sd->data, n, void), 0, want - n);
        sd->chunk->offset = 0;
        sd->chunk->stride = (int32_t)stride;
        sd->chunk->size = want;
    }
    pw_stream_queue_buffer(s->stream, b);
    publish(s);
    ring_wake(&s->ring);
}

static void tell_state(struct stream* s);
static void retry_soon(void);
static uint8_t has_source(void);
static void stream_runs(void);

static void on_state(void* d, enum pw_stream_state old, enum pw_stream_state state, const char* error) {
    struct stream* s = d;
    (void)old;
    if (state == PW_STREAM_STATE_ERROR || state == PW_STREAM_STATE_UNCONNECTED) {
        if (error != NULL) pw_log_error("ahl stream: %s", error);
        s->failed = 1;
        if (s->ring.input) retry_soon();
    }
    s->streaming = state == PW_STREAM_STATE_STREAMING;
    tell_state(s);
    if (s->streaming) stream_runs();
}

static const struct pw_stream_events EVENTS = {
    PW_VERSION_STREAM_EVENTS,
    .state_changed = on_state,
    .process = on_process,
};

static enum spa_audio_format spa_format(uint32_t f) {
    switch (f) {
        case AHL_AUDIO_S16: return SPA_AUDIO_FORMAT_S16;
        case AHL_AUDIO_S24_PACKED: return SPA_AUDIO_FORMAT_S24;
        case AHL_AUDIO_S32: return SPA_AUDIO_FORMAT_S32;
        case AHL_AUDIO_F32: return SPA_AUDIO_FORMAT_F32;
        default: return SPA_AUDIO_FORMAT_UNKNOWN;
    }
}

// ---- the process's one client of the sound server, as a desktop program has one: a thread loop, context and connection. The context loads the client
// modules once; module-rt asks rtkit or the Realtime portal over D-Bus and waits (2 s each), which must not repeat per query or stream.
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
    struct spa_source* retry;      // timer: capture streams the session manager ended are connected anew
    uint8_t retrying;
    uint32_t sources[16];          // the registry's ids of the sound server's sources (media.class Audio/Source...), 0: free
} pw;

static void on_retry(void* d, uint64_t expirations);

// ---- real time for the data thread, which all streams and clients of this process share. PipeWire's module-rt asks rtkit or the Realtime portal for it when the
// thread starts. Refused, or taken back since (rtkit does so when a thread starves the machine), it is asked again when a stream runs, at most every RT_AGAIN_S
#define RT_AGAIN_S 600
#define RT_LOOK_S 3      // the answer is there by then
static struct {
    struct spa_source* timer;
    struct timespec asked;     // 0: never
    int32_t prio;              // of the data thread, 0: no real time, -1: not known yet
} rt = { .prio = -1 };

static int look_rt(struct spa_loop* loop, bool async, uint32_t seq, const void* data, size_t size, void* user) {   // on the data thread
    (void)loop; (void)async; (void)seq; (void)data; (void)size;
    struct sched_param p = { 0 };
    const int32_t policy = sched_getscheduler(0) & ~SCHED_RESET_ON_FORK;
    sched_getparam(0, &p);
    *(int32_t*)user = policy == SCHED_FIFO || policy == SCHED_RR ? p.sched_priority : 0;
    return 0;
}

static void on_rt(void* d, uint64_t expirations) {   // looks whether the data thread has it now
    (void)d; (void)expirations;
    struct pw_data_loop* loop = pw_context_get_data_loop(pw.context);
    int32_t prio = 0;
    if (pw_data_loop_get_thread(loop) == NULL) { rt.asked.tv_sec = 0; return; }   // the sound was short: the next one looks
    if (pw_data_loop_invoke(loop, look_rt, 0, NULL, 0, true, &prio) < 0) return;
    if (prio > 0 && rt.prio <= 0) fprintf(stderr, "ahl_audio: real time for the sound: granted, priority %d\n", prio);
    else if (prio == 0 && rt.prio != 0) fprintf(stderr, "ahl_audio: real time for the sound: refused; asked again when a sound starts, after %d s at the earliest\n", RT_AGAIN_S);
    rt.prio = prio;
}

// (loop's lock held)
static void stream_runs(void) {
    struct timespec now, look = { .tv_sec = RT_LOOK_S };
    clock_gettime(CLOCK_MONOTONIC, &now);
    if (rt.asked.tv_sec != 0) {
        if (now.tv_sec - rt.asked.tv_sec < RT_AGAIN_S) return;
        on_rt(NULL, 0);
        struct spa_thread_utils* u = pw_context_get_object(pw.context, SPA_TYPE_INTERFACE_ThreadUtils);
        struct spa_thread* t = pw_data_loop_get_thread(pw_context_get_data_loop(pw.context));
        if (rt.prio == 0 && u != NULL && t != NULL) spa_thread_utils_acquire_rt(u, t, -1);   // (module-rt's own priority; it asks on a thread of its own)
    }
    rt.asked = now;
    pw_loop_update_timer(pw_thread_loop_get_loop(pw.loop), rt.timer, &look, NULL, false);
}

static void client_create(void) {
    if (getenv("PIPEWIRE_REMOTE") == NULL) return;
    pw_init(NULL, NULL);
    pw.loop = pw_thread_loop_new("ahl-pipewire", NULL);
    if (pw.loop != NULL) pw.context = pw_context_new(pw_thread_loop_get_loop(pw.loop), NULL, 0);
    if (pw.context != NULL) pw.retry = pw_loop_add_timer(pw_thread_loop_get_loop(pw.loop), on_retry, NULL);
    if (pw.context != NULL) rt.timer = pw_loop_add_timer(pw_thread_loop_get_loop(pw.loop), on_rt, NULL);
    if (pw.context == NULL || pw.retry == NULL || rt.timer == NULL || pw_thread_loop_start(pw.loop) != 0) pw.context = NULL;
}

// the client, created on first use: false without a sound server named, or if PipeWire could not set it up
static uint8_t client(void) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, client_create);
    return pw.context != NULL;
}

// the graph's clock: the sound server's settings (metadata "settings": clock.quantum and clock.rate, or their forced values), kept current while connected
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

// ---- the devices that come and go (DEVICES): sinks, sources and audio devices, bound for their full properties. USB: the node or its device is on bus "usb"; headset: form factor headset or headphone; HDMI: ALSA profile or node name says hdmi. Others (the desktop's own card, Bluetooth, virtual sinks) are not reported: the attached speaker and microphone are the desktop's default ones.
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

static void devices_changed(void);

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
    if (props == NULL) return;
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

static void tell_states(void) {
    for (uint32_t i = 0; i < AHL_AUDIO_MAX_STREAMS; i++) if (streams[i] != NULL) tell_state(streams[i]);
}

static void on_global_remove(void* d, uint32_t id) {
    (void)d;
    for (uint32_t i = 0; i < SPA_N_ELEMENTS(pw.sources); i++) if (pw.sources[i] == id) pw.sources[i] = 0;
    tell_states();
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
        retry_soon();
        tell_states();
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
    pw.synced = 1;
    devices_changed();   // the registry's first listing is done
    pw_thread_loop_signal(pw.loop, false);
}

static void on_core_error(void* d, uint32_t id, int seq, int res, const char* message) {
    (void)d; (void)seq; (void)message;
    if (id != PW_ID_CORE || res != -EPIPE) return;
    pw.broken = 1;
    tell_states();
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

// connected and its settings known, with the loop's lock held: 0, or < 0 (-errno); a sound server that does not answer is not waited for (one second)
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

// An app's own client of the sound server for its streams, so the desktop's mixer and Plasma's task manager match streams to the window by application.name (the desktop entry's Name; portal app id and pid do not tell the world's apps apart). Created with the app's first stream, ended with its last (loop's lock held).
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

// the client of the app (uid, package, its desktop names), NULL if it could not be made
static struct app_client* app_ref(const char* app, const struct app_names* n) {
    struct app_client* free_slot = NULL;
    for (uint32_t i = 0; i < AHL_PW_APPS; i++) {
        if (apps[i].refs > 0 && !apps[i].broken && strcmp(apps[i].app, app) == 0) { apps[i].refs++; return &apps[i]; }
        if (apps[i].refs == 0 && free_slot == NULL) free_slot = &apps[i];
    }
    if (free_slot == NULL || strlen(app) >= sizeof(free_slot->app)) return NULL;
    struct pw_properties* props = pw_properties_new(PW_KEY_APP_NAME, n->name, PW_KEY_APP_ID, n->id, PW_KEY_APP_ICON_NAME, n->icon,
                                                    "application.icon_name", n->icon, NULL);   // (PulseAudio's key, read by the mixers)
    pw_properties_set(props, "android.uid", n->uid);
    pw_properties_set(props, "android.package", n->package);
    struct pw_core* core = pw_context_connect(pw.context, props, 0);
    if (core == NULL) return NULL;
    snprintf(free_slot->app, sizeof(free_slot->app), "%s", app);
    free_slot->core = core;
    free_slot->refs = 1;
    pw_core_add_listener(core, &free_slot->listener, &APP_EVENTS, free_slot);
    return free_slot;
}

// (loop's lock held; the stream's end waits for the real-time thread)
void close_stream(struct stream* s) {
    if (s->stream != NULL) pw_stream_destroy(s->stream);
    app_unref(s->app);
    ring_close(&s->ring);
    free(s);
}

uint8_t server_name(void) { return 0; }   // (only PulseAudio's socket may be another server's)

int32_t server_clock(uint32_t* quantum, uint32_t* rate) {
    if (!client()) return -ECONNREFUSED;
    pw_thread_loop_lock(pw.loop);
    int32_t r = client_connect();
    *quantum = pw.force_quantum != 0 ? pw.force_quantum : pw.quantum;
    *rate = pw.force_rate != 0 ? pw.force_rate : pw.rate;
    pw_thread_loop_unlock(pw.loop);
    if (r < 0) return r;
    return *quantum != 0 && *rate != 0 ? 0 : -ENODATA;
}

// with what it lacks from its device
static struct node node_of(const struct object* o) {
    const struct object* dev = NULL;
    for (uint32_t j = 0; j < AHL_PW_OBJECTS && dev == NULL; j++) {
        if (objects[j].id != 0 && !objects[j].is_node && objects[j].id == o->device) dev = &objects[j];
    }
    return (struct node){
        .name = o->name, .description = o->description, .bt = o->bt[0] != '\0' || dev == NULL ? o->bt : dev->bt,
        .card = o->card >= 0 || dev == NULL ? o->card : dev->card, .pcm = o->pcm, .is_input = o->is_input,
        .usb = o->usb || (dev != NULL && dev->usb), .headset = o->headset || (dev != NULL && dev->headset), .hdmi = o->hdmi || (dev != NULL && dev->hdmi),
    };
}

// the node of the device with Android's address device into node (loop's lock held): false if the sound server has none (the stream goes where the desktop says)
static uint8_t device_node(const char* device, uint8_t is_input, char* node, size_t size) {
    for (uint32_t i = 0; i < AHL_PW_OBJECTS; i++) {
        const struct object* o = &objects[i];
        if (o->id == 0 || !o->is_node || o->is_input != is_input || o->name[0] == '\0') continue;
        const struct node n = node_of(o);
        if (node_is(&n, device)) { snprintf(node, size, "%s", o->name); return 1; }
    }
    return 0;
}

// (loop's lock not held)
static void close_unopened(struct stream* s) {
    pw_thread_loop_lock(pw.loop);
    close_stream(s);
    pw_thread_loop_unlock(pw.loop);
}

struct stream* open_stream(const struct ahl_audio_msg* m, const struct ring** ring) {
    const uint8_t is_input = m->is_input != 0;
    const uint32_t rate = m->rate, channels = m->channels;
    const char *name = is_input ? "Android input" : "Android output";
    enum spa_audio_format f = spa_format(m->format);
    if (f == SPA_AUDIO_FORMAT_UNKNOWN || channels == 0 || channels > SPA_AUDIO_MAX_CHANNELS || rate == 0 || m->buffer_frames > 1u << 20) return NULL;
    if (!client()) return NULL;
    struct stream* s = calloc(1, sizeof(*s));
    if (s == NULL) return NULL;
    s->rate = rate;
    if (!ring_open(&s->ring, m)) { close_unopened(s); return NULL; }
    *ring = &s->ring;

    char latency[32];
    snprintf(latency, sizeof(latency), "%u/%u", m->buffer_frames, rate);
    // an app's stream (app bus): its own node and client, named as the app where the HAL knows its names, else after the package
    struct app_names app;
    app_names(&app, m->app);
    const char *package = app.package, *id = app.id;
    char node[600];
    if (package != NULL) snprintf(node, sizeof(node), "android.app.%s", app.uid);
    struct pw_properties* props = pw_properties_new(
            PW_KEY_MEDIA_TYPE, "Audio",
            PW_KEY_MEDIA_CATEGORY, is_input ? "Capture" : "Playback",
            // the system's app bus (ahl.AppAudio): notification sounds, whose volume the desktop has apart and KDE mutes in Do Not Disturb
            PW_KEY_MEDIA_ROLE, package != NULL && strcmp(app.uid, "1000") == 0 ? "Notification" : "Music",
            PW_KEY_APP_NAME, app.name != NULL ? app.name : package != NULL && package[0] != '\0' ? package : "Android",
            PW_KEY_NODE_NAME, package != NULL ? node : is_input ? "android.input" : "android.output",
            PW_KEY_MEDIA_NAME, name,
            PW_KEY_NODE_LATENCY, latency,
            NULL);
    if (package != NULL) {
        pw_properties_set(props, "android.uid", app.uid);
        // the app's desktop entry (ahl.DesktopEntries: id and natively the icon name), under PipeWire's key and PulseAudio's, which the mixers read via pipewire-pulse
        if (id != NULL) {
            pw_properties_set(props, PW_KEY_APP_ID, id);
            pw_properties_set(props, PW_KEY_APP_ICON_NAME, app.icon);
            pw_properties_set(props, "application.icon_name", app.icon);
        } else {
            pw_properties_setf(props, PW_KEY_APP_ID, "io.github.Jimbambuli.AHL.%s", package);
            pw_properties_setf(props, PW_KEY_APP_ICON_NAME, "io.github.Jimbambuli.AHL.%s", package);
            pw_properties_setf(props, "application.icon_name", "io.github.Jimbambuli.AHL.%s", package);
        }
    }
    pw_thread_loop_lock(pw.loop);
    int32_t r = client_connect();
    if (r < 0) { pw_thread_loop_unlock(pw.loop); pw_properties_free(props); close_unopened(s); return NULL; }
    // a device Android routes the stream to: its node, as the desktop's mixer moves a stream there (the session manager keeps the target while the node is there)
    char target[128];
    if (m->device[0] != '\0' && device_node(m->device, is_input, target, sizeof(target))) {
        pw_properties_set(props, PW_KEY_TARGET_OBJECT, target);
    }
    if (id != NULL) {
        s->app = app_ref(m->app, &app);
        if (s->app == NULL) { pw_thread_loop_unlock(pw.loop); pw_properties_free(props); close_unopened(s); return NULL; }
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
    if (r >= 0) tell_state(s);
    pw_thread_loop_unlock(pw.loop);
    if (r < 0) { close_unopened(s); return NULL; }
    return s;
}

// the sound server has a source
static uint8_t has_source(void) {
    for (uint32_t i = 0; i < SPA_N_ELEMENTS(pw.sources); i++) if (pw.sources[i] != 0) return 1;
    return 0;
}

// what the HAL's worker does with the stream now (loop's lock held). A capture stream that the graph does not run, unlinked or
// ended by the session manager with the sound server still there, records silence
static void tell_state(struct stream* s) {
    const enum ahl_audio_state state = s->ring.input && !pw.broken && (s->failed || (!s->streaming && !has_source())) ? AHL_AUDIO_QUIET
            : s->failed ? AHL_AUDIO_BROKEN : AHL_AUDIO_OK;
    ring_state(&s->ring, state);
}

// capture streams ended by the session manager (no target) while there is a source now: connected anew, at most once a second
static void on_retry(void* d, uint64_t expirations) {
    (void)d; (void)expirations;
    pw.retrying = 0;
    uint8_t failed = 0;
    for (uint32_t i = 0; i < AHL_AUDIO_MAX_STREAMS; i++) {
        struct stream* s = streams[i];
        if (s == NULL || !s->ring.input || !s->failed) continue;
        failed = 1;
        if (pw.broken || !has_source()) continue;
        const struct spa_pod* params[1] = { (const struct spa_pod*)s->format };
        pw_stream_disconnect(s->stream);
        s->streaming = 0;
        s->failed = pw_stream_connect(s->stream, PW_DIRECTION_INPUT, PW_ID_ANY,
                                      PW_STREAM_FLAG_AUTOCONNECT | PW_STREAM_FLAG_MAP_BUFFERS | PW_STREAM_FLAG_RT_PROCESS, params, 1) < 0;
        tell_state(s);
    }
    if (failed && has_source()) retry_soon();
}

static void retry_soon(void) {
    if (pw.retrying) return;
    pw.retrying = 1;
    struct timespec t = { .tv_sec = 1 };
    pw_loop_update_timer(pw_thread_loop_get_loop(pw.loop), pw.retry, &t, NULL, false);
}

void flush(struct stream* s) {
    pw_stream_flush(s->stream, false);
    if (!s->ring.input) ring_flush(&s->ring);
}

int32_t set_active(struct stream* s, uint8_t active) { return pw_stream_set_active(s->stream, active); }

void stream_listed(struct stream* s) {
    if (s->failed && s->ring.input) retry_soon();
    tell_state(s);
}

void server_lock(void) { pw_thread_loop_lock(pw.loop); }
void server_unlock(void) { pw_thread_loop_unlock(pw.loop); }

// the devices there now to the HAL (the loop's thread, or its lock held)
static void devices_changed(void) {
    static struct ahl_audio_devices now;
    if (!pw.synced) return;
    memset(&now, 0, sizeof(now));
    for (uint32_t i = 0; i < AHL_PW_OBJECTS; i++) {
        const struct object* o = &objects[i];
        if (o->id == 0 || !o->is_node || o->name[0] == '\0') continue;
        const struct node n = node_of(o);
        devices_add(&now, &n);
    }
    devices_tell(&now);
}

/*
 * ahl_audio_pulse: the audio helper of AHL's audio HAL where the desktop has PulseAudio and no PipeWire (audio_common.h). As
 * audio_pipewire.c, with libpulse: one client of the sound server per process, one more per app whose stream is on an app bus.
 *
 * libpulse's thread moves a stream's ring to the server when that asks for more, or from it when it has something, and wakes the
 * HAL. Only the server PULSE_SERVER names is used (the launcher's AHL_PULSE, never guessed) and none is started.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <pulse/pulseaudio.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "audio_common.h"

#define APP_ID "io.github.Jimbambuli.AHL"

struct app_client;
struct stream {
    struct app_client* app;     // the app's own client it is a stream of, NULL: the process' client
    pa_stream* stream;          // NULL: a capture stream, and the server has no source
    pa_proplist* props;
    pa_sample_spec spec;
    pa_channel_map map;
    uint32_t frames;            // the HAL's buffer
    char device[64];            // Android's address of the device it is on, "": where the desktop says
    pa_time_event* again;       // looks into the ring once more before the server asks again
    struct ring ring;
    uint8_t active;
    uint8_t failed;             // the server ended the stream or refused it
};
const char* const server_env[] = { "PULSE_SERVER", "PULSE_CLIENTCONFIG", NULL };

// ---- the process's one client of the sound server
#define NODES 64
struct entry {
    char name[256], description[128], bt[18];
    int32_t card, pcm;
    uint32_t rate;
    uint8_t is_input, usb, headset, hdmi;
};
static struct {
    pa_threaded_mainloop* loop;
    pa_mainloop_api* api;
    pa_context* context;            // NULL: not connected
    pa_time_event* retry;           // capture streams without a server's stream are connected anew
    uint8_t retrying;
    uint8_t synced;                 // the first listing of the connection is done
    uint8_t broken;                 // the connection failed (the sound server ended): connected again when next needed
    uint8_t listing, listing_again;
    char sink[256];                 // the default one's name
    uint32_t server_rate;
    struct entry nodes[NODES], fresh[NODES];   // its sinks and sources without the sinks' monitors; as listed now
    uint32_t count, fresh_count;
} pulse;

void server_lock(void) { pa_threaded_mainloop_lock(pulse.loop); }
void server_unlock(void) { pa_threaded_mainloop_unlock(pulse.loop); }

static uint8_t started(pa_operation* o) {
    if (o == NULL) return 0;
    pa_operation_unref(o);
    return 1;
}

static uint8_t has_source(void) {
    for (uint32_t i = 0; i < pulse.count; i++) if (pulse.nodes[i].is_input) return 1;
    return 0;
}

// what the HAL's worker does with the stream now. A capture stream the server has nothing for records silence
static void tell_state(struct stream* s) {
    const uint8_t none = s->failed || s->stream == NULL;
    ring_state(&s->ring, !none ? AHL_AUDIO_OK : s->ring.input && !pulse.broken ? AHL_AUDIO_QUIET : AHL_AUDIO_BROKEN);
}

// ---- the streams (the loop's thread, or its lock held)
struct app_client {
    char app[512];          // ahl_audio_msg.app
    pa_context* context;
    uint32_t refs;
    uint8_t broken;
};

// the time and delay of now: what the server and the device still have to play, or had captured before what is in the ring
static void publish(struct stream* s) {
    pa_usec_t delay = 0;
    int negative = 0;
    struct timespec now;
    if (pa_stream_get_latency(s->stream, &delay, &negative) != 0) return;   // not known yet
    clock_gettime(CLOCK_MONOTONIC, &now);
    ring_cycle(&s->ring, now.tv_sec * INT64_C(1000000000) + now.tv_nsec, negative ? 0 : (int64_t)(delay * s->spec.rate / 1000000u), 0);
}

// what the server's buffer needs so that it lasts until the server asks again: one block of its device and one request
static uint32_t least_queued(const struct stream* s, const pa_buffer_attr* a) {
    const pa_timing_info* t = pa_stream_get_timing_info(s->stream);
    const size_t device = t != NULL ? pa_usec_to_bytes(t->configured_sink_usec, &s->spec) : 0;
    return device == 0 || device + a->minreq > a->tlength ? a->tlength : (uint32_t)device + a->minreq;
}

static uint32_t write_some(struct stream* s, size_t room, uint8_t silence) {
    void* to = NULL;
    size_t n = room;
    if (pa_stream_begin_write(s->stream, &to, &n) != 0 || to == NULL) return 0;
    if (n > room) n = room;
    n -= n % s->ring.stride;
    if (silence) memset(to, 0, n);
    else n = ring_take(&s->ring, to, (uint32_t)n);
    if (n == 0) { pa_stream_cancel_write(s->stream); return 0; }
    return pa_stream_write(s->stream, to, n, NULL, 0, PA_SEEK_RELATIVE) == 0 ? (uint32_t)n : 0;
}

static void feed(struct stream* s);
static void on_again(pa_mainloop_api* api, pa_time_event* e, const struct timeval* t, void* d) {
    (void)api; (void)e; (void)t;
    feed(d);
}

// the ring to the server, as much as it asks for. Its request may be larger than the ring: the HAL writes on once it is woken, so the ring
// is looked into again shortly. Silence only where the server's buffer would run empty (an underrun): then it would not ask again
static void feed(struct stream* s) {
    if (!s->active || s->stream == NULL || pa_stream_get_state(s->stream) != PA_STREAM_READY) return;
    const pa_buffer_attr* a = pa_stream_get_buffer_attr(s->stream);
    size_t room = pa_stream_writable_size(s->stream);
    if (a == NULL || room == (size_t)-1) return;
    uint32_t n, taken = 0;
    while (room >= s->ring.stride && (n = write_some(s, room, 0)) > 0) { room -= n; taken += n; }
    const uint32_t queued = room < a->tlength ? a->tlength - (uint32_t)room : 0, least = least_queued(s, a);
    for (uint32_t missing = least > queued ? least - queued : 0; missing >= s->ring.stride && (n = write_some(s, missing, 1)) > 0; missing -= n) room -= n;
    publish(s);
    ring_wake(&s->ring);
    if (taken == 0 || room < a->minreq) return;
    pa_context* c = pa_stream_get_context(s->stream);
    const pa_usec_t at = pa_rtclock_now() + (pa_usec_t)s->frames * 1000000u / s->spec.rate / 4u + 1000u;
    if (s->again == NULL) s->again = pa_context_rttime_new(c, at, on_again, s);
    else pa_context_rttime_restart(c, s->again, at);
}

static void on_write(pa_stream* p, size_t n, void* d) {
    (void)p; (void)n;
    feed(d);
}

static void on_read(pa_stream* p, size_t bytes, void* d) {
    struct stream* s = d;
    const void* from;
    size_t n;
    (void)bytes;
    while (pa_stream_peek(p, &from, &n) == 0 && n > 0) {   // (from NULL: a hole)
        ring_put(&s->ring, from, (uint32_t)n);
        pa_stream_drop(p);
    }
    publish(s);
    ring_wake(&s->ring);
}

static void on_retry(pa_mainloop_api* api, pa_time_event* e, const struct timeval* t, void* d);
static void retry_soon(void) {
    if (pulse.retrying || pulse.broken || pulse.context == NULL) return;
    pulse.retrying = 1;
    const pa_usec_t at = pa_rtclock_now() + PA_USEC_PER_SEC;
    if (pulse.retry == NULL) pulse.retry = pa_context_rttime_new(pulse.context, at, on_retry, NULL);
    else pa_context_rttime_restart(pulse.context, pulse.retry, at);
}

static void on_state(pa_stream* p, void* d) {
    struct stream* s = d;
    const pa_stream_state_t state = pa_stream_get_state(p);
    if (state == PA_STREAM_READY) {
        s->failed = 0;
        if (!s->active) started(pa_stream_cork(p, 1, NULL, NULL));   // paused before it was there
    } else if (state == PA_STREAM_FAILED || state == PA_STREAM_TERMINATED) {
        if (!s->failed) fprintf(stderr, "ahl_audio: a stream ended: %s\n", pa_strerror(pa_context_errno(pa_stream_get_context(p))));
        s->failed = 1;
        if (s->ring.input) retry_soon();
    } else {
        return;
    }
    tell_state(s);
}

// a stream closed before the server had made it: ended once it is there
static void on_closed(pa_stream* p, void* d) {
    (void)d;
    if (pa_stream_get_state(p) == PA_STREAM_READY) pa_stream_disconnect(p);
}

static void stream_end(struct stream* s) {
    if (s->again != NULL) pulse.api->time_free(s->again);
    s->again = NULL;
    if (s->stream == NULL) return;
    pa_stream_set_state_callback(s->stream, NULL, NULL);
    pa_stream_set_write_callback(s->stream, NULL, NULL);
    pa_stream_set_read_callback(s->stream, NULL, NULL);
    if (pa_stream_disconnect(s->stream) != 0) pa_stream_set_state_callback(s->stream, on_closed, NULL);
    pa_stream_unref(s->stream);   // (its context keeps it to its end)
    s->stream = NULL;
}

// the sink or source of the device the stream is on, NULL: where the desktop says
static const char* target(const struct stream* s);

// a stream at the server for s: false if it takes none
static uint8_t stream_begin(struct stream* s) {
    s->stream = pa_stream_new_with_proplist(s->app != NULL ? s->app->context : pulse.context, s->ring.input ? "Android input" : "Android output",
                                            &s->spec, &s->map, s->props);
    if (s->stream == NULL) return 0;
    pa_stream_set_state_callback(s->stream, on_state, s);
    pa_stream_set_write_callback(s->stream, on_write, s);
    pa_stream_set_read_callback(s->stream, on_read, s);
    const pa_stream_flags_t flags = PA_STREAM_ADJUST_LATENCY | PA_STREAM_AUTO_TIMING_UPDATE | PA_STREAM_INTERPOLATE_TIMING;
    const uint32_t buffer = s->frames * s->ring.stride, half = (s->frames + 1) / 2 * s->ring.stride, any = (uint32_t)-1;
    // the server gives its device (tlength - 2 minreq) / 2 of latency: one HAL buffer
    const pa_buffer_attr a = { .maxlength = any, .tlength = 2 * half + 2 * buffer, .minreq = half, .prebuf = half, .fragsize = buffer };
    const int r = s->ring.input ? pa_stream_connect_record(s->stream, target(s), &a, flags)
                                : pa_stream_connect_playback(s->stream, target(s), &a, flags, NULL, NULL);
    if (r != 0) stream_end(s);
    return r == 0;
}

// capture streams with a source now, once a second at most: connected (anew)
static void on_retry(pa_mainloop_api* api, pa_time_event* e, const struct timeval* t, void* d) {
    (void)api; (void)e; (void)t; (void)d;
    pulse.retrying = 0;
    if (pulse.broken || !has_source()) return;   // (a source that comes asks again)
    for (uint32_t i = 0; i < AHL_AUDIO_MAX_STREAMS; i++) {
        struct stream* s = streams[i];
        if (s == NULL || !s->ring.input || (s->stream != NULL && !s->failed)) continue;
        stream_end(s);
        if (!stream_begin(s)) retry_soon();
        else s->failed = 0;
        tell_state(s);
    }
}

// without a source the server gives a capture stream the monitor of a sink, what the desktop plays: none then
static void sources_changed(void) {
    const uint8_t there = has_source();
    for (uint32_t i = 0; i < AHL_AUDIO_MAX_STREAMS; i++) {
        struct stream* s = streams[i];
        if (s == NULL || !s->ring.input) continue;
        if (!there) { stream_end(s); s->failed = 0; }
        else if (s->stream == NULL || s->failed) retry_soon();
        tell_state(s);
    }
}

// ---- the server's sinks and sources: listed at the connection and when one comes, goes or becomes the default
static struct node node_of(const struct entry* e) {
    return (struct node){ .name = e->name, .description = e->description, .bt = e->bt, .card = e->card, .pcm = e->pcm,
                          .is_input = e->is_input, .usb = e->usb, .headset = e->headset, .hdmi = e->hdmi };
}

static const char* target(const struct stream* s) {
    for (uint32_t i = 0; s->device[0] != '\0' && i < pulse.count; i++) {
        const struct node n = node_of(&pulse.nodes[i]);
        if (n.is_input == s->ring.input && node_is(&n, s->device)) return n.name;
    }
    return NULL;
}

static uint8_t has(const char* v, const char* what) { return v != NULL && strstr(v, what) != NULL; }
static int32_t number(const char* v) { return v != NULL ? (int32_t)strtol(v, NULL, 10) : -1; }

// (the server gives a sink and a source its card's properties, too)
static void list_add(const char* name, const char* description, const pa_proplist* p, uint32_t rate, uint8_t is_input) {
    if (pulse.fresh_count >= NODES || name == NULL) return;
    struct entry* e = &pulse.fresh[pulse.fresh_count++];
    memset(e, 0, sizeof(*e));
    const char *bus = pa_proplist_gets(p, PA_PROP_DEVICE_BUS), *form = pa_proplist_gets(p, PA_PROP_DEVICE_FORM_FACTOR);
    const char* bt = bus != NULL && strcmp(bus, "bluetooth") == 0 ? pa_proplist_gets(p, PA_PROP_DEVICE_STRING) : NULL;
    snprintf(e->name, sizeof(e->name), "%s", name);
    snprintf(e->description, sizeof(e->description), "%s", description != NULL ? description : name);
    snprintf(e->bt, sizeof(e->bt), "%s", bt != NULL ? bt : "");
    e->card = number(pa_proplist_gets(p, "alsa.card"));
    e->pcm = number(pa_proplist_gets(p, "alsa.device"));
    e->rate = rate;
    e->is_input = is_input;
    e->usb = bus != NULL && strcmp(bus, "usb") == 0;
    e->headset = has(form, "headset") || has(form, "headphone");
    e->hdmi = has(pa_proplist_gets(p, PA_PROP_DEVICE_PROFILE_NAME), "hdmi") || has(name, "hdmi");
}

static void list(void);
static void on_source(pa_context* c, const pa_source_info* i, int end, void* d) {
    (void)c; (void)d;
    if (end == 0) {
        if (i->monitor_of_sink == PA_INVALID_INDEX) list_add(i->name, i->description, i->proplist, i->sample_spec.rate, 1);
        return;
    }
    static struct ahl_audio_devices now;
    memcpy(pulse.nodes, pulse.fresh, sizeof(pulse.nodes));
    pulse.count = pulse.fresh_count;
    pulse.synced = 1;
    pulse.listing = 0;
    memset(&now, 0, sizeof(now));
    for (uint32_t k = 0; k < pulse.count; k++) {
        const struct node n = node_of(&pulse.nodes[k]);
        devices_add(&now, &n);
    }
    devices_tell(&now);
    sources_changed();
    if (pulse.listing_again) list();
    pa_threaded_mainloop_signal(pulse.loop, 0);
}

static void on_sink(pa_context* c, const pa_sink_info* i, int end, void* d) {
    (void)d;
    if (end == 0) list_add(i->name, i->description, i->proplist, i->sample_spec.rate, 0);
    else started(pa_context_get_source_info_list(c, on_source, NULL));
}

static void on_server(pa_context* c, const pa_server_info* i, void* d) {
    (void)d;
    if (i != NULL) {
        snprintf(pulse.sink, sizeof(pulse.sink), "%s", i->default_sink_name != NULL ? i->default_sink_name : "");
        pulse.server_rate = i->sample_spec.rate;
    }
    started(pa_context_get_sink_info_list(c, on_sink, NULL));
}

static void list(void) {
    pulse.listing_again = pulse.listing;
    if (pulse.listing) return;
    pulse.listing = 1;
    pulse.fresh_count = 0;
    started(pa_context_get_server_info(pulse.context, on_server, NULL));
}

static void on_event(pa_context* c, pa_subscription_event_type_t t, uint32_t index, void* d) {
    (void)c; (void)index; (void)d;
    const uint8_t server = (t & PA_SUBSCRIPTION_EVENT_FACILITY_MASK) == PA_SUBSCRIPTION_EVENT_SERVER;
    if (server || (t & PA_SUBSCRIPTION_EVENT_TYPE_MASK) != PA_SUBSCRIPTION_EVENT_CHANGE) list();   // (a change: its volume)
}

// ---- the connections
static void on_context(pa_context* c, void* d) {
    (void)d;
    const pa_context_state_t state = pa_context_get_state(c);
    if (state == PA_CONTEXT_READY) {
        pa_context_set_subscribe_callback(c, on_event, NULL);
        started(pa_context_subscribe(c, PA_SUBSCRIPTION_MASK_SINK | PA_SUBSCRIPTION_MASK_SOURCE | PA_SUBSCRIPTION_MASK_SERVER, NULL, NULL));
        list();
    } else if (!PA_CONTEXT_IS_GOOD(state)) {
        pulse.broken = 1;
        for (uint32_t i = 0; i < AHL_AUDIO_MAX_STREAMS; i++) if (streams[i] != NULL) tell_state(streams[i]);
        pa_threaded_mainloop_signal(pulse.loop, 0);
    }
}

static void context_end(pa_context* c) {
    pa_context_set_state_callback(c, NULL, NULL);
    pa_context_set_subscribe_callback(c, NULL, NULL);
    pa_context_disconnect(c);
    pa_context_unref(c);
}

static void client_disconnect(void) {
    static struct ahl_audio_devices none;
    if (pulse.synced) devices_tell(&none);   // gone with the sound server
    if (pulse.retry != NULL) pulse.api->time_free(pulse.retry);
    if (pulse.context != NULL) context_end(pulse.context);
    pulse.retry = NULL;
    pulse.context = NULL;
    pulse.count = 0;
    pulse.retrying = pulse.synced = pulse.broken = pulse.listing = pulse.listing_again = 0;
}

static void on_late(pa_mainloop_api* api, pa_time_event* e, const struct timeval* t, void* d) {
    (void)api; (void)e; (void)t;
    *(uint8_t*)d = 1;
    pa_threaded_mainloop_signal(pulse.loop, 0);
}

// until the server has taken the client and, for the process' own, told its devices; one that does not answer is not waited for (one second)
static int32_t wait_for(pa_context* c) {
    uint8_t late = 0;
    pa_time_event* e = pa_context_rttime_new(c, pa_rtclock_now() + PA_USEC_PER_SEC, on_late, &late);
    while (!late && PA_CONTEXT_IS_GOOD(pa_context_get_state(c)) &&
           (pa_context_get_state(c) != PA_CONTEXT_READY || (c == pulse.context && !pulse.synced))) pa_threaded_mainloop_wait(pulse.loop);
    pulse.api->time_free(e);
    return !PA_CONTEXT_IS_GOOD(pa_context_get_state(c)) ? -EPIPE : late ? -ETIMEDOUT : 0;
}

static pa_context* context_new(pa_proplist* p, pa_context_notify_cb_t on, void* d) {
    pa_context* c = pa_context_new_with_proplist(pulse.api, NULL, p);
    pa_proplist_free(p);
    if (c == NULL) return NULL;
    pa_context_set_state_callback(c, on, d);
    if (pa_context_connect(c, NULL, PA_CONTEXT_NOAUTOSPAWN, NULL) == 0) return c;
    context_end(c);
    return NULL;
}

// the loop, made on first use (by the one thread that serves the HAL): false without a sound server named
static uint8_t client(void) {
    if (pulse.loop != NULL) return 1;
    if (getenv("PULSE_SERVER") == NULL) return 0;
    pa_threaded_mainloop* l = pa_threaded_mainloop_new();
    if (l == NULL) return 0;
    pa_threaded_mainloop_set_name(l, "ahl-pulse");
    if (pa_threaded_mainloop_start(l) != 0) { pa_threaded_mainloop_free(l); return 0; }
    pulse.loop = l;
    pulse.api = pa_threaded_mainloop_get_api(l);
    return 1;
}

// connected and its devices known, with the loop's lock held: 0, or < 0 (-errno)
static int32_t client_connect(void) {
    if (pulse.broken) client_disconnect();
    if (pulse.context == NULL) {
        pa_proplist* p = pa_proplist_new();
        pa_proplist_sets(p, PA_PROP_APPLICATION_NAME, "Android");
        pa_proplist_sets(p, PA_PROP_APPLICATION_ID, APP_ID);
        pa_proplist_sets(p, PA_PROP_APPLICATION_ICON_NAME, APP_ID);
        pulse.context = context_new(p, on_context, NULL);
        if (pulse.context == NULL) { pulse.broken = 0; return -ECONNREFUSED; }   // (it failed at once)
    }
    return wait_for(pulse.context);
}

// An app's own client of the sound server, named as the app: the mixers show a stream by its client's name. Made with the app's first stream, ended with its last
#define APPS 64
static struct app_client apps[APPS];

static void on_app_context(pa_context* c, void* d) {
    if (!PA_CONTEXT_IS_GOOD(pa_context_get_state(c))) ((struct app_client*)d)->broken = 1;
    pa_threaded_mainloop_signal(pulse.loop, 0);
}

static void app_unref(struct app_client* a) {
    if (a == NULL || --a->refs > 0) return;
    context_end(a->context);
    memset(a, 0, sizeof(*a));
}

static void app_props(pa_proplist* p, const struct app_names* n) {
    pa_proplist_sets(p, PA_PROP_APPLICATION_NAME, n->name != NULL ? n->name : n->package[0] != '\0' ? n->package : "Android");
    if (n->id != NULL) {
        pa_proplist_sets(p, PA_PROP_APPLICATION_ID, n->id);
        pa_proplist_sets(p, PA_PROP_APPLICATION_ICON_NAME, n->icon);
    } else {
        pa_proplist_setf(p, PA_PROP_APPLICATION_ID, APP_ID ".%s", n->package);
        pa_proplist_setf(p, PA_PROP_APPLICATION_ICON_NAME, APP_ID ".%s", n->package);
    }
    pa_proplist_sets(p, "android.uid", n->uid);
    pa_proplist_sets(p, "android.package", n->package);
}

static struct app_client* app_ref(const char* app, const struct app_names* n) {
    struct app_client* a = NULL;
    for (uint32_t i = 0; i < APPS; i++) {
        if (apps[i].refs > 0 && !apps[i].broken && strcmp(apps[i].app, app) == 0) { apps[i].refs++; return &apps[i]; }
        if (apps[i].refs == 0 && a == NULL) a = &apps[i];
    }
    if (a == NULL) return NULL;
    pa_proplist* p = pa_proplist_new();
    app_props(p, n);
    a->context = context_new(p, on_app_context, a);
    if (a->context == NULL) { a->broken = 0; return NULL; }
    snprintf(a->app, sizeof(a->app), "%s", app);
    a->refs = 1;
    if (wait_for(a->context) == 0) return a;
    app_unref(a);
    return NULL;
}

// `ahl_audio_pulse --server`: what the server PULSE_SERVER names calls itself, for the launcher; false: no answer within a second
static void on_name(pa_context* c, const pa_server_info* i, void* d) {
    (void)c;
    if (i != NULL && i->server_name != NULL) printf("%s\n", i->server_name);
    *(uint8_t*)d = 1;
    pa_threaded_mainloop_signal(pulse.loop, 0);
}
static void on_change(pa_context* c, void* d) {
    (void)c; (void)d;
    pa_threaded_mainloop_signal(pulse.loop, 0);
}
uint8_t server_name(void) {
    static uint8_t answered, late;
    if (!client()) return 0;
    server_lock();
    pa_proplist* p = pa_proplist_new();
    pa_proplist_sets(p, PA_PROP_APPLICATION_NAME, "Android");
    pa_context* c = context_new(p, on_change, NULL);
    if (c != NULL && wait_for(c) == 0) {
        pa_context_rttime_new(c, pa_rtclock_now() + PA_USEC_PER_SEC, on_late, &late);
        started(pa_context_get_server_info(c, on_name, &answered));
        while (!answered && !late && PA_CONTEXT_IS_GOOD(pa_context_get_state(c))) pa_threaded_mainloop_wait(pulse.loop);
    }
    server_unlock();
    fflush(stdout);
    return answered;
}

// ---- the HAL's requests
void close_stream(struct stream* s) {
    stream_end(s);
    app_unref(s->app);
    if (s->props != NULL) pa_proplist_free(s->props);
    ring_close(&s->ring);
    free(s);
}

// PulseAudio has no graph with one cycle: the default sink's rate, and 20 ms, the time it asks a client for when nothing else is said
int32_t server_clock(uint32_t* quantum, uint32_t* rate) {
    if (!client()) return -ECONNREFUSED;
    server_lock();
    const int32_t r = client_connect();
    *rate = pulse.server_rate;
    for (uint32_t i = 0; i < pulse.count; i++) {
        if (!pulse.nodes[i].is_input && strcmp(pulse.nodes[i].name, pulse.sink) == 0) *rate = pulse.nodes[i].rate;
    }
    *quantum = *rate / 50;
    server_unlock();
    return r < 0 ? r : *quantum != 0 ? 0 : -ENODATA;
}

static pa_sample_format_t sample_format(uint32_t f) {
    switch (f) {
        case AHL_AUDIO_S16: return PA_SAMPLE_S16NE;
        case AHL_AUDIO_S24_PACKED: return PA_SAMPLE_S24NE;
        case AHL_AUDIO_S32: return PA_SAMPLE_S32NE;
        case AHL_AUDIO_F32: return PA_SAMPLE_FLOAT32NE;
        default: return PA_SAMPLE_INVALID;
    }
}

struct stream* open_stream(const struct ahl_audio_msg* m, const struct ring** ring) {
    const pa_sample_spec spec = { .format = sample_format(m->format), .rate = m->rate, .channels = (uint8_t)m->channels };
    if (m->channels > PA_CHANNELS_MAX || !pa_sample_spec_valid(&spec) || m->buffer_frames == 0 || m->buffer_frames > 1u << 20) return NULL;
    if (!client()) return NULL;
    struct stream* s = calloc(1, sizeof(*s));
    if (s == NULL) return NULL;
    s->spec = spec;
    s->frames = m->buffer_frames;
    s->active = 1;
    pa_channel_map_init_extend(&s->map, spec.channels, PA_CHANNEL_MAP_WAVEEX);   // Android's order, too
    snprintf(s->device, sizeof(s->device), "%s", m->device);
    struct app_names app;
    app_names(&app, m->app);
    s->props = pa_proplist_new();
    if (app.package != NULL) app_props(s->props, &app);
    else pa_proplist_sets(s->props, PA_PROP_APPLICATION_NAME, "Android");
    // the system's app bus (ahl.AppAudio): notification sounds, whose volume the desktop has apart. An app's stream has no role: the server
    // would keep one volume and one device for all apps with it, not each app's own
    if (app.package != NULL && strcmp(app.uid, "1000") == 0) pa_proplist_sets(s->props, PA_PROP_MEDIA_ROLE, "event");
    const uint8_t there = ring_open(&s->ring, m);
    *ring = &s->ring;
    server_lock();
    uint8_t ok = there && client_connect() == 0;
    if (ok && app.id != NULL) ok = (s->app = app_ref(m->app, &app)) != NULL;
    if (ok && (!s->ring.input || has_source())) ok = stream_begin(s);
    if (!ok) { close_stream(s); s = NULL; }
    server_unlock();
    return s;
}

void stream_listed(struct stream* s) {
    if (s->ring.input && (s->failed || s->stream == NULL) && has_source()) retry_soon();
    tell_state(s);
}

int32_t set_active(struct stream* s, uint8_t active) {
    s->active = active;
    if (s->stream == NULL || pa_stream_get_state(s->stream) != PA_STREAM_READY) return 0;   // (on_state has it then)
    if (!started(pa_stream_cork(s->stream, !active, NULL, NULL))) return -EIO;
    if (!s->ring.input) feed(s);
    return 0;
}

void flush(struct stream* s) {
    if (s->stream != NULL && pa_stream_get_state(s->stream) == PA_STREAM_READY) started(pa_stream_flush(s->stream, NULL, NULL));
    if (!s->ring.input) ring_flush(&s->ring);
}

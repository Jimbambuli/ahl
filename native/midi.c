/*
 * ahl_midi: the MIDI helper of the broker (ahl.DesktopMidi): the desktop's MIDI devices as its PipeWire has them (PIPEWIRE_REMOTE).
 *
 * - A device is the MIDI ports of one ALSA sequencer client (WirePlumber's Midi-Bridge: USB keyboards, software synthesizers) or of one
 *   PipeWire node (Bluetooth MIDI, programs of PipeWire and JACK). The kernel's loopback client (Midi Through) is none.
 * - Messages on stdin and stdout, little endian: u8 type, u8 port, u16 length, u32 device, i64 time (CLOCK_MONOTONIC, ns), then length bytes:
 *   out: 'A' a device came ("USB|VIRTUAL\nNAME\nINPUTS\n" and one line per port, inputs first: what Android sends to), 'R' it went,
 *        'L' the devices there at the start are told, 'D' MIDI from a device's output
 *   in:  'O' open a device, 'C' close it, 'D' one MIDI message for a device's input (a system exclusive in parts: the next begin with F7)
 * - An open device has a filter of its own, linked to its ports, which asks the graph for a short cycle. It ends with stdin or the sound server.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include <pipewire/filter.h>
#include <pipewire/pipewire.h>
#include <spa/control/control.h>
#include <spa/pod/builder.h>
#include <spa/pod/iter.h>
#include <spa/utils/ringbuffer.h>

#define LATENCY "256/48000"
#define MAX_PORTS 16u              /* of a device in one direction */
#define MAX_DATA (PIPE_BUF - 16u)  /* a message is written in one piece */
#define RING 65536u
#define CYCLE_BYTES 1024u          /* at most, of MIDI for a port in a cycle (a control buffer has 32 KB; as UMP the data takes four times its size) */
#define SETTLE_MS 100              /* a device's ports come one by one */
#define DRAIN_MS 100               /* what was sent before a close still goes out */

struct msg { uint8_t type, port; uint16_t len; uint32_t device; int64_t time; };

struct node { struct spa_list link; uint32_t id; bool own; char name[128]; };
struct port { struct spa_list link; uint32_t id, node, index; bool out, alsa, hardware; char group[64], name[128], alias[256]; };

struct device {
    struct spa_list link;
    uint32_t id, node;
    char group[64], name[128];
    bool usb, seen;
    uint32_t n[2], ports[2][MAX_PORTS];   /* [1]: the desktop's output ports, Android's outputs */
    char names[2][MAX_PORTS][96];
    struct open* open;
};

struct fport {                      /* a port of a filter: its user data */
    struct open* open;
    uint32_t index;
    bool out;                       /* from the app to the desktop */
    uint32_t target;
    struct pw_proxy* link;
    struct spa_hook link_listener;
    atomic_bool linked;
    struct spa_ringbuffer ring;
    uint8_t data[];
};
struct open {
    uint32_t device;
    struct pw_filter* filter;
    struct spa_hook listener;
    struct fport* ports[2][MAX_PORTS];
    uint32_t n[2];
    struct spa_source* closing;
};

static struct pw_main_loop* loop;
static struct pw_core* core;
static struct pw_registry* registry;
static struct spa_source* settle;
static struct spa_list nodes, ports, devices;
static uint32_t next_device = 1;
static int32_t sync_seq;
static bool listed;

static void out(uint8_t type, uint8_t port, uint32_t device, int64_t time, const void* data, uint32_t len, bool wait) {
    uint8_t b[PIPE_BUF];
    if (len > MAX_DATA) len = MAX_DATA;
    const struct msg m = { type, port, (uint16_t)len, device, time };
    memcpy(b, &m, sizeof m);
    if (len > 0) memcpy(b + sizeof m, data, len);
    while (write(STDOUT_FILENO, b, sizeof m + len) < 0) {
        if (errno == EINTR) continue;
        if (errno != EAGAIN || !wait) return;   /* the audio thread never waits for the broker */
        struct pollfd p = { STDOUT_FILENO, POLLOUT, 0 };
        poll(&p, 1, -1);
    }
}

static struct node* node_of(uint32_t id) {
    struct node* n;
    spa_list_for_each(n, &nodes, link) if (n->id == id) return n;
    return NULL;
}

static struct device* device_of(uint32_t id) {
    struct device* d;
    spa_list_for_each(d, &devices, link) if (d->id == id) return d;
    return NULL;
}

/* ---- an open device ---- */

static void on_process(void* data, struct spa_io_position* pos) {
    struct open* o = data;
    for (uint32_t i = 0; i < o->n[0]; i++) {          /* the app's messages into the graph */
        struct fport* p = o->ports[0][i];
        struct pw_buffer* b = pw_filter_dequeue_buffer(p);
        if (b == NULL) continue;
        struct spa_data* d = &b->buffer->datas[0];
        if (d->data == NULL) { pw_filter_queue_buffer(p, b); continue; }
        struct spa_pod_builder pb = SPA_POD_BUILDER_INIT(d->data, d->maxsize);
        struct spa_pod_frame f;
        spa_pod_builder_push_sequence(&pb, &f, 0);
        uint32_t index, sent = 0;
        int32_t avail = atomic_load(&p->linked) ? spa_ringbuffer_get_read_index(&p->ring, &index) : 0;
        while (avail >= 4) {
            uint32_t len;
            uint8_t m[CYCLE_BYTES + 1];
            spa_ringbuffer_read_data(&p->ring, p->data, RING, index % RING, &len, 4);
            if (sent > 0 && sent + len > CYCLE_BYTES) break;
            spa_ringbuffer_read_data(&p->ring, p->data, RING, (index + 4) % RING, m, len);
            spa_pod_builder_control(&pb, 0, SPA_CONTROL_Midi);
            spa_pod_builder_bytes(&pb, m, len);
            index += 4 + len; avail -= (int32_t)(4 + len); sent += len;
            spa_ringbuffer_read_update(&p->ring, (int32_t)index);
        }
        spa_pod_builder_pop(&pb, &f);
        d->chunk->offset = 0; d->chunk->stride = 1;
        d->chunk->size = pb.state.offset <= d->maxsize ? pb.state.offset : 0;
        pw_filter_queue_buffer(p, b);
    }
    for (uint32_t i = 0; i < o->n[1]; i++) {          /* the graph's messages to the app */
        struct fport* p = o->ports[1][i];
        struct pw_buffer* b = pw_filter_dequeue_buffer(p);
        if (b == NULL) continue;
        struct spa_data* d = &b->buffer->datas[0];
        struct spa_pod* pod = d->data != NULL ? spa_pod_from_data(d->data, d->maxsize, d->chunk->offset, d->chunk->size) : NULL;
        if (pod != NULL && spa_pod_is_sequence(pod)) {
            struct spa_pod_control* c;
            SPA_POD_SEQUENCE_FOREACH((struct spa_pod_sequence*)pod, c) {
                if (c->type != SPA_CONTROL_Midi || SPA_POD_TYPE(&c->value) != SPA_TYPE_Bytes) continue;
                /* a cycle carries what came during the one before it */
                int64_t t = 0;
                if (pos != NULL && pos->clock.rate.denom > 0)
                    t = (int64_t)pos->clock.nsec + ((int64_t)c->offset - (int64_t)pos->clock.duration) * (int64_t)SPA_NSEC_PER_SEC
                            * (int64_t)pos->clock.rate.num / (int64_t)pos->clock.rate.denom;
                const uint8_t* v = SPA_POD_BODY(&c->value);
                for (uint32_t n = SPA_POD_BODY_SIZE(&c->value), at = 0; at < n; at += MAX_DATA)
                    out('D', (uint8_t)p->index, o->device, t, v + at, SPA_MIN(n - at, MAX_DATA), false);
            }
        }
        pw_filter_queue_buffer(p, b);
    }
}

static void on_filter_state(void* data, enum pw_filter_state old, enum pw_filter_state state, const char* error) {
    struct open* o = data;
    (void)old;
    if (state == PW_FILTER_STATE_ERROR) fprintf(stderr, "ahl_midi: device %u: %s\n", o->device, error != NULL ? error : "error");
}

static const struct pw_filter_events FILTER_EVENTS = {
    PW_VERSION_FILTER_EVENTS, .state_changed = on_filter_state, .process = on_process,
};

static void on_link_info(void* data, const struct pw_link_info* info) {
    struct fport* p = data;
    if (info->state == PW_LINK_STATE_ERROR) fprintf(stderr, "ahl_midi: no link to port %u: %s\n", p->target, info->error != NULL ? info->error : "error");
    atomic_store(&p->linked, info->state == PW_LINK_STATE_ACTIVE);
}
static const struct pw_link_events LINK_EVENTS = { PW_VERSION_LINK_EVENTS, .info = on_link_info };

static void close_open(struct open* o) {
    if (o->closing != NULL) pw_loop_destroy_source(pw_main_loop_get_loop(loop), o->closing);
    for (uint32_t k = 0; k < 2; k++) for (uint32_t i = 0; i < o->n[k]; i++) {
        struct fport* p = o->ports[k][i];
        if (p->link != NULL) { spa_hook_remove(&p->link_listener); pw_proxy_destroy(p->link); }
    }
    spa_hook_remove(&o->listener);
    pw_filter_destroy(o->filter);
    free(o);
}

static void on_drained(void* data, uint64_t n) { (void)n; close_open(data); }

static void device_close(struct device* d, bool drain) {
    struct open* o = d->open;
    d->open = NULL;
    if (o == NULL) return;
    if (!drain) { close_open(o); return; }
    struct pw_loop* l = pw_main_loop_get_loop(loop);
    o->closing = pw_loop_add_timer(l, on_drained, o);
    struct timespec t = { 0, DRAIN_MS * 1000000L };
    pw_loop_update_timer(l, o->closing, &t, NULL, false);
}

static void device_open(struct device* d) {
    if (d->open != NULL) return;
    struct open* o = calloc(1, sizeof *o);
    if (o == NULL) return;
    o->device = d->id;
    o->filter = pw_filter_new(core, "Android", pw_properties_new(
            PW_KEY_MEDIA_TYPE, "Midi", PW_KEY_MEDIA_CATEGORY, "Filter", PW_KEY_MEDIA_ROLE, "DSP", PW_KEY_NODE_NAME, "android.midi",
            PW_KEY_NODE_DESCRIPTION, "Android", PW_KEY_NODE_LATENCY, LATENCY, NULL));
    if (o->filter == NULL) { free(o); return; }
    pw_filter_add_listener(o->filter, &o->listener, &FILTER_EVENTS, o);
    for (uint32_t k = 0; k < 2; k++) for (uint32_t i = 0; i < d->n[k]; i++) {
        struct fport* p = pw_filter_add_port(o->filter, k == 0 ? PW_DIRECTION_OUTPUT : PW_DIRECTION_INPUT, PW_FILTER_PORT_FLAG_MAP_BUFFERS,
                sizeof *p + (k == 0 ? RING : 0), pw_properties_new(PW_KEY_FORMAT_DSP, "8 bit raw midi", PW_KEY_PORT_NAME, d->names[k][i], NULL), NULL, 0);
        if (p == NULL) break;
        p->open = o; p->index = i; p->out = k == 0; p->target = d->ports[k][i]; p->link = NULL;
        atomic_init(&p->linked, false);
        spa_ringbuffer_init(&p->ring);
        o->ports[k][i] = p; o->n[k] = i + 1;
    }
    d->open = o;
    if (pw_filter_connect(o->filter, PW_FILTER_FLAG_RT_PROCESS, NULL, 0) < 0) device_close(d, false);
}

/* a port of an open device's filter is known to the sound server: linked to the desktop's */
static void link_port(uint32_t node, uint32_t id, bool is_out, uint32_t index) {
    struct device* d;
    spa_list_for_each(d, &devices, link) {
        struct open* o = d->open;
        if (o == NULL || pw_filter_get_node_id(o->filter) != node) continue;
        if (index >= o->n[is_out ? 0 : 1]) return;
        struct fport* p = o->ports[is_out ? 0 : 1][index];
        if (p->link != NULL) return;
        struct pw_properties* props = pw_properties_new(PW_KEY_OBJECT_LINGER, "false", NULL);
        pw_properties_setf(props, PW_KEY_LINK_OUTPUT_NODE, "%u", is_out ? node : d->node);
        pw_properties_setf(props, PW_KEY_LINK_OUTPUT_PORT, "%u", is_out ? id : p->target);
        pw_properties_setf(props, PW_KEY_LINK_INPUT_NODE, "%u", is_out ? d->node : node);
        pw_properties_setf(props, PW_KEY_LINK_INPUT_PORT, "%u", is_out ? p->target : id);
        p->link = pw_core_create_object(core, "link-factory", PW_TYPE_INTERFACE_Link, PW_VERSION_LINK, &props->dict, 0);
        pw_properties_free(props);
        if (p->link != NULL) pw_link_add_listener((struct pw_link*)p->link, &p->link_listener, &LINK_EVENTS, p);
        return;
    }
}

/* ---- the desktop's devices ---- */

static void copy(char* to, size_t size, const char* from) {   /* one line */
    snprintf(to, size, "%s", from != NULL ? from : "");
    for (char* c = to; *c != '\0'; c++) if (*c == '\n') *c = ' ';
}

static void device_free(struct device* d) {
    device_close(d, false);
    spa_list_remove(&d->link);
    free(d);
}

static void tell(const struct device* d) {
    char t[MAX_DATA];
    int32_t n = snprintf(t, sizeof t, "%s\n%s\n%u\n", d->usb ? "USB" : "VIRTUAL", d->name, d->n[0]);
    for (uint32_t k = 0; k < 2; k++) for (uint32_t i = 0; i < d->n[k]; i++) n += snprintf(t + n, sizeof t - (size_t)n, "%s\n", d->names[k][i]);
    out('A', 0, d->id, 0, t, (uint32_t)n, true);
}

static bool same(const struct device* a, const struct device* b) {
    return a->node == b->node && strcmp(a->group, b->group) == 0 && strcmp(a->name, b->name) == 0
            && a->n[0] == b->n[0] && a->n[1] == b->n[1] && memcmp(a->ports, b->ports, sizeof a->ports) == 0;
}

static void rescan(void) {
    struct spa_list now;
    struct device *d, *e, *t;
    struct port* p;
    spa_list_init(&now);
    spa_list_for_each(p, &ports, link) {
        struct node* n = node_of(p->node);
        if (n == NULL || n->own) continue;
        d = NULL;
        spa_list_for_each(e, &now, link) if (e->node == p->node && strcmp(e->group, p->group) == 0) { d = e; break; }
        const char* colon = p->alsa ? strchr(p->alias, ':') : NULL;   /* "CLIENT:PORT" */
        if (d == NULL) {
            if ((d = calloc(1, sizeof *d)) == NULL) return;
            d->node = p->node; d->usb = p->hardware;
            strcpy(d->group, p->group);
            if (colon != NULL && colon > p->alias) snprintf(d->name, sizeof d->name, "%.*s", (int)(colon - p->alias), p->alias);
            else strcpy(d->name, n->name);
            spa_list_append(&now, &d->link);
        }
        const uint32_t k = p->out ? 1 : 0;
        if (d->n[k] == MAX_PORTS) continue;
        uint32_t i = d->n[k]++;   /* in the order of their ids */
        for (; i > 0 && d->ports[k][i - 1] > p->id; i--) { d->ports[k][i] = d->ports[k][i - 1]; strcpy(d->names[k][i], d->names[k][i - 1]); }
        d->ports[k][i] = p->id;
        copy(d->names[k][i], sizeof d->names[k][i], colon != NULL ? colon + 1 : p->name);
    }
    spa_list_for_each(d, &devices, link) d->seen = false;
    spa_list_for_each_safe(e, t, &now, link) spa_list_for_each(d, &devices, link) if (same(d, e)) {
        d->seen = true; spa_list_remove(&e->link); free(e);
        break;
    }
    spa_list_for_each_safe(d, t, &devices, link) if (!d->seen) { out('R', 0, d->id, 0, NULL, 0, true); device_free(d); }
    spa_list_for_each_safe(d, t, &now, link) {
        spa_list_remove(&d->link);
        d->id = next_device++;
        spa_list_append(&devices, &d->link);
        tell(d);
    }
}

static void on_settled(void* data, uint64_t n) { (void)data; (void)n; rescan(); }

static void changed(void) {
    if (!listed) return;
    struct timespec t = { 0, SETTLE_MS * 1000000L };
    pw_loop_update_timer(pw_main_loop_get_loop(loop), settle, &t, NULL, false);
}

static const char* get(const struct spa_dict* props, const char* key) { const char* v = spa_dict_lookup(props, key); return v != NULL ? v : ""; }

static void on_global(void* data, uint32_t id, uint32_t permissions, const char* type, uint32_t version, const struct spa_dict* props) {
    (void)data; (void)permissions; (void)version;
    if (props == NULL) return;
    if (strcmp(type, PW_TYPE_INTERFACE_Node) == 0) {
        struct node* n = calloc(1, sizeof *n);
        if (n == NULL) return;
        n->id = id;
        n->own = strcmp(get(props, PW_KEY_NODE_NAME), "android.midi") == 0;
        const char* name = get(props, PW_KEY_NODE_DESCRIPTION);
        if (*name == '\0') name = get(props, PW_KEY_NODE_NICK);
        if (*name == '\0') name = get(props, PW_KEY_NODE_NAME);
        copy(n->name, sizeof n->name, *name != '\0' ? name : "MIDI");
        spa_list_append(&nodes, &n->link);
        return;
    }
    if (strcmp(type, PW_TYPE_INTERFACE_Port) != 0) return;
    const char *dsp = get(props, PW_KEY_FORMAT_DSP), *path = get(props, PW_KEY_OBJECT_PATH);
    if (strstr(dsp, "midi") == NULL && strstr(dsp, "UMP") == NULL) return;
    const uint32_t node = (uint32_t)strtoul(get(props, PW_KEY_NODE_ID), NULL, 10), index = (uint32_t)strtoul(get(props, PW_KEY_PORT_ID), NULL, 10);
    const bool is_out = strcmp(get(props, PW_KEY_PORT_DIRECTION), "out") == 0;
    const struct node* n = node_of(node);
    if (n != NULL && n->own) { link_port(node, id, is_out, index); return; }
    if (strstr(path, ":client_14:") != NULL) return;   /* SNDRV_SEQ_CLIENT_DUMMY */
    struct port* p = calloc(1, sizeof *p);
    if (p == NULL) return;
    p->id = id; p->node = node; p->index = index; p->out = is_out;
    p->alsa = strncmp(path, "alsa:seq:", 9) == 0;
    p->hardware = p->alsa && strcmp(get(props, PW_KEY_PORT_PHYSICAL), "true") == 0;   /* a client of the kernel */
    const char* group = get(props, "port.group");
    if (*group != '\0') snprintf(p->group, sizeof p->group, "%s", group);
    else if (p->alsa) snprintf(p->group, sizeof p->group, "%.*s", (int)(strrchr(path, ':') - path), path);
    copy(p->name, sizeof p->name, get(props, PW_KEY_PORT_NAME));
    copy(p->alias, sizeof p->alias, get(props, PW_KEY_PORT_ALIAS));
    spa_list_append(&ports, &p->link);
    changed();
}

static void on_global_remove(void* data, uint32_t id) {
    struct node *n, *tn;
    struct port *p, *tp;
    (void)data;
    spa_list_for_each_safe(n, tn, &nodes, link) if (n->id == id) { spa_list_remove(&n->link); free(n); return; }
    spa_list_for_each_safe(p, tp, &ports, link) if (p->id == id) { spa_list_remove(&p->link); free(p); changed(); return; }
}
static const struct pw_registry_events REGISTRY_EVENTS = { PW_VERSION_REGISTRY_EVENTS, .global = on_global, .global_remove = on_global_remove };

static void on_done(void* data, uint32_t id, int seq) {
    (void)data;
    if (id != PW_ID_CORE || seq != sync_seq || listed) return;
    listed = true;
    rescan();
    out('L', 0, 0, 0, NULL, 0, true);
}
static void on_error(void* data, uint32_t id, int seq, int res, const char* message) {
    (void)data; (void)seq;
    if (id == PW_ID_CORE && res == -EPIPE) pw_main_loop_quit(loop);   /* the sound server ended: the broker starts another helper */
    else fprintf(stderr, "ahl_midi: object %u: %s\n", id, message);
}
static const struct pw_core_events CORE_EVENTS = { PW_VERSION_CORE_EVENTS, .done = on_done, .error = on_error };

/* ---- the broker ---- */

static void on_message(const struct msg* m, const uint8_t* data) {
    struct device* d = device_of(m->device);
    if (d == NULL) return;   /* gone meanwhile */
    if (m->type == 'O') device_open(d);
    else if (m->type == 'C') device_close(d, true);
    else if (m->type == 'D' && d->open != NULL && m->port < d->open->n[0] && m->len > 0 && m->len <= CYCLE_BYTES + 1) {
        struct fport* p = d->open->ports[0][m->port];
        uint32_t index, len = m->len;
        const int32_t filled = spa_ringbuffer_get_write_index(&p->ring, &index);
        if (filled < 0 || (uint32_t)filled + 4 + len > RING) return;
        spa_ringbuffer_write_data(&p->ring, p->data, RING, index % RING, &len, 4);
        spa_ringbuffer_write_data(&p->ring, p->data, RING, (index + 4) % RING, data, len);
        spa_ringbuffer_write_update(&p->ring, (int32_t)(index + 4 + len));
    }
}

static void on_stdin(void* data, int fd, uint32_t mask) {
    static uint8_t b[2 * PIPE_BUF];
    static uint32_t have;
    (void)data; (void)mask;
    const ssize_t n = read(fd, b + have, sizeof b - have);
    if (n <= 0) { if (n == 0 || errno != EINTR) pw_main_loop_quit(loop); return; }
    have += (uint32_t)n;
    uint32_t at = 0;
    struct msg m;
    while (have - at >= sizeof m) {
        memcpy(&m, b + at, sizeof m);
        if (m.len > MAX_DATA) { pw_main_loop_quit(loop); return; }
        if (have - at < sizeof m + m.len) break;
        on_message(&m, b + at + sizeof m);
        at += (uint32_t)sizeof m + m.len;
    }
    have -= at;
    memmove(b, b + at, have);
}

int main(int argc, char** argv) {
    if (getenv("PIPEWIRE_REMOTE") == NULL) return 2;
    signal(SIGPIPE, SIG_IGN);
    fcntl(STDOUT_FILENO, F_SETFL, fcntl(STDOUT_FILENO, F_GETFL) | O_NONBLOCK);
    pw_init(&argc, &argv);
    spa_list_init(&nodes); spa_list_init(&ports); spa_list_init(&devices);
    loop = pw_main_loop_new(NULL);
    struct pw_context* context = loop != NULL ? pw_context_new(pw_main_loop_get_loop(loop), NULL, 0) : NULL;
    core = context != NULL ? pw_context_connect(context, pw_properties_new(PW_KEY_APP_NAME, "Android", NULL), 0) : NULL;
    if (core == NULL) { fprintf(stderr, "ahl_midi: no PipeWire: %s\n", strerror(errno)); return 3; }
    struct spa_hook core_listener, registry_listener;
    pw_core_add_listener(core, &core_listener, &CORE_EVENTS, NULL);
    registry = pw_core_get_registry(core, PW_VERSION_REGISTRY, 0);
    pw_registry_add_listener(registry, &registry_listener, &REGISTRY_EVENTS, NULL);
    settle = pw_loop_add_timer(pw_main_loop_get_loop(loop), on_settled, NULL);
    pw_loop_add_io(pw_main_loop_get_loop(loop), STDIN_FILENO, SPA_IO_IN | SPA_IO_HUP | SPA_IO_ERR, false, on_stdin, NULL);
    sync_seq = pw_core_sync(core, PW_ID_CORE, 0);
    pw_main_loop_run(loop);
    return 0;   /* the sound server drops the filters and links with the connection */
}

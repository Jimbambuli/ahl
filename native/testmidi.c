/*
 * testmidi: a MIDI device of the tests on a private PipeWire (PIPEWIRE_REMOTE), with the properties WirePlumber's Midi-Bridge gives a
 * USB keyboard's ports: testmidi NAME INPUTS OUTPUTS [CLIENT]. What comes in is printed ("in PORT HEX... at NS") and answered on the output of the
 * same number, notes a semitone higher. "PORT HEX..." on stdin is played on an output. Ends with stdin or the sound server.
 */
#include <errno.h>
#include <signal.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include <pipewire/filter.h>
#include <pipewire/pipewire.h>
#include <spa/control/control.h>
#include <spa/pod/builder.h>
#include <spa/pod/iter.h>

struct port { uint32_t len; uint8_t data[4096]; };   /* what goes out in the next cycle */
static struct port *in[16], *outs[16];
static uint32_t n_in, n_out;
static struct pw_main_loop* loop;
static struct pw_filter* filter;

static void play(struct port* p, const uint8_t* v, uint32_t n) {   /* records: u16 length, bytes */
    if (p->len + 2 + n > sizeof p->data) return;
    p->data[p->len] = (uint8_t)n; p->data[p->len + 1] = (uint8_t)(n >> 8);
    memcpy(p->data + p->len + 2, v, n);
    p->len += 2 + n;
}

static void on_process(void* data, struct spa_io_position* pos) {
    (void)data; (void)pos;
    for (uint32_t i = 0; i < n_in; i++) {
        struct pw_buffer* b = pw_filter_dequeue_buffer(in[i]);
        if (b == NULL) continue;
        struct spa_data* d = &b->buffer->datas[0];
        struct spa_pod* pod = spa_pod_from_data(d->data, d->maxsize, d->chunk->offset, d->chunk->size);
        struct spa_pod_control* c;
        if (pod != NULL && spa_pod_is_sequence(pod)) SPA_POD_SEQUENCE_FOREACH((struct spa_pod_sequence*)pod, c) {
            if (c->type != SPA_CONTROL_Midi) continue;
            uint8_t v[2048];
            const uint32_t n = SPA_MIN((uint32_t)SPA_POD_BODY_SIZE(&c->value), (uint32_t)sizeof v);
            memcpy(v, SPA_POD_BODY(&c->value), n);
            struct timespec t;
            clock_gettime(CLOCK_MONOTONIC, &t);
            char l[3 * sizeof v + 64];
            int32_t at = snprintf(l, sizeof l, "in %u", i);
            for (uint32_t k = 0; k < n; k++) at += snprintf(l + at, sizeof l - (size_t)at, " %02x", v[k]);
            at += snprintf(l + at, sizeof l - (size_t)at, " at %lld\n", (long long)t.tv_sec * 1000000000 + t.tv_nsec);
            if (write(STDOUT_FILENO, l, (size_t)at) < 0) return;
            if (i >= n_out) continue;
            if (n == 3 && (v[0] & 0xe0) == 0x80) v[1]++;
            play(outs[i], v, n);
        }
        pw_filter_queue_buffer(in[i], b);
    }
    for (uint32_t i = 0; i < n_out; i++) {
        struct pw_buffer* b = pw_filter_dequeue_buffer(outs[i]);
        if (b == NULL) continue;
        struct spa_data* d = &b->buffer->datas[0];
        struct spa_pod_builder pb = SPA_POD_BUILDER_INIT(d->data, d->maxsize);
        struct spa_pod_frame f;
        spa_pod_builder_push_sequence(&pb, &f, 0);
        for (uint32_t at = 0; at < outs[i]->len;) {
            const uint32_t n = outs[i]->data[at] | (uint32_t)outs[i]->data[at + 1] << 8;
            spa_pod_builder_control(&pb, 0, SPA_CONTROL_Midi);
            spa_pod_builder_bytes(&pb, outs[i]->data + at + 2, n);
            at += 2 + n;
        }
        outs[i]->len = 0;
        spa_pod_builder_pop(&pb, &f);
        d->chunk->offset = 0; d->chunk->stride = 1; d->chunk->size = pb.state.offset;
        pw_filter_queue_buffer(outs[i], b);
    }
}
static void on_state(void* data, enum pw_filter_state old, enum pw_filter_state state, const char* error) {
    (void)data; (void)old; (void)error;
    if (state == PW_FILTER_STATE_ERROR || (state == PW_FILTER_STATE_UNCONNECTED && old != PW_FILTER_STATE_UNCONNECTED)) pw_main_loop_quit(loop);
}
static const struct pw_filter_events EVENTS = { PW_VERSION_FILTER_EVENTS, .state_changed = on_state, .process = on_process };

static int do_play(struct spa_loop* l, bool async, uint32_t seq, const void* data, size_t size, void* user) {
    (void)l; (void)async; (void)seq;
    play(user, data, (uint32_t)size);
    return 0;
}

static void on_stdin(void* data, int fd, uint32_t mask) {
    char l[4096];
    (void)data; (void)mask;
    const ssize_t n = read(fd, l, sizeof l - 1);
    if (n <= 0) { pw_main_loop_quit(loop); return; }
    l[n] = '\0';
    for (char *save, *s = strtok_r(l, "\n", &save); s != NULL; s = strtok_r(NULL, "\n", &save)) {
        uint8_t v[1024];
        uint32_t len = 0;
        const uint32_t port = (uint32_t)strtoul(s, &s, 10);
        for (char* e; len < sizeof v; s = e) { const unsigned long x = strtoul(s, &e, 16); if (e == s) break; v[len++] = (uint8_t)x; }
        struct timespec t;
        clock_gettime(CLOCK_MONOTONIC, &t);
        dprintf(STDOUT_FILENO, "played %u %u bytes at %lld\n", port, len, (long long)t.tv_sec * 1000000000 + t.tv_nsec);
        if (port < n_out && len > 0) pw_loop_invoke(pw_filter_get_data_loop(filter), do_play, 0, v, len, false, outs[port]);
    }
}

static struct port* add(bool is_in, uint32_t i, const char* name, const char* client) {
    struct pw_properties* p = pw_properties_new(PW_KEY_FORMAT_DSP, "8 bit raw midi", PW_KEY_PORT_PHYSICAL, "true", PW_KEY_PORT_TERMINAL, "true", NULL);
    pw_properties_setf(p, PW_KEY_PORT_NAME, "%s: Port-%u (%s)", name, i, is_in ? "playback" : "capture");
    pw_properties_setf(p, PW_KEY_PORT_ALIAS, "%s:%s MIDI %u", name, name, i + 1);
    pw_properties_setf(p, PW_KEY_OBJECT_PATH, "alsa:seq:default:client_%s:%s_%u", client, is_in ? "playback" : "capture", i);
    pw_properties_setf(p, "port.group", "client_%s", client);
    return pw_filter_add_port(filter, is_in ? PW_DIRECTION_INPUT : PW_DIRECTION_OUTPUT, PW_FILTER_PORT_FLAG_MAP_BUFFERS, sizeof(struct port), p, NULL, 0);
}

int main(int argc, char** argv) {
    if (argc < 4 || getenv("PIPEWIRE_REMOTE") == NULL) { fprintf(stderr, "usage: PIPEWIRE_REMOTE=... testmidi NAME INPUTS OUTPUTS [CLIENT]\n"); return 2; }
    signal(SIGPIPE, SIG_IGN);
    pw_init(NULL, NULL);
    loop = pw_main_loop_new(NULL);
    filter = pw_filter_new_simple(pw_main_loop_get_loop(loop), "testmidi", pw_properties_new(PW_KEY_NODE_NAME, "Midi-Bridge", PW_KEY_MEDIA_CLASS, "Midi/Bridge", NULL), &EVENTS, NULL);
    if (filter == NULL) return 3;
    for (uint32_t i = 0; i < 16 && i < strtoul(argv[2], NULL, 10); i++) { in[i] = add(true, i, argv[1], argc > 4 ? argv[4] : "24"); n_in++; }
    for (uint32_t i = 0; i < 16 && i < strtoul(argv[3], NULL, 10); i++) { outs[i] = add(false, i, argv[1], argc > 4 ? argv[4] : "24"); n_out++; }
    if (pw_filter_connect(filter, PW_FILTER_FLAG_RT_PROCESS, NULL, 0) < 0) return 3;
    pw_loop_add_io(pw_main_loop_get_loop(loop), STDIN_FILENO, SPA_IO_IN | SPA_IO_HUP | SPA_IO_ERR, false, on_stdin, NULL);
    pw_main_loop_run(loop);
    return 0;
}

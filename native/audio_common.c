/*
 * The HAL's side of the audio helpers (audio_common.h): the socket, the rings and the start of the HAL.
 *
 *   ahl_audio_pipewire|ahl_audio_pulse FD PROGRAM ARG...   starts PROGRAM (ahl sandbox hal) with one end of a socket pair at FD and serves the other end
 *   ahl_audio_pulse --server                               what the sound server calls itself (broker/ahl)
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/futex.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <unistd.h>

#include "audio_common.h"

struct stream* streams[AHL_AUDIO_MAX_STREAMS];

static uint32_t min(uint32_t a, uint32_t b) { return a < b ? a : b; }

// ---- the rings
void ring_wake(struct ring* r) {
    struct ahl_audio_shared* h = r->shared;
    __atomic_add_fetch(&h->wake, 1, __ATOMIC_SEQ_CST);
    if (__atomic_exchange_n(&h->waiting, 0, __ATOMIC_SEQ_CST) != 0) syscall(SYS_futex, &h->wake, FUTEX_WAKE, INT_MAX, NULL, NULL, 0);
}

void ring_state(struct ring* r, enum ahl_audio_state state) {
    if (__atomic_exchange_n(&r->shared->state, state, __ATOMIC_ACQ_REL) != state) ring_wake(r);
}

void ring_cycle(struct ring* r, int64_t now_ns, int64_t delay, int64_t queued) {
    struct ahl_audio_shared* h = r->shared;
    const uint32_t seq = __atomic_load_n(&h->seq, __ATOMIC_RELAXED) | 1u;
    __atomic_store_n(&h->seq, seq, __ATOMIC_RELAXED);
    __atomic_thread_fence(__ATOMIC_RELEASE);
    __atomic_store_n(&h->index, __atomic_load_n(&r->index, __ATOMIC_RELAXED), __ATOMIC_RELAXED);
    __atomic_store_n(&h->now_ns, now_ns, __ATOMIC_RELAXED);
    __atomic_store_n(&h->delay, delay, __ATOMIC_RELAXED);
    __atomic_store_n(&h->queued, queued, __ATOMIC_RELAXED);
    __atomic_store_n(&h->seq, seq + 1, __ATOMIC_RELEASE);
}

static void ring_moved(struct ring* r, uint32_t mine, uint32_t n) {
    __atomic_compare_exchange_n(&r->index, &mine, mine + n, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE);   // not if a flush moved it
    __atomic_store_n(r->input ? &r->shared->write : &r->shared->read, __atomic_load_n(&r->index, __ATOMIC_ACQUIRE), __ATOMIC_RELEASE);
}

uint32_t ring_put(struct ring* r, const void* from, uint32_t n) {
    const uint32_t mine = __atomic_load_n(&r->index, __ATOMIC_ACQUIRE), filled = mine - __atomic_load_n(&r->shared->read, __ATOMIC_ACQUIRE);
    n = min(n, filled > r->size ? 0 : r->size - filled);
    n -= n % r->stride;
    const uint32_t at = mine % r->size, first = min(n, r->size - at);
    if (from != NULL) {
        memcpy(r->data + at, from, first);
        memcpy(r->data, (const uint8_t*)from + first, n - first);
    } else {
        memset(r->data + at, 0, first);
        memset(r->data, 0, n - first);
    }
    ring_moved(r, mine, n);
    return n;
}

uint32_t ring_take(struct ring* r, void* to, uint32_t n) {
    const uint32_t mine = __atomic_load_n(&r->index, __ATOMIC_ACQUIRE), avail = __atomic_load_n(&r->shared->write, __ATOMIC_ACQUIRE) - mine;
    n = avail > r->size ? 0 : min(avail, n);
    n -= n % r->stride;
    const uint32_t at = mine % r->size, first = min(n, r->size - at);
    memcpy(to, r->data + at, first);
    memcpy((uint8_t*)to + first, r->data, n - first);
    ring_moved(r, mine, n);
    return n;
}

void ring_flush(struct ring* r) {
    const uint32_t w = __atomic_load_n(&r->shared->write, __ATOMIC_ACQUIRE);
    __atomic_store_n(&r->index, w, __ATOMIC_RELEASE);
    __atomic_store_n(&r->shared->read, w, __ATOMIC_RELEASE);
}

uint8_t ring_open(struct ring* r, const struct ahl_audio_msg* m) {
    const uint32_t sample = m->format == AHL_AUDIO_S16 ? 2 : m->format == AHL_AUDIO_S24_PACKED ? 3 : 4;
    r->memfd = -1;
    r->input = m->is_input != 0;
    r->stride = m->channels * sample;
    // room for two HAL buffers, so a write never waits longer than the graph's next cycle
    const uint64_t want = (uint64_t)m->buffer_frames * 2u * r->stride;
    for (r->size = 4096; r->size < want; r->size <<= 1) { }
    // sealed: the HAL cannot shrink it below the sound server's thread
    r->memfd = memfd_create("ahl-audio", MFD_CLOEXEC | MFD_ALLOW_SEALING);
    if (r->memfd < 0 || ftruncate(r->memfd, AHL_AUDIO_DATA + r->size) != 0 ||
        fcntl(r->memfd, F_ADD_SEALS, F_SEAL_SHRINK | F_SEAL_GROW | F_SEAL_SEAL) != 0) return 0;
    void* p = mmap(NULL, AHL_AUDIO_DATA + r->size, PROT_READ | PROT_WRITE, MAP_SHARED, r->memfd, 0);
    if (p == MAP_FAILED) return 0;
    r->shared = p;
    r->data = (uint8_t*)p + AHL_AUDIO_DATA;
    return 1;
}

void ring_close(struct ring* r) {
    if (r->shared != NULL) munmap(r->shared, AHL_AUDIO_DATA + r->size);
    if (r->memfd >= 0) close(r->memfd);
}

// "UID:PACKAGE", with "\nAPPID\nNAME\nICON" behind it where the HAL knows the app's names on the desktop
void app_names(struct app_names* n, const char* app) {
    memset(n, 0, sizeof(*n));
    if (strchr(app, ':') == NULL || strlen(app) >= sizeof(n->text)) return;
    snprintf(n->text, sizeof(n->text), "%s", app);
    char* at = strchr(n->text, ':');
    *at++ = '\0';
    n->uid = n->text;
    n->package = at;
    char* part[3] = { NULL, NULL, NULL };
    for (uint32_t i = 0; i < 3; i++) {
        if ((at = strchr(at, '\n')) == NULL) return;
        *at++ = '\0';
        part[i] = at;
    }
    if (*part[0] == '\0' || *part[1] == '\0') return;
    n->id = part[0]; n->name = part[1]; n->icon = part[2];
}

// ---- the devices that come and go. Others than USB's and HDMI's (the desktop's own card, Bluetooth, virtual sinks) are not told: the attached speaker and microphone are the desktop's default ones
// An HDMI sink's address: AudioPolicy takes 31 characters, a node's name may have more, alike but for its end: the name's hash (FNV-1a)
static void hdmi_address(char* to, size_t size, const char* name) {
    uint32_t h = 2166136261u;
    for (const char* c = name; *c != '\0'; c++) h = (h ^ (uint8_t)*c) * 16777619u;
    snprintf(to, size, "hdmi=%08x", h);
}

void devices_add(struct ahl_audio_devices* all, const struct node* n) {
    const uint8_t hdmi = n->hdmi && !n->is_input;
    const uint8_t kind = n->usb ? (n->headset ? AHL_AUDIO_USB_HEADSET : AHL_AUDIO_USB) : hdmi ? AHL_AUDIO_HDMI : 0;
    if (all->count >= AHL_AUDIO_MAX_DEVICES || kind == 0 || (n->usb && n->card < 0)) return;   // a USB device is known by its ALSA card
    struct ahl_audio_device* d = &all->device[all->count++];
    d->is_input = n->is_input;
    d->kind = kind;
    snprintf(d->name, sizeof(d->name), "%s", n->name);
    if (n->usb) snprintf(d->address, sizeof(d->address), "card=%d;device=%d", n->card, n->pcm >= 0 ? n->pcm : 0);
    else hdmi_address(d->address, sizeof(d->address), n->name);
    snprintf(d->description, sizeof(d->description), "%s", n->description);
}

uint8_t node_is(const struct node* n, const char* device) {
    int32_t card = -1, pcm = -1;
    unsigned b[6];
    if (sscanf(device, "card=%d;device=%d", &card, &pcm) == 2) return n->card == card && (n->pcm >= 0 ? n->pcm : 0) == pcm;
    if (strlen(device) == 17 && sscanf(device, "%2x:%2x:%2x:%2x:%2x:%2x", &b[0], &b[1], &b[2], &b[3], &b[4], &b[5]) == 6) {
        return strcasecmp(n->bt, device) == 0;
    }
    char hdmi[16];
    hdmi_address(hdmi, sizeof(hdmi), n->name);
    return strcmp(hdmi, device) == 0;
}

// ---- the socket
static int32_t sock = -1;

static void send_msg(const void* m, size_t size, int32_t fd) {
    struct iovec v = { (void*)m, size };
    union { char buf[CMSG_SPACE(sizeof(int))]; struct cmsghdr align; } c = { 0 };
    struct msghdr h = { .msg_iov = &v, .msg_iovlen = 1 };
    if (fd >= 0) {
        h.msg_control = c.buf;
        h.msg_controllen = sizeof(c.buf);
        struct cmsghdr* p = CMSG_FIRSTHDR(&h);
        p->cmsg_level = SOL_SOCKET; p->cmsg_type = SCM_RIGHTS; p->cmsg_len = CMSG_LEN(sizeof(int));
        memcpy(CMSG_DATA(p), &fd, sizeof(int));
    }
    if (sendmsg(sock, &h, MSG_NOSIGNAL) < 0) perror("ahl_audio: send");
}

void devices_tell(struct ahl_audio_devices* all) {   // (the server's lock held)
    static struct ahl_audio_devices told;
    static uint8_t first = 1;
    all->type = AHL_AUDIO_DEVICES;
    if (!first && memcmp(&told, all, sizeof(told)) == 0) return;
    first = 0;
    told = *all;
    send_msg(all, sizeof(*all), -1);
}

// a request of the HAL's; its answer in m, a descriptor for it or -1 returned
static int32_t serve(struct ahl_audio_msg* m) {
    m->app[sizeof(m->app) - 1] = m->device[sizeof(m->device) - 1] = '\0';
    if (m->type == AHL_AUDIO_CLOCK) { m->status = server_clock(&m->buffer_frames, &m->rate); return -1; }
    if (m->type == AHL_AUDIO_OPEN) {
        uint32_t i = 0;
        while (i < AHL_AUDIO_MAX_STREAMS && streams[i] != NULL) i++;   // (only this thread changes the list)
        const struct ring* ring = NULL;
        struct stream* s = i < AHL_AUDIO_MAX_STREAMS ? open_stream(m, &ring) : NULL;
        m->status = s != NULL ? 0 : -ENOTCONN;
        if (s == NULL) return -1;
        m->stream = i;
        m->size = ring->size;
        server_lock();
        streams[i] = s;
        stream_listed(s);
        server_unlock();
        return ring->memfd;
    }
    struct stream* s = m->stream < AHL_AUDIO_MAX_STREAMS ? streams[m->stream] : NULL;
    m->status = -EINVAL;
    if (s == NULL) return -1;
    server_lock();
    m->status = 0;
    if (m->type == AHL_AUDIO_CLOSE) { streams[m->stream] = NULL; close_stream(s); }
    else if (m->type == AHL_AUDIO_ACTIVE) m->status = set_active(s, m->value != 0);
    else if (m->type == AHL_AUDIO_FLUSH) flush(s);
    else m->status = -EINVAL;
    server_unlock();
    return -1;
}

int main(int argc, char** argv) {
    if (argc == 2 && strcmp(argv[1], "--server") == 0) return !server_name();
    if (argc < 3) { fprintf(stderr, "usage: ahl_audio FD PROGRAM ARG...\n"); return 2; }
    const int32_t fd = atoi(argv[1]);
    int32_t sv[2];
    if (fd < 3 || socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sv) != 0) { perror("ahl_audio"); return 1; }
    const pid_t hal = getpid(), child = fork();
    if (child < 0) { perror("ahl_audio: fork"); return 1; }
    if (child == 0) {   // the helper: ends with the HAL (the process that goes on as PROGRAM)
        close(sv[0]);
        prctl(PR_SET_PDEATHSIG, SIGKILL);
        if (getppid() != hal) _exit(0);
        sock = sv[1];
        struct ahl_audio_msg m;
        ssize_t n;
        while ((n = recv(sock, &m, sizeof(m), 0)) > 0 || (n < 0 && errno == EINTR)) {
            if (n != (ssize_t)sizeof(m)) continue;
            const int32_t with = serve(&m);
            m.type = AHL_AUDIO_REPLY;
            send_msg(&m, sizeof(m), with);
        }
        _exit(0);
    }
    close(sv[1]);
    for (const char* const* e = server_env; *e != NULL; e++) unsetenv(*e);   // the helper's alone
    if (dup2(sv[0], fd) < 0) { perror("ahl_audio: dup2"); return 1; }   // the copy at FD is not close-on-exec
    if (sv[0] != fd) close(sv[0]);
    else fcntl(fd, F_SETFD, 0);
    execvp(argv[2], argv + 2);
    perror("ahl_audio: exec");
    return 127;
}

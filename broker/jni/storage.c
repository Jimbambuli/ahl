// storage SOCK: the shared storage's FUSE mounts, one per app sandbox, in front of MediaProvider's one FUSE session. A device's kernel names
// the calling app by its uid; here every process has the desktop user's, so whose a request is comes from the mount it was made at, and at
// the mount of the system's packages, which share a sandbox, from the calling process the kernel names. MediaProvider decides; this carries.
//
// SOCK (SEQPACKET; the world's processes outside the apps' sandboxes only) takes the messages of storage.h: the session's descriptor (the
// broker's vold stand-in), a mount's (storagemount), a process and its uid (the broker).
//
// Node numbers and file handles are this program's own: MediaProvider's are addresses in its memory, gone when it starts anew. Then
// a path is looked up again (ESTALE makes the kernel do so); an open file goes on, its data are the lower file's, whose descriptor
// MediaProvider's answer brought. The names above the mounts within the mount (Android/data/PKG) keep their numbers: the kernel would drop those.
//
// Nothing may wait for ever: a process in a FUSE call does not even die before the call is answered. A killed one's calls are answered at once, any
// other's after 30 s, whatever MediaProvider does. A second process ends this one if it does not answer (stopped, deadlocked):
// the kernel then ends the mounts and every call at them.
//
// The kernel cannot freeze a process that waits in a FUSE call, and freezes this program in no particular order: with one app calling, the
// machine does not go to sleep. So the broker has the apps stopped first (STORAGE_HOLD).
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/fuse.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/epoll.h>
#include <sys/eventfd.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/uio.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>
#include "storage.h"

#define DATA_MAX (128 << 10)   // a message with it fits a socket's send buffer (212992 bytes)
#define MSG_MAX (DATA_MAX + 8192)
#define WORKERS 8
#define APP_WORKERS 4         // at most so many of them for one mount, and so many requests of it before another mount's turn
#define APP_TURN 8
#define SLOTS 16384
#define BUCKETS 65536
#define MOUNTS 1024
#define VALID_S 1              // a program of the desktop changes files without a word to the kernel's cache
#define CALL_MS 30000
#define SESSION_MS 5000        // a call waits so long for a session (a session for its INIT, while MediaProvider starts: CALL_MS)
#define STOPPED_MS 5000
#define DEAF_MS 60000
#define HOLD_READY_MS 2000     // of the 5 s logind waits
#define KERNEL_S 120           // the kernel's own limit, where it has one: behind all of the above

// newer than some systems' linux/fuse.h
#define F_AUTO_INVAL_DATA (1u << 12)
#define F_INIT_EXT (1u << 30)
#define F2_REQUEST_TIMEOUT (1u << 10)
#define F2_ANDROID_PASSTHROUGH (1u << 31)
#define O_DIRECT_IO 1u
#define O_KEEP_CACHE 2u
#define O_PASSTHROUGH (1u << 7)
struct init_in { uint32_t major, minor, max_readahead, flags, flags2, unused[11]; };
struct init_out { uint32_t major, minor, max_readahead, flags; uint16_t max_background, congestion_threshold; uint32_t max_write, time_gran;
    uint16_t max_pages, map_alignment; uint32_t flags2, max_stack_depth; uint16_t request_timeout, unused[11]; };
_Static_assert(sizeof(struct init_in) == 64 && sizeof(struct init_out) == 64, "FUSE's INIT");

// what a directory is to the rules of the names (the apps' own directories' places)
enum kind { PLAIN, ROOT, VOLUME, ANDROID, DATA, OBB, MEDIA };
struct mount { int32_t dev, refs, alive, minor, pid, pidfd, slot, busy, files, waits; uint32_t uid; char* names; size_t namelen; };
// up: MediaProvider's number of the directory it is in; stale: its name is gone or another file's by now, which the kernel does not know
struct node { struct node* next; uint64_t id, far, session, lookups, left, up; struct node *nextfar, *nextname; struct mount* m; enum kind kind; int32_t refs, dead, stale, nudge; uint64_t ino; char* name; };   // nudge: how often another mount changed the file; ino: the lower file its attributes are of
struct handle { struct handle* next; uint64_t id, far, session; struct mount* m; struct node* n; uint32_t uid; int32_t fd, refs, dir; };
struct call { uint64_t unique; uint32_t op, uid, tid; int32_t answered, interrupted, cuts; int64_t since; struct mount* m; struct node* n; struct handle* h; enum kind kind; int32_t pin; uint64_t id, up, up2; char *name, *name2; };   // up, name: the entry the call is about; up2, name2: a rename's new one
struct out { struct out* next; size_t n; char b[]; };
struct session { int32_t fd, wake, client, ready, pinsleft; uint64_t gen; int64_t since; struct out* first; struct out** last; };
struct parked { struct parked* next; struct mount* m; int64_t since; uint32_t tid; int32_t interrupted; size_t n; char b[]; };
struct process { int32_t pid, fd; uint32_t uid; int32_t receiver; };

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static struct mount* mounts[MOUNTS];
static struct node* nodes[BUCKETS]; static struct node* fars[BUCKETS]; static struct node* named[BUCKETS];
static struct handle* handles[BUCKETS];
static struct call* calls[SLOTS]; static uint32_t nextcall; static uint64_t callgen[SLOTS];
static struct session* cur; static uint64_t gens, ids = 16;
static struct parked* parkedlist;
static int32_t nfiles, nwaits, maxfiles;   // open files; calls under way and parked ones; of one mount: files, waits
static struct process procs[4096]; static int32_t nprocs;
static char volume[16] = "0";
static struct { uint64_t far; int32_t parent; enum kind kind; const char* name; } pins[] = {   // their numbers: index + 1
    {1, -1, ROOT, ""}, {0, 0, VOLUME, volume}, {0, 1, ANDROID, "Android"}, {0, 2, DATA, "data"}, {0, 2, OBB, "obb"}};
#define PINS 5
static _Atomic int32_t waiting;   // calls and parked ones a signal has come to
static int32_t epfd; static uid_t me; static gid_t mygid;

static void process(struct mount* m, char* b, size_t n, char* out);

static int64_t now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000ll + t.tv_nsec / 1000000; }
static void say(const char* f, ...) { va_list a; va_start(a, f); char b[512]; int32_t n = vsnprintf(b, sizeof b - 1, f, a); va_end(a); if (n > (int32_t)sizeof b - 2) n = sizeof b - 2; b[n] = '\n'; (void)!write(2, b, n + 1); }
static void* need(void* p) { if (p == NULL) { say("storage: no memory"); _exit(1); } return p; }

// --- answers to the kernel. ENOENT: the call has ended meanwhile
static void answer(struct mount* m, uint64_t unique, int32_t err, const void* p, size_t n) {
    struct fuse_out_header h = {.len = (uint32_t)(sizeof h + n), .error = -err, .unique = unique};
    struct iovec v[2] = {{&h, sizeof h}, {(void*)p, n}};
    (void)!writev(m->dev, v, n ? 2 : 1);
}
static void valid(uint64_t* s, uint32_t* nsec) { if (*s >= VALID_S) { *s = VALID_S; *nsec = 0; } }   // (0: what MediaProvider answers each app differently)
static void own_attr(struct fuse_attr* a) { a->uid = me; a->gid = mygid; }
static struct fuse_attr dir_attr(uint64_t id) {   // a directory here, whatever is below
    return (struct fuse_attr){.ino = id, .mode = S_IFDIR | 0771, .nlink = 2, .uid = me, .gid = mygid, .blksize = 4096};
}
static void answer_entry(struct mount* m, uint64_t unique, uint64_t id, uint64_t s) { struct fuse_entry_out o = {.nodeid = id, .entry_valid = VALID_S, .attr_valid = s, .attr = dir_attr(id)}; answer(m, unique, 0, &o, sizeof o); }
static void answer_attr(struct mount* m, uint64_t unique, uint64_t id, uint64_t s) { struct fuse_attr_out o = {.attr_valid = s, .attr = dir_attr(id)}; answer(m, unique, 0, &o, sizeof o); }

// --- everything below under the lock, but where it says otherwise
static void put_mount(struct mount* m) { if (--m->refs == 0) { close(m->dev); if (m->pidfd >= 0) close(m->pidfd); free(m->names); free(m); } }
static void put_node(struct node* n) { if (n != NULL && --n->refs == 0) { free(n->name); free(n); } }
static void put_handle(struct handle* h) { if (h != NULL && --h->refs == 0) { if (h->fd >= 0) close(h->fd); put_node(h->n); free(h); } }

static struct node* find_node(struct mount* m, uint64_t id) { for (struct node* n = nodes[id % BUCKETS]; n; n = n->next) if (n->id == id && n->m == m) return n; return NULL; }
static struct handle* find_handle(struct mount* m, uint64_t id) { for (struct handle* h = handles[id % BUCKETS]; h; h = h->next) if (h->id == id && h->m == m) return h; return NULL; }
static uint32_t farhash(struct mount* m, uint64_t far) { return (uint32_t)(((far >> 4) ^ ((uintptr_t)m >> 5) * 31) * 0x9E3779B97F4A7C15ull >> 40) % BUCKETS; }

static struct node* new_node(struct mount* m, uint64_t id, enum kind k, const char* name) {
    struct node* n = need(calloc(1, sizeof *n));
    *n = (struct node){.id = id, .m = m, .kind = k, .refs = 1, .name = need(strdup(name))};
    n->next = nodes[id % BUCKETS]; nodes[id % BUCKETS] = n;
    return n;
}
static void send_far(const void* p, size_t n) {
    struct session* s = cur;
    if (s == NULL) return;
    if (s->first == NULL) { if (send(s->fd, p, n, MSG_NOSIGNAL | MSG_DONTWAIT) == (ssize_t)n || (errno != EAGAIN && errno != ENOBUFS && errno != EINTR)) return; }   // (another error: its thread sees the end)
    struct out* o = need(malloc(sizeof *o + n)); o->next = NULL; o->n = n; memcpy(o->b, p, n); *s->last = o; s->last = &o->next;
    (void)!write(s->wake, &(uint64_t){1}, 8);
}
static void forget_far(uint64_t far, uint64_t count) {
    struct { struct fuse_in_header h; struct fuse_forget_in f; } q = {{.len = sizeof q, .opcode = FUSE_FORGET, .nodeid = far}, {count}};
    if (far > 1 && count) send_far(&q, sizeof q);
}
static uint32_t namehash(uint64_t up, const char* name) { uint64_t h = up; for (; *name; name++) h = (h ^ (uint8_t)*name) * 0x100000001b3ull; return (uint32_t)(h ^ h >> 32) % BUCKETS; }
static void unname(struct node* n) { if (!n->up) return; struct node** p; for (p = &named[namehash(n->up, n->name)]; *p != n; p = &(*p)->nextname) {} *p = n->nextname; n->up = 0; }
static void rename_node(struct node* n, uint64_t up, const char* name) {
    if (n->up == up && !strcmp(n->name, name)) return;
    unname(n); if (n->name != name) { char* x = need(strdup(name)); free(n->name); n->name = x; }
    n->up = up; struct node** p = &named[namehash(up, name)]; n->nextname = *p; *p = n;
}
// The entry NAME of the directory UP is gone, or another file's now: the kernel asks again for what it knows of that number, and is then told to look the
// name up (ESTALE). Not at the mount BY, whose kernel did it. FUSE's own word for it (INVAL_ENTRY) waits for a directory a caller of ours may hold
// while it waits for us, and any that drops a name above the mounts within (INC_EPOCH drops all) unmounts those
static void name_gone(uint64_t up, const char* name, const struct mount* by) {
    for (struct node* n = named[namehash(up, name)]; n; n = n->nextname) if (n->up == up && n->m != by && n->session == cur->gen && !strcmp(n->name, name)) {
        n->stale = 1; struct { struct fuse_out_header h; struct fuse_notify_inval_inode_out v; } q = {{sizeof q, FUSE_NOTIFY_INVAL_INODE, 0}, {n->id, -1, 0}};
        (void)!write(n->m->dev, &q, sizeof q);
    }
}
// The file FAR was changed at the mount BY: the page cache of every other mount has it as it was. Told before the change is answered, their kernels ask for
// the attributes at the next read, and drop the pages in the reader's own call when the time of change is another (pages dropped from here would
// wait for a read that waits for us). The file's time may be the same for some ms: a nanosecond more or less tells (nudged)
static void changed(const struct mount* by, uint64_t far) {
    if (far && cur) for (int32_t i = 0; i < MOUNTS; i++) if (mounts[i] && mounts[i] != by)
        for (struct node* k = fars[farhash(mounts[i], far)]; k; k = k->nextfar) if (k->far == far && k->m == mounts[i] && k->session == cur->gen) {
            k->nudge++; struct { struct fuse_out_header h; struct fuse_notify_inval_inode_out v; } q = {{sizeof q, FUSE_NOTIFY_INVAL_INODE, 0}, {k->id, -1, 0}};
            (void)!write(mounts[i]->dev, &q, sizeof q); break;
        }
}
static void nudged(const struct node* n, struct fuse_attr* a) { if (n && n->nudge & 1) a->mtimensec ^= 1; }
static void drop_node(struct node* n) {   // the kernel has forgotten it, or its mount has ended
    struct node** p;
    for (p = &nodes[n->id % BUCKETS]; *p != n; p = &(*p)->next) {}
    *p = n->next;
    if (n->far) {
        for (p = &fars[farhash(n->m, n->far)]; *p != n; p = &(*p)->nextfar) {}
        *p = n->nextfar;
        if (cur && n->session == cur->gen) forget_far(n->far, n->lookups);
    }
    unname(n); n->dead = 1; put_node(n);
}
static struct node* entered(struct mount* m, uint64_t far, enum kind k, uint64_t up, const char* name) {
    struct node* n;
    for (n = fars[farhash(m, far)]; n; n = n->nextfar) if (n->far == far && n->m == m && n->session == cur->gen) break;
    if (n == NULL) {
        n = new_node(m, ++ids, k, name); n->far = far; n->session = cur->gen;
        n->nextfar = fars[farhash(m, far)]; fars[farhash(m, far)] = n;
    } else n->kind = k;
    rename_node(n, up, name); n->stale = 0;
    n->lookups++; n->left++;
    return n;
}

// --- names
static enum kind child(enum kind parent, const char* name) {
    if (parent == ROOT) return strcmp(name, volume) ? PLAIN : VOLUME;
    if (parent == VOLUME && !strcasecmp(name, "Android")) return ANDROID;
    if (parent == ANDROID) return !strcasecmp(name, "data") ? DATA : !strcasecmp(name, "obb") ? OBB : !strcasecmp(name, "media") ? MEDIA : PLAIN;
    return PLAIN;
}
static int32_t pin_of(enum kind parent, const char* name) {
    for (int32_t i = 1; i < PINS; i++) if (pins[pins[i].parent].kind == parent && !strcmp(pins[i].name, name)) return i;
    return 0;
}
static int32_t is_own(struct mount* m, const char* name) {
    for (char* p = m->names; p < m->names + m->namelen; p += strlen(p) + 1) if (!strcmp(p, name)) return 1;
    return 0;
}
// the directories that hold the apps' own are hidden, and another app's data nobody sees
static int32_t hidden(enum kind parent, const char* name) { return (parent == ANDROID && !strncasecmp(name, ".uid-", 5)) || parent == DATA; }
// what tells the apps' own directories' places is moved, replaced or removed by nobody: EBUSY, as the kernel answers for a mount
static int32_t fixed(struct mount* m, enum kind parent, const char* name) {
    return parent == ROOT || child(parent, name) != PLAIN || ((parent == DATA || parent == OBB) && is_own(m, name));
}

// --- whose a call is
// a thread's process and its number in its own pid namespace: MediaProvider knows its threads by that
static int32_t read_thread(uint32_t tid, int32_t* tgid, int32_t* parent, uint32_t* inner, int32_t* killed) {
    char p[40], b[4096]; snprintf(p, sizeof p, "/proc/%u/status", tid);
    int32_t fd = open(p, O_RDONLY | O_CLOEXEC); if (fd < 0) return -1;
    ssize_t n = read(fd, b, sizeof b - 1); close(fd); if (n <= 0) return -1;
    b[n] = 0; char* s;
    if (tgid) { if (!(s = strstr(b, "\nTgid:"))) return -1; *tgid = atoi(s + 6); }
    if (parent) { if (!(s = strstr(b, "\nPPid:"))) return -1; *parent = atoi(s + 6); }
    if (inner) { if (!(s = strstr(b, "\nNSpid:"))) return -1; for (s += 7; *s == '\t'; ) *inner = (uint32_t)strtoul(s + 1, &s, 10); }
    if (killed) for (int32_t i = 0; i < 2; i++) if ((s = strstr(b, i ? "\nShdPnd:" : "\nSigPnd:"))) *killed |= (strtoull(s + 8, NULL, 16) >> (SIGKILL - 1)) & 1;
    return 0;
}
static int32_t gone(int32_t pidfd) { struct pollfd p = {pidfd, POLLIN, 0}; return poll(&p, 1, 0) != 0; }
// The caller waits in this very call, so its number is its own; the entry's process lives, so the number is not a later one's
static int32_t is_isolated(uint32_t uid) { return uid % 100000 >= 90000; }   // AOSP's Process.FIRST_APP_ZYGOTE_ISOLATED_UID: such a process has no shared storage
// Whether a thread is of the sandbox the mount was made for, below its bwrap; else UID: whose it is, if that is known
static int32_t inside(const struct mount* m, uint32_t tid, uint32_t* uid) {
    int32_t p, up; if (m->pid == 0) return 1;   // (its numbers mean nothing here: such a mount's files are not handed on, STORAGE_FILE)
    if (tid == 0 || read_thread(tid, &p, NULL, NULL, NULL)) return 0;
    for (int32_t i = 0; i < nprocs; i++) if (procs[i].pid == p && !gone(procs[i].fd)) { *uid = procs[i].uid; return *uid == m->uid; }
    if (m->pidfd < 0 || gone(m->pidfd)) return 0;
    for (int32_t k = 0; k < 64 && p > 1 && p != m->pid; k++, p = up) if (read_thread((uint32_t)p, NULL, &up, NULL, NULL)) return 0;
    return p == m->pid;
}
// The init of process p's sandbox (bwrap's, number 1 in it), or 0; first: the number there of the process below it that p comes from. Ends at a process that has an entry, if any is asked for
static int32_t init_of(int32_t p, uint32_t* first, const struct process** known) {
    uint32_t inner = 0; int32_t up;
    for (int32_t k = 0; k < 256 && p > 1; k++, p = up) {
        for (int32_t i = 0; known && i < nprocs; i++) if (procs[i].pid == p && !gone(procs[i].fd)) { *known = &procs[i]; return 0; }
        *first = inner;
        if (read_thread((uint32_t)p, NULL, &up, &inner, NULL)) return 0;
        if (inner == 1) return p;
    }
    return 0;
}
// Whether a process is an isolated one or comes from one: what it forked has no entry of its own. An orphan (init's child, but not its first, the zygote) counts as one where its sandbox has any
static int32_t of_isolated(int32_t p) {
    const struct process* known = NULL; uint32_t first = 0, other; const int32_t init = init_of(p, &first, &known);
    if (known) return is_isolated(known->uid);
    if (init == 0 || first == 2) return 0;
    for (int32_t i = 0; i < nprocs; i++) if (is_isolated(procs[i].uid) && !gone(procs[i].fd) && init_of(procs[i].pid, &other, NULL) == init) return 1;
    return 0;
}
// -1: nobody's; 1: a process that has no path here
static int32_t caller(struct mount* m, struct fuse_in_header* h) {
    int32_t tgid, any = 0; uint32_t inner = 0;
    if (m->uid != STORAGE_BY_PROCESS) {
        for (int32_t i = 0; i < nprocs && !any; i++) any = is_isolated(procs[i].uid);
        if (any && h->pid && !read_thread(h->pid, &tgid, NULL, NULL, NULL) && of_isolated(tgid)) return -1;
        // any process may have been handed a file open here: what it does without that open file (opens it again, sets its times) it does by its own right, never the app's
        uint32_t uid = 0; const int32_t in = (h->opcode != FUSE_OPEN && h->opcode != FUSE_SETATTR) || inside(m, h->pid, &uid);
        if (!in && uid == 0) return -1;
        h->uid = h->gid = in ? m->uid : uid; h->pid = 0; return !in;
    }
    if (h->pid == 0 || read_thread(h->pid, &tgid, NULL, &inner, NULL)) return -1;
    for (int32_t i = 0; i < nprocs; i++) if (procs[i].pid == tgid && !gone(procs[i].fd)) {
        if (is_isolated(procs[i].uid)) return -1;
        h->uid = h->gid = procs[i].uid; h->pid = inner; return procs[i].receiver;
    }
    return -1;
}

// --- each mount's share. One app leaves the others as much room as it has taken itself (half of all at most): a device's limits are each process' own, here one program serves all
static int32_t may_wait(const struct mount* m) { return m->waits < SLOTS - nwaits; }
static int32_t may_open(const struct mount* m) { return m->files + m->waits < maxfiles - nfiles; }
static void waits(struct mount* m, int32_t n) { m->waits += n; nwaits += n; }

// --- calls under way
static void free_call(uint32_t i) {
    struct call* c = calls[i]; calls[i] = NULL; callgen[i]++;
    if (c->interrupted && !c->answered) waiting--;
    if (c->m) { waits(c->m, -1); put_mount(c->m); }
    put_node(c->n); put_handle(c->h); free(c->name); free(c->name2); free(c);
}
static struct call* new_call(uint64_t* unique) {
    for (uint32_t k = 0; k < SLOTS; k++) {
        const uint32_t i = nextcall++ % SLOTS;
        if (calls[i] == NULL) { calls[i] = need(calloc(1, sizeof(struct call))); calls[i]->since = now(); *unique = (callgen[i] << 16 | i) << 1 | 1ull << 62; return calls[i]; }
    }
    return NULL;
}
static void give_up(struct call* c, int32_t err) {
    if (c->answered) return;
    if (c->interrupted) waiting--;
    c->answered = 1; if (c->m) answer(c->m, c->unique, err, NULL, 0);
}
static void release_far(uint64_t far, int32_t dir) {
    struct { struct fuse_in_header h; struct fuse_release_in r; } q = {{.len = sizeof q, .opcode = dir ? FUSE_RELEASEDIR : FUSE_RELEASE, .nodeid = 1}, {.fh = far}};
    struct call* c = new_call(&q.h.unique);
    if (c == NULL) return;
    c->op = q.h.opcode; c->answered = 1; send_far(&q, sizeof q);
}
static void drop_handle(struct handle* h) {
    struct handle** p; for (p = &handles[h->id % BUCKETS]; *p != h; p = &(*p)->next) {}
    *p = h->next; h->m->files--; nfiles--; put_handle(h);
}
static void lookup_pin(int32_t i) {
    struct { struct fuse_in_header h; char name[256]; } q = {.h = {.opcode = FUSE_LOOKUP, .nodeid = pins[pins[i].parent].far}};
    const size_t n = strlen(pins[i].name) + 1; memcpy(q.name, pins[i].name, n); q.h.len = (uint32_t)(sizeof q.h + n);
    struct call* c = new_call(&q.h.unique); if (c == NULL) return;
    c->op = FUSE_LOOKUP; c->pin = i; c->answered = 1; cur->pinsleft++; send_far(&q, q.h.len);
}
static void pinned(int32_t i, uint64_t far) { if (far == pins[i].far) forget_far(far, 1); else { forget_far(pins[i].far, 1); pins[i].far = far; } }

static void unmounted(struct mount* m) {   // the app's sandbox has ended, or the kernel ended the connection
    if (!m->alive) return;
    m->alive = 0; epoll_ctl(epfd, EPOLL_CTL_DEL, m->dev, NULL);
    for (int32_t i = 0; i < MOUNTS; i++) if (mounts[i] == m) mounts[i] = NULL;
    for (uint32_t i = 0; i < SLOTS; i++) if (calls[i] && calls[i]->m == m) give_up(calls[i], ENOTCONN);
    for (struct parked** p = &parkedlist; *p; ) { struct parked* k = *p; if (k->m == m) { *p = k->next; waiting -= k->interrupted; waits(m, -1); put_mount(m); free(k); } else p = &k->next; }   // (interrupted: counted in waiting, see killed_calls)
    for (uint32_t i = 0; i < BUCKETS; i++) {
        for (struct handle* h = handles[i], *x; h; h = x) { x = h->next; if (h->m == m) { if (cur && h->session == cur->gen) release_far(h->far, h->dir); drop_handle(h); } }
        for (struct node* n = nodes[i], *x; n; n = x) { x = n->next; if (n->m == m) drop_node(n); }
    }
    say("storage: the mount of uid %d has ended", (int32_t)m->uid);
    put_mount(m);
}

// --- MediaProvider's answers
static void undo(struct call* c, const char* o, size_t n) {   // nobody waits for it any more: what it took is given back
    if ((c->op == FUSE_LOOKUP || c->op == FUSE_MKDIR || c->op == FUSE_MKNOD || c->op == FUSE_CREATE) && n >= sizeof(struct fuse_entry_out)) forget_far(((const struct fuse_entry_out*)o)->nodeid, 1);
    if (c->op == FUSE_READDIRPLUS) for (size_t at = 0; at + FUSE_NAME_OFFSET_DIRENTPLUS <= n; at += FUSE_DIRENTPLUS_SIZE((const struct fuse_direntplus*)(o + at))) forget_far(((const struct fuse_direntplus*)(o + at))->entry_out.nodeid, 1);
    if ((c->op == FUSE_OPEN || c->op == FUSE_OPENDIR) && n >= sizeof(struct fuse_open_out)) release_far(((const struct fuse_open_out*)o)->fh, c->op == FUSE_OPENDIR);
    if (c->op == FUSE_CREATE && n >= sizeof(struct fuse_entry_out) + sizeof(struct fuse_open_out)) release_far(((const struct fuse_open_out*)(o + sizeof(struct fuse_entry_out)))->fh, 0);
}
static int32_t entry(struct call* c, struct fuse_entry_out* e) {
    const uint32_t t = e->attr.mode & S_IFMT;
    if (e->nodeid == 0) return ENOENT;
    if (t != S_IFREG && t != S_IFDIR && t != S_IFLNK) { forget_far(e->nodeid, 1); return EIO; }
    if (c->pin) { pinned(c->pin, e->nodeid); e->nodeid = c->pin + 1; }
    else { struct node* n = entered(c->m, e->nodeid, c->kind, c->up, c->name); e->nodeid = n->id; n->ino = e->attr.ino; nudged(n, &e->attr); }
    e->generation = 0; valid(&e->entry_valid, &e->entry_valid_nsec); valid(&e->attr_valid, &e->attr_valid_nsec); own_attr(&e->attr);
    return 0;
}
static int32_t is_lower(const struct handle* h) { struct stat s; return h->fd >= 0 && h->n && !fstat(h->fd, &s) && s.st_ino == h->n->ino; }
static void opened(struct call* c, struct fuse_open_out* o, struct node* n, int32_t* fd) {
    struct handle* h = need(calloc(1, sizeof *h));
    *h = (struct handle){.id = ++ids, .far = o->fh, .session = cur->gen, .m = c->m, .n = n, .uid = c->uid, .fd = *fd, .refs = 1, .dir = c->op == FUSE_OPENDIR};
    if (n) n->refs++;
    c->m->files++; nfiles++;
    *fd = -1; h->next = handles[h->id % BUCKETS]; handles[h->id % BUCKETS] = h;
    // without the lower file's descriptor MediaProvider changes what is read (location taken out, video converted): never into the page cache, which outlives the permission
    o->fh = h->id; o->open_flags &= ~(O_PASSTHROUGH | O_KEEP_CACHE); ((uint32_t*)o)[3] = 0;
    // another file's (the converted video, once there is one): the kernel's size is the original's, by which the page cache would cut or fill it
    if (!h->dir && (h->fd < 0 || !is_lower(h))) o->open_flags |= O_DIRECT_IO;
    else if (!h->dir && n) {   // its size may be another than the kernel remembers: asked for at the first read
        struct { struct fuse_out_header h; struct fuse_notify_inval_inode_out v; } q = {{sizeof q, FUSE_NOTIFY_INVAL_INODE, 0}, {n->id, -1, 0}}; (void)!write(c->m->dev, &q, sizeof q);
    }
}
static size_t entries(struct call* c, char* o, size_t n) {   // READDIRPLUS: the numbers, without the names nobody sees
    size_t to = 0;
    for (size_t at = 0; at + FUSE_NAME_OFFSET_DIRENTPLUS <= n; ) {
        struct fuse_direntplus* d = (void*)(o + at); const size_t len = FUSE_DIRENTPLUS_SIZE(d); char name[256];
        if (at + len > n || d->dirent.namelen > 255) break;
        memcpy(name, d->dirent.name, d->dirent.namelen); name[d->dirent.namelen] = 0; at += len;
        const enum kind p = c->kind; const uint64_t far = d->entry_out.nodeid;
        const int32_t drop = p == ANDROID && hidden(p, name);
        if (far) {
            // a name above or at a mount within the mount gets no entry here (0): the kernel keeps the one it has
            if (drop || child(p, name) != PLAIN || p == DATA || p == OBB) { forget_far(far, 1); memset(&d->entry_out, 0, sizeof d->entry_out); }
            else { struct call k = {.m = c->m, .kind = PLAIN, .up = c->up, .name = name}; if (entry(&k, &d->entry_out)) memset(&d->entry_out, 0, sizeof d->entry_out); }
        }
        if (!drop) { memmove(o + to, d, len); to += len; }
    }
    return to;
}
static void unpark(void) {   // called and left with the lock, which it gives up between
    struct parked* k = parkedlist; parkedlist = NULL;
    char* out = k ? need(malloc(MSG_MAX)) : NULL;
    while (k) {
        struct parked* x = k->next; waits(k->m, -1); const uint64_t unique = ((struct fuse_in_header*)k->b)->unique; pthread_mutex_unlock(&lock); process(k->m, k->b, k->n, out);
        pthread_mutex_lock(&lock);
        // (its signal the kernel has told once, and does not tell again)
        if (k->interrupted) { waiting--; for (uint32_t i = 0; i < SLOTS; i++) if (calls[i] && calls[i]->m == k->m && calls[i]->unique == unique && !calls[i]->answered && !calls[i]->interrupted) { calls[i]->interrupted = 1; waiting++; } }
        put_mount(k->m); free(k); k = x;
    }
    free(out);
}
static void tell(int32_t client, int32_t err, const char* text) {
    struct { int32_t err; char t[4096]; } r = {.err = err}; snprintf(r.t, sizeof r.t, "%s", text); (void)!send(client, &r, 4 + strlen(r.t), MSG_NOSIGNAL | MSG_DONTWAIT);
}
static void ready(struct session* s) {
    s->ready = 1; tell(s->client, 0, "ready"); unpark();
}
static void notified(int32_t code, const char* o, size_t n) {
    const size_t at = code == FUSE_NOTIFY_INVAL_ENTRY ? sizeof(struct fuse_notify_inval_entry_out) : code == FUSE_NOTIFY_DELETE ? sizeof(struct fuse_notify_delete_out) : 0;   // before the name
    const uint64_t far = n >= 8 ? *(const uint64_t*)o : 0;
    if (at && n > at && o[n - 1] == 0) name_gone(far, o + at, NULL);
    for (int32_t i = 0; i < MOUNTS; i++) {
        struct mount* m = mounts[i]; if (m == NULL) continue;
        for (struct node* k = fars[farhash(m, far)]; code == FUSE_NOTIFY_INVAL_INODE && k; k = k->nextfar) if (k->far == far && k->m == m && k->session == cur->gen) {
            struct { struct fuse_out_header h; struct fuse_notify_inval_inode_out v; } q = {{sizeof q, FUSE_NOTIFY_INVAL_INODE, 0}, {k->id, -1, 0}};
            (void)!write(m->dev, &q, sizeof q); break;
        }
    }
}
static void answered(struct session* s, char* b, size_t n, int32_t fd) {
    struct fuse_out_header* h = (void*)b; char* o = b + sizeof *h; size_t len = n - sizeof *h;
    if (h->unique == 0) { notified(h->error, o, len); goto end; }
    const uint32_t i = (uint32_t)(h->unique >> 1) & 0xffff; struct call* c = i < SLOTS ? calls[i] : NULL;
    if (c == NULL || (h->unique & ~(1ull << 62)) >> 17 != callgen[i]) goto end;
    if (c->op == FUSE_INIT) {
        const struct init_out* r = (void*)o; free_call(i);
        if (h->error || len < 24 || r->major != 7) { say("storage: MediaProvider refused the session"); shutdown(s->fd, SHUT_RDWR); goto end; }
        lookup_pin(1); goto end;
    }
    if (c->pin && c->m == NULL) {   // the session's start
        const int32_t p = c->pin, ok = h->error == 0 && len >= sizeof(struct fuse_entry_out) && ((struct fuse_entry_out*)o)->nodeid;
        free_call(i); s->pinsleft--;
        if (ok) { pinned(p, ((struct fuse_entry_out*)o)->nodeid); for (int32_t k = p + 1; k < PINS; k++) if (pins[k].parent == p) lookup_pin(k); }
        if (s->pinsleft == 0 && !s->ready) ready(s);
        goto end;
    }
    if (c->answered) { if (h->error == 0) undo(c, o, len); free_call(i); goto end; }
    int32_t err = -h->error;
    if (err == 0) switch (c->op) {
        case FUSE_LOOKUP: case FUSE_MKDIR: case FUSE_MKNOD: err = len < sizeof(struct fuse_entry_out) ? EIO : entry(c, (void*)o); break;
        case FUSE_CREATE:
            if (len < sizeof(struct fuse_entry_out) + sizeof(struct fuse_open_out)) { err = EIO; break; }
            struct fuse_open_out* x = (void*)(o + sizeof(struct fuse_entry_out));
            if ((err = entry(c, (void*)o))) release_far(x->fh, 0); else opened(c, x, find_node(c->m, ((struct fuse_entry_out*)o)->nodeid), &fd);
            break;
        case FUSE_OPEN: case FUSE_OPENDIR: if (len < sizeof(struct fuse_open_out)) err = EIO; else opened(c, (void*)o, c->n, &fd); break;
        case FUSE_GETATTR: case FUSE_SETATTR: if (len < sizeof(struct fuse_attr_out)) { err = EIO; break; }
            struct fuse_attr_out* a = (void*)o; valid(&a->attr_valid, &a->attr_valid_nsec); own_attr(&a->attr); if (c->n) c->n->ino = a->attr.ino; nudged(c->n, &a->attr); break;
        case FUSE_READDIRPLUS: len = entries(c, o, len); break;
        default: break;
    }
    if (err == 0 && c->n && c->n->session == cur->gen && c->cuts) changed(c->m, c->n->far);
    if (err == 0 && c->name && (c->op == FUSE_UNLINK || c->op == FUSE_RMDIR || c->name2)) {   // the other apps' mounts
        name_gone(c->up, c->name, c->m);
        if (c->name2) {
            name_gone(c->up2, c->name2, c->m);
            for (struct node* k = named[namehash(c->up, c->name)], *x; k; k = x) { x = k->nextname; if (k->m == c->m && k->up == c->up && !strcmp(k->name, c->name)) rename_node(k, c->up2, c->name2); }
        }
    }
    // the names above the mounts within the mount stay, whatever has become of them below
    if (err && c->pin && c->op == FUSE_LOOKUP) { answer_entry(c->m, c->unique, (uint64_t)c->pin + 1, 0); free_call(i); goto end; }
    if (err == ENOENT && c->id <= PINS && c->op == FUSE_GETATTR) { answer_attr(c->m, c->unique, c->id, 0); free_call(i); goto end; }   // (the root itself MediaProvider does not know)
    answer(c->m, c->unique, err, o, err ? 0 : len);
    free_call(i);
end:
    if (fd >= 0) close(fd);
}
static void* session_thread(void* p) {   // without the lock
    struct session* s = p; char* b = need(aligned_alloc(4096, 2 * MSG_MAX));
    for (;;) {
        pthread_mutex_lock(&lock);
        while (s->first) {
            struct out* o = s->first;
            if (send(s->fd, o->b, o->n, MSG_NOSIGNAL | MSG_DONTWAIT) < 0 && (errno == EAGAIN || errno == ENOBUFS || errno == EINTR)) break;
            s->first = o->next; if (s->first == NULL) s->last = &s->first; free(o);
        }
        struct pollfd f[2] = {{s->fd, POLLIN | (s->first ? POLLOUT : 0), 0}, {s->wake, POLLIN, 0}};
        pthread_mutex_unlock(&lock);
        poll(f, 2, -1);
        if (f[1].revents) (void)!read(s->wake, &(uint64_t){0}, 8);
        if (!(f[0].revents & ~POLLOUT)) continue;
        struct iovec v = {b, 2 * MSG_MAX}; char ctl[CMSG_SPACE(4 * sizeof(int32_t))]; int32_t fd = -1;
        struct msghdr m = {.msg_iov = &v, .msg_iovlen = 1, .msg_control = ctl, .msg_controllen = sizeof ctl};
        const ssize_t n = recvmsg(s->fd, &m, MSG_CMSG_CLOEXEC | MSG_DONTWAIT);
        if (n < 0 && (errno == EAGAIN || errno == EINTR)) continue;
        if (n <= 0) break;
        for (struct cmsghdr* h = CMSG_FIRSTHDR(&m); h; h = CMSG_NXTHDR(&m, h)) if (h->cmsg_level == SOL_SOCKET && h->cmsg_type == SCM_RIGHTS)
            for (size_t k = 0; k + sizeof fd <= h->cmsg_len - CMSG_LEN(0); k += sizeof fd) { if (fd >= 0) close(fd); memcpy(&fd, CMSG_DATA(h) + k, sizeof fd); }
        if (n < (ssize_t)sizeof(struct fuse_out_header) || (m.msg_flags & MSG_TRUNC)) { if (fd >= 0) close(fd); continue; }
        pthread_mutex_lock(&lock);
        if (cur == s) answered(s, b, n, fd); else if (fd >= 0) close(fd);
        pthread_mutex_unlock(&lock);
    }
    pthread_mutex_lock(&lock);
    if (cur == s) {
        cur = NULL; for (int32_t i = 1; i < PINS; i++) pins[i].far = 0;
        for (uint32_t i = 0; i < SLOTS; i++) if (calls[i]) { give_up(calls[i], ENOTCONN); free_call(i); }
    }
    for (struct out* o = s->first; o; ) { struct out* x = o->next; free(o); o = x; }
    say("storage: MediaProvider's session has ended"); if (!s->ready) tell(s->client, ENOTCONN, "no session"); shutdown(s->client, SHUT_RDWR); close(s->fd); close(s->wake); free(s);
    pthread_mutex_unlock(&lock);
    free(b);
    return NULL;
}

// --- the kernel's requests
static void init(struct mount* m, const struct fuse_in_header* h, size_t n) {
    const struct init_in* in = (const void*)(h + 1); const uint32_t f2 = (in->flags & F_INIT_EXT) && n >= sizeof *h + sizeof *in ? in->flags2 : 0;
    struct init_out o = {.major = 7, .minor = in->minor < 45 ? in->minor : 45, .max_readahead = in->max_readahead, .max_background = 64, .congestion_threshold = 48, .max_write = DATA_MAX, .time_gran = 1, .max_pages = DATA_MAX / 4096};
    o.flags = in->flags & (FUSE_ASYNC_READ | FUSE_ATOMIC_O_TRUNC | FUSE_BIG_WRITES | F_AUTO_INVAL_DATA | FUSE_DO_READDIRPLUS | FUSE_ASYNC_DIO | FUSE_PARALLEL_DIROPS | FUSE_MAX_PAGES | F_INIT_EXT);
    o.flags2 = f2 & F2_REQUEST_TIMEOUT; o.request_timeout = o.flags2 ? KERNEL_S : 0;
    m->minor = in->minor; answer(m, h->unique, 0, &o, sizeof o);
}
static void interrupted(struct mount* m, const struct fuse_in_header* h) {
    const uint64_t u = ((const struct fuse_interrupt_in*)(h + 1))->unique;
    for (uint32_t i = 0; i < SLOTS; i++) if (calls[i] && calls[i]->m == m && calls[i]->unique == u) {
        struct call* c = calls[i]; if (c->answered) return;
        // a signal that does not kill is no reason to fail a stat: the call goes on, but a kill that follows comes without another word (killed_calls)
        if (!c->interrupted) { c->interrupted = 1; waiting++; }
        return;
    }
    for (struct parked* k = parkedlist; k; k = k->next) if (k->m == m && ((struct fuse_in_header*)k->b)->unique == u) { if (!k->interrupted) { k->interrupted = 1; waiting++; } return; }
    pthread_mutex_unlock(&lock); usleep(2000); pthread_mutex_lock(&lock);
    answer(m, h->unique, EAGAIN, NULL, 0);   // not here yet (another worker has it): the kernel says it again, unless the call has ended
}
static int32_t is_killed(uint32_t tid) { int32_t k = 0; return tid != 0 && (read_thread(tid, NULL, NULL, NULL, &k) != 0 || k); }
static void unparked(struct parked** p, int32_t err) {
    struct parked* k = *p; *p = k->next; waiting -= k->interrupted; waits(k->m, -1);
    answer(k->m, ((struct fuse_in_header*)k->b)->unique, err, NULL, 0); put_mount(k->m); free(k);
}
static void killed_calls(void) {
    for (uint32_t i = 0; i < SLOTS; i++) if (calls[i] && calls[i]->interrupted && !calls[i]->answered && is_killed(calls[i]->tid)) give_up(calls[i], EINTR);
    for (struct parked** p = &parkedlist; *p; ) if ((*p)->interrupted && is_killed((*p)->tid)) unparked(p, EINTR); else p = &(*p)->next;
}
static void late_calls(void) {
    const int64_t t = now(); int32_t late = 0;
    for (uint32_t i = 0; i < SLOTS; i++) if (calls[i] && !calls[i]->answered && t - calls[i]->since > CALL_MS) { late++; give_up(calls[i], EIO); }
    if (late) say("storage: no answer from MediaProvider within %d s to %d calls", CALL_MS / 1000, late);
    for (struct parked** p = &parkedlist; *p; ) if (t - (*p)->since > SESSION_MS) unparked(p, ENOTCONN); else p = &(*p)->next;
    if (cur && !cur->ready && t - cur->since > CALL_MS) { say("storage: MediaProvider did not start the session"); shutdown(cur->fd, SHUT_RDWR); }
    for (int32_t i = 0; i < nprocs; i++) if (gone(procs[i].fd)) { close(procs[i].fd); procs[i--] = procs[--nprocs]; }
}

#define OWN_ID (1ull << 63)   // an own directory's place: OWN_ID | in obb; what is there is the mount over it
static void forgotten(struct mount* m, uint64_t id, uint64_t count) {
    struct node* n = id > PINS ? find_node(m, id) : NULL;
    if (n && (n->left -= count < n->left ? count : n->left) == 0) drop_node(n);
}
static struct handle* open_at(struct mount* m, uint64_t id) {
    for (uint32_t i = 0; i < BUCKETS; i++) for (struct handle* f = handles[i]; f; f = f->next) if (f->m == m && f->n && f->n->id == id) return f;
    return NULL;
}
static int32_t of_open_file(struct mount* m, uint64_t id, struct stat* st) {   // MediaProvider started anew, or the name is gone, and the file is still open
    for (uint32_t i = 0; i < BUCKETS; i++) for (struct handle* f = handles[i]; f; f = f->next)
        if (f->m == m && f->fd >= 0 && f->n && f->n->id == id) return fstat(f->fd, st);
    return -1;
}

// An open file's data, by the lower file's descriptor; called and left with the lock, not held for the file. 1: not here
static int32_t data(struct mount* m, struct handle* f, const struct fuse_in_header* h, const char* in, char* out) {
    const int32_t fd = f->fd; const uint64_t unique = h->unique; ssize_t k; const uint32_t op = h->opcode;
    if (fd < 0 || (op != FUSE_READ && op != FUSE_WRITE && op != FUSE_FSYNC && op != FUSE_FALLOCATE && op != FUSE_LSEEK)) return 1;
    f->refs++; pthread_mutex_unlock(&lock);
    if (op == FUSE_READ) {
        const struct fuse_read_in* r = (const void*)in; k = pread(fd, out, r->size < DATA_MAX ? r->size : DATA_MAX, (off_t)r->offset);
        answer(m, unique, k < 0 ? errno : 0, out, k < 0 ? 0 : (size_t)k);
    } else if (op == FUSE_WRITE) {
        const struct fuse_write_in* w = (const void*)in; k = pwrite(fd, w + 1, w->size, (off_t)w->offset); const int32_t e = errno;
        pthread_mutex_lock(&lock); if (k > 0 && f->n && cur && f->n->session == cur->gen) changed(m, f->n->far); pthread_mutex_unlock(&lock);
        struct fuse_write_out o = {.size = k < 0 ? 0 : (uint32_t)k}; answer(m, unique, k < 0 ? e : 0, &o, k < 0 ? 0 : sizeof o);
    } else if (op == FUSE_LSEEK) {
        const struct fuse_lseek_in* l = (const void*)in; struct fuse_lseek_out o = {(uint64_t)lseek(fd, (off_t)l->offset, (int32_t)l->whence)};   // (SEEK_DATA, SEEK_HOLE; pread and pwrite use no position)
        answer(m, unique, (int64_t)o.offset < 0 ? errno : 0, &o, (int64_t)o.offset < 0 ? 0 : sizeof o);
    } else {
        const struct fuse_fallocate_in* a = (const void*)in;
        k = op == FUSE_FALLOCATE ? fallocate(fd, (int32_t)a->mode, (off_t)a->offset, (off_t)a->length) : ((const struct fuse_fsync_in*)in)->fsync_flags & 1 ? fdatasync(fd) : fsync(fd);
        const int32_t e = k ? errno : 0;
        if (op == FUSE_FALLOCATE) { pthread_mutex_lock(&lock); if (f->n && cur && f->n->session == cur->gen) changed(m, f->n->far); pthread_mutex_unlock(&lock); }
        answer(m, unique, e, NULL, 0);
    }
    pthread_mutex_lock(&lock); put_handle(f);
    return 0;
}

// One request under the lock: its errno to answer now, 0: answered or under way
static int32_t request(struct mount* m, char* b, size_t n, char* out) {
    struct fuse_in_header* h = (void*)b; char* in = b + sizeof *h; const uint32_t op = h->opcode, tid = h->pid; const uint64_t id = h->nodeid, unique = h->unique;
    struct node* nd = NULL; struct handle* f = NULL; enum kind kind = PLAIN; int32_t who = 0; uint64_t far = 0, up2 = 0; char* name = NULL; int32_t pin = 0;
    const int32_t live = cur != NULL && cur->ready;
    uint64_t* fh = NULL;
    switch (op) {
        case FUSE_INIT: init(m, h, n); return 0;
        case FUSE_DESTROY: return 0;
        case FUSE_FORGET: forgotten(m, id, ((struct fuse_forget_in*)in)->nlookup); return 0;
        case FUSE_BATCH_FORGET: { struct fuse_forget_one* o = (void*)(in + sizeof(struct fuse_batch_forget_in)); for (uint32_t i = 0; i < ((struct fuse_batch_forget_in*)in)->count; i++) forgotten(m, o[i].nodeid, o[i].nlookup); return 0; }
        case FUSE_INTERRUPT: interrupted(m, h); return 0;
        case FUSE_IOCTL: {   // the world's descriptor filter asks what file an open one is
            const struct fuse_ioctl_in* i = (void*)in; if (i->cmd != STORAGE_FILE || i->out_size < sizeof(struct storage_file) || m->pid == 0) return ENOTTY;
            struct { struct fuse_ioctl_out o; struct storage_file f; } r = {0}; struct stat s;
            if ((f = find_handle(m, i->fh)) && is_lower(f) && !fstat(f->fd, &s)) r.f = (struct storage_file){s.st_dev, s.st_ino};
            answer(m, unique, 0, &r, sizeof r); return 0; }
        case FUSE_READ: case FUSE_WRITE: case FUSE_FSYNC: case FUSE_FALLOCATE: case FUSE_LSEEK: case FUSE_FLUSH: case FUSE_RELEASE: case FUSE_RELEASEDIR: case FUSE_READDIRPLUS: fh = (void*)in; break;
        case FUSE_GETATTR: if (((struct fuse_getattr_in*)in)->getattr_flags & FUSE_GETATTR_FH) fh = &((struct fuse_getattr_in*)in)->fh; break;
        case FUSE_SETATTR: if (((struct fuse_setattr_in*)in)->valid & FATTR_FH) fh = &((struct fuse_setattr_in*)in)->fh; break;
        case FUSE_LOOKUP: case FUSE_UNLINK: case FUSE_RMDIR: name = in; break;
        case FUSE_MKDIR: case FUSE_RENAME: name = in + 8; break;
        case FUSE_CREATE: case FUSE_RENAME2: name = in + 16; break;
        case FUSE_MKNOD: if (!S_ISREG(((struct fuse_mknod_in*)in)->mode)) return EPERM; name = in + sizeof(struct fuse_mknod_in); break;
        case FUSE_OPEN: case FUSE_OPENDIR: case FUSE_STATFS: case FUSE_ACCESS: break;
        default: return ENOSYS;
    }
    // where: the numbers above the mounts within, an own directory's place, a node
    if (id >= 1 && id <= PINS) { kind = pins[id - 1].kind; far = pins[id - 1].far; }
    else if (id & OWN_ID) {
        if (op == FUSE_GETATTR) { answer_attr(m, unique, id, VALID_S); return 0; }
        return op == FUSE_LOOKUP ? ENOENT : EACCES;
    } else if ((nd = find_node(m, id))) { kind = nd->kind; if (live && nd->session == cur->gen) far = nd->far; }
    if (fh) {
        if ((f = find_handle(m, *fh)) == NULL) return EBADF;
        if (!data(m, f, h, in, out)) return 0;
        const int32_t old = !live || f->session != cur->gen;
        if (op == FUSE_RELEASE || op == FUSE_RELEASEDIR) { *fh = f->far; const uint32_t uid = f->uid; drop_handle(f); f = NULL; if (old) { answer(m, unique, 0, NULL, 0); return 0; } h->uid = h->gid = uid; h->pid = 0; if (far == 0) far = 1; goto forward; }
        if (op == FUSE_FLUSH && old) { answer(m, unique, 0, NULL, 0); return 0; }
        if (old && op != FUSE_GETATTR && op != FUSE_SETATTR) return ENOTCONN;
        if (old && op == FUSE_SETATTR && f->fd >= 0 && (((struct fuse_setattr_in*)in)->valid & FATTR_SIZE) && ftruncate(f->fd, (off_t)((struct fuse_setattr_in*)in)->size)) return errno;
        if (!old) *fh = f->far;
    }
    struct stat st;
    if (nd && nd->stale && !f) far = 0;   // (ESTALE below: the kernel looks the name up again)
    if (far == 0 && nd && (op == FUSE_GETATTR || (op == FUSE_SETATTR && f)) && of_open_file(m, id, &st) == 0) {
        struct fuse_attr_out o = {.attr_valid = VALID_S, .attr = {.ino = st.st_ino, .size = (uint64_t)st.st_size, .blocks = (uint64_t)st.st_blocks, .atime = (uint64_t)st.st_atim.tv_sec, .mtime = (uint64_t)st.st_mtim.tv_sec, .ctime = (uint64_t)st.st_ctim.tv_sec,
            .atimensec = (uint32_t)st.st_atim.tv_nsec, .mtimensec = (uint32_t)st.st_mtim.tv_nsec, .ctimensec = (uint32_t)st.st_ctim.tv_nsec, .mode = S_IFREG | 0660, .nlink = 1, .uid = me, .gid = mygid, .blksize = (uint32_t)st.st_blksize}};
        answer(m, unique, 0, &o, sizeof o); return 0;
    }
    if (name) {
        if (op == FUSE_LOOKUP) {
            uint64_t there = (kind == DATA || kind == OBB) && is_own(m, name) ? OWN_ID | (uint64_t)(kind == OBB) : 0;
            if (there) for (char* p = m->names; strcmp(p, name); p += strlen(p) + 1) there += 2;
            if (!there && hidden(kind, name)) return ENOENT;
            pin = there ? 0 : pin_of(kind, name);
            if (there) { answer_entry(m, unique, there, VALID_S); return 0; }
            if (pin && (!live || far == 0)) { answer_entry(m, unique, (uint64_t)pin + 1, 0); return 0; }
        } else {
            if (hidden(kind, name) && !is_own(m, name)) return ENOENT;
            if ((op == FUSE_UNLINK || op == FUSE_RMDIR || op == FUSE_RENAME || op == FUSE_RENAME2) && fixed(m, kind, name)) return EBUSY;
        }
    }
    if (op == FUSE_GETATTR && id <= PINS && (!live || far == 0)) { answer_attr(m, unique, id, 0); return 0; }
    if (!may_wait(m)) return EAGAIN;
    if (!live) {   // MediaProvider starts (anew): the call waits, at most SESSION_MS
        struct parked* k = need(malloc(sizeof *k + n)), **p = &parkedlist; *k = (struct parked){.m = m, .since = now(), .tid = tid, .n = n}; memcpy(k->b, b, n); m->refs++; waits(m, 1);
        while (*p) p = &(*p)->next;
        *p = k; return 0;
    }
    if (far == 0) return id <= PINS ? ENOENT : ESTALE;
    if ((op == FUSE_OPEN || op == FUSE_OPENDIR || op == FUSE_CREATE) && !may_open(m)) return EMFILE;
    if (op == FUSE_RENAME || op == FUSE_RENAME2) {
        uint64_t* to = (void*)in; const char* z = name + strlen(name) + 1; enum kind k = PLAIN; uint64_t tofar = 0; struct node* t;
        if (*to >= 1 && *to <= PINS) { k = pins[*to - 1].kind; tofar = pins[*to - 1].far; } else if ((t = find_node(m, *to)) && t->session == cur->gen) { k = t->kind; tofar = t->far; }
        if (hidden(k, z) && !is_own(m, z)) return ENOENT;
        if (fixed(m, k, z)) return EBUSY;
        if (tofar == 0) return ESTALE;
        *to = up2 = tofar;
    }
    if (f) { h->uid = h->gid = f->uid; h->pid = 0; }
    else if ((who = caller(m, h)) != 0) {   // (the sandbox's bwrap itself, before there is a process of an app: it binds the mount)
        if (op == FUSE_GETATTR && id <= PINS) { answer_attr(m, unique, id, 0); return 0; }
        if (op == FUSE_LOOKUP && pin) { answer_entry(m, unique, (uint64_t)pin + 1, 0); return 0; }
        // a file handed to it open: looked at (fstat, fstatfs) with the right it was opened with; opened again (/proc/self/fd/N) with its own
        const struct handle* o = nd && (op == FUSE_GETATTR || op == FUSE_STATFS || (op == FUSE_OPEN && who == 1)) ? open_at(m, id) : NULL;
        if (o == NULL) return EACCES;
        if (op != FUSE_OPEN) h->uid = h->gid = o->uid;
        h->pid = 0;
    }
forward:;
    uint64_t u; struct call* c = new_call(&u);
    if (c == NULL) return EIO;
    c->unique = unique; c->op = op; c->uid = h->uid; c->tid = tid; c->id = id; c->m = m; m->refs++; waits(m, 1); c->n = nd; if (nd) nd->refs++;
    c->up = far; c->up2 = up2; if (up2) c->name2 = need(strdup(name + strlen(name) + 1));
    c->pin = op == FUSE_LOOKUP ? pin : 0; if (name) { c->name = need(strdup(name)); c->kind = child(kind, name); }
    if (op == FUSE_READDIRPLUS) c->kind = kind;
    c->cuts = op == FUSE_SETATTR || op == FUSE_WRITE || op == FUSE_FALLOCATE || (op == FUSE_OPEN && ((struct fuse_open_in*)in)->flags & O_TRUNC);
    h->unique = u; h->nodeid = far; send_far(b, n);
    return 0;
}
static void process(struct mount* m, char* b, size_t n, char* out) {   // without the lock
    const struct fuse_in_header* h = (const void*)b; const uint64_t unique = h->unique;
    pthread_mutex_lock(&lock);
    const int32_t err = m->alive ? request(m, b, n, out) : 0;
    pthread_mutex_unlock(&lock);
    if (err) answer(m, unique, err, NULL, 0);
}
static void listen_to(struct mount* m, int32_t on) { struct epoll_event e = {.events = on ? EPOLLIN : 0, .data.u32 = (uint32_t)m->slot}; if (m->alive) epoll_ctl(epfd, EPOLL_CTL_MOD, m->dev, &e); }
static void* worker(void* p) {
    (void)p; char* b = need(aligned_alloc(4096, 2 * MSG_MAX)), *out = need(aligned_alloc(4096, 2 * MSG_MAX));
    for (;;) {
        struct epoll_event e; if (epoll_wait(epfd, &e, 1, -1) != 1) continue;
        pthread_mutex_lock(&lock); struct mount* m = mounts[e.data.u32]; 
        if (m) { m->refs++; if (++m->busy >= APP_WORKERS) listen_to(m, 0); }
        pthread_mutex_unlock(&lock); if (m == NULL) continue;
        for (int32_t i = 0; i < APP_TURN; i++) {
            const ssize_t n = read(m->dev, b, 2 * MSG_MAX);
            if (n >= (ssize_t)sizeof(struct fuse_in_header)) { process(m, b, (size_t)n, out); continue; }
            if (n < 0 && (errno == EINTR || errno == ENOENT)) continue;
            if (n < 0 && errno == EAGAIN) break;
            pthread_mutex_lock(&lock); if (n >= 0 || errno != ENODEV) say("storage: a mount's request: %s", n < 0 ? strerror(errno) : "too short"); unmounted(m); pthread_mutex_unlock(&lock); break;
        }
        pthread_mutex_lock(&lock); if (m->busy-- == APP_WORKERS) listen_to(m, 1); put_mount(m); pthread_mutex_unlock(&lock);
    }
    return NULL;
}

// --- the messages; under the lock. Whether the connection stays
static int32_t message(int32_t client, char* b, size_t n, int32_t fd) {
    struct storage_message* q = (void*)b; char* names = b + sizeof *q; const size_t len = n - sizeof *q; pthread_t t; int32_t err = 0;
    if (len && names[len - 1]) { err = EINVAL; goto out; }
    if (q->what == STORAGE_SESSION && fd >= 0 && len && len <= sizeof volume) {
        struct session* s = need(calloc(1, sizeof *s));
        if (cur) shutdown(cur->fd, SHUT_RDWR);
        while (cur) { pthread_mutex_unlock(&lock); usleep(1000); pthread_mutex_lock(&lock); }
        *s = (struct session){.fd = fd, .wake = eventfd(0, EFD_CLOEXEC | EFD_NONBLOCK), .client = client, .gen = ++gens, .since = now()}; s->last = &s->first;
        strcpy(volume, names); cur = s;
        struct { struct fuse_in_header h; struct init_in i; } r = {{.len = sizeof r, .opcode = FUSE_INIT},
            {.major = 7, .minor = 39, .flags = FUSE_ASYNC_READ | FUSE_ATOMIC_O_TRUNC | FUSE_DO_READDIRPLUS | FUSE_PARALLEL_DIROPS | F_INIT_EXT, .flags2 = F2_ANDROID_PASSTHROUGH}};
        struct call* c = new_call(&r.h.unique); if (c) { c->op = FUSE_INIT; c->answered = 1; send_far(&r, sizeof r); }
        if (pthread_create(&t, NULL, session_thread, s)) need(NULL);
        pthread_detach(t); return 1;
    }
    if (q->what == STORAGE_MOUNT && fd >= 0) {
        int32_t i = 0; while (i < MOUNTS && mounts[i]) i++;
        if (i == MOUNTS) { err = EMFILE; goto out; }
        struct ucred of = {0}; socklen_t z = sizeof of; getsockopt(client, SOL_SOCKET, SO_PEERCRED, &of, &z);   // storagemount, which becomes the sandbox's bwrap
        struct stat own, its; char ns[40]; snprintf(ns, sizeof ns, "/proc/%d/ns/pid", of.pid);   // 0: of another pid namespace (a shell started outside the world)
        if (of.pid && (stat("/proc/self/ns/pid", &own) || stat(ns, &its) || own.st_ino != its.st_ino)) of.pid = 0;
        struct mount* m = need(calloc(1, sizeof *m)); fcntl(fd, F_SETFL, O_RDWR | O_NONBLOCK);
        *m = (struct mount){.dev = fd, .refs = 1, .alive = 1, .slot = i, .pid = of.pid, .pidfd = of.pid ? (int32_t)syscall(SYS_pidfd_open, of.pid, 0) : -1, .uid = q->uid, .names = need(malloc(len + 1)), .namelen = len}; memcpy(m->names, names, len);
        mounts[i] = m; fd = -1; struct epoll_event e = {.events = EPOLLIN, .data.u32 = (uint32_t)i};
        if (epoll_ctl(epfd, EPOLL_CTL_ADD, m->dev, &e)) { err = errno; unmounted(m); }
        goto out;
    }
    if ((q->what == STORAGE_PROCESS || q->what == STORAGE_RECEIVER) && q->pid > 0) {
        if (fd < 0) fd = (int32_t)syscall(SYS_pidfd_open, q->pid, 0);
        if (fd < 0) { err = errno; goto out; }
        // the number may be another process' by now: the pidfd holds the one that has it, whose own number tells
        int32_t tgid; uint32_t inner = 0;
        if (len && (read_thread((uint32_t)q->pid, &tgid, NULL, &inner, NULL) || tgid != q->pid || inner != (uint32_t)strtoul(names, NULL, 10) || gone(fd))) { err = ESRCH; goto out; }
        int32_t i = 0; while (i < nprocs && procs[i].pid != q->pid) i++;
        if (i == (int32_t)(sizeof procs / sizeof procs[0])) { err = EMFILE; goto out; }
        if (i == nprocs) nprocs++; else close(procs[i].fd);
        procs[i] = (struct process){q->pid, fd, q->uid, q->what == STORAGE_RECEIVER}; fd = -1; goto out;
    }
    if (q->what == STORAGE_STATE) {
        int32_t nc = 0, np = 0, nm = 0, nn = 0, nh = 0; char x[256];
        for (uint32_t i = 0; i < SLOTS; i++) nc += calls[i] != NULL;
        for (struct parked* k = parkedlist; k; k = k->next) np++;
        for (int32_t i = 0; i < MOUNTS; i++) nm += mounts[i] != NULL;
        for (uint32_t i = 0; i < BUCKETS; i++) { for (struct node* k = nodes[i]; k; k = k->next) nn++; for (struct handle* k = handles[i]; k; k = k->next) nh++; }
        snprintf(x, sizeof x, "session %d calls %d waiting %d interrupted %d mounts %d nodes %d files %d processes %d", cur ? cur->ready : -1, nc, np, waiting, nm, nn, nh, nprocs);
        tell(client, 0, x); if (fd >= 0) close(fd); return 1;
    }
    err = EINVAL;
out:
    if (fd >= 0) close(fd);
    tell(client, err, err ? strerror(err) : ""); return 1;
}
// --- the apps stopped for the machine's sleep: the main thread's alone, without the lock but for the mounts
static struct { int32_t client, told, still; int64_t since; } hold = {.client = -1};
static struct { int32_t pid, fd; } held[4096]; static int32_t nheld;
static int32_t read_stat(const char* path, int32_t* parent) {   // the state's letter; 0: gone
    char b[512]; const int32_t fd = open(path, O_RDONLY | O_CLOEXEC); if (fd < 0) return 0;
    const ssize_t n = read(fd, b, sizeof b - 1); close(fd); if (n <= 0) return 0;
    b[n] = 0; const char* e = strrchr(b, ')'); if (!e || !e[1] || !e[2]) return 0;
    if (parent) *parent = atoi(e + 3);
    return e[2];
}
static int32_t rests(int32_t state) { return state == 0 || strchr("TtZX", state) != NULL; }
static int32_t threads_rest(int32_t pid) {
    char p[64]; snprintf(p, sizeof p, "/proc/%d/task", pid); DIR* d = opendir(p); int32_t r = 1; if (!d) return 1;
    for (struct dirent* e; r && (e = readdir(d)); ) if (e->d_name[0] != '.') { snprintf(p, sizeof p, "/proc/%d/task/%.16s/stat", pid, e->d_name); r = rests(read_stat(p, NULL)); }
    closedir(d); return r;
}
static int32_t by_pid(const void* a, const void* b) { return *(const int32_t*)a - *(const int32_t*)b; }
// Stops what runs below the sandboxes' bwraps, which themselves go on: they end with the broker. What was stopped before (a debugger's) is not ours
// to continue. 1: nothing was left to stop, and no thread is on its way
static int32_t stop_apps(void) {
    static struct seen { int32_t pid, parent, state, app; } all[32768]; static int32_t roots[MOUNTS]; int32_t n = 0, nroots = 0, rest = 1; char p[64];
    pthread_mutex_lock(&lock);
    for (int32_t i = 0; i < MOUNTS; i++) if (mounts[i] && mounts[i]->alive && mounts[i]->uid != STORAGE_BY_PROCESS && mounts[i]->pidfd >= 0 && !gone(mounts[i]->pidfd)) roots[nroots++] = mounts[i]->pid;
    pthread_mutex_unlock(&lock);
    DIR* d = opendir("/proc"); if (!d) return 0;
    for (struct dirent* e; n < (int32_t)(sizeof all / sizeof all[0]) && (e = readdir(d)); ) if (e->d_name[0] >= '1' && e->d_name[0] <= '9') {
        snprintf(p, sizeof p, "/proc/%.16s/stat", e->d_name); all[n] = (struct seen){.pid = atoi(e->d_name)}; if ((all[n].state = read_stat(p, &all[n].parent))) n++;
    }
    closedir(d); qsort(all, (size_t)n, sizeof all[0], by_pid);
    for (int32_t i = 0; i < n; i++) {
        const struct seen* s = &all[i];
        for (int32_t k = 0; s && !all[i].app && k < 64; k++) {
            for (int32_t r = 0; r < nroots; r++) all[i].app |= s->parent == roots[r];
            s = bsearch(&s->parent, all, (size_t)n, sizeof all[0], by_pid);
        }
        if (!all[i].app) continue;
        if (rests(all[i].state)) { rest &= threads_rest(all[i].pid); continue; }
        rest = 0; int32_t h = 0, up; while (h < nheld && held[h].pid != all[i].pid) h++;
        if (h < nheld && !gone(held[h].fd)) continue;   // on its way, or continued by its own kind: not again
        if (h == (int32_t)(sizeof held / sizeof held[0])) continue;
        const int32_t fd = (int32_t)syscall(SYS_pidfd_open, all[i].pid, 0); if (fd < 0) continue;
        snprintf(p, sizeof p, "/proc/%d/stat", all[i].pid);   // the number may be another process' by now
        if (!read_stat(p, &up) || up != all[i].parent || syscall(SYS_pidfd_send_signal, fd, SIGSTOP, NULL, 0)) { close(fd); continue; }
        if (h < nheld) close(held[h].fd); else nheld++;
        held[h].pid = all[i].pid; held[h].fd = fd;
    }
    return rest;
}
static void continue_apps(const char* why) {
    if (hold.client < 0) return;
    for (int32_t i = 0; i < nheld; i++) { syscall(SYS_pidfd_send_signal, held[i].fd, SIGCONT, NULL, 0); close(held[i].fd); }
    say("storage: %d processes of apps go on after %lld ms: %s", nheld, (long long)(now() - hold.since), why); nheld = 0; hold.client = -1;
}
static void hold_apps(void) {   // each round of the main thread: also what starts meanwhile
    if (hold.client < 0) return;
    const int64_t t = now() - hold.since; if (t > STORAGE_HOLD_MS) { continue_apps("the time is up"); return; }
    hold.still = stop_apps() ? hold.still + 1 : 0;   // twice: a process may have been forked behind the first look
    if (hold.told || (hold.still < 2 && t < HOLD_READY_MS)) return;
    int32_t calls_left = 0; pthread_mutex_lock(&lock); calls_left = nwaits; pthread_mutex_unlock(&lock);   // MediaProvider's own at its mount, then
    if (calls_left && t < HOLD_READY_MS) return;
    char x[128]; snprintf(x, sizeof x, "%d processes stopped, %d calls left, %lld ms", nheld, calls_left, (long long)(now() - hold.since));
    hold.told = 1; tell(hold.client, hold.still < 2 || calls_left ? EBUSY : 0, x);
}

static void serve(int32_t l, int32_t ping) {   // the main thread: the socket, the time, the watcher's question
    static struct pollfd f[66]; int32_t n = 2; int64_t second = 0; char* b = need(malloc(65536)); pthread_t t;
    f[0] = (struct pollfd){l, POLLIN, 0}; f[1] = (struct pollfd){ping, POLLIN, 0};
    for (int32_t i = 0; i < WORKERS; i++) if (pthread_create(&t, NULL, worker, NULL)) need(NULL);
    for (;;) {
        f[0].events = n < 66 ? POLLIN : 0;
        poll(f, (nfds_t)n, hold.client >= 0 && !hold.told ? 5 : waiting ? 20 : 250);
        pthread_mutex_lock(&lock);
        if (waiting) killed_calls();
        if (now() - second >= 1000) { second = now(); late_calls(); }
        if (f[1].revents) { char c; if (read(ping, &c, 1) == 1) (void)!write(ping, &c, 1); }
        for (int32_t i = 2; i < n; i++) if (f[i].revents) {
            struct iovec v = {b, 65536}; char ctl[CMSG_SPACE(sizeof(int32_t))]; int32_t fd = -1, keep = 0;
            struct msghdr m = {.msg_iov = &v, .msg_iovlen = 1, .msg_control = ctl, .msg_controllen = sizeof ctl};
            const ssize_t k = recvmsg(f[i].fd, &m, MSG_CMSG_CLOEXEC | MSG_DONTWAIT); struct cmsghdr* h;
            if (k > 0 && (h = CMSG_FIRSTHDR(&m)) && h->cmsg_type == SCM_RIGHTS) memcpy(&fd, CMSG_DATA(h), sizeof fd);
            if (k == sizeof(struct storage_message) && ((struct storage_message*)b)->what == STORAGE_HOLD && fd < 0) {
                if (hold.client >= 0) tell(f[i].fd, EALREADY, "held"); else { hold.client = f[i].fd; hold.told = hold.still = 0; hold.since = now(); }
                continue;
            }
            if (k >= (ssize_t)sizeof(struct storage_message) && !(m.msg_flags & MSG_TRUNC)) keep = message(f[i].fd, b, (size_t)k, fd); else if (fd >= 0) close(fd);
            if (keep) continue;
            if (cur && cur->client == f[i].fd) { shutdown(cur->fd, SHUT_RDWR); cur->client = -1; }   // the broker unmounts: its session ends
            if (hold.client == f[i].fd) continue_apps("the machine is awake, or the broker has ended");
            close(f[i].fd); f[i--] = f[--n];
        }
        if (f[0].revents) { const int32_t c = accept4(l, NULL, NULL, SOCK_CLOEXEC); if (c >= 0) f[n++] = (struct pollfd){c, POLLIN, 0}; }
        pthread_mutex_unlock(&lock);
        hold_apps();
    }
}

static int32_t is_stopped(pid_t p) {
    char f[32], b[512]; snprintf(f, sizeof f, "/proc/%d/stat", p); const int32_t fd = open(f, O_RDONLY | O_CLOEXEC); if (fd < 0) return 0;
    const ssize_t n = read(fd, b, sizeof b - 1); close(fd); if (n <= 0) return 0;
    b[n] = 0; const char* e = strrchr(b, ')'); return e && (e[2] == 'T' || e[2] == 't');
}
int32_t main(int32_t argc, char** argv) {
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    if (argc != 2 || strlen(argv[1]) >= sizeof a.sun_path) { say("usage: storage SOCK"); return 2; }
    signal(SIGPIPE, SIG_IGN); strcpy(a.sun_path, argv[1]); unlink(argv[1]); umask(0077);
    const int32_t l = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    if (l < 0 || bind(l, (void*)&a, sizeof a) || listen(l, 64)) { say("storage: %s: %s", argv[1], strerror(errno)); return 1; }
    int32_t s[2]; if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, s)) return 1;
    const pid_t self = getpid(), p = fork();
    if (p < 0) return 1;
    if (p == 0) {
        prctl(PR_SET_PDEATHSIG, SIGKILL); if (getppid() != self) _exit(1);
        setsid();   // no signal to a terminal's job stops both
        close(s[0]); me = getuid(); mygid = getgid(); epfd = epoll_create1(EPOLL_CLOEXEC); struct rlimit r; getrlimit(RLIMIT_NOFILE, &r); maxfiles = (int32_t)(r.rlim_cur < 1 << 20 ? r.rlim_cur : 1 << 20) / 4 * 3; serve(l, s[1]);
    }
    close(s[1]); close(l);
    for (int64_t last = now(), asked = 0;;) {
        int32_t st; char c = 0;
        if (waitpid(p, &st, WNOHANG) == p) { say("storage: ended (%s %d)", WIFSIGNALED(st) ? "signal" : "exit", WIFSIGNALED(st) ? WTERMSIG(st) : WEXITSTATUS(st)); return 1; }
        if (now() - asked >= 1000) { asked = now(); (void)!send(s[0], &c, 1, MSG_NOSIGNAL | MSG_DONTWAIT); }
        struct pollfd f = {s[0], POLLIN, 0}; if (poll(&f, 1, 500) > 0) { if (read(s[0], &c, 1) == 1) last = now(); else usleep(100000); }
        const int64_t quiet = now() - last;
        if (quiet > DEAF_MS || (quiet > STOPPED_MS && is_stopped(p))) { say("storage: %s for %d s: ended, so that no call waits for ever", is_stopped(p) ? "stopped" : "no answer", (int32_t)(quiet / 1000)); kill(p, SIGKILL); }
    }
}

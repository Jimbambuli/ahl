/* The Android uid of a process where no user namespace maps it (libahl_d_ids, components/device.sh): LD_PRELOADed in the processes of the
 * device world that run under the desktop user's own uid: the broker and what ahl world starts
 * (bwrap maps the native services'). AHL_UID is the uid. As in a user namespace with that one uid, it stands for the kernel's: in getuid() and
 * its like, in the owner of a file by its path, in a socket peer's credentials, and in a change of owner back to the kernel's. Only the
 * kernel's own uid and gid are translated, others stay. The desktop user's uid may be any, also one that Android gives an app.
 * Not translated: fstat, by which the C library compares the property area's owner with the kernel's uid. A compatibility view, no
 * security boundary; a caller's identity is its RPC session's. Without AHL_UID everything is the C library's.
 * And malloc() leaves errno alone (prctl), as in the sandboxes of apps, services and the shell, whose filter does it (rust/world filter.rs). */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdlib.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/types.h>
#include <unistd.h>

static int64_t android_id = -1;   /* AHL_UID, uid and gid; -1: none */
static uid_t kernel_uid;
static gid_t kernel_gid;

/* The functions behind these (libahl_d_prio's path views, libahl_d_owner, the C library), resolved at load: dlsym at a call takes the linker's lock (jni/prio_device.c) */
static struct {
    int (*stat)(const char *, struct stat *);
    int (*lstat)(const char *, struct stat *);
    int (*fstatat)(int, const char *, struct stat *, int);
    int (*statx)(int, const char *, int, unsigned int, struct statx *);
    int (*chown)(const char *, uid_t, gid_t);
    int (*lchown)(const char *, uid_t, gid_t);
    int (*fchown)(int, uid_t, gid_t);
    int (*fchownat)(int, const char *, uid_t, gid_t, int);
    int (*getsockopt)(int, int, int, void *, socklen_t *);
    ssize_t (*recvmsg)(int, struct msghdr *, int);
} next;
static int32_t resolved;

static void resolve_next(void) {
    next.stat = (int (*)(const char *, struct stat *))dlsym(RTLD_NEXT, "stat");
    next.lstat = (int (*)(const char *, struct stat *))dlsym(RTLD_NEXT, "lstat");
    next.fstatat = (int (*)(int, const char *, struct stat *, int))dlsym(RTLD_NEXT, "fstatat");
    next.statx = (int (*)(int, const char *, int, unsigned int, struct statx *))dlsym(RTLD_NEXT, "statx");
    next.chown = (int (*)(const char *, uid_t, gid_t))dlsym(RTLD_NEXT, "chown");
    next.lchown = (int (*)(const char *, uid_t, gid_t))dlsym(RTLD_NEXT, "lchown");
    next.fchown = (int (*)(int, uid_t, gid_t))dlsym(RTLD_NEXT, "fchown");
    next.fchownat = (int (*)(int, const char *, uid_t, gid_t, int))dlsym(RTLD_NEXT, "fchownat");
    next.getsockopt = (int (*)(int, int, int, void *, socklen_t *))dlsym(RTLD_NEXT, "getsockopt");
    next.recvmsg = (ssize_t (*)(int, struct msghdr *, int))dlsym(RTLD_NEXT, "recvmsg");
    __atomic_store_n(&resolved, 1, __ATOMIC_RELEASE);
}
#define NEXT(f) (__atomic_load_n(&resolved, __ATOMIC_ACQUIRE) != 0 ? next.f : (resolve_next(), next.f))

__attribute__((constructor)) static void init(void) {
    if (__atomic_load_n(&resolved, __ATOMIC_ACQUIRE) == 0) resolve_next();
    kernel_uid = (uid_t)syscall(SYS_getuid);
    kernel_gid = (gid_t)syscall(SYS_getgid);
    const char *v = getenv("AHL_UID");
    if (v != NULL && *v >= '0' && *v <= '9') android_id = (int64_t)strtoul(v, NULL, 10);
    if (getenv("AHL_PRELOAD_ONCE") != NULL) unsetenv("AHL_UID");   /* the broker's own, as its LD_PRELOAD (jni/prio_device.c) */
}

/* from the kernel to Android */
static uid_t uid_in(uid_t u) { return android_id >= 0 && u == kernel_uid ? (uid_t)android_id : u; }
static gid_t gid_in(gid_t g) { return android_id >= 0 && g == kernel_gid ? (gid_t)android_id : g; }
/* and back; -1 (unchanged) is no id */
static uid_t uid_out(uid_t u) { return android_id >= 0 && u == (uid_t)android_id ? kernel_uid : u; }
static gid_t gid_out(gid_t g) { return android_id >= 0 && g == (gid_t)android_id ? kernel_gid : g; }

uid_t getuid(void) { return uid_in((uid_t)syscall(SYS_getuid)); }
uid_t geteuid(void) { return uid_in((uid_t)syscall(SYS_geteuid)); }
gid_t getgid(void) { return gid_in((gid_t)syscall(SYS_getgid)); }
gid_t getegid(void) { return gid_in((gid_t)syscall(SYS_getegid)); }

static int owner_in(int r, struct stat *b) {
    if (r == 0) { b->st_uid = uid_in(b->st_uid); b->st_gid = gid_in(b->st_gid); }
    return r;
}
int stat(const char *p, struct stat *b) { return owner_in(NEXT(stat)(p, b), b); }
int stat64(const char *p, struct stat64 *b) { return stat(p, (struct stat *)b); }
int lstat(const char *p, struct stat *b) { return owner_in(NEXT(lstat)(p, b), b); }
int lstat64(const char *p, struct stat64 *b) { return lstat(p, (struct stat *)b); }
int fstatat(int d, const char *p, struct stat *b, int f) { return owner_in(NEXT(fstatat)(d, p, b, f), b); }
int fstatat64(int d, const char *p, struct stat64 *b, int f) { return fstatat(d, p, (struct stat *)b, f); }
int statx(int d, const char *p, int f, unsigned int mask, struct statx *b) {
    const int r = NEXT(statx)(d, p, f, mask, b);
    if (r == 0) { b->stx_uid = uid_in(b->stx_uid); b->stx_gid = gid_in(b->stx_gid); }
    return r;
}

int chown(const char *p, uid_t u, gid_t g) { return NEXT(chown)(p, uid_out(u), gid_out(g)); }
int lchown(const char *p, uid_t u, gid_t g) { return NEXT(lchown)(p, uid_out(u), gid_out(g)); }
int fchown(int fd, uid_t u, gid_t g) { return NEXT(fchown)(fd, uid_out(u), gid_out(g)); }
int fchownat(int d, const char *p, uid_t u, gid_t g, int f) { return NEXT(fchownat)(d, p, uid_out(u), gid_out(g), f); }

static void peer_in(struct ucred *c) { c->uid = uid_in(c->uid); c->gid = gid_in(c->gid); }
int getsockopt(int fd, int level, int name, void *value, socklen_t *len) {
    const int r = NEXT(getsockopt)(fd, level, name, value, len);
    if (r == 0 && level == SOL_SOCKET && name == SO_PEERCRED && *len >= sizeof(struct ucred)) peer_in((struct ucred *)value);
    return r;
}
ssize_t recvmsg(int fd, struct msghdr *m, int flags) {
    const ssize_t r = NEXT(recvmsg)(fd, m, flags);
    if (r < 0 || android_id < 0 || m->msg_controllen == 0) return r;
    for (struct cmsghdr *c = CMSG_FIRSTHDR(m); c != NULL; c = CMSG_NXTHDR(m, c))
        if (c->cmsg_level == SOL_SOCKET && c->cmsg_type == SCM_CREDENTIALS && c->cmsg_len >= CMSG_LEN(sizeof(struct ucred)))
            peer_in((struct ucred *)CMSG_DATA(c));
    return r;
}

/* Scudo's malloc() names its memory. A kernel without such names (CONFIG_ANON_VMA_NAME) answers EINVAL, which stayed in the caller's errno; every device's kernel has them.
 * The C library's prctl is this call and nothing else; dlsym here would wait for the linker's lock with one of Scudo's held. */
int prctl(int op, ...) {
    va_list l;
    va_start(l, op);
    unsigned long a[4];
    for (int32_t i = 0; i < 4; i++) a[i] = va_arg(l, unsigned long);
    va_end(l);
    const int before = errno;
    const int r = (int)syscall(SYS_prctl, op, a[0], a[1], a[2], a[3]);
    if (op != PR_SET_VMA || r == 0 || errno != EINVAL) return r;
    errno = before;
    return 0;
}

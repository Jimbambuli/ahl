/* The shared storage by path (LD_PRELOAD after libahl_d_appzygote, before libahl_d_path): a device's kernel sends these
 * calls over its FUSE mount to MediaProvider's daemon; here they go to the broker's ahl.storage, which puts the caller's
 * uid and pid from its session into the FUSE requests, so MediaProvider decides. Compatibility, not a boundary.
 * Local stays what the sandbox has itself (Android, the own Android/data|obb/PKG binds, as vold's on a device); the
 * system's packages (AHL_MNT_USER) route vold's /mnt/user/USER/emulated instead. A forked child without exec gets ENOENT.
 * Its stable AIDL (version 2) by hand over libbinder_ndk. */
#define _GNU_SOURCE
#include <android/binder_ibinder.h>
#include <android/binder_parcel.h>
#include <android/binder_status.h>
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/statfs.h>
#include <sys/statvfs.h>
#include <sys/syscall.h>
#include <sys/sysmacros.h>
#include <sys/time.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>
#include <utime.h>

/* resolved while single-threaded (at load, or at a call from an earlier library's constructor), never later: dlsym takes the linker's lock */
static struct {
    int (*open)(const char*, int, ...);
    int (*openat)(int, const char*, int, ...);
    int (*open_2)(const char*, int);
    int (*openat_2)(int, const char*, int);
    FILE* (*fopen)(const char*, const char*);
    int (*stat)(const char*, struct stat*);
    int (*lstat)(const char*, struct stat*);
    int (*fstatat)(int, const char*, struct stat*, int);
    int (*statx)(int, const char*, int, unsigned, struct statx*);
    int (*access)(const char*, int);
    int (*faccessat)(int, const char*, int, int);
    DIR* (*opendir)(const char*);
    struct dirent* (*readdir)(DIR*);
    int (*readdir_r)(DIR*, struct dirent*, struct dirent**);
    int (*closedir)(DIR*);
    void (*rewinddir)(DIR*);
    long (*telldir)(DIR*);
    void (*seekdir)(DIR*, long);
    int (*dirfd)(DIR*);
    int (*scandir)(const char*, struct dirent***, int (*)(const struct dirent*), int (*)(const struct dirent**, const struct dirent**));
    int (*mkdir)(const char*, mode_t);
    int (*chown)(const char*, uid_t, gid_t);
    int (*lchown)(const char*, uid_t, gid_t);
    int (*mkdirat)(int, const char*, mode_t);
    int (*unlink)(const char*);
    int (*unlinkat)(int, const char*, int);
    int (*rmdir)(const char*);
    int (*remove)(const char*);
    int (*rename)(const char*, const char*);
    int (*renameat)(int, const char*, int, const char*);
    int (*renameat2)(int, const char*, int, const char*, unsigned);
    char* (*realpath)(const char*, char*);
    int (*statfs)(const char*, struct statfs*);
    int (*statvfs)(const char*, struct statvfs*);
    int (*truncate)(const char*, off_t);
    int (*utimes)(const char*, const struct timeval*);
    int (*lutimes)(const char*, const struct timeval*);
    int (*utime)(const char*, const struct utimbuf*);
    int (*utimensat)(int, const char*, const struct timespec*, int);
    int (*chmod)(const char*, mode_t);
    int (*fchmodat)(int, const char*, mode_t, int);
    ssize_t (*readlink)(const char*, char*, size_t);
    ssize_t (*readlinkat)(int, const char*, char*, size_t);
    DIR* (*fdopendir)(int);
    int (*close)(int);
    int (*fdsan_close)(int, uint64_t);
    int (*dup)(int);
    int (*dup2)(int, int);
    int (*dup3)(int, int, int);
    int (*fcntl)(int, int, ...);
    int (*fstat)(int, struct stat*);
    int (*chdir)(const char*);
    int (*fchdir)(int);
    char* (*getcwd)(char*, size_t);
    AIBinder* (*check_service)(const char*);   /* libbinder_ndk's platform API, not in the NDK's stubs */
} next;
static int32_t resolved;
static int32_t loaded;     /* the constructor ran: before it, libbinder's constructors may not have either */
static int32_t mnt_user;   /* the system's packages: /mnt/user/USER/emulated */
static int32_t zygote;     /* the zygote: its forks are app processes with sessions of their own */
static int32_t forked;     /* a child forked without exec: its parent's session */
static int32_t android;    /* the volume's Android itself is the sandbox's (a device's shell: vold's bind of Android/data and obb) */
static int32_t volume_android(void);

#define R(f) next.f = dlsym(RTLD_NEXT, #f)
static void resolve_next(void) {
    R(open); R(openat); next.open_2 = dlsym(RTLD_NEXT, "__open_2"); next.openat_2 = dlsym(RTLD_NEXT, "__openat_2"); R(fopen);
    R(stat); R(lstat); R(fstatat); R(statx); R(access); R(faccessat);
    R(opendir); R(readdir); R(readdir_r); R(closedir); R(rewinddir); R(telldir); R(seekdir); R(dirfd); R(scandir);
    R(mkdir); R(chown); R(lchown); R(mkdirat); R(unlink); R(unlinkat); R(rmdir); R(remove); R(rename); R(renameat); R(renameat2); R(realpath);
    R(statfs); R(statvfs); R(truncate); R(utimes); R(lutimes); R(utime); R(utimensat); R(chmod); R(fchmodat); R(readlink); R(readlinkat);
    R(fdopendir); R(close); next.fdsan_close = dlsym(RTLD_NEXT, "android_fdsan_close_with_tag"); R(dup); R(dup2); R(dup3); R(fcntl);
    R(fstat); R(chdir); R(fchdir); R(getcwd);
    next.check_service = (AIBinder * (*)(const char*))dlsym(RTLD_DEFAULT, "AServiceManager_checkService");
    __atomic_store_n(&resolved, 1, __ATOMIC_RELEASE);
}
#define NEXT(f) (__atomic_load_n(&resolved, __ATOMIC_ACQUIRE) != 0 ? next.f : (resolve_next(), next.f))
/* before the constructor, the descriptor calls go to the kernel: an earlier preload's constructor may call them in a vfork
 * child, where dlsym waits for the linker's lock its parent holds */
#define EARLY (__atomic_load_n(&resolved, __ATOMIC_ACQUIRE) == 0)

static void after_fork(void) {
    if (zygote) zygote = 0;   /* an app process: specialized, it connects its own session */
    else forked = 1;
}

__attribute__((constructor)) static void load(void) {
    if (__atomic_load_n(&resolved, __ATOMIC_ACQUIRE) == 0) resolve_next();
    mnt_user = getenv("AHL_MNT_USER") != NULL;
    char b[4096];
    const int32_t fd = (int32_t)syscall(SYS_openat, AT_FDCWD, "/proc/self/cmdline", O_RDONLY | O_CLOEXEC);
    if (fd >= 0) {
        const ssize_t n = read(fd, b, sizeof(b) - 1);
        close(fd);
        for (ssize_t i = 0; n > 0 && i < n; i += (ssize_t)strlen(b + i) + 1) {
            b[n] = '\0';
            if (strcmp(b + i, "--zygote") == 0) zygote = 1;
        }
    }
    android = volume_android();
    pthread_atfork(NULL, NULL, after_fork);
    __atomic_store_n(&loaded, 1, __ATOMIC_RELEASE);
}

/* --- paths */

/* p (absolute) without "//", "." and ".." into n (PATH_MAX): its length, or -1 */
static int32_t normal(const char* p, char* n) {
    size_t l = 0;
    n[0] = '/';
    while (*p != '\0') {
        while (*p == '/') p++;
        const char* s = p;
        while (*p != '\0' && *p != '/') p++;
        const size_t k = (size_t)(p - s);
        if (k == 0 || (k == 1 && s[0] == '.')) continue;
        if (k == 2 && s[0] == '.' && s[1] == '.') { while (l > 0 && n[l] != '/') l--; continue; }
        if (l + 1 + k + 1 > PATH_MAX) return -1;
        n[l++] = '/';
        memcpy(n + l, s, k);
        l += k;
        n[l] = '\0';
    }
    if (l == 0) { n[0] = '/'; n[1] = '\0'; return 1; }
    n[l] = '\0';
    return (int32_t)l;
}

static int32_t starts(const char* p, const char* a, size_t l) { return strncmp(p, a, l) == 0 && (p[l] == '\0' || p[l] == '/'); }

#define ROOT "/storage/emulated"
#define V0 ROOT "/0"
static const char* const aliases[] = {V0, "/sdcard", "/storage/self/primary"};

/* an app's skeleton is on the file system of V0; the volume's Android, bound or linked in, is not */
static int32_t volume_android(void) {
    struct stat v, a;
    return syscall(SYS_newfstatat, AT_FDCWD, V0, &v, AT_SYMLINK_NOFOLLOW) == 0
        && syscall(SYS_newfstatat, AT_FDCWD, V0 "/Android/data", &a, 0) == 0 && a.st_dev != v.st_dev;
}

/* what the sandbox has itself under V0; Android/media and the rest are FUSE on a device, the daemon's */
static int32_t local(const char* rest) {
    if (!starts(rest, "/Android", 8)) return 0;
    const char* t = rest + 8;
    size_t k = 0;
    if (*t != '\0') {
        t++;
        k = starts(t, "data", 4) ? 4 : starts(t, "obb", 3) ? 3 : 0;
        if (k == 0) return 0;
        if (android) return 1;
        if (t[k] == '\0') return 0;
        k += 1 + strcspn(t + k + 1, "/");
    }
    char own[PATH_MAX];
    if (snprintf(own, sizeof(own), V0 "/Android%s%.*s", k > 0 ? "/" : "", (int)k, t) >= (int)sizeof(own)) return 0;
    struct stat s;
    return syscall(SYS_newfstatat, AT_FDCWD, own, &s, AT_SYMLINK_NOFOLLOW) == 0;
}

static int32_t based(int d, char* name);   /* the name of the directory a relative path is in (below), 0: the kernel's */

/* 1: ahl.storage's path in s; 0: the kernel's as given; 2: the kernel's by s (relative, out of the storage); -1: too long */
static int32_t route2(int d, const char* p, char* s, char* name) {
    if (p == NULL || __atomic_load_n(&loaded, __ATOMIC_ACQUIRE) == 0) return 0;   /* an earlier preload's constructor: the kernel's */
    if (p[0] != '/') {
        char j[PATH_MAX];
        if (!based(d, j)) return 0;
        const size_t l = strlen(j);
        if (l + 1 + strlen(p) + 1 > PATH_MAX) return -1;
        j[l] = '/';
        strcpy(j + l + 1, p);
        const int32_t v = route2(AT_FDCWD, j, s, name);
        if (v != 0) return v;
        return normal(j, s) < 0 ? -1 : 2;
    }
    if (strstr(p, "//") == NULL && strstr(p, "/.") == NULL) {   /* most paths: no normalizing */
        int32_t maybe = mnt_user ? strncmp(p, "/mnt/user/", 10) == 0 : 0;
        for (size_t i = 0; !mnt_user && !maybe && i < sizeof(aliases) / sizeof(aliases[0]); i++) maybe = starts(p, aliases[i], strlen(aliases[i]));
        if (!maybe) return 0;
    }
    if (getuid() % 100000 >= 90000) return 0;   /* an isolated process has no storage: the kernel's refusal (EACCES, as isolated_app's) */
    char n[PATH_MAX];
    if (normal(p, n) < 0) return 0;   /* the kernel's ENAMETOOLONG */
    if (mnt_user) {
        if (strncmp(n, "/mnt/user/", 10) != 0) return 0;
        const char* q = n + 10;
        if (*q < '0' || *q > '9') return 0;
        while (*q >= '0' && *q <= '9') q++;
        if (!starts(q, "/emulated", 9)) return 0;
        if (snprintf(s, PATH_MAX, ROOT "%s", q + 9) >= PATH_MAX) return -1;
        if (name != NULL) strcpy(name, n);
        return 1;
    }
    for (size_t i = 0; i < sizeof(aliases) / sizeof(aliases[0]); i++) {
        const size_t l = strlen(aliases[i]);
        if (!starts(n, aliases[i], l)) continue;
        if (local(n + l)) return 0;
        if (snprintf(s, PATH_MAX, V0 "%s", n + l) >= PATH_MAX) return -1;
        if (name != NULL) strcpy(name, s);
        return 1;
    }
    return 0;
}
static int32_t route(int d, const char* p, char* s) { return route2(d, p, s, NULL); }

/* --- ahl.storage */

enum { STAT = 1, ACCESS, LIST, OPEN, MKDIR, UNLINK, RMDIR, RENAME, TRUNCATE, UTIMENS, STATFS, CHMOD };   /* FIRST_CALL_TRANSACTION + the method's index */

static void* on_create(void* args) { return args; }
static void on_destroy(void* data) { (void)data; }
static binder_status_t on_transact(AIBinder* b, transaction_code_t code, const AParcel* in, AParcel* out) {
    (void)b; (void)code; (void)in; (void)out;
    return STATUS_UNKNOWN_TRANSACTION;
}

static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static AIBinder* service;   /* kept once found: the broker's, for the process' life */

static AIBinder* storage(void) {
    pthread_mutex_lock(&lock);
    if (service == NULL && NEXT(check_service) != NULL) {
        static AIBinder_Class* cls;
        if (cls == NULL) cls = AIBinder_Class_define("ahl.storage.IStorage", on_create, on_destroy, on_transact);
        AIBinder* b = next.check_service("ahl.storage");
        if (b != NULL && cls != NULL && AIBinder_associateClass(b, cls)) service = b;
        else if (b != NULL) AIBinder_decStrong(b);
    }
    AIBinder* b = service;
    pthread_mutex_unlock(&lock);
    return b;
}

/* one call: fmt's arguments ('s' a path of s[], 'i' an int, 'l' a long of n[]); 0 and the reply after its status, or -errno */
static int32_t call(int32_t code, const char* fmt, const char* const* s, const int64_t* n, AParcel** reply) {
    if (forked) return -ENOENT;
    AIBinder* b = storage();
    if (b == NULL) return -ENOENT;
    AParcel *in = NULL, *out = NULL;
    if (AIBinder_prepareTransaction(b, &in) != STATUS_OK) return -EIO;
    binder_status_t w = STATUS_OK;
    for (const char* f = fmt; *f != '\0' && w == STATUS_OK; f++) {
        if (*f == 's') { w = AParcel_writeString(in, *s, (int32_t)strlen(*s)); s++; }
        else if (*f == 'i') w = AParcel_writeInt32(in, (int32_t)*n++);
        else w = AParcel_writeInt64(in, *n++);
    }
    int32_t r = -EIO;
    if (w == STATUS_OK && AIBinder_transact(b, (transaction_code_t)(FIRST_CALL_TRANSACTION + code - 1), &in, &out, 0) == STATUS_OK) {
        AStatus* st = NULL;
        if (AParcel_readStatusHeader(out, &st) == STATUS_OK) {
            if (AStatus_isOk(st)) r = 0;
            else if (AStatus_getExceptionCode(st) == EX_SERVICE_SPECIFIC) r = -AStatus_getServiceSpecificError(st);
            AStatus_delete(st);
        }
    }
    if (in != NULL) AParcel_delete(in);
    if (r == 0 && reply != NULL) *reply = out;
    else if (out != NULL) AParcel_delete(out);
    return r;
}
static int32_t call1(int32_t code, const char* path) { const char* s[] = {path}; return call(code, "s", s, NULL, NULL); }

/* the volume's lower file system: the device of what an open gives (passthrough), and of the daemon's device id */
static dev_t volume_dev(void) {
    static dev_t dev;
    if (dev != 0) return dev;
    struct stat s;
    if (mnt_user) { if (syscall(SYS_newfstatat, AT_FDCWD, ROOT, &s, 0) == 0) dev = s.st_dev; return dev; }
    if (android) { if (syscall(SYS_newfstatat, AT_FDCWD, V0 "/Android/data", &s, 0) == 0) dev = s.st_dev; return dev; }   /* the shell: df finds the volume by it */
    /* an app: its own directories are binds of it */
    const int32_t fd = (int32_t)syscall(SYS_openat, AT_FDCWD, V0 "/Android/data", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    if (fd < 0) return 0;
    char b[1024];
    const ssize_t n = syscall(SYS_getdents64, fd, b, sizeof(b));
    for (ssize_t at = 0; n > 0 && at < n; at += ((struct dirent*)(b + at))->d_reclen) {
        const char* name = ((struct dirent*)(b + at))->d_name;
        if (name[0] == '.') continue;
        if (syscall(SYS_newfstatat, fd, name, &s, 0) == 0) { dev = s.st_dev; break; }
    }
    close(fd);
    return dev;
}

/* a Stat parcelable (after its non-null mark) */
static int32_t read_stat(const AParcel* p, struct stat* st) {
    const int32_t at = AParcel_getDataPosition(p);
    int32_t size = 0, an = 0, mn = 0, cn = 0, mode = 0, nlink = 0, uid = 0, gid = 0, rdev = 0, blksize = 0;
    int64_t ino = 0, len = 0, blocks = 0, a = 0, m = 0, c = 0;
    if (AParcel_readInt32(p, &size) != STATUS_OK || size < 4) return -EIO;
    if (AParcel_readInt64(p, &ino) != STATUS_OK || AParcel_readInt64(p, &len) != STATUS_OK || AParcel_readInt64(p, &blocks) != STATUS_OK
            || AParcel_readInt64(p, &a) != STATUS_OK || AParcel_readInt64(p, &m) != STATUS_OK || AParcel_readInt64(p, &c) != STATUS_OK
            || AParcel_readInt32(p, &an) != STATUS_OK || AParcel_readInt32(p, &mn) != STATUS_OK || AParcel_readInt32(p, &cn) != STATUS_OK
            || AParcel_readInt32(p, &mode) != STATUS_OK || AParcel_readInt32(p, &nlink) != STATUS_OK || AParcel_readInt32(p, &uid) != STATUS_OK
            || AParcel_readInt32(p, &gid) != STATUS_OK || AParcel_readInt32(p, &rdev) != STATUS_OK || AParcel_readInt32(p, &blksize) != STATUS_OK)
        return -EIO;
    AParcel_setDataPosition(p, at + size);
    memset(st, 0, sizeof(*st));
    st->st_dev = volume_dev(); st->st_ino = (ino_t)ino; st->st_mode = (mode_t)mode; st->st_nlink = (nlink_t)nlink;
    st->st_uid = (uid_t)uid; st->st_gid = (gid_t)gid; st->st_rdev = (dev_t)rdev; st->st_size = (off_t)len;
    st->st_blksize = blksize; st->st_blocks = blocks;
    st->st_atim.tv_sec = a; st->st_atim.tv_nsec = an; st->st_mtim.tv_sec = m; st->st_mtim.tv_nsec = mn;
    st->st_ctim.tv_sec = c; st->st_ctim.tv_nsec = cn;
    return 0;
}

/* --- the attributes of the last listings */

#define SLOTS 4096
#define KEEP_NS 1000000000LL
static struct { char* path; int64_t until; uint32_t gen; struct stat st; } cache[SLOTS];
static uint32_t gen = 1;   /* with lock; a change made here makes every entry old */

static int64_t now_ns(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (int64_t)t.tv_sec * 1000000000LL + t.tv_nsec; }
static uint32_t slot(const char* p) { uint32_t h = 2166136261u; for (; *p != '\0'; p++) h = (h ^ (uint8_t)*p) * 16777619u; return h & (SLOTS - 1); }

static void changed(void) { pthread_mutex_lock(&lock); gen++; pthread_mutex_unlock(&lock); }

static void keep(const char* path, const struct stat* st, int64_t until) {
    const uint32_t i = slot(path);
    pthread_mutex_lock(&lock);
    if (cache[i].path == NULL || strcmp(cache[i].path, path) != 0) { free(cache[i].path); cache[i].path = strdup(path); }
    cache[i].until = until; cache[i].gen = gen; cache[i].st = *st;
    pthread_mutex_unlock(&lock);
}

static int32_t kept(const char* path, struct stat* st) {
    const uint32_t i = slot(path);
    int32_t r = 0;
    const int64_t t = now_ns();
    pthread_mutex_lock(&lock);
    if (cache[i].path != NULL && cache[i].gen == gen && cache[i].until > t && strcmp(cache[i].path, path) == 0) { *st = cache[i].st; r = 1; }
    pthread_mutex_unlock(&lock);
    return r;
}

/* --- the operations on a path of the storage: 0 or -errno */

static int32_t do_stat(const char* s, struct stat* st) {
    if (!forked && kept(s, st)) return 0;
    AParcel* out = NULL;
    const char* a[] = {s};
    int32_t r = call(STAT, "s", a, NULL, &out);
    if (r != 0) return r;
    int32_t present = 0;
    r = AParcel_readInt32(out, &present) == STATUS_OK && present != 0 ? read_stat(out, st) : -EIO;
    AParcel_delete(out);
    return r;
}

static int32_t do_access(const char* s, int mode) { const char* a[] = {s}; const int64_t n[] = {mode}; return call(ACCESS, "si", a, n, NULL); }

struct name { char b[NAME_MAX + 1]; int32_t ok; };
static bool name_alloc(void* data, int32_t length, char** buffer) {
    struct name* n = data;
    if (length <= 0 || length > (int32_t)sizeof(n->b)) { n->ok = 0; return length == -1; }
    n->ok = 1;
    *buffer = n->b;
    return true;
}

/* the directory's entries (malloc'd, *count of them); each one's attributes kept for stat */
static int32_t do_list(const char* s, struct dirent** list, size_t* count) {
    AParcel* out = NULL;
    const char* a[] = {s};
    int32_t r = call(LIST, "s", a, NULL, &out);
    if (r != 0) return r;
    int32_t n = 0;
    struct dirent* e = NULL;
    size_t k = 0;
    r = -EIO;
    if (AParcel_readInt32(out, &n) == STATUS_OK && n >= 0 && (e = calloc((size_t)n + 1, sizeof(*e))) != NULL) {
        const int64_t until = now_ns() + KEEP_NS;
        char path[PATH_MAX];
        r = 0;
        for (int32_t i = 0; i < n && r == 0; i++) {
            int32_t present = 0, at, size = 0, type = 0, has = 0;
            if (AParcel_readInt32(out, &present) != STATUS_OK) { r = -EIO; break; }
            if (present == 0) continue;
            at = AParcel_getDataPosition(out);
            struct name nm = {.ok = 0};
            struct stat st;
            if (AParcel_readInt32(out, &size) != STATUS_OK || AParcel_readString(out, &nm, name_alloc) != STATUS_OK || !nm.ok
                    || AParcel_readInt32(out, &type) != STATUS_OK || AParcel_readInt32(out, &has) != STATUS_OK) { r = -EIO; break; }
            if (has != 0 && read_stat(out, &st) != 0) { r = -EIO; break; }
            AParcel_setDataPosition(out, at + size);
            e[k].d_ino = has != 0 ? st.st_ino : 0;
            e[k].d_off = (off_t)(k + 1);
            e[k].d_reclen = sizeof(struct dirent);
            e[k].d_type = (unsigned char)type;
            strcpy(e[k].d_name, nm.b);
            k++;
            if (has != 0 && st.st_mode != 0 && snprintf(path, sizeof(path), "%s/%s", s, nm.b) < (int)sizeof(path)) keep(path, &st, until);
        }
    }
    AParcel_delete(out);
    if (r != 0) { free(e); return r; }
    *list = e;
    *count = k;
    return 0;
}

/* --- a directory's descriptor, as the kernel's OPENDIR gives one: a descriptor of the skeleton's V0 and its name here;
 * the inode check catches one closed by a direct system call */
#define DFDS 256
static struct { int32_t fd; char* name; struct dirent* e; size_t n; } dfds[DFDS];   /* with lock; name NULL: free; e: the listing of open */
static int32_t ndfds;   /* in use; 0: no descriptor is one (no lock) */
static dev_t skel_dev;
static ino_t skel_ino;
static char* cwd;       /* with lock: the working directory, when it is one of the storage (its name) */
static int32_t has_cwd;

static int32_t dfd_at(int32_t fd) {   /* the entry of fd (lock held) or -1 */
    for (int32_t i = 0; i < DFDS; i++) if (dfds[i].name != NULL && dfds[i].fd == fd) return i;
    return -1;
}
static void dfd_free(int32_t i) {   /* (lock held) */
    free(dfds[i].name); free(dfds[i].e);
    dfds[i].name = NULL; dfds[i].e = NULL;
    __atomic_sub_fetch(&ndfds, 1, __ATOMIC_RELEASE);
}
static void dfd_drop(int32_t fd) {
    if (__atomic_load_n(&ndfds, __ATOMIC_ACQUIRE) == 0) return;
    pthread_mutex_lock(&lock);
    const int32_t i = dfd_at(fd);
    if (i >= 0) dfd_free(i);
    pthread_mutex_unlock(&lock);
}
/* with e, the listing made at open goes along once */
static int32_t dfd_name(int32_t fd, char* name, struct dirent** e, size_t* n) {
    if (fd < 0 || __atomic_load_n(&ndfds, __ATOMIC_ACQUIRE) == 0) return 0;
    pthread_mutex_lock(&lock);
    const int32_t i = dfd_at(fd);
    struct stat st;
    int32_t r = 0;
    if (i >= 0 && syscall(SYS_fstat, fd, &st) == 0 && st.st_dev == skel_dev && st.st_ino == skel_ino) {
        strcpy(name, dfds[i].name);
        if (e != NULL) { *e = dfds[i].e; *n = dfds[i].n; dfds[i].e = NULL; }
        r = 1;
    } else if (i >= 0) dfd_free(i);
    pthread_mutex_unlock(&lock);
    return r;
}
static int32_t dfd_add(int32_t fd, const char* name, struct dirent* e, size_t n) {   /* 0 or -errno */
    char* c = strdup(name);
    if (c == NULL) return -ENOMEM;
    pthread_mutex_lock(&lock);
    int32_t i = dfd_at(fd);   /* a stale one of the same number */
    if (i >= 0) dfd_free(i);
    for (i = 0; i < DFDS && dfds[i].name != NULL; i++) {}
    if (i < DFDS) {
        if (skel_ino == 0) { struct stat st; if (syscall(SYS_fstat, fd, &st) == 0) { skel_dev = st.st_dev; skel_ino = st.st_ino; } }
        dfds[i].fd = fd; dfds[i].name = c; dfds[i].e = e; dfds[i].n = n;
        __atomic_add_fetch(&ndfds, 1, __ATOMIC_RELEASE);
    }
    pthread_mutex_unlock(&lock);
    if (i < DFDS) return 0;
    free(c);
    return -EMFILE;
}

static int32_t dfd_open(const char* name, int flags, struct dirent* e, size_t n) {
    const int32_t fd = (int32_t)syscall(SYS_openat, AT_FDCWD, V0, O_DIRECTORY | (flags & O_CLOEXEC) | ((flags & O_PATH) != 0 ? O_PATH : O_RDONLY));
    if (fd < 0) { free(e); return -errno; }
    const int32_t r = dfd_add(fd, name, e, n);
    if (r != 0) { syscall(SYS_close, fd); free(e); return r; }
    return fd;
}
static void dfd_copy(int32_t from, int32_t to) {   /* dup's */
    char name[PATH_MAX];
    if (to != from && dfd_name(from, name, NULL, NULL)) dfd_add(to, name, NULL, 0);
}

static int32_t based(int d, char* name) {
    if (d != AT_FDCWD) return dfd_name(d, name, NULL, NULL);
    if (__atomic_load_n(&has_cwd, __ATOMIC_ACQUIRE) == 0) return 0;
    pthread_mutex_lock(&lock);
    const int32_t r = cwd != NULL;
    if (r) strcpy(name, cwd);
    pthread_mutex_unlock(&lock);
    return r;
}
static void set_cwd(const char* name) {
    char* c = name != NULL ? strdup(name) : NULL;
    pthread_mutex_lock(&lock);
    free(cwd);
    cwd = c;
    __atomic_store_n(&has_cwd, c != NULL, __ATOMIC_RELEASE);
    pthread_mutex_unlock(&lock);
}

static int32_t do_open(const char* s, const char* name, int flags, mode_t mode) {
    struct stat st;
    if ((flags & (O_PATH | O_DIRECTORY)) != 0) {
        const int32_t r = do_stat(s, &st);
        if (r != 0) return r;
        if (!S_ISDIR(st.st_mode)) return (flags & O_DIRECTORY) != 0 ? -ENOTDIR : -EOPNOTSUPP;   /* O_PATH of a file: unsupported */
    } else {
        if ((flags & (O_ACCMODE | O_CREAT | O_TRUNC)) != O_RDONLY) changed();
        AParcel* out = NULL;
        const char* a[] = {s};
        const int64_t n[] = {flags, (int64_t)mode, mnt_user ? gettid() : 0};
        int32_t r = call(OPEN, "siii", a, n, &out);
        if (r == 0) {
            int fd = -1;
            r = AParcel_readParcelFileDescriptor(out, &fd) == STATUS_OK && fd >= 0 ? fd : -EIO;
            AParcel_delete(out);
            if (r >= 0 && (flags & O_CLOEXEC) == 0) fcntl(r, F_SETFD, 0);
            return r;
        }
        if (r != -EISDIR || (flags & (O_ACCMODE | O_CREAT)) != O_RDONLY) return r;   /* a directory read only: the kernel's OPENDIR */
    }
    if ((flags & O_ACCMODE) != O_RDONLY) return -EISDIR;
    struct dirent* e = NULL;
    size_t n = 0;
    if ((flags & O_PATH) == 0) {   /* refused at open, as the kernel's OPENDIR */
        const int32_t r = do_list(s, &e, &n);
        if (r != 0) return r;
    }
    return dfd_open(name, flags, e, n);
}

static int32_t do_path_int(int32_t code, const char* s, int64_t v) {
    changed();
    const char* a[] = {s};
    const int64_t n[] = {v};
    return call(code, code == TRUNCATE ? "sl" : "si", a, n, NULL);
}

static int32_t do_rename(const char* f, const char* t, unsigned flags) {
    changed();
    const char* a[] = {f, t};
    const int64_t n[] = {flags};
    return call(RENAME, "ssi", a, n, NULL);
}

static int32_t do_utimens(const char* s, const struct timespec* ts) {
    changed();
    const char* a[] = {s};
    const int64_t n[] = {ts != NULL ? ts[0].tv_sec : 0, ts != NULL ? ts[0].tv_nsec : UTIME_NOW, ts != NULL ? ts[1].tv_sec : 0, ts != NULL ? ts[1].tv_nsec : UTIME_NOW};
    return call(UTIMENS, "slili", a, n, NULL);
}

static int32_t do_statfs(const char* s, int64_t* v, int32_t* w) {   /* blocks, bfree, bavail, files, ffree; bsize, namelen, frsize */
    AParcel* out = NULL;
    const char* a[] = {s};
    int32_t r = call(STATFS, "s", a, NULL, &out);
    if (r != 0) return r;
    int32_t present = 0, size = 0;
    r = -EIO;
    if (AParcel_readInt32(out, &present) == STATUS_OK && present != 0) {
        const int32_t at = AParcel_getDataPosition(out);
        if (AParcel_readInt32(out, &size) == STATUS_OK) {
            r = 0;
            for (int32_t i = 0; i < 5 && r == 0; i++) if (AParcel_readInt64(out, &v[i]) != STATUS_OK) r = -EIO;
            for (int32_t i = 0; i < 3 && r == 0; i++) if (AParcel_readInt32(out, &w[i]) != STATUS_OK) r = -EIO;
            AParcel_setDataPosition(out, at + size);
        }
    }
    AParcel_delete(out);
    return r;
}

/* -errno or a result: errno set, -1 */
static int32_t ret(int32_t r) { if (r < 0) { errno = -r; return -1; } return r; }
#define TOO_LONG (errno = ENAMETOOLONG, -1)

#define KD(d) (v == 2 ? AT_FDCWD : (d))
#define KP(p) (v == 2 ? s : (p))

/* --- the C library's entry points */

static int32_t has_mode(int flags) { return (flags & O_CREAT) != 0 || (flags & O_TMPFILE) == O_TMPFILE; }

/* the machine's names (jni/hostname_device.c), which SELinux closes to apps on a device (proc_hostname) */
static int32_t machine_name(const char* p) {
    return p != NULL && (strcmp(p, "/proc/sys/kernel/hostname") == 0 || strcmp(p, "/proc/sys/kernel/domainname") == 0);
}

static int32_t open_at(int d, const char* p, int flags, mode_t mode, int32_t two) {
    if (machine_name(p)) { errno = EACCES; return -1; }
    char s[PATH_MAX], name[PATH_MAX];
    const int32_t v = route2(d, p, s, name);
    if (v == 1) return ret(do_open(s, name, flags, mode));
    if (v < 0) return TOO_LONG;
    if (two) return d == AT_FDCWD && v == 0 ? NEXT(open_2)(p, flags) : NEXT(openat_2)(KD(d), KP(p), flags);
    return d == AT_FDCWD && v == 0 ? NEXT(open)(p, flags, mode) : NEXT(openat)(KD(d), KP(p), flags, mode);
}
int open(const char* p, int flags, ...) {
    mode_t mode = 0;
    if (has_mode(flags)) { va_list a; va_start(a, flags); mode = (mode_t)va_arg(a, int); va_end(a); }
    return open_at(AT_FDCWD, p, flags, mode, 0);
}
int open64(const char* p, int flags, ...) __attribute__((alias("open")));
int openat(int d, const char* p, int flags, ...) {
    mode_t mode = 0;
    if (has_mode(flags)) { va_list a; va_start(a, flags); mode = (mode_t)va_arg(a, int); va_end(a); }
    return open_at(d, p, flags, mode, 0);
}
int openat64(int d, const char* p, int flags, ...) __attribute__((alias("openat")));
int __open_2(const char* p, int flags) { return open_at(AT_FDCWD, p, flags, 0, 1); }
int __openat_2(int d, const char* p, int flags) { return open_at(d, p, flags, 0, 1); }
int creat(const char* p, mode_t m) { return open(p, O_CREAT | O_WRONLY | O_TRUNC, m); }
int creat64(const char* p, mode_t m) { return open(p, O_CREAT | O_WRONLY | O_TRUNC, m); }

FILE* fopen(const char* p, const char* m) {
    if (machine_name(p)) { errno = EACCES; return NULL; }
    char s[PATH_MAX], name[PATH_MAX];
    const int32_t v = route2(AT_FDCWD, p, s, name);
    if (v == 0 || v == 2) return NEXT(fopen)(KP(p), m);
    if (v < 0) { errno = ENAMETOOLONG; return NULL; }
    int flags = m[0] == 'r' ? O_RDONLY : m[0] == 'w' ? O_WRONLY | O_CREAT | O_TRUNC : m[0] == 'a' ? O_WRONLY | O_CREAT | O_APPEND : -1;
    if (flags < 0) { errno = EINVAL; return NULL; }
    for (const char* c = m + 1; *c != '\0'; c++) {
        if (*c == '+') flags = (flags & ~O_ACCMODE) | O_RDWR;
        else if (*c == 'e') flags |= O_CLOEXEC;
        else if (*c == 'x') flags |= O_EXCL;
    }
    const int32_t fd = ret(do_open(s, name, flags, 0666));
    if (fd < 0) return NULL;
    FILE* f = fdopen(fd, m);
    if (f == NULL) { const int e = errno; close(fd); errno = e; }
    return f;
}
FILE* fopen64(const char* p, const char* m) { return fopen(p, m); }

int stat(const char* p, struct stat* st) {
    char s[PATH_MAX];
    const int32_t v = route(AT_FDCWD, p, s);
    if (v == 1) return ret(do_stat(s, st));
    if (v < 0) return TOO_LONG;
    return NEXT(stat)(KP(p), st);
}
int stat64(const char* p, struct stat64* st) { return stat(p, (struct stat*)st); }
int lstat(const char* p, struct stat* st) {   /* the daemon has no symbolic links */
    char s[PATH_MAX];
    const int32_t v = route(AT_FDCWD, p, s);
    if (v == 1) return ret(do_stat(s, st));
    if (v < 0) return TOO_LONG;
    return NEXT(lstat)(KP(p), st);
}
int lstat64(const char* p, struct stat64* st) { return lstat(p, (struct stat*)st); }
int fstatat(int d, const char* p, struct stat* st, int flags) {
    char s[PATH_MAX];
    const int32_t v = route(d, p, s);
    if (v == 1) return ret(do_stat(s, st));
    if (v < 0) return TOO_LONG;
    return NEXT(fstatat)(KD(d), KP(p), st, flags);
}
int fstatat64(int d, const char* p, struct stat64* st, int flags) { return fstatat(d, p, (struct stat*)st, flags); }
int statx(int d, const char* p, int flags, unsigned mask, struct statx* x) {
    char s[PATH_MAX];
    const int32_t v = route(d, p, s);
    if (v == 0 || v == 2) return NEXT(statx)(KD(d), KP(p), flags, mask, x);
    if (v < 0) return TOO_LONG;
    struct stat st;
    const int32_t r = do_stat(s, &st);
    if (r != 0) return ret(r);
    memset(x, 0, sizeof(*x));
    x->stx_mask = STATX_BASIC_STATS;
    x->stx_blksize = (uint32_t)st.st_blksize; x->stx_nlink = (uint32_t)st.st_nlink; x->stx_uid = st.st_uid; x->stx_gid = st.st_gid;
    x->stx_mode = (uint16_t)st.st_mode; x->stx_ino = st.st_ino; x->stx_size = (uint64_t)st.st_size; x->stx_blocks = (uint64_t)st.st_blocks;
    x->stx_atime.tv_sec = st.st_atim.tv_sec; x->stx_atime.tv_nsec = (uint32_t)st.st_atim.tv_nsec;
    x->stx_mtime.tv_sec = st.st_mtim.tv_sec; x->stx_mtime.tv_nsec = (uint32_t)st.st_mtim.tv_nsec;
    x->stx_ctime.tv_sec = st.st_ctim.tv_sec; x->stx_ctime.tv_nsec = (uint32_t)st.st_ctim.tv_nsec;
    x->stx_rdev_major = major(st.st_rdev); x->stx_rdev_minor = minor(st.st_rdev);
    x->stx_dev_major = major(st.st_dev); x->stx_dev_minor = minor(st.st_dev);
    return 0;
}
int fstat(int fd, struct stat* st) {
    if (EARLY) return (int)syscall(SYS_fstat, fd, st);
    char name[PATH_MAX], s[PATH_MAX];
    if (dfd_name(fd, name, NULL, NULL) && route(AT_FDCWD, name, s) == 1) return ret(do_stat(s, st));
    return NEXT(fstat)(fd, st);
}
int fstat64(int fd, struct stat64* st) { return fstat(fd, (struct stat*)st); }

int access(const char* p, int mode) {
    char s[PATH_MAX];
    const int32_t v = route(AT_FDCWD, p, s);
    if (v == 1) return ret(do_access(s, mode));
    if (v < 0) return TOO_LONG;
    return NEXT(access)(KP(p), mode);
}
int faccessat(int d, const char* p, int mode, int flags) {
    char s[PATH_MAX];
    const int32_t v = route(d, p, s);
    if (v == 1) return ret(do_access(s, mode));
    if (v < 0) return TOO_LONG;
    return NEXT(faccessat)(KD(d), KP(p), mode, flags);
}

/* a stream is the daemon's READDIRPLUS at opendir */
struct sdir { struct sdir* next; struct dirent* e; size_t n, pos; char* name; int32_t fd; };
static struct sdir* dirs;   /* with lock */

static struct sdir* ours(DIR* d) {
    pthread_mutex_lock(&lock);
    struct sdir* s = dirs;
    while (s != NULL && (DIR*)s != d) s = s->next;
    pthread_mutex_unlock(&lock);
    return s;
}
static DIR* new_dir(const char* name, struct dirent* e, size_t n, int32_t fd) {
    struct sdir* d = calloc(1, sizeof(*d));
    char* c = strdup(name);
    if (d == NULL || c == NULL) { free(d); free(c); free(e); errno = ENOMEM; return NULL; }
    d->e = e; d->n = n; d->name = c; d->fd = fd;
    pthread_mutex_lock(&lock);
    d->next = dirs; dirs = d;
    pthread_mutex_unlock(&lock);
    return (DIR*)d;
}

DIR* opendir(const char* p) {
    char s[PATH_MAX], name[PATH_MAX];
    const int32_t v = route2(AT_FDCWD, p, s, name);
    if (v == 0 || v == 2) return NEXT(opendir)(KP(p));
    if (v < 0) { errno = ENAMETOOLONG; return NULL; }
    struct dirent* e;
    size_t n;
    const int32_t r = do_list(s, &e, &n);
    if (r != 0) { errno = -r; return NULL; }
    return new_dir(name, e, n, -1);
}
DIR* fdopendir(int fd) {
    char name[PATH_MAX], s[PATH_MAX];
    struct dirent* e = NULL;
    size_t n = 0;
    if (!dfd_name(fd, name, &e, &n)) return NEXT(fdopendir)(fd);
    if (e == NULL) {   /* a second stream lists again */
        int32_t r = route(AT_FDCWD, name, s) == 1 ? do_list(s, &e, &n) : -ENOENT;
        if (r != 0) { errno = -r; return NULL; }
    }
    return new_dir(name, e, n, fd);
}
/* the system's packages and the shell: an app's link Android/TYPE/PKG -> ../.uid-UID/TYPE/PKG of the volume (box.sh appzygote) is the
 * directory a device has; MediaProvider lists the lower file system's directories by d_type */
static void as_dir(DIR* d, struct dirent* e) {
    if (!(mnt_user || android) || e == NULL || e->d_type != DT_LNK) return;
    const int fd = NEXT(dirfd)(d);
    char t[PATH_MAX], self[32], dir[PATH_MAX];
    const ssize_t n = syscall(SYS_readlinkat, fd, e->d_name, t, sizeof(t) - 1);
    if (n <= 8 || strncmp(t, "../.uid-", 8) != 0) return;
    t[n] = '\0';
    const char* q = t + 8;
    if (*q < '0' || *q > '9') return;
    while (*q >= '0' && *q <= '9') q++;
    if (*q++ != '/') return;
    const char* type = q;
    const char* slash = strchr(type, '/');
    if (slash == NULL || strcmp(slash + 1, e->d_name) != 0) return;
    const size_t tl = (size_t)(slash - type);
    if (!((tl == 4 && strncmp(type, "data", 4) == 0) || (tl == 5 && strncmp(type, "media", 5) == 0) || (tl == 3 && strncmp(type, "obb", 3) == 0))) return;
    snprintf(self, sizeof(self), "/proc/self/fd/%d", fd);
    const ssize_t m = syscall(SYS_readlinkat, AT_FDCWD, self, dir, sizeof(dir) - 1);
    if (m < (ssize_t)(9 + tl)) return;
    dir[m] = '\0';
    if (strncmp(dir + m - tl - 9, "/Android/", 9) == 0 && strncmp(dir + m - tl, type, tl) == 0) e->d_type = DT_DIR;
}

struct dirent* readdir(DIR* d) {
    struct sdir* s = ours(d);
    if (s == NULL) { struct dirent* e = NEXT(readdir)(d); as_dir(d, e); return e; }
    return s->pos < s->n ? &s->e[s->pos++] : NULL;
}
struct dirent64* readdir64(DIR* d) { return (struct dirent64*)readdir(d); }
int readdir_r(DIR* d, struct dirent* e, struct dirent** r) {
    struct sdir* s = ours(d);
    if (s == NULL) { const int v = NEXT(readdir_r)(d, e, r); if (v == 0 && *r != NULL) as_dir(d, *r); return v; }
    if (s->pos < s->n) { *e = s->e[s->pos++]; *r = e; } else *r = NULL;
    return 0;
}
int readdir64_r(DIR* d, struct dirent64* e, struct dirent64** r) { return readdir_r(d, (struct dirent*)e, (struct dirent**)r); }
int closedir(DIR* d) {
    pthread_mutex_lock(&lock);
    struct sdir** l = &dirs;
    while (*l != NULL && (DIR*)*l != d) l = &(*l)->next;
    struct sdir* s = *l;
    if (s != NULL) *l = s->next;
    pthread_mutex_unlock(&lock);
    if (s == NULL) return NEXT(closedir)(d);
    if (s->fd >= 0) { dfd_drop(s->fd); NEXT(close)(s->fd); }
    free(s->e);
    free(s->name);
    free(s);
    return 0;
}
void rewinddir(DIR* d) { struct sdir* s = ours(d); if (s == NULL) NEXT(rewinddir)(d); else s->pos = 0; }
long telldir(DIR* d) { struct sdir* s = ours(d); return s == NULL ? NEXT(telldir)(d) : (long)s->pos; }
void seekdir(DIR* d, long at) { struct sdir* s = ours(d); if (s == NULL) NEXT(seekdir)(d, at); else s->pos = at < 0 ? 0 : (size_t)at > s->n ? s->n : (size_t)at; }
int dirfd(DIR* d) {
    struct sdir* s = ours(d);
    if (s == NULL) return NEXT(dirfd)(d);
    if (s->fd < 0) {   /* made on demand, the stream's */
        const int32_t fd = dfd_open(s->name, O_CLOEXEC, NULL, 0);
        if (fd < 0) return ret(fd);
        s->fd = fd;
    }
    return s->fd;
}
int scandir(const char* p, struct dirent*** out, int (*filter)(const struct dirent*), int (*cmp)(const struct dirent**, const struct dirent**)) {
    char s[PATH_MAX];
    const int32_t v = route(AT_FDCWD, p, s);
    if (v == 0 || v == 2) return NEXT(scandir)(KP(p), out, filter, cmp);
    if (v < 0) return TOO_LONG;
    struct dirent* e;
    size_t n, k = 0;
    const int32_t r = do_list(s, &e, &n);
    if (r != 0) return ret(r);
    struct dirent** l = calloc(n + 1, sizeof(*l));
    for (size_t i = 0; l != NULL && i < n; i++) {
        if (filter != NULL && !filter(&e[i])) continue;
        if ((l[k] = malloc(sizeof(struct dirent))) == NULL) { while (k > 0) free(l[--k]); free(l); l = NULL; break; }
        *l[k++] = e[i];
    }
    free(e);
    if (l == NULL) { errno = ENOMEM; return -1; }
    if (cmp != NULL) qsort(l, k, sizeof(*l), (int (*)(const void*, const void*))cmp);
    *out = l;
    return (int)k;
}
int scandir64(const char* p, struct dirent64*** out, int (*filter)(const struct dirent64*), int (*cmp)(const struct dirent64**, const struct dirent64**)) {
    return scandir(p, (struct dirent***)out, (int (*)(const struct dirent*))filter, (int (*)(const struct dirent**, const struct dirent**))cmp);
}

int close(int fd) { if (EARLY) return (int)syscall(SYS_close, fd); dfd_drop(fd); return NEXT(close)(fd); }
int android_fdsan_close_with_tag(int fd, uint64_t tag) { if (EARLY) return (int)syscall(SYS_close, fd); dfd_drop(fd); return NEXT(fdsan_close)(fd, tag); }
int dup(int fd) {
    if (EARLY) return (int)syscall(SYS_dup, fd);
    const int r = NEXT(dup)(fd);
    if (r >= 0) dfd_copy(fd, r);
    return r;
}
int dup2(int fd, int to) {
#ifdef SYS_dup2
    if (EARLY) return (int)syscall(SYS_dup2, fd, to);
#else   // arm64: as bionic's dup2
    if (EARLY) return fd != to ? (int)syscall(SYS_dup3, fd, to, 0) : syscall(SYS_fcntl, fd, F_GETFD) < 0 ? -1 : fd;
#endif
    if (fd != to) dfd_drop(to);
    const int r = NEXT(dup2)(fd, to);
    if (r >= 0) dfd_copy(fd, r);
    return r;
}
int dup3(int fd, int to, int flags) {
    if (EARLY) return (int)syscall(SYS_dup3, fd, to, flags);
    if (fd != to) dfd_drop(to);
    const int r = NEXT(dup3)(fd, to, flags);
    if (r >= 0) dfd_copy(fd, r);
    return r;
}
int fcntl(int fd, int cmd, ...) {
    va_list a;
    va_start(a, cmd);
    void* arg = va_arg(a, void*);
    va_end(a);
    if (EARLY) return (int)syscall(SYS_fcntl, fd, cmd, arg);
    const int r = NEXT(fcntl)(fd, cmd, arg);
    if (r >= 0 && (cmd == F_DUPFD || cmd == F_DUPFD_CLOEXEC)) dfd_copy(fd, r);
    return r;
}

/* a working directory in the storage is kept here: the kernel cannot enter it */
int chdir(const char* p) {
    if (EARLY) return (int)syscall(SYS_chdir, p);
    char s[PATH_MAX], name[PATH_MAX];
    const int32_t v = route2(AT_FDCWD, p, s, name);
    if (v < 0) return TOO_LONG;
    if (v == 1) {
        struct stat st;
        const int32_t r = do_stat(s, &st);
        if (r != 0) return ret(r);
        if (!S_ISDIR(st.st_mode)) return ret(-ENOTDIR);
        set_cwd(name);
        return 0;
    }
    const int r = NEXT(chdir)(KP(p));
    if (r == 0) set_cwd(NULL);
    return r;
}
int fchdir(int fd) {
    if (EARLY) return (int)syscall(SYS_fchdir, fd);
    char name[PATH_MAX];
    if (dfd_name(fd, name, NULL, NULL)) { set_cwd(name); return 0; }
    const int r = NEXT(fchdir)(fd);
    if (r == 0) set_cwd(NULL);
    return r;
}
char* getcwd(char* b, size_t size) {
    char name[PATH_MAX];
    if (EARLY && b != NULL) return syscall(SYS_getcwd, b, size) < 0 ? NULL : b;
    if (!based(AT_FDCWD, name)) return NEXT(getcwd)(b, size);
    const size_t l = strlen(name) + 1;
    if (b == NULL) { b = malloc(size > l ? size : l); if (b == NULL) { errno = ENOMEM; return NULL; } }
    else if (size < l) { errno = size == 0 ? EINVAL : ERANGE; return NULL; }
    memcpy(b, name, l);
    return b;
}

int mkdir(const char* p, mode_t m) {
    char s[PATH_MAX];
    const int32_t v = route(AT_FDCWD, p, s);
    if (v == 1) return ret(do_path_int(MKDIR, s, m));
    if (v < 0) return TOO_LONG;
    return NEXT(mkdir)(KP(p), m);
}
int mkdirat(int d, const char* p, mode_t m) {
    char s[PATH_MAX];
    const int32_t v = route(d, p, s);
    if (v == 1) return ret(do_path_int(MKDIR, s, m));
    if (v < 0) return TOO_LONG;
    return NEXT(mkdirat)(KD(d), KP(p), m);
}
int unlink(const char* p) {
    char s[PATH_MAX];
    const int32_t v = route(AT_FDCWD, p, s);
    if (v == 1) { changed(); return ret(call1(UNLINK, s)); }
    if (v < 0) return TOO_LONG;
    return NEXT(unlink)(KP(p));
}
int unlinkat(int d, const char* p, int flags) {
    char s[PATH_MAX];
    const int32_t v = route(d, p, s);
    if (v == 1) { changed(); return ret(call1((flags & AT_REMOVEDIR) != 0 ? RMDIR : UNLINK, s)); }
    if (v < 0) return TOO_LONG;
    return NEXT(unlinkat)(KD(d), KP(p), flags);
}
int rmdir(const char* p) {
    char s[PATH_MAX];
    const int32_t v = route(AT_FDCWD, p, s);
    if (v == 1) { changed(); return ret(call1(RMDIR, s)); }
    if (v < 0) return TOO_LONG;
    return NEXT(rmdir)(KP(p));
}
int remove(const char* p) {
    char s[PATH_MAX];
    const int32_t v = route(AT_FDCWD, p, s);
    if (v == 0 || v == 2) return NEXT(remove)(KP(p));
    if (v < 0) return TOO_LONG;
    changed();
    int32_t r = call1(UNLINK, s);
    if (r == -EISDIR) r = call1(RMDIR, s);
    return ret(r);
}

/* both paths the storage's, or both the kernel's; else another file system (EXDEV), as the FUSE mount on a device */
static int32_t renamed(int* fd, const char** f, int* td, const char** t, unsigned flags, int32_t* done, char* a, char* b) {
    const int32_t v = route(*fd, *f, a), w = route(*td, *t, b);
    *done = v == 1 || w == 1 || v < 0 || w < 0;
    if (v < 0 || w < 0) return -ENAMETOOLONG;
    if (v == 2) { *fd = AT_FDCWD; *f = a; }
    if (w == 2) { *td = AT_FDCWD; *t = b; }
    if (!*done) return 0;
    if (v != 1 || w != 1) return -EXDEV;
    return do_rename(a, b, flags);
}
int renameat(int fd, const char* f, int td, const char* t) {
    int32_t done;
    char a[PATH_MAX], b[PATH_MAX];
    const int32_t r = renamed(&fd, &f, &td, &t, 0, &done, a, b);
    return done ? ret(r) : NEXT(renameat)(fd, f, td, t);
}
int rename(const char* f, const char* t) { return renameat(AT_FDCWD, f, AT_FDCWD, t); }
int renameat2(int fd, const char* f, int td, const char* t, unsigned flags) {
    int32_t done;
    char a[PATH_MAX], b[PATH_MAX];
    const int32_t r = renamed(&fd, &f, &td, &t, flags, &done, a, b);
    if (done) return ret(r);
    if (NEXT(renameat2) == NULL) return (int)syscall(SYS_renameat2, fd, f, td, t, flags);
    return next.renameat2(fd, f, td, t, flags);
}

/* the storage's canonical path: an alias named by /storage/emulated/0 (a device's /sdcard is a link there), if it exists */
char* realpath(const char* p, char* resolved) {
    char s[PATH_MAX], name[PATH_MAX];
    const int32_t v = route2(AT_FDCWD, p, s, name);
    if (v == 0 || v == 2) return NEXT(realpath)(KP(p), resolved);
    if (v < 0) { errno = ENAMETOOLONG; return NULL; }
    struct stat st;
    const int32_t r = do_stat(s, &st);
    if (r != 0) { errno = -r; return NULL; }
    if (resolved == NULL) return strdup(name);   /* MediaProvider's own name of it, /mnt/user/... */
    strcpy(resolved, name);
    return resolved;
}

#define FUSE_SUPER_MAGIC 0x65735546
int statfs(const char* p, struct statfs* f) {
    char s[PATH_MAX];
    const int32_t v = route(AT_FDCWD, p, s);
    if (v == 0 || v == 2) return NEXT(statfs)(KP(p), f);
    if (v < 0) return TOO_LONG;
    int64_t a[5];
    int32_t b[3];
    const int32_t r = do_statfs(s, a, b);
    if (r != 0) return ret(r);
    memset(f, 0, sizeof(*f));
    f->f_type = FUSE_SUPER_MAGIC; f->f_blocks = (uint64_t)a[0]; f->f_bfree = (uint64_t)a[1]; f->f_bavail = (uint64_t)a[2];
    f->f_files = (uint64_t)a[3]; f->f_ffree = (uint64_t)a[4]; f->f_bsize = b[0]; f->f_namelen = b[1]; f->f_frsize = b[2];
    return 0;
}
int statfs64(const char* p, struct statfs64* f) { return statfs(p, (struct statfs*)f); }
int statvfs(const char* p, struct statvfs* f) {
    char s[PATH_MAX];
    const int32_t v = route(AT_FDCWD, p, s);
    if (v == 0 || v == 2) return NEXT(statvfs)(KP(p), f);
    if (v < 0) return TOO_LONG;
    int64_t a[5];
    int32_t b[3];
    const int32_t r = do_statfs(s, a, b);
    if (r != 0) return ret(r);
    memset(f, 0, sizeof(*f));
    f->f_bsize = (unsigned long)b[0]; f->f_frsize = (unsigned long)b[2]; f->f_blocks = (fsblkcnt_t)a[0]; f->f_bfree = (fsblkcnt_t)a[1];
    f->f_bavail = (fsblkcnt_t)a[2]; f->f_files = (fsfilcnt_t)a[3]; f->f_ffree = (fsfilcnt_t)a[4]; f->f_favail = (fsfilcnt_t)a[4];
    f->f_namemax = (unsigned long)b[1];
    return 0;
}
int statvfs64(const char* p, struct statvfs64* f) { return statvfs(p, (struct statvfs*)f); }

int truncate(const char* p, off_t len) {
    char s[PATH_MAX];
    const int32_t v = route(AT_FDCWD, p, s);
    if (v == 1) return ret(do_path_int(TRUNCATE, s, len));
    if (v < 0) return TOO_LONG;
    return NEXT(truncate)(KP(p), len);
}
int truncate64(const char* p, off64_t len) { return truncate(p, (off_t)len); }

static const struct timespec* from_timeval(const struct timeval* tv, struct timespec* ts) {
    if (tv == NULL) return NULL;
    for (int32_t i = 0; i < 2; i++) { ts[i].tv_sec = tv[i].tv_sec; ts[i].tv_nsec = tv[i].tv_usec * 1000; }
    return ts;
}
int utimes(const char* p, const struct timeval tv[2]) {
    char s[PATH_MAX];
    const int32_t v = route(AT_FDCWD, p, s);
    if (v == 0 || v == 2) return NEXT(utimes)(KP(p), tv);
    if (v < 0) return TOO_LONG;
    struct timespec ts[2];
    return ret(do_utimens(s, from_timeval(tv, ts)));
}
int lutimes(const char* p, const struct timeval tv[2]) {
    char s[PATH_MAX];
    const int32_t v = route(AT_FDCWD, p, s);
    if (v == 0 || v == 2) return NEXT(lutimes)(KP(p), tv);
    if (v < 0) return TOO_LONG;
    struct timespec ts[2];
    return ret(do_utimens(s, from_timeval(tv, ts)));
}
int utime(const char* p, const struct utimbuf* t) {
    char s[PATH_MAX];
    const int32_t v = route(AT_FDCWD, p, s);
    if (v == 0 || v == 2) return NEXT(utime)(KP(p), t);
    if (v < 0) return TOO_LONG;
    struct timespec ts[2] = {{t != NULL ? t->actime : 0, 0}, {t != NULL ? t->modtime : 0, 0}};
    return ret(do_utimens(s, t != NULL ? ts : NULL));
}
int utimensat(int d, const char* p, const struct timespec ts[2], int flags) {
    char s[PATH_MAX], name[PATH_MAX];
    int32_t v = route(d, p, s);
    if (p == NULL && dfd_name(d, name, NULL, NULL)) v = route(AT_FDCWD, name, s);   /* futimens of a directory's descriptor */
    if (v == 0 || v == 2) return NEXT(utimensat)(KD(d), KP(p), ts, flags);
    if (v < 0) return TOO_LONG;
    return ret(do_utimens(s, ts));
}

int chmod(const char* p, mode_t m) {
    char s[PATH_MAX];
    const int32_t v = route(AT_FDCWD, p, s);
    if (v == 1) return ret(do_path_int(CHMOD, s, m));
    if (v < 0) return TOO_LONG;
    return NEXT(chmod)(KP(p), m);
}
int fchmodat(int d, const char* p, mode_t m, int flags) {
    char s[PATH_MAX];
    const int32_t v = route(d, p, s);
    if (v == 1) return ret(do_path_int(CHMOD, s, m));
    if (v < 0) return TOO_LONG;
    return NEXT(fchmodat)(KD(d), KP(p), m, flags);
}
/* no process of the world may give a file away (EPERM); -1, -1 changes nothing (adbd's push asks it of each directory it made) */
static int32_t do_chown(const char* s, uid_t u, gid_t g) { struct stat st; const int32_t r = do_stat(s, &st); return r != 0 ? r : u == (uid_t)-1 && g == (gid_t)-1 ? 0 : -EPERM; }
#define CHOWN(name) \
    int name(const char* p, uid_t u, gid_t g) { \
        char s[PATH_MAX]; \
        const int32_t v = route(AT_FDCWD, p, s); \
        if (v == 1) return ret(do_chown(s, u, g)); \
        if (v < 0) return TOO_LONG; \
        return NEXT(name)(KP(p), u, g); \
    }
CHOWN(chown)
CHOWN(lchown)

/* the daemon has no symbolic links: EINVAL for what exists */
static ssize_t no_link(const char* s) { struct stat st; const int32_t r = do_stat(s, &st); return ret(r != 0 ? r : -EINVAL); }
ssize_t readlink(const char* p, char* b, size_t n) {
    char s[PATH_MAX];
    const int32_t v = route(AT_FDCWD, p, s);
    if (v == 1) return no_link(s);
    if (v < 0) return TOO_LONG;
    return NEXT(readlink)(KP(p), b, n);
}
ssize_t readlinkat(int d, const char* p, char* b, size_t n) {
    char s[PATH_MAX];
    const int32_t v = route(d, p, s);
    if (v == 1) return no_link(s);
    if (v < 0) return TOO_LONG;
    return NEXT(readlinkat)(KD(d), KP(p), b, n);
}

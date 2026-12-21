/* /mnt/user/USER/emulated of the system's packages (libahl_d_path, AHL 8.3 §15): vold's FUSE mount on a device, where
 * MediaProvider opens what it redacts (openWithFuse). No mount here: open() of it goes to ahl.storage with this thread's id,
 * by which the daemon finds MediaProvider's pending open. Its stable AIDL (version 1) by hand over libbinder_ndk. */
#define _GNU_SOURCE
#include <android/binder_ibinder.h>
#include <android/binder_parcel.h>
#include <android/binder_status.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>

/* resolved while single-threaded (at load, or at an open of an earlier library's constructor), never later: dlsym takes the linker's lock */
static struct {
    int (*open)(const char *, int, ...);
    int (*openat)(int, const char *, int, ...);
    int (*open_2)(const char *, int);
    int (*openat_2)(int, const char *, int);
    AIBinder *(*check_service)(const char *);   /* libbinder_ndk's platform API, not in the NDK's stubs */
} next;
static int32_t resolved;

__attribute__((constructor)) static void resolve_next(void) {
    next.open = (int (*)(const char *, int, ...))dlsym(RTLD_NEXT, "open");
    next.openat = (int (*)(int, const char *, int, ...))dlsym(RTLD_NEXT, "openat");
    next.open_2 = (int (*)(const char *, int))dlsym(RTLD_NEXT, "__open_2");
    next.openat_2 = (int (*)(int, const char *, int))dlsym(RTLD_NEXT, "__openat_2");
    next.check_service = (AIBinder * (*)(const char *))dlsym(RTLD_DEFAULT, "AServiceManager_checkService");
    __atomic_store_n(&resolved, 1, __ATOMIC_RELEASE);
}
#define NEXT(f) (__atomic_load_n(&resolved, __ATOMIC_ACQUIRE) != 0 ? next.f : (resolve_next(), next.f))

static void *on_create(void *args) { return args; }
static void on_destroy(void *data) { (void)data; }
static binder_status_t on_transact(AIBinder *b, transaction_code_t code, const AParcel *in, AParcel *out) {
    (void)b; (void)code; (void)in; (void)out;
    return STATUS_UNKNOWN_TRANSACTION;
}

#define STORAGE_OPEN (FIRST_CALL_TRANSACTION + 3)   /* IStorage.open, the fourth method */
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
static AIBinder *service;   /* kept once found: the broker's, for the process' life */
static pid_t user;          /* the process that called first: a child forked without exec shares its session */

/* ahl.storage's open: the descriptor, or -errno */
static int32_t storage_open(const char *path, int32_t flags, int32_t mode, int32_t tid) {
    pid_t me = getpid(), none = 0;
    if (!__atomic_compare_exchange_n(&user, &none, me, 0, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE) && none != me) return -ENOENT;
    pthread_mutex_lock(&lock);
    if (service == NULL && NEXT(check_service) != NULL) {
        static AIBinder_Class *cls;
        if (cls == NULL) cls = AIBinder_Class_define("ahl.storage.IStorage", on_create, on_destroy, on_transact);
        AIBinder *b = next.check_service("ahl.storage");
        if (b != NULL && cls != NULL && AIBinder_associateClass(b, cls)) service = b;
        else if (b != NULL) AIBinder_decStrong(b);
    }
    AIBinder *b = service;
    pthread_mutex_unlock(&lock);
    if (b == NULL) return -ENOENT;
    AParcel *in = NULL, *out = NULL;
    int32_t r = -EIO;
    if (AIBinder_prepareTransaction(b, &in) != STATUS_OK) return -EIO;
    if (AParcel_writeString(in, path, (int32_t)strlen(path)) == STATUS_OK && AParcel_writeInt32(in, flags) == STATUS_OK
            && AParcel_writeInt32(in, mode) == STATUS_OK && AParcel_writeInt32(in, tid) == STATUS_OK
            && AIBinder_transact(b, STORAGE_OPEN, &in, &out, 0) == STATUS_OK) {
        AStatus *st = NULL;
        if (AParcel_readStatusHeader(out, &st) == STATUS_OK) {
            if (AStatus_isOk(st)) {
                int fd = -1;
                if (AParcel_readParcelFileDescriptor(out, &fd) == STATUS_OK && fd >= 0) r = fd;
            } else if (AStatus_getExceptionCode(st) == EX_SERVICE_SPECIFIC) {
                r = -AStatus_getServiceSpecificError(st);
            }
            AStatus_delete(st);
        }
    }
    if (in != NULL) AParcel_delete(in);
    if (out != NULL) AParcel_delete(out);
    return r;
}

/* p as /storage/emulated/... into s (PATH_MAX); 0: not below /mnt/user/USER/emulated */
static int32_t on_volume(const char *p, char *s) {
    static const char m[] = "/mnt/user/";
    if (p == NULL || strncmp(p, m, sizeof m - 1) != 0) return 0;
    const char *q = p + sizeof m - 1;
    if (*q < '0' || *q > '9') return 0;
    while (*q >= '0' && *q <= '9') q++;
    if (strncmp(q, "/emulated", 9) != 0 || (q[9] != 0 && q[9] != '/')) return 0;
    return snprintf(s, PATH_MAX, "/storage/emulated%s", q + 9) < PATH_MAX ? 1 : -1;
}

/* v: on_volume's answer for s */
static int by_broker(int32_t v, const char *s, int flags, mode_t mode) {
    if (v < 0) { errno = ENAMETOOLONG; return -1; }
    const int32_t fd = storage_open(s, flags, (int32_t)mode, (int32_t)gettid());
    if (fd < 0) { errno = -fd; return -1; }
    if ((flags & O_CLOEXEC) == 0) fcntl(fd, F_SETFD, 0);
    return fd;
}

static int32_t has_mode(int flags) { return (flags & O_CREAT) != 0 || (flags & O_TMPFILE) == O_TMPFILE; }

int open(const char *p, int flags, ...) {
    mode_t mode = 0;
    if (has_mode(flags)) { va_list a; va_start(a, flags); mode = (mode_t)va_arg(a, int); va_end(a); }
    char s[PATH_MAX];
    const int32_t v = on_volume(p, s);
    if (v != 0) return by_broker(v, s, flags, mode);
    return NEXT(open)(p, flags, mode);
}
int open64(const char *p, int flags, ...) __attribute__((alias("open")));

int openat(int d, const char *p, int flags, ...) {
    mode_t mode = 0;
    if (has_mode(flags)) { va_list a; va_start(a, flags); mode = (mode_t)va_arg(a, int); va_end(a); }
    char s[PATH_MAX];
    const int32_t v = on_volume(p, s);
    if (v != 0) return by_broker(v, s, flags, mode);
    return NEXT(openat)(d, p, flags, mode);
}
int openat64(int d, const char *p, int flags, ...) __attribute__((alias("openat")));

int __open_2(const char *p, int flags) {
    char s[PATH_MAX];
    const int32_t v = on_volume(p, s);
    if (v != 0) return by_broker(v, s, flags, 0);
    return NEXT(open_2)(p, flags);
}

int __openat_2(int d, const char *p, int flags) {
    char s[PATH_MAX];
    const int32_t v = on_volume(p, s);
    if (v != 0) return by_broker(v, s, flags, 0);
    return NEXT(openat_2)(d, p, flags);
}

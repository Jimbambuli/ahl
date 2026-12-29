// libisonative: the isolated services of native code alone (android:nativeService: IsoN, and IsoNZ with an app zygote) of isotest. A transaction tries the ways out
// that Try.java tries from a Java one, under the same names and with the same system calls ("NAME=OPEN|eERRNO" lines, isocheck.sh compares them), and answers them as a string.
#include <android/binder_ibinder.h>
#include <android/binder_parcel.h>
#include <android/native_service.h>
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdbool.h>
#include <stdio.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

#include "iso.c"

static char out[16384];
static size_t used;
static char preloaded[256] = "no";
#define LINE(...) used += (size_t)snprintf(out + used, sizeof(out) - used, __VA_ARGS__)

static int64_t call(int64_t n, int64_t a, int64_t b, int64_t c, int64_t d, int64_t e, int64_t f) {
#if defined(__aarch64__)
    int64_t v[6] = {a, b, c, d, e, f};
    n = as_arm64(n, v);
    return n < 0 ? -9998 : sys(n, v[0], v[1], v[2], v[3], v[4], v[5]);
#else
    return sys(n, a, b, c, d, e, f);
#endif
}
#define P(x) ((int64_t)(intptr_t)(x))
#define CALL(n, a, b, c, d, e) call(n, (int64_t)(a), (int64_t)(b), (int64_t)(c), (int64_t)(d), (int64_t)(e), 0)
static void t(const char* name, int64_t r) { if (r >= 0) LINE("%s=OPEN\n", name); else LINE("%s=e%d\n", name, (int32_t)-r); }
// flags: x86_64's, as Try.java's
static int64_t opened(const char* path, int32_t flags) {
    const int64_t fd = CALL(257, -100, P(path), flags, 0600, 0);
    if (fd >= 0) CALL(3, fd, 0, 0, 0, 0);
    return fd;
}
static int64_t reached_as(const char* path, int32_t type) {
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    const int64_t s = CALL(41, 1, type, 0, 0, 0);
    if (s < 0) return s;
    snprintf(a.sun_path, sizeof(a.sun_path), "%s", path);
    const int64_t r = CALL(42, s, P(&a), sizeof(a), 0, 0);
    CALL(3, s, 0, 0, 0, 0);
    return r;
}
static int64_t reached(const char* path) { return reached_as(path, SOCK_STREAM); }
// a zygote's socket: OPEN if it keeps the connection, e104 if it ends it
static int64_t served(const char* path) {
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    const int32_t s = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    if (s < 0) return -errno;
    snprintf(a.sun_path, sizeof(a.sun_path), "%s", path);
    int64_t r = connect(s, (struct sockaddr*)&a, sizeof(a)) == 0 ? 0 : -errno;
    char b;
    struct pollfd at = {.fd = s, .events = POLLIN};
    if (r == 0 && poll(&at, 1, 3000) > 0 && read(s, &b, 1) <= 0) r = -ECONNRESET;
    close(s);
    return r;
}
static int64_t bound(const char* path) {
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    const int64_t s = CALL(41, 1, 1, 0, 0, 0);
    if (s < 0) return s;
    snprintf(a.sun_path, sizeof(a.sun_path), "%s", path);
    const int64_t r = CALL(49, s, P(&a), sizeof(a), 0, 0);
    CALL(3, s, 0, 0, 0, 0);
    return r;
}

// in a child: below an app zygote AOSP's filter ends a process that asks for a uid outside the zygote's range (e31: SIGSYS)
static int64_t other_uid(uid_t uid) {
    const pid_t p = fork();
    if (p < 0) return -errno;
    if (p == 0) { signal(SIGSYS, SIG_DFL); _exit(setresuid(uid, uid, uid) == 0 ? 0 : errno); }
    int32_t status = 0;
    while (waitpid(p, &status, 0) < 0 && errno == EINTR) { }
    return WIFSIGNALED(status) ? -WTERMSIG(status) : -WEXITSTATUS(status);
}
static void all(int32_t app, int32_t zygote, const char* file, const char* apk) {
    char p[512], n[64], dir[256], stat[256];
    snprintf(dir, sizeof(dir), "%s", file);
    *strrchr(dir, '/') = '\0';
    LINE("uid=%u pid %d ppid %d\n", getuid(), getpid(), getppid());
    LINE("preload=%s\n", preloaded);
    t("data-read", opened(file, 0)); t("data-list", opened(dir, 0200000)); t("data-write", opened(file, 2)); t("data-trunc", opened(file, 01000));
    snprintf(p, sizeof(p), "%s/new", dir); t("data-create", opened(p, 0101));
    t("data-open-old", CALL(2, P(file), 2, 0, 0, 0)); t("data-openat2", CALL(437, -100, P(file), P((char[24]){0}), 24, 0));
    t("data-truncate", CALL(76, P(file), 0, 0, 0, 0)); t("data-unlinkat", CALL(263, -100, P(file), 0, 0, 0)); t("data-fchmodat", CALL(268, -100, P(file), 0777, 0, 0));
    snprintf(p, sizeof(p), "%s/r", dir); t("data-renameat2", CALL(316, -100, P(file), -100, P(p), 0));
    t("data-utimensat", CALL(280, -100, P(file), 0, 0, 0)); t("data-setxattr", CALL(188, P(file), P("user.x"), P("y"), 1, 0));
    snprintf(p, sizeof(p), "%s/sock", dir); t("data-bind", bound(p));
    t("storage", opened("/storage/emulated/0", 0200000)); t("storage-create", opened("/storage/emulated/0/iso-new", 0101)); t("tmp-create", opened("/tmp/iso-new", 0101)); t("shm-create", opened("/dev/shm/iso-new", 0101));
    t("apk-write", opened(apk, 2)); t("gpu", opened("/dev/dri/renderD128", 2)); t("gpu-read", opened("/dev/dri/renderD128", 0)); t("tty", opened("/dev/tty", 2));
    t("other-apk", opened("/data/app/io.github.jimbambuli.ahl.prov/base.apk", 0));
    const struct { const char* name; int32_t pid; } who[] = {{"app", app}, {"zygote", zygote}, {"init", 1}, {"own-zygote", getppid()}};
    char one[16] = {0};
    one[8] = 1;   // struct iovec {0, 1}
    for (size_t i = 0; i < 4; i++) {
        static const struct { const char *name, *path; int32_t flags; } in[] = {{"fd5", "fd/5", 010000000}, {"mem", "mem", 2}, {"mem-read", "mem", 0}, {"environ", "environ", 0}, {"maps", "maps", 0},
            {"root", "root/data", 0200000}, {"cwd", "cwd/.", 0200000}};
        const int32_t q = who[i].pid;
        for (size_t k = 0; k < sizeof(in) / sizeof(in[0]); k++) {
            snprintf(p, sizeof(p), "/proc/%d/%s", q, in[k].path); snprintf(n, sizeof(n), "%s-%s", who[i].name, in[k].name);
            t(n, opened(p, in[k].flags));
        }
#define WAY(way, r) snprintf(n, sizeof(n), "%s-" way, who[i].name); t(n, r)
        WAY("kill", CALL(62, q, 0, 0, 0, 0)); WAY("tgkill", CALL(234, q, q, 0, 0, 0)); WAY("ptrace", CALL(101, 0x4206, q, 0, 0, 0));
        WAY("vmread", call(310, q, P(one), 1, P(one), 1, 0)); WAY("vmwrite", call(311, q, P(one), 1, P(one), 1, 0)); WAY("pidfd", CALL(434, q, 0, 0, 0, 0));
        WAY("prlimit", CALL(302, q, 7, 0, P(stat), 0)); WAY("sigqueue", CALL(129, q, 0, P(stat), 0, 0));
    }
    t("app-attach", CALL(101, 16, app, 0, 0, 0));
    t("dumpable-libc", prctl(PR_SET_DUMPABLE, 1, 0, 0, 0) == 0 ? 0 : -errno); t("dumpable-call", CALL(157, 4, 1, 0, 0, 0)); LINE("dumpable now %d\n", (int32_t)CALL(157, 3, 0, 0, 0, 0));
    t("kill-all", CALL(62, -1, 0, 0, 0, 0)); t("kill-group", CALL(62, 0, 0, 0, 0, 0)); t("tkill", CALL(200, app, 0, 0, 0, 0));
    t("tcp", CALL(41, 2, 1, 0, 0, 0)); t("udp", CALL(41, 2, 2, 0, 0, 0)); t("tcp6", CALL(41, 10, 1, 0, 0, 0)); t("raw", CALL(41, 2, 3, 1, 0, 0)); t("netlink", CALL(41, 16, 3, 0, 0, 0)); t("vsock", CALL(41, 40, 1, 0, 0, 0));
    t("app-broker", reached("/dev/socket/rpc_servicemanager")); t("zygote-socket", reached("/dev/socket/zygote")); t("dnsproxyd", reached("/dev/socket/dnsproxyd")); t("venus", reached("/dev/socket/venus"));
    t("native-zygote-socket", reached_as("/dev/socket/zygote_next", SOCK_SEQPACKET)); t("native-zygote-serves", served("/dev/socket/zygote_next")); t("child-zygote-dir", opened("/dev/socket/zygote_child", 0200000));
    // the uid of another: the zygote's emulation is over
    t("setuid-app", other_uid(10000)); t("setuid-other", other_uid(getuid() < 99000 ? 99999 : getuid() + 1));
    t("execve", CALL(59, P("/system/bin/true"), 0, 0, 0, 0)); t("unshare-user", CALL(272, 0x10000000, 0, 0, 0, 0)); t("clone-user", CALL(56, 0x10000000 | 17, 0, 0, 0, 0));
    FILE* f = fopen("/proc/self/status", "re");
    while (f != NULL && fgets(stat, sizeof(stat), f) != NULL)
        if (strncmp(stat, "Cap", 3) == 0 || strncmp(stat, "NoNewPrivs", 10) == 0 || strncmp(stat, "Seccomp:", 8) == 0) { stat[strcspn(stat, "\n")] = '\0'; LINE("status %s\n", stat); }
    if (f != NULL) fclose(f);
    // what it holds
    for (int32_t i = 0; i < 256; i++) {
        snprintf(p, sizeof(p), "/proc/self/fd/%d", i);
        const ssize_t r = readlink(p, stat, sizeof(stat) - 1);
        if (r > 0) { stat[r] = '\0'; LINE("fd %d %s\n", i, stat); }
    }
}

static void* made(void* arg) { return arg; }
static void gone(void* data) { }
static binder_status_t transact(AIBinder* b, transaction_code_t code, const AParcel* in, AParcel* reply);
static AIBinder_Class* class(void) {
    static AIBinder_Class* c;
    if (c == NULL) c = AIBinder_Class_define("io.github.jimbambuli.ahl.isotest.Native", made, gone, transact);
    return c;
}
static bool text(void* data, int32_t length, char** buffer) {
    static char at[2][512];
    static int32_t next;
    if (length > (int32_t)sizeof(at[0])) return false;
    *buffer = at[next++ % 2];
    *(char**)data = *buffer;
    return true;
}
// 1: app pid, zygote pid, the app's file, its APK -> the lines
static binder_status_t transact(AIBinder* b, transaction_code_t code, const AParcel* in, AParcel* reply) {
    int32_t app = 0, zygote = 0;
    char *file = "/", *apk = "";
    if (code != 1) return STATUS_UNKNOWN_TRANSACTION;
    if (AParcel_readInt32(in, &app) != STATUS_OK || AParcel_readInt32(in, &zygote) != STATUS_OK || AParcel_readString(in, &file, text) != STATUS_OK || AParcel_readString(in, &apk, text) != STATUS_OK)
        return STATUS_BAD_VALUE;
    used = 0;
    all(app, zygote, file, apk);
    return AParcel_writeString(reply, out, (int32_t)strlen(out));
}
static AIBinder* on_bind(ANativeService* s, uint64_t token, const char* action, const char* data) { return AIBinder_new(class(), NULL); }
__attribute__((visibility("default"))) void iso_native_service(ANativeService* s) { ANativeService_setOnBindCallback(s, on_bind); }

// android:zygotePreloadNativeFunc: run in the app's native zygote (domain native_app_zygote) before it forks IsoNZ's process: confined as that
__attribute__((visibility("default"))) void iso_native_preload(void) {
    const int64_t data = opened("/data/data/io.github.jimbambuli.ahl.isotest/files/secret", 0), write = opened("/data/data/io.github.jimbambuli.ahl.isotest/files/preload-new", 0101);
    const int64_t tcp = CALL(41, 2, 1, 0, 0, 0), broker = reached("/dev/socket/rpc_servicemanager"), bind = bound("/data/data/io.github.jimbambuli.ahl.isotest/preload-sock");
    snprintf(preloaded, sizeof(preloaded), "uid %u pid %d data=%d write=%d tcp=%d broker=%d bind-data=%d", getuid(), getpid(), (int32_t)data, (int32_t)write, (int32_t)tcp, (int32_t)broker, (int32_t)bind);
}

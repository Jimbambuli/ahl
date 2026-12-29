// What an app's native code sees of its process: "WAY SUBJECT|VALUE" lines, by libc (C) and by direct system calls (D), read while the
// library is loaded (constructor, JNI_OnLoad) and later.
#define _GNU_SOURCE
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <jni.h>
#include <limits.h>
#include <link.h>
#include <pthread.h>
#include <sched.h>
#include <setjmp.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/auxv.h>
#include <sys/mman.h>
#include <sys/prctl.h>
#include <sys/ptrace.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/system_properties.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <sys/utsname.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "../../missing.h"

static char early[1 << 17];   // what was seen before the app gave a file
static size_t early_n;
static FILE* out;

static void say(const char* f, ...) {
    va_list ap;
    va_start(ap, f);
    if (out != NULL) vfprintf(out, f, ap);
    else if (early_n < sizeof(early)) {
        int32_t n = vsnprintf(early + early_n, sizeof(early) - early_n, f, ap);
        if (n > 0) early_n += (size_t)n;
    }
    va_end(ap);
}

// a system call without libc; the kernel's answer (-errno)
static int64_t sys(int64_t n, int64_t a, int64_t b, int64_t c, int64_t d, int64_t e) {
#if defined(__aarch64__)
    register int64_t x8 __asm__("x8") = n, x0 __asm__("x0") = a, x1 __asm__("x1") = b, x2 __asm__("x2") = c, x3 __asm__("x3") = d, x4 __asm__("x4") = e, x5 __asm__("x5") = 0;
    __asm__ volatile("svc #0" : "+r"(x0) : "r"(x8), "r"(x1), "r"(x2), "r"(x3), "r"(x4), "r"(x5) : "memory", "cc");
    return x0;
#else
    int64_t r;
    register int64_t r10 __asm__("r10") = d, r8 __asm__("r8") = e;
    __asm__ volatile("syscall" : "=a"(r) : "a"(n), "D"(a), "S"(b), "d"(c), "r"(r10), "r"(r8) : "rcx", "r11", "memory");
    return r;
#endif
}
static int64_t libc(int64_t n, int64_t a, int64_t b, int64_t c, int64_t d, int64_t e) {
    int64_t r = syscall(n, a, b, c, d, e);
    return r == -1 ? -errno : r;
}
typedef int64_t (*call)(int64_t, int64_t, int64_t, int64_t, int64_t, int64_t);

// a file as "WAY PATH|LINE" lines, zero bytes as spaces
static void file(const char* way, call f, const char* path) {
    static __thread char b[1 << 16];
    int32_t libc_way = f == NULL, fd = libc_way ? open(path, O_RDONLY | O_CLOEXEC) : (int32_t)f(__NR_openat, AT_FDCWD, (int64_t)path, O_RDONLY | O_CLOEXEC, 0, 0);
    if (fd < 0) { say("%s %s|open: %d\n", way, path, libc_way ? errno : -fd); return; }
    size_t k = 0;
    int32_t lines = 0;
    for (;;) {
        int64_t n = libc_way ? read(fd, b + k, sizeof(b) - k - 1) : f(__NR_read, fd, (int64_t)(b + k), (int64_t)(sizeof(b) - k - 1), 0, 0);
        if (n < 0) say("%s %s|read: %d\n", way, path, libc_way ? errno : (int32_t)-n);
        size_t have = k + (n > 0 ? (size_t)n : 0), from = 0;
        for (size_t i = k; i < have; i++) {
            if (b[i] == 0) b[i] = ' ';
            if (b[i] != '\n') continue;
            b[i] = 0;
            say("%s %s|%s\n", way, path, b + from);
            lines++;
            from = i + 1;
        }
        if (n <= 0) { b[have] = 0; if (from < have || lines == 0) say("%s %s|%s\n", way, path, b + from); break; }
        memmove(b, b + from, have - from);
        k = have - from;
        if (k > sizeof(b) - 2) k = 0;
    }
    if (libc_way) close(fd); else f(__NR_close, fd, 0, 0, 0, 0);
}

// every thread's privileges, by direct system calls
static void threads(const char* when) {
    DIR* d = opendir("/proc/self/task");
    if (d == NULL) { say("T %s|opendir: %d\n", when, errno); return; }
    for (struct dirent* e; (e = readdir(d)) != NULL;) {
        if (e->d_name[0] == '.') continue;
        char p[64], b[4096], l[512] = "";
        snprintf(p, sizeof(p), "/proc/self/task/%s/status", e->d_name);
        int32_t fd = (int32_t)sys(__NR_openat, AT_FDCWD, (int64_t)p, O_RDONLY, 0, 0);
        if (fd < 0) { say("T %s %s|open: %d\n", when, e->d_name, -fd); continue; }
        int64_t n = sys(__NR_read, fd, (int64_t)b, sizeof(b) - 1, 0, 0);
        sys(__NR_close, fd, 0, 0, 0, 0);
        b[n > 0 ? n : 0] = 0;
        char* s;
        for (char* t = strtok_r(b, "\n", &s); t != NULL; t = strtok_r(NULL, "\n", &s)) {
            static const char* const w[] = {"Name:", "TracerPid:", "CapPrm:", "CapBnd:", "NoNewPrivs:", "Seccomp:", "Seccomp_filters:", "SigBlk:"};
            for (size_t i = 0; i < sizeof(w) / sizeof(w[0]); i++) if (strncmp(t, w[i], strlen(w[i])) == 0) { strlcat(l, t, sizeof(l)); strlcat(l, " ", sizeof(l)); }
        }
        for (char* t = l; *t != 0; t++) if (*t == '\t') *t = ' ';
        say("T %s %s|%s\n", when, atoi(e->d_name) == getpid() ? "main" : "thread", l);
    }
    closedir(d);
    say("T %s self|prctl libc nnp %d seccomp %d direct nnp %lld seccomp %lld\n", when, prctl(PR_GET_NO_NEW_PRIVS, 0, 0, 0, 0), prctl(PR_GET_SECCOMP, 0, 0, 0, 0),
        (long long)sys(__NR_prctl, PR_GET_NO_NEW_PRIVS, 0, 0, 0, 0), (long long)sys(__NR_prctl, PR_GET_SECCOMP, 0, 0, 0, 0));
}

static void info(const char* p) {
    struct stat s = {0}, t = {0};
    int64_t c = stat(p, &s) == 0 ? 0 : -errno, d = sys(__NR_newfstatat, AT_FDCWD, (int64_t)p, (int64_t)&t, 0, 0);
    say("C stat %s|%lld uid %u gid %u mode %o nlink %llu\n", p, (long long)c, s.st_uid, s.st_gid, s.st_mode, (unsigned long long)s.st_nlink);
    say("D stat %s|%lld uid %u gid %u mode %o nlink %llu\n", p, (long long)d, t.st_uid, t.st_gid, t.st_mode, (unsigned long long)t.st_nlink);
    char l[512];
    ssize_t n = readlink(p, l, sizeof(l) - 1);
    if (n >= 0) { l[n] = 0; say("C link %s|%s\n", p, l); }
    n = (ssize_t)sys(__NR_readlinkat, AT_FDCWD, (int64_t)p, (int64_t)l, sizeof(l) - 1, 0);
    if (n >= 0) { l[n] = 0; say("D link %s|%s\n", p, l); }
    static const int32_t modes[] = {R_OK, W_OK, X_OK};
    for (int32_t i = 0; i < 3; i++) say("C access %d %s|%d\n", modes[i], p, access(p, modes[i]) == 0 ? 0 : errno);
}

static void list(const char* p) {
    DIR* d = opendir(p);
    if (d == NULL) { say("C list %s|opendir: %d\n", p, errno); return; }
    for (struct dirent* e; (e = readdir(d)) != NULL;) if (e->d_name[0] != '.' && (e->d_name[0] < '0' || e->d_name[0] > '9')) say("C list %s|%s\n", p, e->d_name);
    closedir(d);
}

static int32_t object(struct dl_phdr_info* i, size_t n, void* arg) {
    (void)n; (void)arg;
    say("C object|%s\n", i->dlpi_name);
    return 0;
}

static void prop_value(void* c, const char* n, const char* v, uint32_t s) { (void)c; (void)s; say("C prop %s|%s\n", n, v); }
static void prop(const prop_info* p, void* c) { __system_property_read_callback(p, prop_value, c); }

static __attribute__((unused)) sigjmp_buf back;
static volatile int32_t got, got_code;
__attribute__((unused)) static void caught(int s, siginfo_t* i, void* u) { (void)u; got = s; got_code = i->si_code; siglongjmp(back, 1); }

// in a child: what a process may do to itself and its parent
static void child(const char* what, int32_t (*f)(void)) {
    pid_t p = fork();
    if (p == 0) _exit(f());
    int32_t st = -1;
    if (p > 0) waitpid(p, &st, 0);
    say("C child %s|%s %d\n", what, WIFEXITED(st) ? "exit" : "signal", WIFEXITED(st) ? WEXITSTATUS(st) : WTERMSIG(st));
}
static int32_t traceme(void) { return ptrace(PTRACE_TRACEME, 0, 0, 0) == 0 ? 0 : errno; }
static int32_t attach(void) { pid_t p = getppid(); if (ptrace(PTRACE_ATTACH, p, 0, 0) != 0) return errno; waitpid(p, NULL, __WALL); ptrace(PTRACE_DETACH, p, 0, 0); return 0; }
// ... reads and writes a word of it
static volatile long word = 77;
static int32_t debug(void) {
    pid_t p = getppid(); if (ptrace(PTRACE_ATTACH, p, 0, 0) != 0) return errno;
    waitpid(p, NULL, __WALL); errno = 0; const long v = ptrace(PTRACE_PEEKDATA, p, (void*)&word, 0);
    const int32_t r = errno != 0 || v != 77 ? 201 : ptrace(PTRACE_POKEDATA, p, (void*)&word, (void*)(v + 1)) != 0 ? 202 : 0;
    ptrace(PTRACE_DETACH, p, 0, 0); return r;
}
static int32_t child_nnp(void) { return prctl(PR_GET_NO_NEW_PRIVS, 0, 0, 0, 0) * 10 + prctl(PR_GET_SECCOMP, 0, 0, 0, 0); }
static int32_t alarmed(void) { alarm(1); sleep(3); return 0; }   // SIGALRM without a handler ends it
static int32_t own_mem(void) { int32_t fd = open("/proc/self/mem", O_RDONLY); return fd < 0 ? errno : 0; }
static int32_t own_maps(void) { int32_t fd = open("/proc/self/maps", O_RDONLY); char c; return fd < 0 ? errno : read(fd, &c, 1) == 1 ? 0 : 200; }

#if defined(__aarch64__)
#define REG(n) {uint64_t v = 0; got = 0; if (sigsetjmp(back, 1) == 0) __asm__ volatile("mrs %0, " #n : "=r"(v)); \
    if (got) say("C reg " #n "|signal %d code %d\n", got, got_code); else say("C reg " #n "|%llx\n", (unsigned long long)v);}
// an instruction of each optional feature with its bit of AT_HWCAP: it runs, or raises SIGILL (uscat's: SIGBUS)
#define RUNS(name, bit, ext, insn) {got = 0; if (sigsetjmp(back, 1) == 0) __asm__ volatile(".arch armv8.5-a\n.arch_extension " ext "\n" insn "\n" \
    ::"r"(line) : "x9", "x10", "x11", "x12", "x13", "v0", "v1", "v2", "v3", "cc", "memory"); \
    say("C feature " name "|%s %s\n", (getauxval(AT_HWCAP) >> (bit)) & 1 ? "told" : "not told", got == 0 ? "runs" : got == SIGILL ? "SIGILL" : "other signal");}
static void features(void) {
    static uint64_t line[16] __attribute__((aligned(64)));
    RUNS("aes", 3, "crypto", "aese v0.16b, v1.16b") RUNS("pmull", 4, "crypto", "pmull v0.1q, v1.1d, v2.1d") RUNS("sha1", 5, "crypto", "sha1h s0, s1") RUNS("sha2", 6, "crypto", "sha256su0 v0.4s, v1.4s")
    RUNS("crc32", 7, "crc", "crc32x w9, w10, x11") RUNS("atomics", 8, "lse", "ldadd x9, x10, [%0]") RUNS("fphp", 9, "fp16", "fadd h0, h1, h2") RUNS("asimdhp", 10, "fp16", "fadd v0.8h, v1.8h, v2.8h")
    RUNS("asimdrdm", 12, "rdm", "sqrdmlah v0.4s, v1.4s, v2.4s") RUNS("jscvt", 13, "fp", "fjcvtzs w9, d0") RUNS("fcma", 14, "simd", "fcadd v0.4s, v1.4s, v2.4s, #90") RUNS("lrcpc", 15, "rcpc", "ldapr x9, [%0]")
    RUNS("dcpop", 16, "fp", "dc cvap, %0") RUNS("sha3", 17, "sha3", "eor3 v0.16b, v1.16b, v2.16b, v3.16b") RUNS("sm3", 18, "sm4", "sm3partw1 v0.4s, v1.4s, v2.4s") RUNS("sm4", 19, "sm4", "sm4e v0.4s, v1.4s")
    RUNS("asimddp", 20, "dotprod", "sdot v0.4s, v1.16b, v2.16b") RUNS("sha512", 21, "sha3", "sha512su0 v0.2d, v1.2d") RUNS("sve", 22, "sve", "cntb x9") RUNS("asimdfhm", 23, "fp16fml", "fmlal v0.4s, v1.4h, v2.4h")
    RUNS("uscat", 25, "lse", "mov x9, %0\nadd x9, x9, #4\nldadd x10, x11, [x9]") RUNS("ilrcpc", 26, "rcpc", "ldapur x9, [%0]") RUNS("flagm", 27, "fp", "cfinv") RUNS("sb", 29, "sb", "sb")
}
static void registers(void) {
    struct sigaction a = {.sa_sigaction = caught, .sa_flags = SA_SIGINFO | SA_ONSTACK}, o, b;
    sigaction(SIGILL, &a, &o); sigaction(SIGBUS, &a, &b);
    REG(ctr_el0) REG(dczid_el0) REG(cntfrq_el0) REG(fpcr) REG(fpsr)
    if (getauxval(AT_HWCAP) & (1 << 11)) { REG(midr_el1) REG(id_aa64isar0_el1) REG(id_aa64isar1_el1) REG(id_aa64pfr0_el1) REG(id_aa64pfr1_el1) REG(id_aa64mmfr0_el1) }
    features();
    sigaction(SIGILL, &o, NULL); sigaction(SIGBUS, &b, NULL);
    uint64_t c0, c1, f;
    struct timespec t0, t1;
    clock_gettime(CLOCK_MONOTONIC, &t0);
    __asm__ volatile("isb\n mrs %0, cntvct_el0" : "=r"(c0));
    usleep(200000);
    clock_gettime(CLOCK_MONOTONIC, &t1);
    __asm__ volatile("isb\n mrs %0, cntvct_el0" : "=r"(c1));
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(f));
    double s = (double)(t1.tv_sec - t0.tv_sec) + (double)(t1.tv_nsec - t0.tv_nsec) / 1e9;
    say("C cntvct|ticks per second / cntfrq = %.3f, since boot / monotonic = %.2f\n", (double)(c1 - c0) / s / (double)f, (double)c1 / (double)f / (double)t1.tv_sec);
}
#else
static void registers(void) {}
#endif

#define SHARED "/storage/emulated/0"
#define OWN SHARED "/Android/data/io.github.jimbambuli.ahl.envtest/files"
static int32_t by_name(const void* a, const void* b) { return strcmp(*(char* const*)a, *(char* const*)b); }
// the shared storage, "S WAY SUBJECT|VALUE": the same lines as the app's Java code writes (Main.shared)
static void shared(const char* way, call f) {
    static const char* const paths[] = {SHARED, SHARED "/Download", SHARED "/Download/envtest.txt", SHARED "/Android", SHARED "/Android/data", OWN, OWN "/own.txt", SHARED "/none", "/sdcard/Download/envtest.txt"};
    for (size_t i = 0; i < sizeof(paths) / sizeof(paths[0]); i++) {
        struct stat s = {0};
        const int64_t r = f(__NR_newfstatat, AT_FDCWD, (int64_t)paths[i], (int64_t)&s, 0, 0);
        if (r != 0) say("S %s stat %s|%lld\n", way, paths[i], (long long)-r);
        else say("S %s stat %s|uid %u gid %u mode %o nlink %llu size %lld\n", way, paths[i], s.st_uid, s.st_gid, s.st_mode, (unsigned long long)s.st_nlink, S_ISREG(s.st_mode) ? (long long)s.st_size : -1);
        const int32_t fd = (int32_t)f(__NR_openat, AT_FDCWD, (int64_t)paths[i], O_RDONLY | O_CLOEXEC, 0, 0);
        if (fd < 0) { say("S %s open %s|%d\n", way, paths[i], -fd); continue; }
        char p[64], l[512] = "", b[1 << 15];
        snprintf(p, sizeof(p), "/proc/self/fd/%d", fd);
        const int64_t n = f(__NR_readlinkat, AT_FDCWD, (int64_t)p, (int64_t)l, sizeof(l) - 1, 0);
        say("S %s name %s|%s\n", way, paths[i], n > 0 ? l : "none");
        if (S_ISREG(s.st_mode)) {
            const int64_t got = f(__NR_read, fd, (int64_t)b, sizeof(b) - 1, 0, 0);
            b[got > 0 ? got : 0] = 0;
            say("S %s read %s|%s\n", way, paths[i], b);
        } else {
            char* names[512];
            size_t k = 0;
            for (int64_t got; (got = f(__NR_getdents64, fd, (int64_t)b, sizeof(b), 0, 0)) > 0;)
                for (int64_t at = 0; at < got;) {
                    struct dirent* e = (struct dirent*)(b + at);   // (bionic's is the kernel's linux_dirent64)
                    if (strcmp(e->d_name, ".") != 0 && strcmp(e->d_name, "..") != 0 && k < 512) names[k++] = strdup(e->d_name);
                    at += e->d_reclen;
                }
            qsort(names, k, sizeof(names[0]), by_name);
            say("S %s list %s|", way, paths[i]);
            for (size_t j = 0; j < k; j++) { say("%s ", names[j]); free(names[j]); }
            say("\n");
        }
        f(__NR_close, fd, 0, 0, 0, 0);
    }
    static const char* const links[] = {"/sdcard", "/storage/self/primary"};
    for (size_t i = 0; i < 2; i++) {
        char l[512] = "";
        const int64_t n = f(__NR_readlinkat, AT_FDCWD, (int64_t)links[i], (int64_t)l, sizeof(l) - 1, 0);
        if (n > 0) say("S %s link %s|%s\n", way, links[i], l); else say("S %s link %s|%lld\n", way, links[i], (long long)-n);
    }
    if (f(__NR_chdir, (int64_t)"/sdcard/Download", 0, 0, 0, 0) == 0) {
        char l[512] = "";
        f(__NR_getcwd, (int64_t)l, sizeof(l), 0, 0, 0);
        say("S %s cwd|%s\n", way, l);
        chdir("/");
    }
}

// every file of /proc beside the processes, "P WAY PATH|ERRNO" (0: opened), and directories that cannot be listed
static void walk(const char* path) {
    DIR* d = opendir(path);
    if (d == NULL) { say("P dir %s|%d\n", path, errno); return; }
    for (struct dirent* e; (e = readdir(d)) != NULL;) {
        if (e->d_name[0] == '.' || (strcmp(path, "/proc") == 0 && e->d_name[0] >= '0' && e->d_name[0] <= '9')) continue;
        char p[PATH_MAX];
        struct stat s;
        snprintf(p, sizeof(p), "%s/%s", path, e->d_name);
        if (lstat(p, &s) != 0) { say("P stat %s|%d\n", p, errno); continue; }
        if (S_ISLNK(s.st_mode)) continue;
        if (S_ISDIR(s.st_mode)) { walk(p); continue; }
        const int32_t c = open(p, O_RDONLY | O_CLOEXEC | O_NONBLOCK), ce = c < 0 ? errno : 0;
        if (c >= 0) close(c);
        const int32_t k = (int32_t)sys(__NR_openat, AT_FDCWD, (int64_t)p, O_RDONLY | O_CLOEXEC | O_NONBLOCK, 0, 0);
        if (k >= 0) close(k);
        say("P C %s|%d\nP D %s|%d\n", p, ce, p, k < 0 ? -k : 0);
    }
    closedir(d);
}

// a new connection to the app's render server that has answered; WHAT is sent then, and once more a question: 1 it answers still, 0 it ended the connection, -1 no server
static int32_t rendering(uint32_t what) {
    struct sockaddr_un at = {.sun_family = AF_UNIX, .sun_path = "/dev/socket/venus"};
    struct timeval bound = {.tv_sec = 5};
    const uint32_t hello[] = {4, 8 /* VCMD_CREATE_RENDERER */, 0}, version[] = {1, 11 /* VCMD_PROTOCOL_VERSION */, 5}, ask[] = {1, what, 0};
    uint32_t answer[3];
    int32_t s = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0), r = -1;
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &bound, sizeof(bound));
    if (connect(s, (struct sockaddr*)&at, sizeof(at)) == 0 && send(s, hello, sizeof(hello), MSG_NOSIGNAL) > 0 && send(s, version, sizeof(version), MSG_NOSIGNAL) > 0 &&
        recv(s, answer, sizeof(answer), MSG_WAITALL) == sizeof(answer) && answer[1] == 11) {
        send(s, ask, sizeof(ask), MSG_NOSIGNAL);
        r = recv(s, answer, sizeof(answer), MSG_WAITALL) == sizeof(answer);
    }
    close(s);
    return r;
}

static void everything(void) {
    say("C render server|asked again %d, DRM syncobj made %d\n", rendering(11), rendering(25 /* VCMD_DRM_SYNC_CREATE */));
    shared("C", libc);
    shared("D", sys);
    walk("/proc");
    { int32_t c = setpriority(PRIO_PROCESS, 0, -4) == 0 ? 0 : errno; say("C setpriority|%d\nC libc chown|%d\n", c, chown(OWN "/../..", 1, 1) == 0 ? 0 : errno); }
    static const char* const files[] = {"/proc/self/status", "/proc/self/stat", "/proc/self/maps", "/proc/self/mounts", "/proc/self/mountinfo", "/proc/self/cmdline",
        "/proc/self/environ", "/proc/self/attr/current", "/proc/self/attr/prev", "/proc/self/cgroup", "/proc/self/limits", "/proc/self/comm", "/proc/self/oom_score_adj",
        "/proc/self/wchan", "/proc/self/personality", "/proc/self/timerslack_ns", "/proc/self/loginuid", "/proc/self/uid_map", "/proc/cpuinfo", "/proc/version", "/proc/cmdline", "/proc/meminfo",
        "/proc/stat", "/proc/uptime", "/proc/loadavg", "/proc/filesystems", "/proc/modules", "/proc/devices", "/proc/misc", "/proc/net/tcp", "/proc/net/unix", "/proc/net/dev", "/proc/net/route",
        "/proc/sys/kernel/osrelease", "/proc/sys/kernel/random/boot_id", "/proc/sys/kernel/randomize_va_space", "/proc/sys/vm/overcommit_memory", "/proc/sys/vm/mmap_min_addr", "/proc/sys/fs/pipe-max-size",
        "/sys/devices/system/cpu/possible", "/sys/devices/system/cpu/present", "/sys/devices/system/cpu/online", "/sys/devices/system/cpu/cpu0/cpufreq/cpuinfo_max_freq",
        "/sys/devices/system/cpu/cpu0/regs/identification/midr_el1", "/sys/fs/selinux/enforce", "/sys/fs/selinux/policyvers", "/sys/class/net", "/sys/kernel/mm/transparent_hugepage/enabled"};
    for (size_t i = 0; i < sizeof(files) / sizeof(files[0]); i++) { file("C", NULL, files[i]); file("D", sys, files[i]); }
    static const char* const paths[] = {"/", "/proc", "/proc/self", "/proc/self/exe", "/proc/self/cwd", "/proc/self/root", "/proc/self/maps", "/proc/self/mem", "/proc/self/fd", "/proc/1", "/proc/1/cmdline",
        "/data", "/data/app", "/data/data", "/data/user", "/data/user/0", "/data/user_de/0", "/data/local/tmp", "/data/misc", "/data/system", "/data/dalvik-cache", "/system", "/system/bin", "/system/bin/app_process", "/system/bin/app_process64",
        "/system/bin/sh", "/system/bin/su", "/system/xbin", "/system/xbin/su", "/system/bin/linker64", "/system/lib64/libc.so", "/system/lib64/arm64/libc.so", "/system/lib64/libandroid_runtime.so", "/system/build.prop",
        "/vendor", "/vendor/build.prop", "/product", "/apex", "/apex/com.android.runtime/lib64/bionic/libc.so", "/apex/com.android.art/lib64/libart.so", "/sbin", "/bin", "/etc", "/init", "/init.rc", "/default.prop", "/storage", "/storage/emulated/0", "/sdcard", "/mnt", "/tmp", "/usr", "/run", "/lib64", "/home",
        "/dev", "/dev/binder", "/dev/hwbinder", "/dev/vndbinder", "/dev/ashmem", "/dev/kmsg", "/dev/null", "/dev/zero", "/dev/random", "/dev/urandom", "/dev/ptmx", "/dev/pts", "/dev/tty", "/dev/fuse", "/dev/shm", "/dev/kvm", "/dev/socket", "/dev/socket/logdw", "/dev/socket/zygote",
        "/dev/socket/tombstoned_crash", "/dev/__properties__", "/dev/dri", "/dev/dma_heap/system", "/dev/udmabuf", "/dev/input", "/dev/cpuset", "/dev/stdin", "/sys", "/sys/fs/selinux", "/acct", "/config", "/linkerconfig", "/linkerconfig/ld.config.txt", "/metadata", "/odm", "/oem", "/postinstall"};
    for (size_t i = 0; i < sizeof(paths) / sizeof(paths[0]); i++) info(paths[i]);
    static const char* const dirs[] = {"/", "/dev", "/dev/socket", "/dev/__properties__", "/proc", "/proc/self", "/proc/self/ns", "/sys", "/data", "/system", "/system/lib64/arm64", "/apex", "/storage", "/system/bin/arm64"};
    for (size_t i = 0; i < sizeof(dirs) / sizeof(dirs[0]); i++) list(dirs[i]);
    for (int32_t i = 0; i < 256; i++) {
        char p[64], l[512];
        snprintf(p, sizeof(p), "/proc/self/fd/%d", i);
        ssize_t n = readlink(p, l, sizeof(l) - 1);
        if (n > 0) { l[n] = 0; say("C fd|%s\n", l); }
        n = (ssize_t)sys(__NR_readlinkat, AT_FDCWD, (int64_t)p, (int64_t)l, sizeof(l) - 1, 0);
        if (n > 0) { l[n] = 0; say("D fd|%s\n", l); }
    }
    for (uint64_t i = 1; i < 64; i++) {
        errno = 0;
        uint64_t v = getauxval(i);
        if (errno == 0) say("C auxval %llu|%llx %s\n", (unsigned long long)i, (unsigned long long)v, i == AT_PLATFORM || i == AT_BASE_PLATFORM || i == AT_EXECFN ? (v != 0 ? (const char*)v : "-") : "");
    }
    int32_t fd = (int32_t)sys(__NR_openat, AT_FDCWD, (int64_t)"/proc/self/auxv", O_RDONLY, 0, 0);
    uint64_t av[2];
    if (fd < 0) say("D auxv|open: %d\n", -fd);
    else { while (sys(__NR_read, fd, (int64_t)av, 16, 0, 0) == 16) say("D auxv %llu|%llx\n", (unsigned long long)av[0], (unsigned long long)av[1]); close(fd); }
    struct utsname u, v;
    uname(&u); sys(__NR_uname, (int64_t)&v, 0, 0, 0, 0);
    say("C uname|%s %s %s %s %s %s\n", u.sysname, u.nodename, u.release, u.version, u.machine, u.domainname);
    say("D uname|%s %s %s %s %s %s\n", v.sysname, v.nodename, v.release, v.version, v.machine, v.domainname);
    static const struct { const char* n; int64_t op; } ops[] = {{"dumpable", PR_GET_DUMPABLE}, {"nnp", PR_GET_NO_NEW_PRIVS}, {"seccomp", PR_GET_SECCOMP}, {"keepcaps", PR_GET_KEEPCAPS}, {"securebits", PR_GET_SECUREBITS},
        {"timerslack", PR_GET_TIMERSLACK}, {"thp_disable", PR_GET_THP_DISABLE}, {"tagged_addr", 56}, {"pac_keys", 61}, {"sve_vl", 51}, {"sme_vl", 64}, {"mdwe", 66}, {"timing", PR_GET_TIMING}, {"speculation", 52}, {"io_flusher", 58}};
    call ways[] = {libc, sys};
    for (int32_t w = 0; w < 2; w++) {
        const char* k = w == 0 ? "C" : "D";
        call f = ways[w];
        for (size_t i = 0; i < sizeof(ops) / sizeof(ops[0]); i++) say("%s prctl %s|%lld\n", k, ops[i].n, (long long)f(__NR_prctl, ops[i].op, 0, 0, 0, 0));
        int32_t bnd = 0;
        for (int32_t i = 0; i < 41; i++) if (f(__NR_prctl, PR_CAPBSET_READ, i, 0, 0, 0) == 1) bnd++;
        say("%s prctl capbset|%d\n", k, bnd);
        say("%s ids|uid %lld euid %lld gid %lld egid %lld\n", k, (long long)f(__NR_getuid, 0, 0, 0, 0, 0), (long long)f(__NR_geteuid, 0, 0, 0, 0, 0), (long long)f(__NR_getgid, 0, 0, 0, 0, 0), (long long)f(__NR_getegid, 0, 0, 0, 0, 0));
        uint32_t r[3] = {0};
        f(__NR_getresuid, (int64_t)&r[0], (int64_t)&r[1], (int64_t)&r[2], 0, 0);
        say("%s resuid|%u %u %u\n", k, r[0], r[1], r[2]);
        uint32_t g[64];
        int64_t n = f(__NR_getgroups, 64, (int64_t)g, 0, 0, 0);
        say("%s groups|%lld:", k, (long long)n);
        for (int64_t i = 0; i < n; i++) say(" %u", g[i]);
        say("\n%s ppid|%s sid %s pgid %s\n", k, f(__NR_getppid, 0, 0, 0, 0, 0) > 1 ? "other" : "init or outside", f(__NR_getsid, 0, 0, 0, 0, 0) > 0 ? "inside" : "outside", f(__NR_getpgid, 0, 0, 0, 0, 0) > 0 ? "inside" : "outside");
        char cwd[512] = "";
        f(__NR_getcwd, (int64_t)cwd, sizeof(cwd), 0, 0, 0);
        say("%s cwd|%s\n", k, cwd);
        for (int32_t i = 0; i < 12; i++) { struct timespec t = {0}; int64_t q = f(__NR_clock_gettime, i, (int64_t)&t, 0, 0, 0); struct timespec z = {0}; f(__NR_clock_getres, i, (int64_t)&z, 0, 0, 0); say("%s clock %d|%lld res %ld\n", k, i, (long long)q, z.tv_nsec); }
        struct { uint32_t size, policy; uint64_t flags; int32_t nice; uint32_t prio; uint64_t a, b, c; } sa = {0};
        f(__NR_sched_getattr, 0, (int64_t)&sa, 48, 0, 0);
        say("%s sched|policy %u nice %d flags %llu\n", k, sa.policy, sa.nice, (unsigned long long)sa.flags);
    }
    say("C libc ids|uid %u euid %u gid %u egid %u\n", getuid(), geteuid(), getgid(), getegid());
    say("C pagesize|%ld conf cpus %ld online %ld phys %s\n", sysconf(_SC_PAGESIZE), sysconf(_SC_NPROCESSORS_CONF), sysconf(_SC_NPROCESSORS_ONLN), sysconf(_SC_PHYS_PAGES) > 0 ? "yes" : "no");
    for (int32_t i = 1; i < 65; i++) {
        struct sigaction a;
        if (sigaction(i, NULL, &a) != 0) { say("C sigaction %d|errno %d\n", i, errno); continue; }
        Dl_info di = {0};
        void* h = (void*)a.sa_sigaction;
        say("C sigaction %d|%s flags %x restorer %s\n", i, h == (void*)SIG_DFL ? "default" : h == (void*)SIG_IGN ? "ignore" : dladdr(h, &di) ? di.dli_fname : "unknown", (uint32_t)a.sa_flags,
#if defined(SA_RESTORER)
            a.sa_restorer != NULL ? "yes" : "no");
#else
            "-");
#endif
    }
    dl_iterate_phdr(object, NULL);
    static const char* const syms[] = {"open", "getuid", "prctl", "readlink", "execve", "connect", "dlopen", "pthread_create", "__system_property_get", "clock_gettime", "getauxval", "kill", "gettid"};
    for (size_t i = 0; i < sizeof(syms) / sizeof(syms[0]); i++) { Dl_info di = {0}; void* p = dlsym(RTLD_DEFAULT, syms[i]); say("C symbol %s|%s\n", syms[i], p != NULL && dladdr(p, &di) ? di.dli_fname : "none"); }
    extern char** environ;
    for (char** e = environ; *e != NULL; e++) say("C env|%s\n", *e);
    __system_property_foreach(prop, NULL);
    pthread_attr_t at;
    void* sp;
    size_t sz;
    pthread_getattr_np(pthread_self(), &at);
    pthread_attr_getstack(&at, &sp, &sz);
    say("C stack|size %zu contains %s\n", sz, (char*)&at >= (char*)sp && (char*)&at < (char*)sp + sz ? "yes" : "no");
    say("C pointers|stack %p heap %p code %p libc %p\n", (void*)&at, (void*)environ, (void*)everything, dlsym(RTLD_DEFAULT, "open"));
    void* wx = mmap(NULL, 4096, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    say("C mmap rwx|%d\n", wx == MAP_FAILED ? errno : 0);
    child("traceme", traceme);
    child("attach parent", attach);
    for (int32_t direct = 0; direct < 2; direct++) {   // dumpable by libc's prctl, by the system call
        const int64_t r = direct ? syscall(SYS_prctl, PR_SET_DUMPABLE, 1, 0, 0, 0) : prctl(PR_SET_DUMPABLE, 1, 0, 0, 0); word = 77;
        say("C dumpable %s|%d is %d\n", direct ? "call" : "libc", (int32_t)r, prctl(PR_GET_DUMPABLE, 0, 0, 0, 0));
        child(direct ? "attach dumpable parent call" : "attach dumpable parent libc", debug); say("C dumpable word|%ld\n", word);
        prctl(PR_SET_DUMPABLE, 0, 0, 0, 0); say("C dumpable back|%d\n", prctl(PR_GET_DUMPABLE, 0, 0, 0, 0)); child("attach parent again", attach);
    }
    child("nnp*10+seccomp", child_nnp);
    child("own mem", own_mem);
    child("own maps", own_maps);
    FILE* p = popen("id; cat /proc/self/status; uname -a; cat /proc/self/attr/current; echo; env", "r");
    if (p == NULL) say("C popen|%d\n", errno);
    else { char l[2048]; while (fgets(l, sizeof(l), p) != NULL) { l[strcspn(l, "\n")] = 0; say("C shell|%s\n", l); } say("C popen|status %x\n", (uint32_t)pclose(p)); }
    say("C system|status %x\n", (uint32_t)system("exit 3"));
    for (int32_t v = 0; v < 2; v++) {   // again and again: a child on a stack too small fails only now and then
        int32_t good = 0;
        for (int32_t i = 0; i < 25; i++) {
            int32_t st = -1;
            pid_t c = v == 0 ? fork() : vfork();
            if (c == 0) { execl("/system/bin/sh", "sh", "-c", "exit 4", NULL); _exit(100); }
            waitpid(c, &st, 0);
            if (WIFEXITED(st) && WEXITSTATUS(st) == 4) good++;
        }
        say("C %s exec|%d of 25\n", v == 0 ? "fork" : "vfork", good);
    }
    child("alarm", alarmed);
    registers();
}

__attribute__((constructor)) static void loading(void) { threads("constructor"); }

JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM* vm, void* r) { (void)vm; (void)r; threads("onload"); return JNI_VERSION_1_6; }

// where the library loaded from FILE is, as the linker and the kernel name it
JNIEXPORT jstring JNICALL Java_io_github_jimbambuli_ahl_envtest_Main_load(JNIEnv* env, jclass c, jstring file) {
    (void)c;
    const char* p = (*env)->GetStringUTFChars(env, file, NULL);
    char t[1024];
    Dl_info di = {0};
    void* h = dlopen(p, RTLD_NOW | RTLD_LOCAL);
    void* f = h == NULL ? NULL : dlsym(h, "JNI_OnLoad");
    if (h == NULL) snprintf(t, sizeof(t), "%s", dlerror());
    else snprintf(t, sizeof(t), "%s", f != NULL && dladdr(f, &di) ? di.dli_fname : "no symbol");
    (*env)->ReleaseStringUTFChars(env, file, p);
    return (*env)->NewStringUTF(env, t);
}

JNIEXPORT void JNICALL Java_io_github_jimbambuli_ahl_envtest_Main_report(JNIEnv* env, jclass c, jstring path) {
    (void)c;
    const char* p = (*env)->GetStringUTFChars(env, path, NULL);
    FILE* f = fopen(p, "we");
    (*env)->ReleaseStringUTFChars(env, path, p);
    if (f == NULL) return;
    fwrite(early, 1, early_n < sizeof(early) ? early_n : sizeof(early) - 1, f);
    fflush(f);
    out = f;
    threads("later");
    fflush(f);
    char answers[2048], *rest = answers;
    missing(answers, sizeof(answers));
    for (char* l; (l = strsep(&rest, "\n")) != NULL && *l != 0;) say("C missing|%s\n", l);
    everything();
    out = NULL;
    fclose(f);
}

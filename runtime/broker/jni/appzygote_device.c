// LD_PRELOAD of AOSP's app zygote and its forked app processes (bionic, device ART; ahl sandbox appzygote): the app's sandbox
// maps one uid and gives only the zygote two capabilities, until its first fork a third (settle), so calls AOSP's zygote makes as root are reported as success without effect
// (NAMED DEVIATION): unshare(NEWNS), mount MS_SLAVE, PR_CAPBSET_DROP, setgroups, setresuid/gid, setpriority,
// PR_SET_DUMPABLE 1 of an isolated process while it is specialized, capset, chown,
// chmod on read-only mounts.
// SO_PEERCRED of the world's processes (outside the sandbox's pid namespace, this user's, at a socket with a path) reads as the
// system's uid 1000 (the user namespace maps one uid); any other peer outside is nobody, a socket without a peer has uid -1.
// Isolated processes report their isolated uid, get their own broker socket /dev/socket/isolated/UID and are confined by
// jni/seal.h (seccomp + highest Landlock ABI); an app's child zygote is confined like an isolated process. Both stay not dumpable; any other
// process is so only until its own prctl, as on a device.
// Each forked process hands its /proc/self/smaps over on /dev/socket/ahl_smaps (ahl.ProcessMemory; it is not dumpable at its start).
// AHL_SYS/AHL_STORE_FD/AHL_HANDED_FD: Landlock layer limiting /sys (seal_sys_view). AHL_UIDS: shared sandbox of the system's packages,
// where each process reports its uid and uses /dev/socket/uid/UID. AHL_ZYGOTE_SOCKETS: make init's zygote sockets here; this zygote is no app's until its first connection says so (assigned).
// AHL_ZYGOTE_SOCKETS also leaves a process that starts AOSP's native zygote (zygote_next, for services of native code alone) with the first
// request at its socket, as init does; AHL_NATIVE_ZYGOTE: this is that zygote, and all said here of the zygote holds for it and its processes.
// binfmt_misc entries of the native bridge are applied at libc's execve (the world may not register with the kernel).
#define _GNU_SOURCE
#include <signal.h>
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <limits.h>
#include <linux/capability.h>
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <net/if.h>
#include <poll.h>
#include <sched.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mount.h>
#include <sys/system_properties.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/un.h>
#include <sys/wait.h>
#include <unistd.h>

#include "appnet.h"
#include "seal.h"

static uint32_t told;   // one bit per deviation already reported

// Resolved once while single-threaded, never at a call: dlsym takes the linker's lock and deadlocked against Scudo's prctl(PR_SET_VMA) under a size-class lock.
static struct {
    ssize_t (*readlink)(const char*, char*, size_t);
    ssize_t (*readlinkat)(int, const char*, char*, size_t);
    char* (*getcwd)(char*, size_t);
    int (*connect)(int, const struct sockaddr*, socklen_t);
    int (*unshare)(int);
    int (*mount)(const char*, const char*, const char*, unsigned long, const void*);
    int (*prctl)(int, ...);
    int (*chown)(const char*, uid_t, gid_t);
    int (*lchown)(const char*, uid_t, gid_t);
    int (*fchown)(int, uid_t, gid_t);
    int (*chmod)(const char*, mode_t);
    int (*setpriority)(int, id_t, int);
    int (*getsockopt)(int, int, int, void*, socklen_t*);
    const prop_info* (*property_find)(const char*);
    void (*property_read_callback)(const prop_info*, void (*)(void*, const char*, const char*, uint32_t), void*);
    int (*property_get)(const char*, char*);
    int (*log_print)(int, const char*, const char*, ...);   // liblog's, when the program has it
    int (*access)(const char*, int);
    int (*properties_init)(void);   // bionic's __system_properties_init (not in the NDK's libc)
    int (*execve)(const char*, char* const*, char* const*);
    int (*setcontext)(uid_t, bool, const char*, const char*);   // libselinux's selinux_android_setcontext
    int (*open)(const char*, int, ...);
    int (*open_2)(const char*, int);   // bionic's __open_2 (FORTIFY)
    int (*clone3)(struct clone_args*, size_t, int (*)(void*), void*);
    pid_t (*fork)(void);
} next;

static int32_t resolved;

static void resolve_next(void) {
    next.readlink = (ssize_t (*)(const char*, char*, size_t))dlsym(RTLD_NEXT, "readlink");
    next.getcwd = (char* (*)(char*, size_t))dlsym(RTLD_NEXT, "getcwd");
    next.readlinkat = (ssize_t (*)(int, const char*, char*, size_t))dlsym(RTLD_NEXT, "readlinkat");
    next.connect = (int (*)(int, const struct sockaddr*, socklen_t))dlsym(RTLD_NEXT, "connect");
    next.unshare = (int (*)(int))dlsym(RTLD_NEXT, "unshare");
    next.mount = (int (*)(const char*, const char*, const char*, unsigned long, const void*))dlsym(RTLD_NEXT, "mount");
    next.prctl = (int (*)(int, ...))dlsym(RTLD_NEXT, "prctl");
    next.chown = (int (*)(const char*, uid_t, gid_t))dlsym(RTLD_NEXT, "chown");
    next.lchown = (int (*)(const char*, uid_t, gid_t))dlsym(RTLD_NEXT, "lchown");
    next.fchown = (int (*)(int, uid_t, gid_t))dlsym(RTLD_NEXT, "fchown");
    next.chmod = (int (*)(const char*, mode_t))dlsym(RTLD_NEXT, "chmod");
    next.setpriority = (int (*)(int, id_t, int))dlsym(RTLD_NEXT, "setpriority");
    next.getsockopt = (int (*)(int, int, int, void*, socklen_t*))dlsym(RTLD_NEXT, "getsockopt");
    next.property_find = (const prop_info* (*)(const char*))dlsym(RTLD_NEXT, "__system_property_find");
    next.property_read_callback = (void (*)(const prop_info*, void (*)(void*, const char*, const char*, uint32_t), void*))
                                  dlsym(RTLD_NEXT, "__system_property_read_callback");
    next.property_get = (int (*)(const char*, char*))dlsym(RTLD_NEXT, "__system_property_get");
    next.log_print = (int (*)(int, const char*, const char*, ...))dlsym(RTLD_DEFAULT, "__android_log_print");
    next.access = (int (*)(const char*, int))dlsym(RTLD_NEXT, "access");
    next.properties_init = (int (*)(void))dlsym(RTLD_NEXT, "__system_properties_init");
    next.execve = (int (*)(const char*, char* const*, char* const*))dlsym(RTLD_NEXT, "execve");
    next.setcontext = (int (*)(uid_t, bool, const char*, const char*))dlsym(RTLD_NEXT, "selinux_android_setcontext");
    next.open = (int (*)(const char*, int, ...))dlsym(RTLD_NEXT, "open");
    next.open_2 = (int (*)(const char*, int))dlsym(RTLD_NEXT, "__open_2");
    next.clone3 = (int (*)(struct clone_args*, size_t, int (*)(void*), void*))dlsym(RTLD_NEXT, "clone3");
    next.fork = (pid_t (*)(void))dlsym(RTLD_NEXT, "fork");
    __atomic_store_n(&resolved, 1, __ATOMIC_RELEASE);
}
#define NEXT(f) (__atomic_load_n(&resolved, __ATOMIC_ACQUIRE) != 0 ? next.f : (resolve_next(), next.f))

static void tell(uint32_t bit, const char* what) {
    if ((__atomic_fetch_or(&told, 1u << bit, __ATOMIC_RELAXED) & (1u << bit)) != 0) return;
    if (NEXT(log_print) != NULL) next.log_print(5 /* ANDROID_LOG_WARN */, "ahl-appzygote", "pid %d: %s", getpid(), what);
}

static int32_t refused(int32_t rc) { return rc != 0 && (errno == EPERM || errno == EINVAL); }

static int32_t isolated = -1;   // the isolated uid of this process, or -1
static int32_t child_zygote;    // an app's child zygote, confined (selinux_android_setcontext)
static int32_t devnull = -1;    // there: /dev/null for reading and writing (null_again), or -1
static int32_t shared;          // AHL_UIDS: the sandbox of the system's packages
static int32_t own_uid = -1;    // there: the uid this process was specialized to, or -1 (the zygote)
static int32_t own_gid = -1;
static int32_t is_isolated(uid_t u) { return u % 100000 >= 90000 && u % 100000 <= 99999; }   // AID_ISOLATED_START..END (app zygotes' and others)
static int32_t unassigned;       // the zygote of a sandbox that is no app's yet
static void assigned(int32_t fd);
static struct assignment { char is[4]; uint32_t net /* 0: none, 1: the machine's, 2: by rust/appnet */, properties, size; char own[4000]; } app;   // the head of what an assigner says (rust/storage/src/join.rs), then SIZE bytes of names
#define ASSIGNMENT_HEAD offsetof(struct assignment, own)
static int32_t for_native[2] = {-1, -1};   // a pipe: the assignment goes on to the process that waits for the native zygote's start
static int32_t settled;          // the zygote has the network its app may have
static int32_t specialized;   // the uid change of the zygote's specialization was made
static int32_t zygote_process;   // the zygote (AHL_ZYGOTE_SOCKETS, AHL_NATIVE_ZYGOTE) or a process it forked
static int32_t native_zygote;    // ... AOSP's native one
static int32_t in_context;   // ... and is over: the app's code follows
static pid_t smaps_handed_over;  // the process that handed over its smaps (a fork has another pid)

// Properties read otherwise than the view has them: init.svc.adbd (JDWP) and odsign.verification.success (AndroidRuntime reads it before trusting the ART APEX data); name -> value plus a stand-in prop_info
#define OWN_PROPS 2
#define ODSIGN 1
static const char* own_name[OWN_PROPS] = {"init.svc.adbd", "odsign.verification.success"};
static char own_value[OWN_PROPS][PROP_VALUE_MAX];
static const prop_info* own_info[OWN_PROPS];
static uint64_t own_stand_in[16];

// one byte plus the descriptor of its own /proc/self/smaps on the broker's socket (sender = SO_PASSCRED credentials)
static void hand_over_smaps(void) {
    int32_t m = open("/proc/self/smaps", O_RDONLY | O_CLOEXEC);
    int32_t s = socket(AF_UNIX, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    struct sockaddr_un a = {.sun_family = AF_UNIX, .sun_path = "/dev/socket/ahl_smaps"};
    char b = 0;
    struct iovec v = {.iov_base = &b, .iov_len = 1};
    union { struct cmsghdr h; char c[CMSG_SPACE(sizeof(int32_t))]; } u;
    memset(&u, 0, sizeof(u));
    struct msghdr msg = {.msg_name = &a, .msg_namelen = sizeof(a), .msg_iov = &v, .msg_iovlen = 1, .msg_control = u.c,
                         .msg_controllen = sizeof(u.c)};
    struct cmsghdr* c = CMSG_FIRSTHDR(&msg);
    c->cmsg_level = SOL_SOCKET;
    c->cmsg_type = SCM_RIGHTS;
    c->cmsg_len = CMSG_LEN(sizeof(int32_t));
    memcpy(CMSG_DATA(c), &m, sizeof(m));
    if (m < 0 || s < 0 || sendmsg(s, &msg, MSG_DONTWAIT | MSG_NOSIGNAL) != 1)
        tell(14, "no descriptor of its smaps handed over to the broker");
    if (m >= 0) close(m);
    if (s >= 0) close(s);
    smaps_handed_over = getpid();
}

// property areas of isolated_app: bionic drops areas the new domain cannot read after setcon; the zygote has mapped those its preload read
#define PROPS "/dev/__properties__/"
#define CHILD_SOCKETS "/dev/socket/zygote_child"   // where an app's child zygote binds its socket (frameworks/base child-zygote-socket)
#define ISOLATED_PROPS PROPS "isolated_app/"
#define MAX_PROPS 512
static char isolated_props[MAX_PROPS][96];   // the paths in ISOLATED_PROPS of its area files
static size_t n_isolated_props;
static int32_t list_isolated_props(void) {
    DIR* d = opendir(ISOLATED_PROPS);
    if (d == NULL) return -1;
    for (struct dirent* e; (e = readdir(d)) != NULL;) {
        if (e->d_name[0] == '.') continue;
        if (n_isolated_props == MAX_PROPS || snprintf(isolated_props[n_isolated_props], sizeof(isolated_props[0]), "%s%s", ISOLATED_PROPS,
                                                      e->d_name) >= (int)sizeof(isolated_props[0])) { closedir(d); return -1; }
        n_isolated_props++;
    }
    closedir(d);
    return 0;
}
// what access(2) answers an isolated process for an area file of the app's view, as SELinux does
static int32_t isolated_may_read(const char* path) {
    if (strncmp(path, PROPS, sizeof(PROPS) - 1) != 0) return 1;
    for (size_t i = 0; i < n_isolated_props; i++)
        if (strcmp(path + sizeof(PROPS) - 1, isolated_props[i] + sizeof(ISOLATED_PROPS) - 1) == 0) return 1;
    return 0;
}
int access(const char* path, int mode) {
    if (isolated >= 0 && path != NULL && !isolated_may_read(path)) { errno = EACCES; return -1; }
    return NEXT(access)(path, mode);
}

// Landlock and seccomp (jni/seal.h) for an isolated process or child zygote: readable paths, reachable Unix sockets, bind dir (sockdir, NULL: none), property areas. A confinement the kernel refuses ends the process.
static void confine(const char* what, const char* const* sockets, size_t ns, const char* sockdir, const char* props) {
    // what every app domain reads on a device (app.te, domain.te): installed code, dalvik-cache, aconfig storage, WebView relro; of the property area only isolated_app's files
    const char* fixed[] = {"/system", "/vendor", "/product", "/apex", "/linkerconfig", "/proc", "/sys/devices/system/cpu",
                           "/data/resource-cache", "/data/dalvik-cache", "/data/misc/shared_relro", "/metadata/aconfig/maps", "/metadata/aconfig/boot", "/data/app"};
    const size_t nf = sizeof(fixed) / sizeof(fixed[0]) - (access("/data/app", F_OK) == 0 ? 0 : 1);
    static const char* ro[sizeof(fixed) / sizeof(fixed[0]) + MAX_PROPS + 1];
    size_t n = 0;
    for (size_t i = 0; i < nf; i++) ro[n++] = fixed[i];
    if (props != NULL) ro[n++] = props;
    else for (size_t i = 0; i < n_isolated_props; i++) ro[n++] = isolated_props[i];
    if (seal_landlock_abi() >= 1 && seal_landlock(ro, n, NULL, sockets, ns, sockdir) != 0) {
        fprintf(stderr, "ahl-appzygote: %s: Landlock ABI %ld refused: ends\n", what, seal_landlock_abi());
        _exit(127);
    }
    if (seal_seccomp(sockdir != NULL) != 0) {
        fprintf(stderr, "ahl-appzygote: %s: seccomp refused: ends\n", what);
        _exit(127);
    }
}

// an isolated process: its uid, broker socket, Landlock and seccomp, property areas
static void isolate(uid_t u) {
    char sock[64], what[40];
    snprintf(sock, sizeof(sock), "/dev/socket/isolated/%u", (uint32_t)u);
    snprintf(what, sizeof(what), "isolated uid %u", (uint32_t)u);
    if (list_isolated_props() != 0) {
        fprintf(stderr, "ahl-appzygote: isolated uid %u: no list of isolated_app's property areas (%s): ends\n", (uint32_t)u, ISOLATED_PROPS);
        _exit(127);
    }
    const char* sockets[] = {sock, "/dev/socket/logdw", "/dev/socket/tombstoned_java_trace", "/dev/socket/tombstoned_crash"};
    if (devnull >= 0) { close(devnull); devnull = -1; }   // forked from an app's child zygote (above)
    confine(what, sockets, 4, NULL, NULL);
    isolated = (int32_t)u;
    // the areas isolated_app does not read are unmapped, as after setcon
    if (NEXT(properties_init) == NULL || next.properties_init() != 0) {
        fprintf(stderr, "ahl-appzygote: isolated uid %u: the property areas not reset: ends\n", (uint32_t)u);
        _exit(127);
    }
    char m[200], r[150];
    seal_report(r, sizeof(r));
    snprintf(m, sizeof(m), "isolated uid %u: its own broker socket, %s", (uint32_t)u, r);
    tell(10, m);
}

// An app's child zygote is confined where a device gives it domain app_zygote: what an isolated process reads, its own report sockets and /dev/socket/zygote_child; nothing more than isolated processes forked from it.
// /dev/null opened before the confinement: the child zygote's fork reopens standard descriptors, which its seccomp would refuse
static int32_t null_again(const char* p, int32_t flags) {
    if (devnull < 0 || p == NULL || strcmp(p, "/dev/null") != 0) return -2;
    return fcntl(devnull, (flags & O_CLOEXEC) != 0 ? F_DUPFD_CLOEXEC : F_DUPFD, 0);
}
int open(const char* p, int flags, ...) {
    mode_t mode = 0;
    if ((flags & (O_CREAT | O_TMPFILE)) != 0) { va_list ap; va_start(ap, flags); mode = (mode_t)va_arg(ap, int); va_end(ap); }
    const int32_t fd = null_again(p, flags);
    return fd != -2 ? fd : NEXT(open)(p, flags, mode);
}
int __open_2(const char* p, int flags) {
    const int32_t fd = null_again(p, flags);
    return fd != -2 ? fd : NEXT(open_2)(p, flags);
}
// AOSP's zygote had two capabilities (ahl sandbox) and has given them up for this process by now, also from the bounding set; one that has any ends
static void none_left(void) {
    struct __user_cap_header_struct h = {_LINUX_CAPABILITY_VERSION_3, 0};
    struct __user_cap_data_struct c[2] = {{0}};
    uint32_t left = syscall(SYS_capget, &h, c) != 0 ? 1 : c[0].effective | c[0].permitted | c[0].inheritable | c[1].effective | c[1].permitted | c[1].inheritable;
    for (int32_t i = 0, b; (b = NEXT(prctl)(PR_CAPBSET_READ, i, 0, 0, 0)) >= 0; i++) left |= (uint32_t)b;
    if (left == 0) return;
    if (NEXT(log_print) != NULL) next.log_print(6 /* ANDROID_LOG_ERROR */, "ahl-appzygote", "pid %d kept capabilities: ends", getpid());
    _exit(1);
}
static int32_t is_domain(const char* seinfo, const char* domain) {
    const size_t l = strlen(domain);
    return seinfo != NULL && strncmp(seinfo, domain, l) == 0 && (seinfo[l] == '\0' || seinfo[l] == ':');
}
int selinux_android_setcontext(uid_t uid, bool system_server, const char* seinfo, const char* name) {
    const int32_t app_zygote = zygote_process && !child_zygote && (native_zygote ? is_domain(seinfo, "native_app_zygote") || is_domain(seinfo, "native_webview_zygote") : is_domain(seinfo, "app_zygote"));
    if (app_zygote) {   // AOSP leaves it CAP_SETPCAP of its zygote's; the app's code runs in it and its forks have nothing to drop
        struct __user_cap_header_struct h = {_LINUX_CAPABILITY_VERSION_3, 0};
        struct __user_cap_data_struct none[2] = {{0}};
        syscall(SYS_capset, &h, none);
    }
    if (zygote_process) none_left();
    if (app_zygote) {
        const char* sockets[] = {"/dev/socket/isolated", "/dev/socket/logdw", "/dev/socket/ahl_smaps", "/data/system/unsolzygotesocket", "/dev/socket/tombstoned_java_trace", "/dev/socket/tombstoned_crash"};
        devnull = NEXT(open)("/dev/null", O_RDWR | O_CLOEXEC);
        // a debuggable app's was made dumpable by its specialization
        if (NEXT(prctl)(PR_SET_DUMPABLE, 0, 0, 0, 0) != 0) { fprintf(stderr, "ahl-appzygote: app zygote: PR_SET_DUMPABLE 0 failed: ends\n"); _exit(127); }
        confine("app zygote", sockets, 6, CHILD_SOCKETS, PROPS);
        child_zygote = 1;
        char m[200], r[150];
        seal_report(r, sizeof(r));
        snprintf(m, sizeof(m), "app zygote of uid %u: confined as its isolated processes, %s", (uint32_t)uid, r);
        tell(17, m);
    }
    in_context = 1;
    return NEXT(setcontext) != NULL ? next.setcontext(uid, system_server, seinfo, name) : 0;
}

static void own_uid_is(uid_t r) {   // the shared sandbox: the uid this process was specialized to, also for a program it runs (its environment)
    char v[16];
    snprintf(v, sizeof(v), "%u", (uint32_t)r);
    setenv("AHL_OWN_UID", v, 1);
    own_uid = (int32_t)r;
}

// Only a zygote's specialization is reported as done (a child zygote's fork: its isolated uid); after it an app gets the kernel's refusal
static int32_t specializing(void) { return zygote_process && (!specialized || (child_zygote && isolated < 0)); }
// ... to its end, the context: AOSP sets the capabilities after the uid
static int32_t before_context(void) { return specializing() || (zygote_process && !in_context); }
// the native zygote forks with clone3, which the sandbox' filter answers with ENOSYS (its flags are in memory): the same fork by clone, whose flags the filter reads
int clone3(struct clone_args* a, size_t size, int (*fn)(void*), void* arg) {
    if (NEXT(clone3) == NULL) { errno = ENOSYS; return -1; }
    const int32_t rc = next.clone3(a, size, fn, arg);
    if (rc >= 0 || errno != ENOSYS || !native_zygote || !specializing() || fn != NULL || a->flags != 0 || a->set_tid_size != 0) return rc;
    return clone(NULL, NULL, (int)a->exit_signal, NULL);
}
static int32_t ids_refused(uint32_t own, uint32_t r, uint32_t e, uint32_t s) {
    const uint32_t keep = 0xffffffffu;
    if ((r == own || r == keep) && (e == own || e == keep) && (s == own || s == keep)) { errno = 0; return 0; }   // the ids it is told it has
    errno = EPERM;
    return -1;
}

int setresuid(uid_t r, uid_t e, uid_t s) {
    int32_t rc = (int32_t)syscall(SYS_setresuid, r, e, s);   // bionic: a plain system call as well
    if (!specializing()) return refused(rc) ? ids_refused(getuid(), r, e, s) : rc;
    // the kernel's reset of a device at the uid change, before any code of the app
    if ((rc == 0 || refused(rc)) && NEXT(prctl)(PR_SET_DUMPABLE, 0, 0, 0, 0) != 0) {
        fprintf(stderr, "ahl-appzygote: uid %u: PR_SET_DUMPABLE 0 failed: ends\n", (uint32_t)r);
        _exit(127);
    }
    if (zygote_process && smaps_handed_over != getpid()) hand_over_smaps();
    specialized = 1;
    in_context = 0;   // a child zygote's fork has the zygote's
    unsetenv("AHL_WEBVIEW_ADDRESS");   // the zygote's alone (frameworks/base webview-address-of-the-world)
    own_value[ODSIGN][0] = '\0';   // the zygote's alone (above)
    // the shared sandbox runs as the system's uid: a process specialized to it (Settings, KeyChain) still needs its uid's broker socket
    if (rc == 0 && shared && own_uid < 0 && !is_isolated(r)) own_uid_is(r);
    if (!refused(rc)) return rc;
    if (is_isolated(r)) isolate(r);
    else if (shared) {
        own_uid_is(r);
        tell(0, "setresuid refused by the sandbox, the uid reported and its broker socket used");
    }
    else tell(0, "setresuid refused by the sandbox, the app's uid kept");
    errno = 0;
    return 0;
}
// AOSP's native zygote is root on a device until it specializes. With the system's uid (the shared sandbox) libstatssocket would write from a thread of
// its own, and the zygote ends itself when it is not alone
uid_t getuid(void) { return isolated >= 0 ? (uid_t)isolated : own_uid >= 0 ? (uid_t)own_uid : native_zygote && !specialized ? 0 : (uid_t)syscall(SYS_getuid); }
uid_t geteuid(void) { return isolated >= 0 ? (uid_t)isolated : own_uid >= 0 ? (uid_t)own_uid : (uid_t)syscall(SYS_geteuid); }
gid_t getgid(void) { return own_gid >= 0 ? (gid_t)own_gid : (gid_t)syscall(SYS_getgid); }
gid_t getegid(void) { return own_gid >= 0 ? (gid_t)own_gid : (gid_t)syscall(SYS_getegid); }

// a uid's hidden directory of the shared storage (ahl sandbox appzygote): .../Android/.uid-UID/TYPE/PKG is .../Android/TYPE/PKG on a device
static size_t storage_path(const char* real, size_t len, char* out) {
    static const char root[] = "/storage/emulated/", dir[] = "/Android/.uid-";
    size_t i = sizeof(root) - 1;
    if (len >= PATH_MAX || len <= i || memcmp(real, root, i) != 0) return 0;
    while (i < len && real[i] >= '0' && real[i] <= '9') i++;
    if (len - i < sizeof(dir) || memcmp(real + i, dir, sizeof(dir) - 1) != 0) return 0;
    const size_t keep = i + sizeof("/Android") - 1;
    i += sizeof(dir) - 1;
    while (i < len && real[i] >= '0' && real[i] <= '9') i++;
    if (i == len || real[i] != '/') return 0;
    memcpy(out, real, keep);
    memcpy(out + keep, real + i, len - i);
    return keep + (len - i);
}

// The shared sandbox only: an app's own sandbox has these directories as mounts, whose names the kernel gives.
// readlink of /proc/self/fd/N: the descriptor's device path, cut to BUF as the kernel cuts; the kernel's own name is read via libc's readlinkat (which is hooked here)
static ssize_t descriptor_path(const char* p, char* buf, size_t n, ssize_t r) {
    if (!shared || r <= 0 || strncmp(p, "/proc/self/fd/", 14) != 0) return r;
    char real[PATH_MAX], dev[PATH_MAX];
    const char* name = buf;
    if ((size_t)r == n) {
        r = NEXT(readlinkat)(AT_FDCWD, p, real, sizeof(real));
        if (r <= 0) return r;
        name = real;
    }
    size_t len = storage_path(name, (size_t)r, dev);
    if (len == 0) return (size_t)r < n ? r : (ssize_t)n;
    if (len > n) len = n;
    memcpy(buf, dev, len);
    return (ssize_t)len;
}
ssize_t readlink(const char* p, char* buf, size_t n) { return descriptor_path(p, buf, n, NEXT(readlink)(p, buf, n)); }
ssize_t readlinkat(int dir, const char* p, char* buf, size_t n) {
    const ssize_t r = NEXT(readlinkat)(dir, p, buf, n);
    return r > 0 && (dir == AT_FDCWD || p[0] == '/') ? descriptor_path(p, buf, n, r) : r;
}
// the working directory by its device path, as the descriptors' (a game's archive reader cuts the path it named off getcwd's)
char* getcwd(char* buf, size_t n) {
    if (!shared) return NEXT(getcwd)(buf, n);
    char real[PATH_MAX], dev[PATH_MAX];
    if (NEXT(getcwd)(real, sizeof(real)) == NULL) return NULL;
    const char* p = real;
    size_t len = strlen(real);
    const size_t l = storage_path(real, len, dev);
    if (l != 0) { p = dev; len = l; }
    if (buf != NULL && n == 0) { errno = EINVAL; return NULL; }
    if (n != 0 && n <= len) { errno = ERANGE; return NULL; }
    if (buf == NULL && (buf = malloc(n != 0 ? n : len + 1)) == NULL) return NULL;
    memcpy(buf, p, len);
    buf[len] = '\0';
    return buf;
}

// JDWP transport of a debuggable app only: adbd's abstract "jdwp-control" socket is the broker's /dev/socket/jdwp-control; init.svc.adbd reads running; the connected descriptor is tracked by inode
static const char jdwp_name[] = "\0jdwp-control";
static int32_t jdwp_here;    // /dev/socket/jdwp-control is there
static ino_t jdwp_ino;       // the socket connected there, or 0
static void debugger(void) {
    struct stat s;
    jdwp_here = stat("/dev/socket/jdwp-control", &s) == 0 && S_ISSOCK(s.st_mode);
    if (jdwp_here) strcpy(own_value[0], "running");
}
static ino_t ino_of(int fd) { struct stat st; return fstat(fd, &st) == 0 ? st.st_ino : 0; }
int connect(int fd, const struct sockaddr* a, socklen_t len) {
    int (*f)(int, const struct sockaddr*, socklen_t) = NEXT(connect);
    const struct sockaddr_un* u = (const struct sockaddr_un*)a;
    if (jdwp_here && isolated < 0 && a != NULL && a->sa_family == AF_UNIX && len == offsetof(struct sockaddr_un, sun_path) + sizeof(jdwp_name) - 1
            && memcmp(u->sun_path, jdwp_name, sizeof(jdwp_name) - 1) == 0) {
        struct sockaddr_un own = {.sun_family = AF_UNIX, .sun_path = "/dev/socket/jdwp-control"};
        int32_t rc = f(fd, (const struct sockaddr*)&own, sizeof(own));
        if (rc == 0) { jdwp_ino = ino_of(fd); tell(18, "the JDWP control socket is the world's (the broker's, as adbd)"); }
        return rc;
    }
    if ((isolated < 0 && own_uid < 0) || a == NULL || a->sa_family != AF_UNIX || strcmp(u->sun_path, "/dev/socket/rpc_servicemanager") != 0) return f(fd, a, len);
    struct sockaddr_un own = {.sun_family = AF_UNIX};
    if (isolated >= 0) snprintf(own.sun_path, sizeof(own.sun_path), "/dev/socket/isolated/%u", (uint32_t)isolated);
    else snprintf(own.sun_path, sizeof(own.sun_path), "/dev/socket/uid/%u", (uint32_t)own_uid);
    return f(fd, (const struct sockaddr*)&own, sizeof(own));
}
int setresgid(gid_t r, gid_t e, gid_t s) {
    int32_t rc = (int32_t)syscall(SYS_setresgid, r, e, s);
    if (!specializing()) return refused(rc) ? ids_refused(getgid(), r, e, s) : rc;
    if (rc == 0 && shared && own_gid < 0) own_gid = (int32_t)r;   // granted: the system's gid (setresuid)
    if (!refused(rc)) return rc;
    if (shared) own_gid = (int32_t)r;
    tell(1, "setresgid refused by the sandbox, the app's gid kept");
    errno = 0;
    return 0;
}
int setgroups(size_t n, const gid_t* list) {
    int32_t rc = (int32_t)syscall(SYS_setgroups, n, list);
    if (rc == 0 || errno != EPERM || !before_context()) return rc;
    tell(2, "setgroups refused by the sandbox, reported as done");
    errno = 0;
    return 0;
}
int unshare(int flags) {
    int32_t rc = NEXT(unshare)(flags);
    if (rc == 0 || errno != EPERM || flags != CLONE_NEWNS || !before_context()) return rc;
    tell(3, "unshare(CLONE_NEWNS) refused by the sandbox, reported as done");
    errno = 0;
    return 0;
}
int mount(const char* src, const char* target, const char* type, unsigned long flags, const void* data) {
    int32_t rc = NEXT(mount)(src, target, type, flags, data);
    if (rc == 0 || errno != EPERM || target == NULL || strcmp(target, "/") != 0 || flags != (MS_SLAVE | MS_REC) || !before_context()) return rc;
    tell(4, "mount(/, MS_SLAVE|MS_REC) refused by the sandbox, reported as done");
    errno = 0;
    return 0;
}
// AOSP's native zygote makes its child's socket directory, which is there; seal.h's filter refuses the call before the kernel can say so
int mkdir(const char* path, mode_t mode) {
    if (native_zygote && child_zygote && strcmp(path, CHILD_SOCKETS) == 0) { errno = EEXIST; return -1; }
    return mkdirat(AT_FDCWD, path, mode);
}
int prctl(int op, ...) {
    va_list ap;
    va_start(ap, op);
    unsigned long a2 = va_arg(ap, unsigned long), a3 = va_arg(ap, unsigned long), a4 = va_arg(ap, unsigned long), a5 = va_arg(ap, unsigned long);
    va_end(ap);
    int (*f)(int, ...) = NEXT(prctl);
    // seal.h's filter refuses it; AOSP's zygote ends a process it cannot make dumpable (profileable apps), the native one's asks after its context
    if (op == PR_SET_DUMPABLE && a2 != 0 && isolated >= 0 && (!in_context || native_zygote)) {
        tell(13, "prctl(PR_SET_DUMPABLE, 1) in an isolated process' specialization: it stays not dumpable, reported as done");
        return 0;
    }
    int32_t rc = f(op, a2, a3, a4, a5);
    if (rc == 0 || errno != EPERM || op != PR_CAPBSET_DROP) return rc;
    if (f(PR_CAPBSET_READ, a2, 0, 0, 0) == 0) tell(5, "prctl(PR_CAPBSET_DROP) of a capability not in the bounding set, reported as done");
    else if (f(PR_GET_NO_NEW_PRIVS, 0, 0, 0, 0) == 1) tell(6, "prctl(PR_CAPBSET_DROP) refused, no_new_privs set (nothing can be gained), reported as done");
    else return rc;
    errno = 0;
    return 0;
}
static int32_t owner_kept(int32_t rc) {
    if (!shared && !specializing()) {   // an app's own call: the kernel's refusal, as a device's (an id its user namespace has not: EINVAL)
        if (rc != 0 && errno == EINVAL) errno = EPERM;
        return rc;
    }
    if (!refused(rc) && !(rc != 0 && errno == EROFS)) return rc;
    tell(7, "chown refused by the sandbox or a read-only mount, owner kept, reported as done");
    errno = 0;
    return 0;
}
int chown(const char* p, uid_t u, gid_t g) { return owner_kept(NEXT(chown)(p, u, g)); }
int lchown(const char* p, uid_t u, gid_t g) { return owner_kept(NEXT(lchown)(p, u, g)); }
int fchown(int fd, uid_t u, gid_t g) { return owner_kept(NEXT(fchown)(fd, u, g)); }
int chmod(const char* p, mode_t m) {
    int32_t rc = NEXT(chmod)(p, m);
    if (rc == 0 || errno != EROFS || (!shared && !specializing())) return rc;
    struct stat s;
    if (stat(p, &s) != 0 || (s.st_mode & 07777) != (m & 07777)) { errno = EROFS; return rc; }
    tell(13, "chmod of a read-only mount's file to the mode it has, reported as done");
    errno = 0;
    return 0;
}
int capset(cap_user_header_t h, const cap_user_data_t d) {
    int32_t rc = (int32_t)syscall(SYS_capset, h, d);   // bionic: a plain system call as well
    if (rc == 0 || errno != EPERM || !before_context()) return rc;
    // a set with more than the process has (an app's child zygote's, for the uids of its isolated processes, which this sandbox has not): none of it, so that nothing the caller gave up stays
    struct __user_cap_header_struct v = {_LINUX_CAPABILITY_VERSION_3, 0};
    struct __user_cap_data_struct has[2] = {{0}};
    if (h->version != _LINUX_CAPABILITY_VERSION_3 || syscall(SYS_capget, &v, has) != 0) { errno = EPERM; return rc; }
    int32_t p = 1, n = 1;
    for (int32_t i = 0; i < 2; i++) {
        if ((d[i].permitted & ~has[i].permitted) != 0) p = 0;
        if ((d[i].inheritable & ~has[i].permitted) != 0) n = 0;
    }
    for (int32_t i = 0; i < 2; i++) {
        has[i].permitted = p ? d[i].permitted : 0;
        has[i].effective = d[i].effective & has[i].permitted;
        has[i].inheritable = n ? d[i].inheritable & has[i].permitted : 0;
    }
    if (syscall(SYS_capset, &v, has) != 0) return -1;
    tell(12, "capset of capabilities the sandbox does not have: none set, reported as done");
    errno = 0;
    return 0;
}
int setpriority(int which, id_t who, int prio) {
    int32_t rc = NEXT(setpriority)(which, who, prio);
    if (rc == 0 || (errno != EACCES && errno != EPERM)) return rc;
    tell(8, "setpriority refused (RLIMIT_NICE), niceness kept, reported as done");
    errno = 0;
    return 0;
}

// the world serves and connects to sockets with a path only; an abstract name at either end is open to every process of the host's network namespace
static int32_t by_path(int fd) {
    int32_t paths = 0;
    for (int32_t i = 0; i < 2; i++) {
        struct sockaddr_un a = {.sun_family = AF_UNSPEC};
        socklen_t n = sizeof(a);
        if ((i == 0 ? getsockname(fd, (struct sockaddr*)&a, &n) : getpeername(fd, (struct sockaddr*)&a, &n)) != 0 || a.sun_family != AF_UNIX) return 0;
        if (n <= offsetof(struct sockaddr_un, sun_path)) continue;
        if (a.sun_path[0] == '\0') return 0;
        paths++;
    }
    return paths > 0;
}
int getsockopt(int fd, int level, int name, void* value, socklen_t* len);
// AOSP's native zygote serves whoever connects (a device's SELinux lets the system server alone); here the app's processes have the kernel uid of its sockets, so it gets the broker's connections alone
int accept(int s, struct sockaddr* a, socklen_t* l) {
    for (;;) {
        const int32_t fd = accept4(s, a, l, 0);
        if (fd < 0 || !native_zygote || isolated >= 0) return fd;
        struct ucred c = {.uid = (uid_t)-1};
        socklen_t n = sizeof(c);
        if (getsockopt(fd, SOL_SOCKET, SO_PEERCRED, &c, &n) == 0 && c.uid == 1000) return fd;   // AID_SYSTEM
        tell(19, "a process of the app's sandbox at the native zygote's socket: refused");
        close(fd);
    }
}
int getsockopt(int fd, int level, int name, void* value, socklen_t* len) {
    if (unassigned && level == SOL_SOCKET && name == SO_PEERCRED) assigned(fd);   // the zygote's first question about its first connection
    int32_t rc = NEXT(getsockopt)(fd, level, name, value, len);
    if (rc != 0 || level != SOL_SOCKET || name != SO_PEERCRED || len == NULL || *len < sizeof(struct ucred)) return rc;
    struct ucred* c = (struct ucred*)value;
    if (c->pid == 0 && jdwp_ino != 0 && ino_of(fd) == jdwp_ino) { c->uid = 2000; c->gid = 2000; return rc; }   // AID_SHELL: adbd (above)
    if (c->pid != 0) {
        if (shared && c->pid != getpid()) { c->uid = 9999; c->gid = 9999; return rc; }   // which of its uids a peer inside has is not known: AID_NOBODY
        if (shared) { c->uid = getuid(); c->gid = getgid(); return rc; }
        return rc;
    }
    if (c->uid == (uid_t)-1) return rc;   // no peer, as the kernel says it
    if (c->uid != (uid_t)syscall(SYS_getuid) || !by_path(fd)) { c->uid = 9999; c->gid = 9999; return rc; }   // not the world's: AID_NOBODY
    c->uid = 1000;   // AID_SYSTEM
    c->gid = 1000;
    tell(9, "a peer outside the sandbox (the broker) has the system's credentials");
    return rc;
}

static int32_t own(const char* name) {
    for (uint32_t i = 0; i < OWN_PROPS; i++) if (own_value[i][0] != '\0' && strcmp(name, own_name[i]) == 0) return (int32_t)i;
    return -1;
}
const prop_info* __system_property_find(const char* name) {
    int32_t i = own(name);
    if (i == ODSIGN) return own_info[i] = (const prop_info*)own_stand_in;   // not asked of the view: bionic logs its denial
    const prop_info* pi = NEXT(property_find)(name);
    if (i >= 0) own_info[i] = pi;
    return pi;
}
void __system_property_read_callback(const prop_info* pi, void (*cb)(void*, const char*, const char*, uint32_t), void* cookie) {
    for (uint32_t i = 0; i < OWN_PROPS; i++) if (pi != NULL && pi == own_info[i]) { cb(cookie, own_name[i], own_value[i], 0); return; }
    NEXT(property_read_callback)(pi, cb, cookie);
}
int __system_property_get(const char* name, char* value) {
    int32_t i = own(name);
    if (i >= 0) { strcpy(value, own_value[i]); return (int)strlen(value); }
    return NEXT(property_get)(name, value);
}

// binfmt_misc entry: ":name:M:offset:magic:mask:interpreter:flags" with \xHH bytes; read once in the constructor (a vfork child shares memory)
#define BINFMT_DIR "/system/etc/binfmt_misc"
#define BINFMT_HEAD 128   // the kernel's bound for offset + length of a magic
#define MAX_FORMATS 8
static struct format {
    uint8_t magic[BINFMT_HEAD], mask[BINFMT_HEAD];
    uint32_t offset, len;
    uint8_t argv0;   // flag P: the caller's argv[0] is kept, after the path
    char interpreter[128];
} formats[MAX_FORMATS];
static uint32_t n_formats;

// the bytes of an entry's field with \xHH escapes; the count, or -1 if they do not fit
static int32_t format_bytes(const char* from, const char* to, uint8_t* out) {
    uint32_t n = 0;
    while (from < to) {
        if (n == BINFMT_HEAD) return -1;
        uint32_t byte;
        if (to - from >= 4 && from[0] == '\\' && from[1] == 'x' && sscanf(from + 2, "%2" SCNx32, &byte) == 1) { out[n++] = (uint8_t)byte; from += 4; }
        else out[n++] = (uint8_t)*from++;
    }
    return (int32_t)n;
}
static void read_format(const char* file) {
    char line[1024];
    const int32_t fd = open(file, O_RDONLY | O_CLOEXEC);
    const ssize_t got = fd >= 0 ? read(fd, line, sizeof(line) - 1) : -1;
    if (fd >= 0) close(fd);
    if (got < 8 || n_formats == MAX_FORMATS) return;
    line[got] = '\0';
    line[strcspn(line, "\n")] = '\0';
    char* field[8];   // the text between the delimiters (the line's first character): empty, name, type, offset, magic, mask, interpreter, flags
    uint32_t n = 0;
    for (char* at = line; n < 8; n++) {
        field[n] = at;
        char* end = strchr(at, line[0]);
        if (end == NULL) { n++; break; }
        if (n > 0) *end = '\0';
        at = end + 1;
    }
    if (n != 8 || strcmp(field[2], "M") != 0 || field[6][0] != '/' || strlen(field[6]) >= sizeof(formats[0].interpreter)) return;
    struct format* f = &formats[n_formats];
    memset(f, 0, sizeof(*f));
    f->offset = (uint32_t)strtoul(field[3], NULL, 10);
    const int32_t len = format_bytes(field[4], field[4] + strlen(field[4]), f->magic);
    const int32_t mask = format_bytes(field[5], field[5] + strlen(field[5]), f->mask);
    if (len <= 0 || f->offset + (uint32_t)len > BINFMT_HEAD || (mask != 0 && mask != len)) return;
    if (mask == 0) memset(f->mask, 0xff, (size_t)len);
    f->len = (uint32_t)len;
    f->argv0 = strchr(field[7], 'P') != NULL;
    strcpy(f->interpreter, field[6]);
    n_formats++;
}
static void read_formats(void) {
    char on[PROP_VALUE_MAX] = "";
    if (next.property_get == NULL || next.property_get("ro.enable.native.bridge.exec", on) <= 0 || strcmp(on, "1") != 0) return;
    DIR* d = opendir(BINFMT_DIR);
    if (d == NULL) return;
    for (struct dirent* e = readdir(d); e != NULL; e = readdir(d)) {
        char file[sizeof(BINFMT_DIR) + 1 + sizeof(e->d_name)];
        if (e->d_name[0] == '.') continue;
        snprintf(file, sizeof(file), BINFMT_DIR "/%s", e->d_name);
        read_format(file);
    }
    closedir(d);
}
// the entry for a file the caller may execute, or NULL
static const struct format* format_of(const char* path) {
    uint8_t head[BINFMT_HEAD] = {0};
    if (NEXT(access)(path, X_OK) != 0) return NULL;
    const int32_t fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return NULL;
    const ssize_t got = pread(fd, head, sizeof(head), 0);
    close(fd);
    if (got <= 0) return NULL;
    for (uint32_t i = 0; i < n_formats; i++) {
        const struct format* f = &formats[i];
        uint32_t k = 0;
        while (k < f->len && (head[f->offset + k] & f->mask[k]) == f->magic[k]) k++;
        if (k == f->len) return f;
    }
    return NULL;
}
// the bridge keeps the host's linker variables apart from the guest's; this library stays the host's LD_PRELOAD of every program run here, and a guest entry naming it is the host's
#define GUEST_PRELOAD "BERBERIS_GUEST_"
static char preload[sizeof("LD_PRELOAD=") + PATH_MAX];   // the entry "LD_PRELOAD=...", or empty
#define PRELOAD "LD_PRELOAD="
// A vfork child of arm64 code runs here on the bridge's 16 KB stack: no buffer of PATH_MAX, only what the caller's LD_PRELOAD needs.
static int32_t ours_in_front(const char* theirs) {
    const size_t ours = strlen(preload + sizeof(PRELOAD) - 1);
    return strncmp(theirs, preload + sizeof(PRELOAD) - 1, ours) == 0 && (theirs[ours] == '\0' || theirs[ours] == ':' || theirs[ours] == ' ');
}
int execve(const char* path, char* const argv[], char* const envp[]) {
    size_t ne = 0;
    const char* other = NULL;   // the caller's own LD_PRELOAD, which gets this library in front
    for (; envp != NULL && envp[ne] != NULL; ne++)
        if (other == NULL && strncmp(envp[ne], PRELOAD, sizeof(PRELOAD) - 1) == 0) other = envp[ne] + sizeof(PRELOAD) - 1;
    if (other != NULL && (preload[0] == '\0' || ours_in_front(other))) other = NULL;
    char both[other != NULL ? strlen(preload) + 1 + strlen(other) + 1 : 1];
    if (other != NULL) stpcpy(stpcpy(stpcpy(both, preload), ":"), other);
    char* env[ne + 2];
    if (preload[0] != '\0') {
        size_t k = 0;
        int32_t host = 0;   // the host's LD_PRELOAD is in env
        for (size_t i = 0; i < ne; i++) {
            char* e = envp[i];
            if (strncmp(e, GUEST_PRELOAD, sizeof(GUEST_PRELOAD) - 1) == 0 && strcmp(e + sizeof(GUEST_PRELOAD) - 1, preload) == 0) {
                if (host) continue;
                e = preload;
                host = 1;
            } else if (strncmp(e, PRELOAD, sizeof(PRELOAD) - 1) == 0) {
                if (host) continue;
                if (e + sizeof(PRELOAD) - 1 == other) e = both;
                host = 1;
            }
            env[k++] = e;
        }
        if (!host) env[k++] = preload;
        env[k] = NULL;
        envp = env;
    }
    const struct format* f = n_formats != 0 && path != NULL ? format_of(path) : NULL;
    if (f == NULL) return NEXT(execve)(path, argv, envp);
    size_t n = 0;
    while (argv != NULL && argv[n] != NULL) n++;
    const char* run[n + 3];
    size_t k = 0;
    run[k++] = f->interpreter;
    run[k++] = path;
    for (size_t i = f->argv0 || n == 0 ? 0 : 1; i < n; i++) run[k++] = argv[i];
    run[k] = NULL;
    return NEXT(execve)(f->interpreter, (char* const*)run, envp);
}

static void ends(const char* what) {
    if (NEXT(log_print) != NULL) next.log_print(6 /* ANDROID_LOG_ERROR */, "ahl-appzygote", "pid %d: %s: %s: ends", getpid(), what, strerror(errno));
    fprintf(stderr, "ahl-appzygote: %s: %s: ends\n", what, strerror(errno));
    _exit(1);
}
// Out of the machine's network into one of its own with nothing but a loopback device. CLONE_NEWNET moves the calling thread alone, and a socket stays in the network it was made
// in: with another thread or a socket of any family but AF_UNIX the process ends. AF_UNIX ones pass, though they still reach the machine's abstract names: the zygote's own, which
// AOSP closes or opens anew in each process it forks (tests/smoke/reserve.sh looks in the app)
static void leave_network(void) {
    int32_t threads = 0;
    DIR* d = opendir("/proc/self/task");
    for (struct dirent* e; d != NULL && (e = readdir(d)) != NULL;) threads += e->d_name[0] != '.';
    if (d != NULL) closedir(d);
    if (threads != 1) { errno = EBUSY; ends("the network: another thread"); }
    if ((d = opendir("/proc/self/fd")) == NULL) ends("the network: the descriptors");
    for (struct dirent* e; (e = readdir(d)) != NULL;) {
        int32_t family = AF_UNIX;
        socklen_t n = sizeof(family);
        if (e->d_name[0] != '.' && NEXT(getsockopt)((int32_t)strtol(e->d_name, NULL, 10), SOL_SOCKET, SO_DOMAIN, &family, &n) == 0 && family != AF_UNIX) { errno = EBUSY; ends("the network: a socket"); }
    }
    closedir(d);
    if (syscall(SYS_unshare, CLONE_NEWNET) != 0) ends("the network");
    struct ifreq lo = {.ifr_name = "lo"};
    const int32_t s = socket(AF_INET, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    if (s < 0 || ioctl(s, SIOCGIFFLAGS, &lo) != 0) ends("the loopback device");
    lo.ifr_flags |= IFF_UP;
    if (ioctl(s, SIOCSIFFLAGS, &lo) != 0) ends("the loopback device");
    close(s);
}
// For every process the zygote forks, before anything else in it. EPERM for unshare(CLONE_NEWNET), which the sandbox' filter (ahl world) lets pass for the zygote alone, and for a
// signal to the zygote, the sandbox' first process: on a device it is another user's. The kernel keeps from it only those it has no handler for, and AOSP's has some, for a crash's report.
// By the number alone: one to another thread of the zygote, to the own group (kill(0)) or by a pidfd still arrives, and ends no more than the app's own sandbox
static void close_calls(void) {
    static int32_t closed;   // (a child zygote's: it has it already)
    if (closed) return;
    struct sock_filter f[] = {BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, nr)),
                              BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_unshare, 8, 0),
                              BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_kill, 4, 0), BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_tkill, 3, 0),
                              BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_tgkill, 2, 0), BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_rt_sigqueueinfo, 1, 0),
                              BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_rt_tgsigqueueinfo, 0, 2),
                              BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[0])),   // (little endian: the process, its low half)
                              BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, 1, 1, 0),
                              BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW), BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM)};
    const struct sock_fprog p = {.len = sizeof(f) / sizeof(f[0]), .filter = f};
    if (syscall(SYS_seccomp, SECCOMP_SET_MODE_FILTER, 0, &p) != 0) ends("the filter");
    closed = 1;
}
ssize_t sendmsg(int fd, const struct msghdr* m, int flags) { return appnet_sendmsg(fd, m, flags); }
int sendmmsg(int fd, const struct mmsghdr* m, unsigned int count, int flags) { return appnet_sendmmsg(fd, (struct mmsghdr*)m, count, flags); }
// Before the first fork, so before anything of the app runs: the network taken from an app without INTERNET, and from one whose sockets the program outside makes (rust/appnet);
// then for every app CAP_NET_ADMIN, which the loopback device takes
static void settle(void) {
    if (app.net != 1) leave_network();
    const char* const failed = app.net == 2 ? appnet_give("/dev/socket/appnet") : NULL;
    if (failed != NULL) { fprintf(stderr, "ahl-appzygote: the network: %s: %s\n", failed, strerror(errno)); ends("the network's program"); }
    struct __user_cap_header_struct h = {_LINUX_CAPABILITY_VERSION_3, 0};
    struct __user_cap_data_struct c[2] = {{0}};
    const uint32_t net = 1u << CAP_NET_ADMIN;
    if (syscall(SYS_capget, &h, c) != 0) ends("the capabilities");
    c[0].effective &= ~net; c[0].permitted &= ~net; c[0].inheritable &= ~net;
    if (NEXT(prctl)(PR_CAPBSET_DROP, CAP_NET_ADMIN, 0, 0, 0) != 0 || syscall(SYS_capset, &h, c) != 0) ends("the capabilities");
    settled = 1;
}
// AOSP's zygote stops its other threads before it forks (ZygoteHooks.preFork): its first fork is where the network goes. None is made in a sandbox that is no app's
pid_t fork(void) {
    if (zygote_process && !native_zygote && !settled) {
        if (unassigned) { errno = EPERM; ends("a fork before the sandbox is an app's"); }
        settle();
    }
    const pid_t p = NEXT(fork)();
    if (p == 0 && zygote_process && !native_zygote && !specialized) close_calls();
    return p;
}
// The zygote is its sandbox' first process and leads its session, so also its group: the kernel refuses such a one the call by which AOSP's makes itself its group's leader
int setpgid(pid_t p, pid_t group) {
    const int32_t rc = (int32_t)syscall(SYS_setpgid, p, group);
    if (rc == 0 || errno != EPERM || !zygote_process || specialized || p != 0 || group != 0 || getpgid(0) != getpid()) return rc;
    errno = 0;
    return 0;
}

// The Landlock layer of an app's sandbox (seal_sys_view) for the packages OWN, before any app code; the shared storage's descriptor (files MediaProvider hands over open again)
// is closed regardless. It holds for the calling thread: the zygote's main one, which forks every process
static void app_view(char* own) {
    char* parts = getenv("AHL_SYS");
    const char* v = getenv("AHL_STORE_FD");
    const int32_t store = v != NULL ? (int32_t)strtol(v, NULL, 10) : -1;
    v = getenv("AHL_HANDED_FD");
    const int32_t hfd = v != NULL ? (int32_t)strtol(v, NULL, 10) : -1, handed = hfd >= 0 && fcntl(hfd, F_GETFD) >= 0 ? hfd : -1;
    // the registry by the kernel's /data/app name (readlink would give the device path), not to be listed
    char reg[PATH_MAX], fdp[40];
    const char* rp = NULL;
    const int32_t af = open("/data/app", O_PATH | O_DIRECTORY | O_CLOEXEC);
    if (af >= 0) {
        snprintf(fdp, sizeof(fdp), "/proc/self/fd/%d", af);
        const ssize_t r = NEXT(readlinkat)(AT_FDCWD, fdp, reg, sizeof(reg) - 1);
        if (r > 1 && reg[0] == '/') { reg[r] = '\0'; rp = reg; }
        close(af);
    }
    const int32_t view = seal_sys_view(parts != NULL ? parts : "", store, handed, rp, own, app.net == 2);
    if (store >= 0) close(store);
    if (handed >= 0) close(handed);
    unsetenv("AHL_SYS"); unsetenv("AHL_STORE_FD"); unsetenv("AHL_HANDED_FD");
    if (view < 0) {
        ends("the view of /sys: Landlock");
    }
}

// init's part of init.zygote64.rc and zygote_next64.rc: a listening socket NAME at /dev/socket/NAME, descriptor in ANDROID_SOCKET_NAME
static int32_t init_socket(const char* name, int32_t type) {
    int32_t fd = socket(AF_UNIX, type, 0);   // not close-on-exec, as init hands it on
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    snprintf(a.sun_path, sizeof(a.sun_path), "/dev/socket/%s", name);
    unlink(a.sun_path);
    if (fd < 0 || bind(fd, (struct sockaddr*)&a, sizeof(a)) != 0 || listen(fd, 8) != 0) {
        fprintf(stderr, "ahl-appzygote: socket %s: %s\n", a.sun_path, strerror(errno));
        _exit(1);
    }
    char k[64], v[16];
    snprintf(k, sizeof(k), "ANDROID_SOCKET_%s", name);
    snprintf(v, sizeof(v), "%d", fd);
    setenv(k, v, 1);
    return fd;
}
// init's service zygote_next (zygote_next64.rc: disabled, started when ActivityManager first needs it): a process of its own waits at the socket and
// starts the program with the first connection, again if it has ended (init: 5 s later at the earliest)
static void native_zygote_service(void) {
    const int32_t fd = init_socket("zygote_next", SOCK_SEQPACKET);
    if (pipe2(for_native, O_CLOEXEC) != 0) ends("a pipe");
    const pid_t p = NEXT(fork)();
    if (p < 0) ends("zygote_next");
    if (p > 0) {
        close(fd);
        close(for_native[0]);
        unsetenv("ANDROID_SOCKET_zygote_next");
        return;
    }
    close(for_native[1]);
    setenv("AHL_NATIVE_ZYGOTE", "1", 1);
    if (shared) setenv("AHL_UIDS", "1", 1);   // the program reads it anew: its processes report their own uids, too
    NEXT(prctl)(PR_SET_NAME, "zygote_next-init", 0, 0, 0);
    ssize_t n;
    do n = read(for_native[0], &app, sizeof(app)); while (n < 0 && errno == EINTR);
    if (n < (ssize_t)ASSIGNMENT_HEAD) _exit(1);
    close(for_native[0]);
    settle();
    close_calls();
    // all that comes from here is isolated: no_new_privs, with which the filters need no capability of the app's zygote
    for (int32_t i = 0, b; (b = NEXT(prctl)(PR_CAPBSET_READ, i, 0, 0, 0)) >= 0; i++) if (b > 0) NEXT(prctl)(PR_CAPBSET_DROP, i, 0, 0, 0);
    struct __user_cap_header_struct h = {_LINUX_CAPABILITY_VERSION_3, 0};
    struct __user_cap_data_struct none[2] = {{0}};
    if (NEXT(prctl)(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0 || syscall(SYS_capset, &h, none) != 0) ends("zygote_next");
    none_left();
    app_view(shared ? NULL : app.own);
    for (;; sleep(5)) {
        struct pollfd at = {.fd = fd, .events = POLLIN};
        while (poll(&at, 1, -1) <= 0) { }
        const pid_t z = fork();
        if (z == 0) {
            char* const argv[] = {"/system/bin/zygote_next", "--name", "zygote_next", "--species", "/system/lib64/libzygote_species_android_native.so", "--log-level", "INFO",
                                  "--arg-buf-padding", "xxxxxxxxxxxxxxxxxxxxxxxxxxxxxx", NULL};
            execve(argv[0], argv, environ);
            fprintf(stderr, "ahl-appzygote: %s: %s\n", argv[0], strerror(errno));
            _exit(127);
        }
        while (z > 0 && waitpid(z, NULL, 0) < 0 && errno == EINTR) { }
    }
}
// the zygotes are not dumpable, as on a device where they run as root: their memory is the app's preloaded state
static void not_dumpable(void) {
    if (NEXT(prctl)(PR_SET_DUMPABLE, 0, 0, 0, 0) == 0) return;
    fprintf(stderr, "ahl-appzygote: PR_SET_DUMPABLE 0 failed\n");
    _exit(1);
}
// The first who connects to the zygote is the broker's assigner (storagemount --into), which makes the sandbox an app's while the zygote waits here, its preload done: nothing in it
// looks for a file while the mounts change. Whoever else asks first, or an assigner that ends before its last word, ends the sandbox; no process was forked in it
static void assigned(int32_t fd) {
    const struct timeval limit = {.tv_sec = 30}, none = {0};
    struct ucred c = {.pid = -1};
    socklen_t n = sizeof(c);
    if (NEXT(getsockopt)(fd, SOL_SOCKET, SO_PEERCRED, &c, &n) != 0 || c.pid != 0) ends("no assigner");   // (0: outside this pid namespace)
    if (syscall(SYS_gettid) != getpid() || setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof(limit)) != 0 || send(fd, "r", 1, MSG_NOSIGNAL) != 1) ends("the assigner");
    if (recv(fd, &app, ASSIGNMENT_HEAD, MSG_WAITALL) != ASSIGNMENT_HEAD || memcmp(app.is, "AHL1", 4) != 0 || app.size == 0 || app.size > sizeof(app.own)
        || recv(fd, app.own, app.size, MSG_WAITALL) != (ssize_t)app.size || app.own[app.size - 1] != '\0') ends("no assignment");
    const size_t all = ASSIGNMENT_HEAD + app.size;
    if (write(for_native[1], &app, all) != (ssize_t)all) ends("zygote_next");
    close(for_native[1]);
    unassigned = 0;
    debugger();
    if (app.properties != 0 && (NEXT(properties_init) == NULL || next.properties_init() != 0)) ends("the property areas");   // its domain reads others
    app_view(shared ? NULL : app.own);
    if (setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &none, sizeof(none)) != 0 || send(fd, "k", 1, MSG_NOSIGNAL) != 1) ends("the assigner");
}

__attribute__((constructor)) static void zygote_sockets(void) {
    resolve_next();
    read_formats();
    const char* pre = getenv("LD_PRELOAD");
    if (pre != NULL && strlen(pre) < PATH_MAX) snprintf(preload, sizeof(preload), "LD_PRELOAD=%s", pre);
    unsetenv("LD_PRELOAD");   // not in an app's environment on a device; execve gives it to every program run here
    if (getenv("AHL_UIDS") != NULL) { shared = 1; unsetenv("AHL_UIDS"); }
    const char* v = getenv("AHL_OWN_UID");   // a program run by a process of the shared sandbox: that process' uid
    if (v != NULL) { shared = 1; own_uid = own_gid = (int32_t)strtol(v, NULL, 10); }
    debugger();
    if (getenv("AHL_NATIVE_ZYGOTE") != NULL) {
        unsetenv("AHL_NATIVE_ZYGOTE");
        zygote_process = native_zygote = 1;
        not_dumpable();
        return;
    }
    if (getenv("AHL_ZYGOTE_SOCKETS") == NULL) return;
    if (getenv("AHL_BOOT_IMAGE") != NULL) { strcpy(own_value[ODSIGN], "1"); unsetenv("AHL_BOOT_IMAGE"); }
    unsetenv("PWD");   // the sandbox starter's
    unsetenv("AHL_ZYGOTE_SOCKETS");   // the zygote's own, not its children's (they do not exec anyway)
    zygote_process = 1;
    // the sandbox's starter says what fails until here (ahl sandbox); from here on as init gives it to a zygote
    const int32_t null = open("/dev/null", O_RDWR | O_CLOEXEC);
    if (null < 0 || dup2(null, STDOUT_FILENO) < 0 || dup2(null, STDERR_FILENO) < 0) abort();
    if (null > STDERR_FILENO) close(null);
    // init starts the zygote with every signal's default; a shell that started the world in the background leaves SIGINT and SIGQUIT ignored
    for (int32_t i = 1; i < 32; i++) {
        struct sigaction a, d = {.sa_handler = SIG_DFL};
        if (sigaction(i, NULL, &a) == 0 && a.sa_handler == SIG_IGN) sigaction(i, &d, NULL);
    }
    unassigned = 1;
    not_dumpable();
    // directory of the app's child zygote sockets, which they cannot make themselves
    if (mkdir(CHILD_SOCKETS, 0700) != 0 && errno != EEXIST) {
        fprintf(stderr, "ahl-appzygote: %s: %s\n", CHILD_SOCKETS, strerror(errno));
        _exit(1);
    }
    native_zygote_service();   // before the zygote's socket, with which the broker takes both (ahl.SystemZygote)
    init_socket("zygote", SOCK_STREAM);
    init_socket("usap_pool_primary", SOCK_STREAM);
}

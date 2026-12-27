// LD_PRELOAD of AOSP's app zygote and its forked app processes (bionic, device ART; box.sh appzygote): the app's sandbox
// has no capabilities and maps one uid, so calls AOSP's zygote makes as root are reported as success without effect
// (NAMED DEVIATION): unshare(NEWNS), mount MS_SLAVE, PR_CAPBSET_DROP, setgroups, setresuid/gid, setpriority,
// PR_SET_DUMPABLE 1 (stays not dumpable: a dumpable process is open to any peer holding a pidfd of it), capset, chown,
// chmod on read-only mounts.
// SO_PEERCRED of the world's processes (outside the sandbox's pid namespace, this user's, at a socket with a path) reads as the
// system's uid 1000 (the user namespace maps one uid); any other peer outside is nobody, a socket without a peer has uid -1.
// Isolated processes report their isolated uid, get their own broker socket /dev/socket/isolated/UID and are confined by
// jni/seal.h (seccomp + highest Landlock ABI); an app's child zygote is confined like an isolated process.
// Each forked process hands its /proc/self/smaps over on /dev/socket/ahl_smaps (ahl.ProcessMemory; it is not dumpable).
// AHL_SYS/AHL_STORE_FD: Landlock layer limiting /sys (seal_sys_view). AHL_UIDS: shared sandbox of the system's packages,
// where each process reports its uid and uses /dev/socket/uid/UID. AHL_ZYGOTE_SOCKETS: make init's zygote sockets here.
// binfmt_misc entries of the native bridge are applied at libc's execve (the world may not register with the kernel).
// Inside a Flatpak, views set by the sandbox:
//   AHL_UID    the app's uid for getuid() & co and the peer's credentials (the portal maps no uid)
//   AHL_WORLD  the device world's real directory: readlink of /proc/self/fd/N gives device paths (/system/...)
//   AHL_CODE   the real directory of /data/app; AHL_DATA the app's root directory for /data
//   the links  the shared storage's per-app directories are symlinks here; AHL_LINKS (DEV=REAL, one per line) passes the list on
// Programs run by a process here get these views in their environment.
#define _GNU_SOURCE
#include <dirent.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <inttypes.h>
#include <limits.h>
#include <linux/capability.h>
#include <sched.h>
#include <stdarg.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/system_properties.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/un.h>
#include <unistd.h>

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
static int32_t app_uid = -1;    // AHL_UID (Flatpak), or -1
static int32_t shared;          // AHL_UIDS: the sandbox of the system's packages
static int32_t own_uid = -1;    // there: the uid this process was specialized to, or -1 (the zygote)
static int32_t own_gid = -1;
static char world[256];         // AHL_WORLD (Flatpak), or empty
static size_t world_len;
static char code[256];          // AHL_CODE (Flatpak), or empty
static size_t code_len;
static char data[256];          // AHL_DATA (Flatpak), or empty
static size_t data_len;

static int32_t is_isolated(uid_t u) { return u % 100000 >= 90000 && u % 100000 <= 99999; }   // AID_ISOLATED_START..END (app zygotes' and others)
static int32_t specialized;   // the uid change of the zygote's specialization was made: not dumpable from then on (above)
static int32_t zygote_process;   // the zygote (AHL_ZYGOTE_SOCKETS) or a process it forked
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
int selinux_android_setcontext(uid_t uid, bool system_server, const char* seinfo, const char* name) {
    if (zygote_process && !child_zygote && seinfo != NULL && strncmp(seinfo, "app_zygote", 10) == 0 && (seinfo[10] == '\0' || seinfo[10] == ':')) {
        const char* sockets[] = {"/dev/socket/isolated", "/dev/socket/logdw", "/dev/socket/ahl_smaps", "/data/system/unsolzygotesocket", "/dev/socket/tombstoned_java_trace", "/dev/socket/tombstoned_crash"};
        devnull = NEXT(open)("/dev/null", O_RDWR | O_CLOEXEC);
        confine("app zygote", sockets, 6, CHILD_SOCKETS, PROPS);
        child_zygote = 1;
        char m[200], r[150];
        seal_report(r, sizeof(r));
        snprintf(m, sizeof(m), "app zygote of uid %u: confined as its isolated processes, %s", (uint32_t)uid, r);
        tell(17, m);
    }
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
uid_t getuid(void) { return isolated >= 0 ? (uid_t)isolated : own_uid >= 0 ? (uid_t)own_uid : app_uid >= 0 ? (uid_t)app_uid : (uid_t)syscall(SYS_getuid); }
uid_t geteuid(void) { return isolated >= 0 ? (uid_t)isolated : own_uid >= 0 ? (uid_t)own_uid : app_uid >= 0 ? (uid_t)app_uid : (uid_t)syscall(SYS_geteuid); }
gid_t getgid(void) { return own_gid >= 0 ? (gid_t)own_gid : app_uid >= 0 ? (gid_t)app_uid : (gid_t)syscall(SYS_getgid); }
gid_t getegid(void) { return own_gid >= 0 ? (gid_t)own_gid : app_uid >= 0 ? (gid_t)app_uid : (gid_t)syscall(SYS_getegid); }

// the sandbox's links where a device has directories: REAL the kernel's target name, DEV the device path
struct dir_link { char* real; size_t real_len; char* dev; size_t dev_len; };
static struct dir_link* links;
static size_t n_links;

static int32_t add_link(const char* real, size_t real_len, const char* dev, size_t dev_len) {
    struct dir_link* l = realloc(links, (n_links + 1) * sizeof(*links));
    if (l == NULL) return -1;
    links = l;
    l += n_links;
    l->real = strndup(real, real_len); l->real_len = real_len; l->dev = strndup(dev, dev_len); l->dev_len = dev_len;
    if (l->real == NULL || l->dev == NULL) return -1;
    n_links++;
    return 0;
}
static void list_links(const char* dir) {
    DIR* d = opendir(dir);
    if (d == NULL) return;
    for (struct dirent* e; (e = readdir(d)) != NULL;) {
        char dev[PATH_MAX], name[40], real[PATH_MAX];
        struct stat st;
        if (e->d_name[0] == '.' || snprintf(dev, sizeof(dev), "%s/%s", dir, e->d_name) >= (int)sizeof(dev)) continue;
        if (e->d_type != DT_LNK && (e->d_type != DT_UNKNOWN || lstat(dev, &st) != 0 || !S_ISLNK(st.st_mode))) continue;
        const int32_t fd = open(dev, O_PATH | O_CLOEXEC);   // what the link leads to, as the kernel names it
        if (fd < 0) continue;
        snprintf(name, sizeof(name), "/proc/self/fd/%d", fd);
        const ssize_t r = NEXT(readlinkat)(AT_FDCWD, name, real, sizeof(real) - 1);   // the kernel's name (descriptor_path)
        close(fd);
        if (r <= 1 || real[0] != '/') continue;
        if (add_link(real, (size_t)r, dev, strlen(dev)) != 0) break;
    }
    closedir(d);
}
// the zygote's list as a program gets it (AHL_LINKS)
static void read_links(const char* v) {
    while (*v != '\0') {
        const char* end = strchr(v, '\n');
        const size_t n = end != NULL ? (size_t)(end - v) : strlen(v);
        const char* eq = memchr(v, '=', n);
        if (eq != NULL && eq != v && eq[1] == '/' && add_link(eq + 1, n - (size_t)(eq + 1 - v), v, (size_t)(eq - v)) != 0) return;
        v += n;
        if (*v == '\n') v++;
    }
}

// a uid's hidden directory of the shared storage (box.sh appzygote): .../Android/.uid-UID/TYPE/PKG is .../Android/TYPE/PKG on a device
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

// the device path of REAL (LEN bytes) in the world, app code, /data or a link target, into OUT (PATH_MAX); 0 if none (longest directory wins)
static size_t device_path(const char* real, size_t len, char* out) {
    const char* dev = NULL;
    size_t best = 0, dev_len = 0;
    uint32_t what = 0;
    if (world_len != 0 && len > world_len && memcmp(real, world, world_len) == 0 && real[world_len] == '/') { best = world_len; dev = ""; what = 11; }
    // the registry (a privileged app's /data/app), the rest of /data
    const struct { const char* real; size_t len; const char* dev; } dirs[] = {{code, code_len, "/data/app"}, {data, data_len, "/data"}};
    for (size_t i = 0; i < sizeof(dirs) / sizeof(dirs[0]); i++) {
        const size_t l = dirs[i].len;
        if (l <= best || len < l || memcmp(real, dirs[i].real, l) != 0 || (len > l && real[l] != '/')) continue;
        best = l; dev = dirs[i].dev; dev_len = strlen(dev); what = 15;
    }
    for (size_t i = 0; i < n_links; i++) {
        const size_t l = links[i].real_len;
        if (l <= best || len < l || memcmp(real, links[i].real, l) != 0 || (len > l && real[l] != '/')) continue;
        best = l; dev = links[i].dev; dev_len = links[i].dev_len; what = 16;
    }
    // /data itself links to the registry's directory (box.sh): the guest linker finds an arm64 program's section by realpath("/data")
    const char* top = strrchr(code, '/');
    if (dev == NULL && top != NULL && len == (size_t)(top - code) && memcmp(real, code, len) == 0) { memcpy(out, "/data", 5); return 5; }
    if (dev == NULL) return storage_path(real, len, out);
    if (dev_len + (len - best) >= PATH_MAX) return 0;
    memcpy(out, dev, dev_len);
    memcpy(out + dev_len, real + best, len - best);
    tell(what, what == 11 ? "readlink of a descriptor in the device world gives its device path"
               : what == 15 ? "readlink of a descriptor in the app's code or data gives its device path"
               : "readlink of a descriptor in a directory the sandbox links gives its device path");
    return dev_len + (len - best);
}
// readlink of /proc/self/fd/N: the descriptor's device path, cut to BUF as the kernel cuts; the kernel's own name is read via libc's readlinkat (which is hooked here)
static ssize_t descriptor_path(const char* p, char* buf, size_t n, ssize_t r) {
    if (r <= 0 || strncmp(p, "/proc/self/fd/", 14) != 0) return r;
    char real[PATH_MAX], dev[PATH_MAX];
    const char* name = buf;
    if ((size_t)r == n) {
        r = NEXT(readlinkat)(AT_FDCWD, p, real, sizeof(real));
        if (r <= 0) return r;
        name = real;
    }
    size_t len = device_path(name, (size_t)r, dev);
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
    char real[PATH_MAX], dev[PATH_MAX];
    if (NEXT(getcwd)(real, sizeof(real)) == NULL) return NULL;
    const char* p = real;
    size_t len = strlen(real);
    const size_t l = device_path(real, len, dev);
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
static int32_t jdwp_here;    // /dev/socket/jdwp-control is there (the constructor)
static ino_t jdwp_ino;       // the socket connected there, or 0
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
    if (rc == 0 || errno != EPERM) return rc;
    tell(2, "setgroups refused by the sandbox, reported as done");
    errno = 0;
    return 0;
}
int unshare(int flags) {
    int32_t rc = NEXT(unshare)(flags);
    if (rc == 0 || errno != EPERM || flags != CLONE_NEWNS) return rc;
    tell(3, "unshare(CLONE_NEWNS) refused by the sandbox, reported as done");
    errno = 0;
    return 0;
}
int mount(const char* src, const char* target, const char* type, unsigned long flags, const void* data) {
    int32_t rc = NEXT(mount)(src, target, type, flags, data);
    if (rc == 0 || errno != EPERM || target == NULL || strcmp(target, "/") != 0 || flags != (MS_SLAVE | MS_REC)) return rc;
    tell(4, "mount(/, MS_SLAVE|MS_REC) refused by the sandbox, reported as done");
    errno = 0;
    return 0;
}
int prctl(int op, ...) {
    va_list ap;
    va_start(ap, op);
    unsigned long a2 = va_arg(ap, unsigned long), a3 = va_arg(ap, unsigned long), a4 = va_arg(ap, unsigned long), a5 = va_arg(ap, unsigned long);
    va_end(ap);
    int (*f)(int, ...) = NEXT(prctl);
    if (op == PR_SET_DUMPABLE && a2 != 0 && specialized) {
        tell(13, "prctl(PR_SET_DUMPABLE, 1) after the specialization: the process stays not dumpable, reported as done");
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
    if (rc == 0 || errno != EROFS) return rc;
    struct stat s;
    if (stat(p, &s) != 0 || (s.st_mode & 07777) != (m & 07777)) { errno = EROFS; return rc; }
    tell(13, "chmod of a read-only mount's file to the mode it has, reported as done");
    errno = 0;
    return 0;
}
int capset(cap_user_header_t h, const cap_user_data_t d) {
    int32_t rc = (int32_t)syscall(SYS_capset, h, d);   // bionic: a plain system call as well
    if (rc == 0 || errno != EPERM) return rc;
    tell(12, "capset refused by the sandbox (it has no capabilities), reported as done");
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
int getsockopt(int fd, int level, int name, void* value, socklen_t* len) {
    int32_t rc = NEXT(getsockopt)(fd, level, name, value, len);
    if (rc != 0 || level != SOL_SOCKET || name != SO_PEERCRED || len == NULL || *len < sizeof(struct ucred)) return rc;
    struct ucred* c = (struct ucred*)value;
    if (c->pid == 0 && jdwp_ino != 0 && ino_of(fd) == jdwp_ino) { c->uid = 2000; c->gid = 2000; return rc; }   // AID_SHELL: adbd (above)
    if (c->pid != 0) {
        if (shared && c->pid != getpid()) { c->uid = 9999; c->gid = 9999; return rc; }   // which of its uids a peer inside has is not known: AID_NOBODY
        if (shared) { c->uid = getuid(); c->gid = getgid(); return rc; }
        if (app_uid < 0) return rc;
        c->uid = (uid_t)(isolated >= 0 ? isolated : app_uid);   // a process of this sandbox: the app's, not the user's uid
        c->gid = (gid_t)app_uid;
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
// the Flatpak views for the program as environment entries, made in the constructor (vfork-safe); the program's own entries of these names are dropped
#define GUEST_PRELOAD "BERBERIS_GUEST_"
static char preload[sizeof("LD_PRELOAD=") + PATH_MAX];   // the entry "LD_PRELOAD=...", or empty
static char view_uid[24], view_world[sizeof("AHL_WORLD=") + sizeof(world)], view_code[sizeof("AHL_CODE=") + sizeof(code)],
            view_data[sizeof("AHL_DATA=") + sizeof(data)];
static char* view_links;   // "AHL_LINKS=..." of the links (above), or NULL
static char* views[6];   // those of them that are set, then NULL
static uint32_t n_views;
static int32_t is_view(const char* e) {
    return strncmp(e, "AHL_UID=", 8) == 0 || strncmp(e, "AHL_WORLD=", 10) == 0 || strncmp(e, "AHL_CODE=", 9) == 0 || strncmp(e, "AHL_DATA=", 9) == 0
        || strncmp(e, "AHL_LINKS=", 10) == 0;
}
#define PRELOAD "LD_PRELOAD="
int execve(const char* path, char* const argv[], char* const envp[]) {
    char both[sizeof(preload) + PATH_MAX];   // this library in front of the caller's LD_PRELOAD
    size_t ne = 0;
    while (envp != NULL && envp[ne] != NULL) ne++;
    char* env[ne + n_views + 2];
    if (preload[0] != '\0' || n_views != 0) {
        const size_t ours = strlen(preload + sizeof(PRELOAD) - 1);
        size_t k = 0;
        int32_t host = 0;   // the host's LD_PRELOAD is in env
        for (size_t i = 0; i < ne; i++) {
            char* e = envp[i];
            if (n_views != 0 && is_view(e)) continue;
            if (preload[0] != '\0' && strncmp(e, GUEST_PRELOAD, sizeof(GUEST_PRELOAD) - 1) == 0 && strcmp(e + sizeof(GUEST_PRELOAD) - 1, preload) == 0) {
                if (host) continue;
                e = preload;
                host = 1;
            } else if (preload[0] != '\0' && strncmp(e, PRELOAD, sizeof(PRELOAD) - 1) == 0) {
                const char* theirs = e + sizeof(PRELOAD) - 1;
                const int32_t in_front = strncmp(theirs, preload + sizeof(PRELOAD) - 1, ours) == 0 && (theirs[ours] == '\0' || theirs[ours] == ':' || theirs[ours] == ' ');
                if (host) continue;
                if (!in_front && (size_t)snprintf(both, sizeof(both), "%s:%s", preload, theirs) < sizeof(both)) e = both;
                host = 1;
            }
            env[k++] = e;
        }
        if (preload[0] != '\0' && !host) env[k++] = preload;
        for (uint32_t i = 0; i < n_views; i++) env[k++] = views[i];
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

// init's part of init.zygote64.rc: a listening socket NAME at /dev/socket/NAME, descriptor in ANDROID_SOCKET_NAME
static void init_socket(const char* name) {
    int32_t fd = socket(AF_UNIX, SOCK_STREAM, 0);   // not close-on-exec, as init hands it on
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
}
__attribute__((constructor)) static void zygote_sockets(void) {
    resolve_next();
    read_formats();
    const char* pre = getenv("LD_PRELOAD");
    if (pre != NULL && strlen(pre) < PATH_MAX) snprintf(preload, sizeof(preload), "LD_PRELOAD=%s", pre);
    // Flatpak views: a zygote's are kept by its children, not in their environment; the shell client's also by its programs
    const char* v = getenv("AHL_UID");
    if (v != NULL) { app_uid = (int32_t)strtol(v, NULL, 10); if (getenv("AHL_ZYGOTE_SOCKETS") != NULL) unsetenv("AHL_UID"); }
    if (getenv("AHL_UIDS") != NULL) { shared = 1; unsetenv("AHL_UIDS"); }
    v = getenv("AHL_OWN_UID");   // a program run by a process of the shared sandbox: that process' uid
    if (v != NULL) { shared = 1; own_uid = own_gid = (int32_t)strtol(v, NULL, 10); }
    v = getenv("AHL_WORLD");
    if (v != NULL && strlen(v) < sizeof(world)) { strcpy(world, v); world_len = strlen(world); unsetenv("AHL_WORLD"); }
    v = getenv("AHL_CODE");
    if (v != NULL && strlen(v) < sizeof(code)) { strcpy(code, v); code_len = strlen(code); unsetenv("AHL_CODE"); }
    v = getenv("AHL_DATA");
    if (v != NULL && strlen(v) < sizeof(data)) { strcpy(data, v); data_len = strlen(data); unsetenv("AHL_DATA"); }
    v = getenv("AHL_LINKS");   // a program run by a process of the sandbox: the zygote's list (above)
    if (v != NULL) { read_links(v); unsetenv("AHL_LINKS"); }
    else if (data_len != 0) {   // a portal sub-sandbox: its links where a device has directories (above)
        static const char* const linked[] = {"/storage/emulated/0/Android/data", "/storage/emulated/0/Android/media", "/storage/emulated/0/Android/obb"};
        for (size_t i = 0; i < sizeof(linked) / sizeof(linked[0]); i++) list_links(linked[i]);
    }
    // the views a program run by a process here gets
    if (app_uid >= 0) { snprintf(view_uid, sizeof(view_uid), "AHL_UID=%d", app_uid); views[n_views++] = view_uid; }
    if (world_len != 0) { snprintf(view_world, sizeof(view_world), "AHL_WORLD=%s", world); views[n_views++] = view_world; }
    if (code_len != 0) { snprintf(view_code, sizeof(view_code), "AHL_CODE=%s", code); views[n_views++] = view_code; }
    if (data_len != 0) { snprintf(view_data, sizeof(view_data), "AHL_DATA=%s", data); views[n_views++] = view_data; }
    if (n_links != 0) {
        size_t n = sizeof("AHL_LINKS=");
        for (size_t i = 0; i < n_links; i++) n += links[i].dev_len + 1 + links[i].real_len + 1;
        view_links = malloc(n);
        if (view_links != NULL) {
            char* p = stpcpy(view_links, "AHL_LINKS=");
            for (size_t i = 0; i < n_links; i++) {
                if (i != 0) *p++ = '\n';
                memcpy(p, links[i].dev, links[i].dev_len); p += links[i].dev_len; *p++ = '=';
                memcpy(p, links[i].real, links[i].real_len); p += links[i].real_len;
            }
            *p = '\0';
            views[n_views++] = view_links;
        }
    }
    struct stat js;
    jdwp_here = stat("/dev/socket/jdwp-control", &js) == 0 && S_ISSOCK(js.st_mode);
    if (jdwp_here) strcpy(own_value[0], "running");
    if (getenv("AHL_ZYGOTE_SOCKETS") == NULL) return;
    if (getenv("AHL_BOOT_IMAGE") != NULL) { strcpy(own_value[ODSIGN], "1"); unsetenv("AHL_BOOT_IMAGE"); }
    unsetenv("AHL_ZYGOTE_SOCKETS");   // the zygote's own, not its children's (they do not exec anyway)
    zygote_process = 1;
    // in a portal sub-sandbox the directories the packages' data is in, which an app passes through but neither lists nor changes (box.sh PASS)
    static const char* const pass[] = {"/data/data", "/data/user_de/0", "/data/misc/profiles/cur/0", "/data/misc/profiles/ref"};
    for (size_t i = 0; data_len != 0 && i < sizeof(pass) / sizeof(pass[0]); i++)
        if (NEXT(chmod)(pass[i], 0111) != 0) fprintf(stderr, "ahl-appzygote: %s not made unlistable: %s\n", pass[i], strerror(errno));
    // the sandbox's /sys view, single-threaded before any app code; the shared storage descriptor is closed regardless
    char* parts = getenv("AHL_SYS");
    v = getenv("AHL_STORE_FD");
    const int32_t store = v != NULL ? (int32_t)strtol(v, NULL, 10) : -1;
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
    const int32_t view = seal_sys_view(parts != NULL ? parts : "", store, rp, getenv("AHL_OWN"));
    if (store >= 0) close(store);
    unsetenv("AHL_SYS"); unsetenv("AHL_STORE_FD"); unsetenv("AHL_OWN");
    if (view < 0) {
        fprintf(stderr, "ahl-appzygote: the view of /sys: Landlock ABI %ld refused\n", seal_landlock_abi());
        _exit(1);
    }
    // the zygote is not dumpable either, as on a device where it runs as root: its memory is the app's preloaded state
    if (NEXT(prctl)(PR_SET_DUMPABLE, 0, 0, 0, 0) != 0) {
        fprintf(stderr, "ahl-appzygote: PR_SET_DUMPABLE 0 failed\n");
        _exit(1);
    }
    init_socket("zygote");
    init_socket("usap_pool_primary");
    // directory of the app's child zygote sockets, which they cannot make themselves
    if (mkdir(CHILD_SOCKETS, 0700) != 0 && errno != EEXIST) {
        fprintf(stderr, "ahl-appzygote: %s: %s\n", CHILD_SOCKETS, strerror(errno));
        _exit(1);
    }
}

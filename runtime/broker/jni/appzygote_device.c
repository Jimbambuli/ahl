// LD_PRELOAD of AOSP's zygote of an app and of the app's processes forked from it (bionic, device ART; box.sh appzygote,
// AHL draft 7.2 §3, §4: one unchanged AOSP zygote per app in the app's sandbox). The sandbox has no capabilities and maps
// only the app's uid; AOSP's zygote runs as root on a device and specializes a child with calls such a sandbox refuses
// (com_android_internal_os_Zygote.cpp: UnmountStorageOnInit, SpecializeCommon). Each refused call below is a change the
// sandbox already made or one without an object here, so it reports success without effect (NAMED DEVIATION, as
// libahl_d_prio for the broker):
//   unshare(CLONE_NEWNS)            the sandbox is a mount namespace of the app already
//   mount("/", MS_REC|MS_SLAVE)     propagation of that namespace (the sandbox's choice)
//   prctl(PR_CAPBSET_DROP, cap)     a capability not in the bounding set (nothing to drop), or with no_new_privs set
//   setgroups                       no supplementary groups exist for an app here
//   setresuid/setresgid             to another uid than the sandbox's only one: the app's uid stays (one app per sandbox)
//   setpriority                     a refused niceness (RLIMIT_NICE 0) keeps the current one
//   prctl(PR_SET_DUMPABLE, 1)       after the specialization: the process stays not dumpable (below)
//   capset                          capabilities the sandbox has none of (SetInheritable: CAP_SYS_NICE for the gid
//                                   virtualmachine, com.android.shell; AOSP masks the others itself, CalculateCapabilities)
//   chown/lchown/fchown             files stay the sandbox's uid's (app_process: /data/dalvik-cache to root); a file of a
//                                   read-only mount keeps the owner it has (the world's global dalvik-cache, box.sh appzygote)
//   chmod                           of a file of a read-only mount to the mode it has (app_process: the world's global
//                                   dalvik-cache, which init and the world's zygote role gave its owner and mode 0711)
// and one view (NAMED DEVIATION): the credentials of a peer outside the sandbox's pid namespace (SO_PEERCRED pid 0) are
// the system's (uid 1000). The sandbox's user namespace maps one uid, so the kernel reports every peer of the user as the
// app's uid; this is the inverse of that mapping for the peers the sandbox itself keeps apart: outside its pid namespace
// only the broker's side reaches the zygote's socket (ahl.SystemZygote; no other app's sandbox has the socket's
// directory). Who may connect and which uids it may ask for stays AOSP's decision, unchanged (ZygoteConnection, Zygote
// applyUidSecurityPolicy, ZygoteCommandBuffer.cpp use the credentials at several places); the app's own processes keep
// theirs and are refused, as on a device. The view is here, at the system call, and not a patch there: the kernel's
// answer is what differs from a device, and a patch would carry the sandbox's layout into the zygote's checks.
// An isolated process (a uid of the isolated ranges, Process.isIsolated: the WebView's renderers, forked for the WebView
// zygote, ahl.SystemZygote) runs under its app's uid as well. What a device gives it by uid and SELinux (isolated_app),
// it gets here at the same point, its setresuid: getuid() and geteuid() report the isolated uid (Process.myUid()); its
// service manager is its own broker socket /dev/socket/isolated/UID (box.sh appzygote; connect() to
// /dev/socket/rpc_servicemanager goes there: the broker knows the caller by the socket, and serves no other uid's socket
// to it); and jni/seal.h confines it, always, with the best the kernel has (AHL draft 8.3 §6.3): seccomp (no network, no
// socket to listen on, nothing written or changed on disk, no other process reached, no namespace, no program run) and
// Landlock in the kernel's highest ABI (the device's read-only partitions, its app's code and no other UNIX socket than
// that one and logd's, no TCP/UDP, no abstract socket or signal outside; what an older ABI lacks is left out). Without
// Landlock it is in its app's sandbox (it reads what its app can). It starts in every case; the self-test shows what is
// in effect (ro.ahl.isolated_protection, set by the broker: seal_report).
// An app's child zygote (android:useAppZygote: AppZygoteInit, forked by this zygote) is confined at the point a device gives it
// the domain app_zygote (selinux_android_setcontext, below) with what an isolated process has, its own socket and its
// reports: its preload and its isolated processes reach nothing more than an isolated process forked from this zygote.
// Not dumpable (NAMED DEVIATION in its means, as on a device in its effect): on a device the kernel resets the flag where the
// specialized process changes its uid (setresuid from the zygote's root: /proc/sys/fs/suid_dumpable, 0), and with it
// ptrace and the descriptors of the process (pidfd_getfd) for every other process. Here the uid does not change (every
// process of the user has it), so the reset is done at that call; and AOSP's later PR_SET_DUMPABLE 1 (a debuggable app,
// profiling from the shell, debuggerd's handler before crash_dump) is reported as done without effect: a dumpable process
// would be open to any other app's process that holds a pidfd of it (a peer of a Unix socket, SO_PEERPIDFD), the uid
// being the same. A debug way that keeps the isolation is not there yet (§6.3).
// Its memory as ActivityManagerService measures it (ahl.ProcessMemory): each process forked by the zygote hands over a
// descriptor of its own /proc/self/smaps at its specialization (its uid change, below), before any code of the app: one
// datagram on the broker's socket of its sandbox, /dev/socket/ahl_smaps, sent without waiting (a full queue refuses it at
// once: the process is then measured as 0); the broker reads the process' memory there, where the kernel does not let it
// open that file (a Flatpak: the process is not dumpable). A process opens its own smaps only.
// What the sandbox' processes read of /sys (jni/seal.h seal_sys_view, AHL 8.3 §6.3): a Landlock layer the zygote sets on
// itself before anything else, so every process forked from it and every program they run has it; AHL_SYS names the parts
// of /sys an app domain reads on a device, AHL_STORE_FD a descriptor of the shared storage's directory, for that rule only
// and closed here (box.sh appzygote). An isolated process gets seal.h's own layer on top (isolate()): the kernel allows
// what both do. Without Landlock, or with ABI 1, the zygote starts without the layer (ro.ahl.sys_view, set by the broker:
// seal_sys_report); a kernel that has it and refuses it ends the zygote.
// The sandbox of the system's packages (AHL_UIDS, box.sh appzygote with AHL_APP_SHARED: one zygote for all of them, as on a
// device) holds processes of several uids under the sandbox's one. As for an isolated process, the refused setresuid and
// setresgid are where a process gets what its uid gives it on a device: getuid()/geteuid() and getgid()/getegid() report
// them, and its service manager is the broker socket of its uid, /dev/socket/uid/UID. It cannot name another uid's:
// the broker serves a socket only to a process forked for its uid (aosp/vendor/ahl/rpc: checked sandbox). To the zygote a peer inside the
// sandbox is nobody (uid 9999), not the sandbox's uid (the system's): ZygoteConnection refuses it, as on a device.
// The zygote's init sockets (init.zygote64.rc: socket zygote, socket usap_pool_primary): made here, at their fixed paths
// (the zygote's descriptor check before each fork knows /dev/socket/ only), when AHL_ZYGOTE_SOCKETS is set; init passes
// them as ANDROID_SOCKET_<name> as well. Every first use of a deviation is logged once per process (tag ahl-appzygote).
// Programs of the native bridge's guest: on a device init registers the bridge's program runner with the kernel for them
// (binfmt_misc: berberis.rc writes the entries of /system/etc/binfmt_misc when ro.enable.native.bridge.exec is 1), and an
// execve of an arm64 program runs it. No process of the world may register with the kernel. The world's entries are
// applied here instead, at libc's execve (bionic's other exec functions and posix_spawn end in it, as does the bridge's
// execve for guest code): a file the caller may execute whose head matches an entry is run by the entry's interpreter,
// with the arguments the kernel gives it (the file's path, with the flag P the caller's argv[0] after it). Decided before
// the call, not on the kernel's refusal: a registration of the desktop for the same files (qemu-user) would run them with
// another translator. Not covered: execveat and fexecve, and a direct system call (they do not pass libc's execve).
// The Android version the app sees (the starter's setting "sdk", ahl.AppConfig), when the broker names one: AHL_SDK and
// AHL_RELEASE give ro.build.version.sdk, and ro.build.version.release and release_or_codename, to every reader in the
// zygote and its children (Build.VERSION, preloaded in the zygote: before its <clinit>); the property area stays the world's.
// Inside a Flatpak (box.sh appzygote in a portal sub-sandbox, AHL draft 7.2 §18) two more views, set by the sandbox:
//   AHL_UID     the portal maps no uid, every process has the user's: getuid()/geteuid()/getgid()/getegid() report the app's
//               uid, and a peer inside the sandbox (SO_PEERCRED pid != 0) has the app's credentials, so that
//               ZygoteConnection refuses the app's own processes as on a device (the user's uid may be 1000, the system's); in the shell
//               client (box.sh am) the shell's uid, for the programs it runs too
//   AHL_WORLD   the device world's real directory (/app/ahl/device): its paths are symlinks there, so readlink() of a
//               descriptor under /proc/self/fd/ gives the path below it as on a device (/system/..., /apex/...); the
//               zygote's descriptor check before each fork (fd_utils.cpp) knows only those
//   AHL_CODE    the real directory of the app's code (box.sh appzygote: a view, AHL_HOME/run-code-UID, or the registry for an app that
//               sees all of /data/app), whose directories /data/app/~~X/PKG-Y link to: readlink() of a descriptor there
//               gives /data/app/..., the path the app's code has on a device
//   AHL_DATA    the real directory /data links to (the app's root directory): readlink() of a descriptor there gives
//               /data/...
//               realpath() asks so (bionic), and so does the native bridge for guest code (readlinkat): the guest linker
//               of a program of the app's finds the section of its configuration (ld.config.arm64.txt: dir.system = /data,
//               which it resolves with realpath) by the program's device path
//   the links   what is a directory of its own under /data or the shared storage on a device (natively a mount of the
//               sandbox) is a symbolic link here to where the broker has it, outside AHL_DATA: an app's data
//               (/data/data/PKG, which /data/user/0 is a link to as on a device, and /data/user_de/0/PKG; of every package
//               of the sandbox) and its directories of the shared
//               storage (/storage/emulated/0/Android/{data,media,obb}/PKG). The zygote lists them once at its start
//               (the links the sandbox made, box.sh appzygote: no variable names them) and the library gives the link's
//               path for a descriptor in its target: an app's own data resolves to the device's paths, for the app
//               (File.getCanonicalPath, realpath) and for the framework in its process (StorageManager.getUuidForPath of
//               a path or a descriptor's: the volume of /data, the emulated volume). Only the sandbox's own links: a
//               package the sandbox does not show has none. A program gets the zygote's list (AHL_LINKS: DEV=REAL, one
//               per line), it does not list them again: the zygote leaves /data/data as an app has it on a device, not
//               to be listed (mode 0111, below)
// A program a process of the sandbox runs (execve, below) gets these views in its environment, AHL_UID as the app's uid:
// what the zygote's children report, the program reports, as a program an app runs on a device has the app's uid. They
// are what it reports, not what it may: it is in the app's sandbox, with the app's kernel credentials.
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

// The functions this library stands in front of, resolved once while the process has one thread (its constructor, or an
// earlier library's constructor calling one of them), never later at a call: dlsym takes the linker's lock, and some of
// them are called with other locks held. Scudo names its mappings with prctl(PR_SET_VMA) under a size class' lock; a dlopen
// on another thread holds the linker's lock and allocates in a library's constructor. A dlsym in prctl deadlocked both (an
// app's RenderThread and every thread that allocated after it, before the app's first frame).
static struct {
    ssize_t (*readlink)(const char*, char*, size_t);
    ssize_t (*readlinkat)(int, const char*, char*, size_t);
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

// one byte with the descriptor of its own /proc/self/smaps on the broker's socket (above); the sender is the kernel's
// credentials of the datagram (the broker's SO_PASSCRED)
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

// The property areas of isolated_app (seapp_contexts: an app's isolated processes, whatever its own domain): the app's view of
// the area holds those it reads in its directory isolated_app (aosp/vendor/ahl/hal/PropertyArea.cpp), hard links of the same
// files. On a device bionic drops the areas the new domain cannot read after the zygote's setcon (selinux_android_setcon:
// __system_properties_init, ContextNode::ResetAccess, by access(2)); the zygote has mapped those its preload read.
#define PROPS "/dev/__properties__/"
#define CHILD_SOCKETS "/dev/socket/zygote_child"   // where an app's child zygote binds its socket (frameworks-base-0017)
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
// what access(2) answers an isolated process for an area file of the app's view, as SELinux on a device: only isolated_app's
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

// The places the app's code links resolve to: in a portal sub-sandbox /data/app/~~X/PKG-Y is a link into a view of the app's code
// (box.sh appzygote: AHL_HOME/run-code-UID), and Landlock decides by the place a path resolves to (natively they are directories,
// none is listed). Before the confinement, single-threaded.
#define MAX_CODE 16
static char code_targets[MAX_CODE][256];
static size_t list_code_targets(void) {
    size_t k = 0;
    DIR* a = opendir("/data/app");
    if (a == NULL) return 0;
    for (struct dirent* e; k < MAX_CODE && (e = readdir(a)) != NULL;) {
        if (e->d_name[0] == '.') continue;
        char p[256];
        if (snprintf(p, sizeof(p), "/data/app/%s", e->d_name) >= (int)sizeof(p)) continue;
        DIR* b = opendir(p);
        if (b == NULL) continue;
        for (struct dirent* f; k < MAX_CODE && (f = readdir(b)) != NULL;) {
            char q[512], r[PATH_MAX];
            struct stat st;
            if (f->d_name[0] == '.' || snprintf(q, sizeof(q), "%s/%s", p, f->d_name) >= (int)sizeof(q)) continue;
            if (lstat(q, &st) == 0 && S_ISLNK(st.st_mode) && realpath(q, r) != NULL && strlen(r) < sizeof(code_targets[0])) strcpy(code_targets[k++], r);
        }
        closedir(b);
    }
    closedir(a);
    return k;
}

// Landlock and seccomp (jni/seal.h) of an isolated process or an app's child zygote (WHAT, for the log): what it reads (below),
// the Unix sockets it reaches, where it binds one (sockdir, NULL: nowhere); props: the property areas it reads (isolated
// processes: isolated_app's, listed first), or NULL for the sandbox' view of the area. Single-threaded (the zygote's child).
// A confinement the kernel refuses ends the process: it never runs with less than the kernel offers.
static void confine(const char* what, const char* const* sockets, size_t ns, const char* sockdir, const char* props) {
    // /data/app: the code of its app, the only one the sandbox shows (box.sh appzygote), as SELinux lets every app domain
    // read and run apk_data_file (app.te); last in the list, left out where the sandbox has none. /data/dalvik-cache: the
    // world's compiled code of the apps on read-only partitions (box.sh appzygote), which every app domain reads and runs
    // (app.te: dalvikcache_data_file), the WebView provider's among it. /metadata/aconfig/maps and boot: the flag
    // storage, which every domain reads (domain.te: r_dir_file(domain, aconfig_storage_metadata_file); box.sh). Of the
    // property area only isolated_app's files (their inodes: the names in /dev/__properties__ are the same files)
    const char* fixed[] = {"/system", "/vendor", "/product", "/apex", "/linkerconfig", "/proc",
                           "/sys/devices/system/cpu", "/data/resource-cache", "/data/dalvik-cache", "/metadata/aconfig/maps", "/metadata/aconfig/boot", "/data/app"};
    const size_t nf = sizeof(fixed) / sizeof(fixed[0]) - (access("/data/app", F_OK) == 0 ? 0 : 1);
    static const char* ro[sizeof(fixed) / sizeof(fixed[0]) + MAX_CODE + MAX_PROPS + 1];
    size_t n = 0;
    for (size_t i = 0; i < nf; i++) ro[n++] = fixed[i];
    const size_t nc = nf == sizeof(fixed) / sizeof(fixed[0]) ? list_code_targets() : 0;   // the code's links' targets
    for (size_t i = 0; i < nc; i++) ro[n++] = code_targets[i];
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

// an isolated process: the uid it reports, its broker socket, Landlock and seccomp (above), the property areas of isolated_app
static void isolate(uid_t u) {
    char sock[64], what[40];
    snprintf(sock, sizeof(sock), "/dev/socket/isolated/%u", (uint32_t)u);
    snprintf(what, sizeof(what), "isolated uid %u", (uint32_t)u);
    if (list_isolated_props() != 0) {
        fprintf(stderr, "ahl-appzygote: isolated uid %u: no list of isolated_app's property areas (%s): ends\n", (uint32_t)u, ISOLATED_PROPS);
        _exit(127);
    }
    const char* sockets[] = {sock, "/dev/socket/logdw"};
    if (devnull >= 0) { close(devnull); devnull = -1; }   // forked from an app's child zygote (above)
    confine(what, sockets, 2, NULL, NULL);
    isolated = (int32_t)u;
    // the areas isolated_app does not read are unmapped (access above), as after setcon
    if (NEXT(properties_init) == NULL || next.properties_init() != 0) {
        fprintf(stderr, "ahl-appzygote: isolated uid %u: the property areas not reset: ends\n", (uint32_t)u);
        _exit(127);
    }
    char m[200], r[150];
    seal_report(r, sizeof(r));
    snprintf(m, sizeof(m), "isolated uid %u: its own broker socket, %s", (uint32_t)u, r);
    tell(10, m);
}

// An app's child zygote (ProcessList's AppZygote, android:useAppZygote: AppZygoteInit, forked by this zygote on the broker's
// request, ahl.SystemZygote) is confined where a device gives it the domain app_zygote, at its SELinux context
// (selinux_android_setcontext with seinfo app_zygote), before any code of the app (its preload, ZygotePreload.doPreload) and
// before it forks the app's isolated processes: what an isolated process reads, the sandbox' view of the property area, no
// file of the app's data (app_zygote.te: no app_data_file), no network, nothing written; the Unix sockets its isolated
// processes reach (their broker sockets /dev/socket/isolated, logd's), its own reports (the broker's ahl_smaps and
// unsolzygotesocket) and the one it binds and listens on, in /dev/socket/zygote_child (made by this zygote, below). So an
// isolated process forked from it, and what its preload left open, reaches nothing more than one forked from this zygote;
// each gets isolate() on top. No broker socket of the app serves it (ahl.SystemZygote; on a device it finds
// activity and webviewupdate only, which an app's preload does not need).
// /dev/null for reading and writing, opened before the confinement: what the child zygote's fork opens for itself, the
// descriptors it detaches (fd_utils DetachDescriptors) and those it opens again (ReopenOrDetach, its standard ones),
// which its seccomp would refuse (nothing opened for writing); a duplicate of it (open below), until isolate()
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
        const char* sockets[] = {"/dev/socket/isolated", "/dev/socket/logdw", "/dev/socket/ahl_smaps", "/data/system/unsolzygotesocket"};
        devnull = NEXT(open)("/dev/null", O_RDWR | O_CLOEXEC);
        confine("app zygote", sockets, 4, CHILD_SOCKETS, PROPS);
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

int setresuid(uid_t r, uid_t e, uid_t s) {
    int32_t rc = (int32_t)syscall(SYS_setresuid, r, e, s);   // bionic: a plain system call as well
    // the kernel's reset of a device at the uid change (above), before any code of the app
    if ((rc == 0 || refused(rc)) && NEXT(prctl)(PR_SET_DUMPABLE, 0, 0, 0, 0) != 0) {
        fprintf(stderr, "ahl-appzygote: uid %u: PR_SET_DUMPABLE 0 failed: ends\n", (uint32_t)r);
        _exit(127);
    }
    if (zygote_process && smaps_handed_over != getpid()) hand_over_smaps();
    specialized = 1;
    // the shared sandbox runs as the system's uid: a process specialized to it (an app of android.uid.system: Settings,
    // KeyChain) gets it granted, and needs the broker socket of its uid all the same (its service manager)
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

// The links of the sandbox where a device has directories (above): REAL the kernel's name of the link's target, DEV the link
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
// the zygote's list as a program gets it (AHL_LINKS, above)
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

// the device path of what the kernel names REAL (LEN bytes) in the world, the app's code, /data or the target of a link
// (above), in OUT (PATH_MAX bytes): its length, or 0 if REAL is in none of them. The longest of the directories that holds it
static size_t device_path(const char* real, size_t len, char* out) {
    const char* dev = NULL;
    size_t best = 0, dev_len = 0;
    uint32_t what = 0;
    if (world_len != 0 && len > world_len && memcmp(real, world, world_len) == 0 && real[world_len] == '/') { best = world_len; dev = ""; what = 11; }
    // the app's code, the rest of /data (the code's directory is not below it)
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
    if (dev == NULL || dev_len + (len - best) >= PATH_MAX) return 0;
    memcpy(out, dev, dev_len);
    memcpy(out + dev_len, real + best, len - best);
    tell(what, what == 11 ? "readlink of a descriptor in the device world gives its device path"
               : what == 15 ? "readlink of a descriptor in the app's code or data gives its device path"
               : "readlink of a descriptor in a directory the sandbox links gives its device path");
    return dev_len + (len - best);
}
// readlink of /proc/self/fd/N (the R bytes in BUF of N, the kernel's answer): the descriptor's device path. The whole name is
// read again if BUF may have cut it; the device path is cut to BUF as the kernel cuts a name. The kernel's names are read by
// libc's readlinkat: its readlink calls readlinkat, which is this library's (below), and would give the device path already
// (toybox's readlink, whose first buffer is 64 bytes, printed the start of the kernel's name with the device path's length)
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

// The world's JDWP transport (ahl.Jdwp, AHL 8.3 §6.3), in the sandbox of a debuggable app only: adbd's control socket
// (libadbconnection_client: the abstract name "jdwp-control", in the host's network namespace here) is the broker's
// /dev/socket/jdwp-control of the sandbox, its peer is adbd as on a device (uid shell: SocketPeerIsTrusted), and
// init.svc.adbd is running there (WaitForProperty before the connection). The descriptor it connected, by its inode
// (a descriptor number is used again after close).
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

int getsockopt(int fd, int level, int name, void* value, socklen_t* len) {
    int32_t rc = NEXT(getsockopt)(fd, level, name, value, len);
    if (rc != 0 || level != SOL_SOCKET || name != SO_PEERCRED || len == NULL || *len < sizeof(struct ucred)) return rc;
    struct ucred* c = (struct ucred*)value;
    if (c->pid == 0 && jdwp_ino != 0 && ino_of(fd) == jdwp_ino) { c->uid = 2000; c->gid = 2000; return rc; }   // AID_SHELL: adbd (above)
    if (c->pid != 0) {
        if (shared && own_uid < 0) { c->uid = 9999; c->gid = 9999; return rc; }   // the shared zygote: a peer inside is AID_NOBODY
        if (app_uid < 0) return rc;
        c->uid = (uid_t)(isolated >= 0 ? isolated : app_uid);   // a process of this sandbox: the app's, not the user's uid
        c->gid = (gid_t)app_uid;
        return rc;
    }
    c->uid = 1000;   // AID_SYSTEM
    c->gid = 1000;
    tell(9, "a peer outside the sandbox (the broker) has the system's credentials");
    return rc;
}

// the app's view of the build's version (above): name -> value, and the prop_info the world's area has for each name
// and init.svc.adbd in the sandbox of a debuggable app (the JDWP transport, above)
#define OWN_PROPS 4
static const char* own_name[OWN_PROPS] = {"ro.build.version.sdk", "ro.build.version.release", "ro.build.version.release_or_codename", "init.svc.adbd"};
static char own_value[OWN_PROPS][PROP_VALUE_MAX];
static const prop_info* own_info[OWN_PROPS];
static int32_t own(const char* name) {
    for (uint32_t i = 0; i < OWN_PROPS; i++) if (own_value[i][0] != '\0' && strcmp(name, own_name[i]) == 0) return (int32_t)i;
    return -1;
}
const prop_info* __system_property_find(const char* name) {
    const prop_info* pi = NEXT(property_find)(name);
    int32_t i = own(name);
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

// The kernel's binfmt_misc for the native bridge's guest (above). An entry is a line of the kernel's register file,
// ":name:M:offset:magic:mask:interpreter:flags" (Documentation/admin-guide/binfmt-misc.rst); the magic and the mask with
// \xHH for a byte. Read once, in the constructor: an exec may be a vfork child's, which shares its parent's memory.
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

// the bytes of an entry's field with its \xHH escapes; the count, or -1 if they do not fit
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
// LD_PRELOAD as this process was started with it names host libraries (this one). The bridge keeps the host's linker
// variables apart from the guest's (frameworks/libs/binary_translation kernel_api/exec_emulation.cc): guest code does not
// see the host's LD_PRELOAD, and its execve hands on the guest's own as BERBERIS_GUEST_LD_PRELOAD, which the program
// runner gives the guest's linker. This library is the host's LD_PRELOAD of every program a process here runs (an arm64
// one: the runner's), whoever runs it, in front of one the caller names: what it gives a process (the views, the
// sandbox' answers) a program has as well, as on a device the kernel gives them to every process. A guest entry naming
// this library is the host's (the bridge would hand a host library to the guest's linker).
// The views of the Flatpak (above) for the program, as entries of its environment; made in the constructor (a vfork
// child's exec shares its parent's memory): the program's own entries of these names are left out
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

// init's part of init.zygote64.rc: a listening socket NAME at /dev/socket/NAME, its descriptor in ANDROID_SOCKET_NAME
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
    // the views of the Flatpak (above): a zygote's are kept by its children (forks), not in their environment; the shell
    // client's (box.sh am) by the programs it runs as well (a test's shell command: UiAutomationConnection, Runtime.exec)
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
        static const char* const linked[] = {"/data/data", "/data/user_de/0", "/storage/emulated/0/Android/data", "/storage/emulated/0/Android/media",
                                             "/storage/emulated/0/Android/obb"};
        for (size_t i = 0; i < sizeof(linked) / sizeof(linked[0]); i++) list_links(linked[i]);
    }
    // the views a program run by a process here gets (execve)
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
    const char* sdk = getenv("AHL_SDK");
    const char* release = getenv("AHL_RELEASE");
    if (sdk != NULL && release != NULL && strlen(sdk) < PROP_VALUE_MAX && strlen(release) < PROP_VALUE_MAX) {
        strcpy(own_value[0], sdk); strcpy(own_value[1], release); strcpy(own_value[2], release);
    }
    unsetenv("AHL_SDK"); unsetenv("AHL_RELEASE");
    struct stat js;
    jdwp_here = stat("/dev/socket/jdwp-control", &js) == 0 && S_ISSOCK(js.st_mode);
    if (jdwp_here) strcpy(own_value[3], "running");
    if (getenv("AHL_ZYGOTE_SOCKETS") == NULL) return;
    unsetenv("AHL_ZYGOTE_SOCKETS");   // the zygote's own, not its children's (they do not exec anyway)
    zygote_process = 1;
    // /data/data as an app's mount namespace has it on a device (Zygote isolateAppData: a tmpfs of mode 0751, root's): the
    // app passes through it to its packages' data, it does not list it. Natively the sandbox mounts it so (box.sh
    // appzygote); in a portal sub-sandbox it is the app's directory of links, listed above: from now on mode 0111 (box.sh
    // gives it back to its owner when the sandbox ends and before it makes the links again)
    if (data_len != 0 && NEXT(chmod)("/data/data", 0111) != 0) fprintf(stderr, "ahl-appzygote: /data/data not made unlistable: %s\n", strerror(errno));
    // the sandbox' view of /sys (above), single-threaded and before any descriptor or code of the app; the descriptor of
    // the shared storage's directory is closed whatever the kernel has
    char* parts = getenv("AHL_SYS");
    v = getenv("AHL_STORE_FD");
    const int32_t store = v != NULL ? (int32_t)strtol(v, NULL, 10) : -1;
    const int32_t view = seal_sys_view(parts != NULL ? parts : "", store);
    if (store >= 0) close(store);
    unsetenv("AHL_SYS"); unsetenv("AHL_STORE_FD");
    if (view < 0) {
        fprintf(stderr, "ahl-appzygote: the view of /sys: Landlock ABI %ld refused\n", seal_landlock_abi());
        _exit(1);
    }
    // the zygote is not dumpable either (as on a device, where it runs as root): its memory and environment are the app's
    // (its preloaded state), and the sandbox' isolated processes have the same uid (without Landlock they reach its /proc)
    if (NEXT(prctl)(PR_SET_DUMPABLE, 0, 0, 0, 0) != 0) {
        fprintf(stderr, "ahl-appzygote: PR_SET_DUMPABLE 0 failed\n");
        _exit(1);
    }
    init_socket("zygote");
    init_socket("usap_pool_primary");
    // the directory of the sockets of the app's child zygotes (selinux_android_setcontext above), which they cannot make
    if (mkdir(CHILD_SOCKETS, 0700) != 0 && errno != EEXIST) {
        fprintf(stderr, "ahl-appzygote: %s: %s\n", CHILD_SOCKETS, strerror(errno));
        _exit(1);
    }
}

// Confines an isolated process inside its app's sandbox without namespaces or privileges, at its fork before any of its code (also an app's
// child zygote): seccomp always (Unix sockets only, no bind/listen, nothing written or changed on disk, no other process, no namespaces, no programs)
// and Landlock in the kernel's highest ABI (unnamed files unreachable, no ptrace or /proc/PID of outside processes, TCP from ABI 4,
// abstract sockets and signals from 6, Unix socket paths from 9, UDP from 10); an older ABI leaves out what it does not cover.
// Without Landlock the process reads what its app can and reaches the sandbox's Unix sockets only (the broker serves no other uid's: Rpc.checked). seal_report names what is in effect.
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/landlock.h>
#include <linux/seccomp.h>
#include <sched.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/stat.h>
#include <stdio.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <unistd.h>

static long seal_landlock_abi(void) {
#ifdef AHL_TEST_LANDLOCK_ABI   // a test variant of the library (components/broker.sh, tests only): a kernel with this older ABI (0: none)
    if (AHL_TEST_LANDLOCK_ABI < syscall(SYS_landlock_create_ruleset, NULL, 0, LANDLOCK_CREATE_RULESET_VERSION)) return AHL_TEST_LANDLOCK_ABI;
#endif
    return syscall(SYS_landlock_create_ruleset, NULL, 0, LANDLOCK_CREATE_RULESET_VERSION);
}

// making and removing what a directory has
#define SEAL_FILES (LANDLOCK_ACCESS_FS_MAKE_REG | LANDLOCK_ACCESS_FS_MAKE_DIR | LANDLOCK_ACCESS_FS_REMOVE_FILE | LANDLOCK_ACCESS_FS_REMOVE_DIR)
#define SEAL_MAKE (SEAL_FILES | LANDLOCK_ACCESS_FS_MAKE_SYM | LANDLOCK_ACCESS_FS_MAKE_SOCK | LANDLOCK_ACCESS_FS_MAKE_FIFO | LANDLOCK_ACCESS_FS_MAKE_CHAR | LANDLOCK_ACCESS_FS_MAKE_BLOCK)

// a rule for what fd names (a file: without the rights only a directory has); a symbolic link itself (O_NOFOLLOW) gets none
static int32_t seal_rule_fd(int32_t rs, int32_t fd, uint64_t access) {
    struct landlock_path_beneath_attr b = {.allowed_access = access, .parent_fd = fd};
    struct stat st;
    if (fstat(fd, &st) != 0) return -1;
    if (S_ISLNK(st.st_mode)) return 0;
    if (!S_ISDIR(st.st_mode)) b.allowed_access &= ~(uint64_t)(LANDLOCK_ACCESS_FS_READ_DIR | LANDLOCK_ACCESS_FS_REFER | SEAL_MAKE);
    return (int32_t)syscall(SYS_landlock_add_rule, rs, LANDLOCK_RULE_PATH_BENEATH, &b, 0);
}

static int32_t seal_rule(int32_t rs, const char* path, uint64_t access) {
    int32_t fd = path ? open(path, O_PATH | O_CLOEXEC) : -1;
    if (fd < 0) return 0;   // not there: nothing to allow
    int32_t r = seal_rule_fd(rs, fd, access);
    close(fd);
    return r;
}

// a rule of ACCESS for each entry of DIR but SKIP and SKIPS (NULL-terminated, or NULL); with TILDE, entries named ~~X get rules for their entries instead (the registry's ~~X/PKG-Y)
static int32_t seal_rule_entries(int32_t rs, int32_t dir, const char* skip, const char* const* skips, uint64_t access, int32_t tilde) {
    const int32_t fd = openat(dir, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    DIR* d = fd >= 0 ? fdopendir(fd) : NULL;
    if (d == NULL) { if (fd >= 0) close(fd); return -1; }
    int32_t e = 0;
    for (struct dirent* x; (x = readdir(d)) != NULL;) {
        if (strcmp(x->d_name, ".") == 0 || strcmp(x->d_name, "..") == 0) continue;
        if (skip != NULL && strcmp(x->d_name, skip) == 0) continue;
        int32_t skipped = 0;
        for (const char* const* k = skips; k != NULL && *k != NULL && !skipped; k++) skipped = strcmp(x->d_name, *k) == 0;
        if (skipped) continue;
        const int32_t f = openat(dirfd(d), x->d_name, O_PATH | O_NOFOLLOW | O_CLOEXEC);
        if (f < 0) { e = -1; continue; }
        struct stat st;
        if (tilde && strncmp(x->d_name, "~~", 2) == 0 && fstat(f, &st) == 0 && S_ISDIR(st.st_mode)) e |= seal_rule_entries(rs, f, NULL, NULL, access, 0);
        else e |= seal_rule_fd(rs, f, access);
        close(f);
    }
    closedir(d);
    return e;
}

// making and removing below path (links followed: ahl sandbox's, before any app code runs), if it is there
static int32_t seal_rule_make(int32_t rs, const char* path, uint64_t make) {
    const int32_t fd = (int32_t)syscall(SYS_openat, AT_FDCWD, path, O_PATH | O_DIRECTORY | O_CLOEXEC);   // not a preloaded library's open
    if (fd < 0) return errno == ENOENT ? 0 : -1;
    const int32_t e = seal_rule_fd(rs, fd, make);
    close(fd);
    return e;
}

// The /sys of an app's sandbox: a Landlock layer set once by the sandbox' zygote on its main thread, the one that forks, before it does, so every process has it and none can loosen it.
// It limits /sys to the parts an app domain reads on a device (parts: names below /sys, ':' between; ahl sandbox appzygote has the list) and /usr, should the sandbox
// have one; no app process needs it. No boundary between apps, replaces no mount.
// Landlock only allows: the ruleset handles reading files, listing directories and refer (ABI 2: rename/link across directories, refused otherwise), so
// programs of /usr cannot run either. Allowed below every entry of / but sys and usr (links get no rule), below each of parts, and below store (a descriptor
// of the shared storage's directory or -1: files MediaProvider or the file picker hand over reopen via /proc/self/fd/N; the caller closes store), and
// below handed (or -1), the root of the mount of the system's packages, for MediaProvider's files of that mount.
// It also keeps the registry reg (real path of /data/app, or NULL) from being listed, as on a device: every entry on the way from / to reg but the next gets
// the three rights, reg itself only reading its files, each package's directory (~~X/PKG-Y) all three; directories on that way are not listed and
// what is made in them later is not reached.
// As on a device unless said: / itself is not listed. A descriptor of a file below none of these (another app's file from its provider, or a desktop
// file the broker handed over: NAMED DEVIATION) is read and written through itself, opens again for writing only. NAMED DEVIATION: stat, access and
// readlink of a name in /sys and /usr are not covered, and refusals are EACCES where the native mount gives ENOENT.
// own (an app's sandbox; NULL: the system's packages'): the packages of its uid, ' ' between. It makes and removes entries only in their data (every
// kind), their current profiles and the shared storage, where MediaProvider decides (files and directories: AOSP's policy gives an app no link, socket or
// pipe in media_rw_data_file or user_profile_data_file) and in /dev, so that no link of its own is on the way where the system works.
// From ABI 6 no process of the sandbox connects or sends to an abstract Unix socket made outside it: they belong to the network namespace, which an app
// with INTERNET shares with the desktop. As on a device, where SELinux' levels keep an app to its own (AOSP mls: connectto, sendto). NAMED DEVIATION:
// EPERM, not EACCES; apps for API 27 and older do not reach each other's either. Its own stay open to the desktop, sockets with a path are the mounts'.
// served: the program outside connects the app's sockets (rust/appnet), so no process of the sandbox does it itself: TCP from ABI 4, UDP and what is sent to an address from
// ABI 10. Without it a thread that changes a descriptor's number during a call reaches the computer's own services.
// 0: set. 1: no Landlock, or ABI 1 (without refer no app could rename across directories): nothing is set, the sandbox starts anyway (seal_sys_report). -1: the kernel refused it.
static int32_t seal_sys_view(char* parts, int32_t store, int32_t handed, const char* reg, char* own, int32_t served) {
    const long abi = seal_landlock_abi();
    if (abi < 2) return 1;
    const uint64_t R = LANDLOCK_ACCESS_FS_READ_FILE | LANDLOCK_ACCESS_FS_READ_DIR | LANDLOCK_ACCESS_FS_REFER;
    const struct { uint64_t fs, net, scoped; } a = {own != NULL ? R | SEAL_MAKE : R, !served ? 0 : abi >= 10 ? 2 | 8 : abi >= 4 ? 2 : 0, abi >= 6 ? 1 : 0};   // 1: LANDLOCK_SCOPE_ABSTRACT_UNIX_SOCKET
    int32_t rs = (int32_t)syscall(SYS_landlock_create_ruleset, &a, abi >= 6 ? sizeof(a) : abi >= 4 ? 2 * sizeof(a.fs) : sizeof(a.fs), 0);
    int32_t at = open("/", O_PATH | O_DIRECTORY | O_CLOEXEC);
    if (rs < 0 || at < 0) return -1;
    int32_t e = 0;
    // from / along reg's path: every entry but the next one (and sys and usr at /)
    static const char* const top_skips[] = {"sys", "usr", NULL};
    const char* c = reg != NULL && reg[0] == '/' ? reg + 1 : "";
    for (int32_t top = 1;; top = 0) {
        char next[256];
        const size_t n = strcspn(c, "/");
        if (n >= sizeof(next)) { e = -1; break; }
        memcpy(next, c, n); next[n] = '\0';
        c += n; while (*c == '/') c++;
        e |= seal_rule_entries(rs, at, n != 0 ? next : NULL, top ? top_skips : NULL, R, 0);
        if (n == 0) break;
        const int32_t in = openat(at, next, O_PATH | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC);
        close(at); at = in;
        if (at < 0) { e = -1; break; }
        if (*c == '\0') {   // reg: its files, its packages' directories
            e |= seal_rule_fd(rs, at, LANDLOCK_ACCESS_FS_READ_FILE);
            e |= seal_rule_entries(rs, at, NULL, NULL, R, 1);
            break;
        }
    }
    if (at >= 0) close(at);
    int32_t sys = open("/sys", O_PATH | O_DIRECTORY | O_CLOEXEC);
    for (char* p = strtok(parts, ":"); p != NULL && sys >= 0; p = strtok(NULL, ":")) {
        int32_t fd = openat(sys, p, O_PATH | O_NOFOLLOW | O_CLOEXEC);
        if (fd < 0) continue;   // not in this kernel, or not in this sandbox
        e |= seal_rule_fd(rs, fd, R);
        close(fd);
    }
    if (sys >= 0) close(sys);
    if (store >= 0) e |= seal_rule_fd(rs, store, R);
    if (handed >= 0) e |= seal_rule_fd(rs, handed, R);
    if (own != NULL) {
        static const struct { const char* dir; uint64_t make; } in[] = {{"/data/data", SEAL_MAKE}, {"/data/user_de/0", SEAL_MAKE}, {"/data/misc/profiles/cur/0", SEAL_FILES}};
        e |= seal_rule_make(rs, "/dev", SEAL_MAKE) | seal_rule_make(rs, "/dev/socket", SEAL_MAKE) | seal_rule_make(rs, "/storage/emulated", SEAL_FILES);
        for (char* p = strtok(own, " "); p != NULL; p = strtok(NULL, " "))
            for (size_t i = 0; i < sizeof(in) / sizeof(in[0]); i++) {
                char d[PATH_MAX];
                e |= snprintf(d, sizeof(d), "%s/%s", in[i].dir, p) < (int)sizeof(d) ? seal_rule_make(rs, d, in[i].make) : -1;
            }
    }
    // the kernel wants CAP_SYS_ADMIN in the sandbox's own user namespace (ahl sandbox; AOSP's zygote gives it up for each app) or no_new_privs,
    // which an app process does not have on a device
    e |= (int32_t)syscall(SYS_landlock_restrict_self, rs, 0);
    close(rs);
    return e == 0 ? 0 : -1;
}

// What seal_sys_view gives with this kernel, for the self-test (ro.ahl.sys_view)
static void seal_sys_report(char* out, size_t n) {
    const long abi = seal_landlock_abi();
    if (abi >= 6) snprintf(out, n, "device: landlock %ld", abi);
    else if (abi >= 2) snprintf(out, n, "reduced: landlock %ld (an app with INTERNET reaches the desktop's abstract sockets)", abi);
    else snprintf(out, n, "reduced: %s (an app with INTERNET reaches the desktop's abstract sockets; an app may make links in the shared storage)", abi < 1 ? "no landlock" : "landlock 1");
}

// single-threaded only. ro: paths readable (and executable) with everything below; devs: a directory of devices, or NULL; sockets: the only Unix socket paths to connect to (each a socket or a directory; ABI 9), NULL: no confinement; sockdir: the only directory to bind a Unix socket in (a child zygote's own), or NULL
static int32_t seal_landlock(const char* const* ro, size_t n, const char* devs, const char* const* sockets, size_t ns, const char* sockdir) {
    long abi = seal_landlock_abi();
    if (abi < 1) return -1;
    struct { uint64_t fs, net, scoped; } a = {0x1fff, 0, 0};   // ABI 1: the 13 rights of files and directories
    if (abi >= 2) a.fs |= 1u << 13;   // refer
    if (abi >= 3) a.fs |= 1u << 14;   // truncate
    if (abi >= 4) a.net = 3;          // TCP bind, connect
    if (abi >= 5) a.fs |= 1u << 15;   // ioctl on devices
    if (abi >= 6) a.scoped = 3;       // abstract sockets, signals
    if (abi >= 9 && sockets != NULL) a.fs |= 1ull << 16;   // LANDLOCK_ACCESS_FS_RESOLVE_UNIX
    if (abi >= 10 && sockets != NULL) a.net |= 0xc;          // UDP bind, connect and send
    int32_t rs = (int32_t)syscall(SYS_landlock_create_ruleset, &a, abi >= 6 ? 24 : abi >= 4 ? 16 : 8, 0);
    if (rs < 0) return -1;
    const uint64_t R = LANDLOCK_ACCESS_FS_READ_FILE | LANDLOCK_ACCESS_FS_READ_DIR | LANDLOCK_ACCESS_FS_EXECUTE;
    const char* dev[] = {"/dev/null", "/dev/zero", "/dev/full", "/dev/random", "/dev/urandom"};
    int32_t e = 0;
    for (size_t i = 0; i < n; i++) e |= seal_rule(rs, ro[i], R);
    for (size_t i = 0; i < sizeof dev / sizeof dev[0]; i++) e |= seal_rule(rs, dev[i], LANDLOCK_ACCESS_FS_READ_FILE | LANDLOCK_ACCESS_FS_WRITE_FILE);
    e |= seal_rule(rs, devs, R | LANDLOCK_ACCESS_FS_WRITE_FILE | (abi >= 5 ? 1u << 15 : 0));
    for (size_t i = 0; abi >= 9 && sockets != NULL && i < ns; i++) e |= seal_rule(rs, sockets[i], 1ull << 16);
    if (sockdir != NULL) e |= seal_rule(rs, sockdir, LANDLOCK_ACCESS_FS_MAKE_SOCK);
    e |= prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0);
    e |= (int32_t)syscall(SYS_landlock_restrict_self, rs, 0);
    close(rs);
    return e;
}

// The confinements seal_landlock gives with this kernel's ABI, and those it cannot: "full" or "reduced: ..." (ro.ahl.isolated_protection). seccomp is always in effect.
#define SEAL_LANDLOCK_FULL 10   // the highest ABI seal_landlock uses
static void seal_report(char* out, size_t n) {
    const long abi = seal_landlock_abi();
    if (abi >= SEAL_LANDLOCK_FULL) { snprintf(out, n, "full: seccomp, landlock %ld", abi); return; }
    if (abi < 1) { snprintf(out, n, "reduced: seccomp, no landlock (files and sockets of the app's sandbox reachable)"); return; }
    snprintf(out, n, "reduced: seccomp, landlock %ld (not confined:%s%s%s%s)", abi, abi < 4 ? " tcp," : "", abi < 6 ? " abstract sockets, signals," : "",
             abi < 9 ? " unix socket paths," : "", " udp");
}

// all threads (TSYNC); sockets: Unix only; listen: may bind and listen on one (a child zygote's own socket, confined by seal_landlock's sockdir), else neither
static int32_t seal_seccomp(int32_t listen) {
    const uint32_t me = (uint32_t)getpid();
    const uint32_t none = 0xffffffffu;   // no system call's number: a rule for it holds for none
    const uint32_t bind_nr = listen ? none : SYS_bind, listen_nr = listen ? none : SYS_listen;
    // from ABI 6 Landlock keeps signals inside; a filter's pid is wrong in a forked child, whose crash handler then cannot raise its signal
    const int32_t scoped = seal_landlock_abi() >= 6;
    const uint32_t kill_nr = scoped ? none : SYS_kill, tgkill_nr = scoped ? none : SYS_tgkill, queue_nr = scoped ? none : SYS_rt_tgsigqueueinfo;
#define NOT(nr, err) BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, nr, 0, 1), BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | err)
// opening for writing (also creating: open flags in argument n)
#define RDONLY(nr, n) BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, nr, 0, 4), BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[n])), \
        BPF_JUMP(BPF_JMP | BPF_JSET | BPF_K, O_WRONLY | O_RDWR | O_CREAT | O_TRUNC, 0, 1), BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EACCES), \
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW)
#define UNIXONLY(nr) BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, nr, 0, 4), BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[0])), \
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, AF_UNIX, 1, 0), BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EACCES), BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW)
#define OWN(nr) BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, nr, 0, 4), BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[0])), \
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, me, 1, 0), BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM), BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW)
#define OWN0(nr) BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, nr, 0, 5), BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[0])), \
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, 0, 2, 0), BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, me, 1, 0), BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM), \
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW)
// one process, not a group or all
#define ONE(nr) BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, nr, 0, 5), BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[0])), \
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, 0, 1, 0), BPF_JUMP(BPF_JMP | BPF_JSET | BPF_K, 0x80000000u, 0, 1), BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM), \
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW)
// an open file's flags (FS_IOC_SETFLAGS, FS_IOC_FSSETXATTR), for which one open for reading is enough
#define NOT_FLAGS BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_ioctl, 0, 5), BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[1])), \
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, 0x40086602, 1, 0), BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, 0x401c5820, 0, 1), BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM), \
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW)
// PR_SET_DUMPABLE other than 0: the app's processes have its kernel uid too and could read its memory
#define NOT_DUMPABLE BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_prctl, 0, 6), BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[0])), \
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, PR_SET_DUMPABLE, 0, 3), BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[1])), \
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, 0, 1, 0), BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM), BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW)
    struct sock_filter f[] = {
        BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, arch)),
#if defined(__x86_64__)
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, AUDIT_ARCH_X86_64, 1, 0),
#else
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, AUDIT_ARCH_AARCH64, 1, 0),
#endif
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | ENOSYS),
        BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, nr)),
#if defined(__x86_64__)
        BPF_JUMP(BPF_JMP | BPF_JGE | BPF_K, 0x40000000, 0, 1), BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | ENOSYS),   // x32
        NOT(SYS_chmod, EPERM), NOT(SYS_chown, EPERM), NOT(SYS_lchown, EPERM), NOT(SYS_utime, EPERM), NOT(SYS_utimes, EPERM),
        NOT(SYS_futimesat, EPERM), NOT(SYS_mknod, EPERM), RDONLY(SYS_open, 1), NOT(SYS_creat, EACCES), NOT(SYS_mkdir, EACCES), NOT(SYS_rmdir, EACCES),
        NOT(SYS_unlink, EACCES), NOT(SYS_rename, EACCES), NOT(SYS_link, EACCES), NOT(SYS_symlink, EACCES),
#endif
        // nothing on disk is changed, no device is opened (no Landlock needed for that)
        RDONLY(SYS_openat, 2), NOT(SYS_openat2, ENOSYS), NOT(SYS_open_by_handle_at, EPERM), NOT(SYS_mkdirat, EACCES), NOT(SYS_unlinkat, EACCES), NOT(SYS_renameat2, EACCES),
        NOT(SYS_linkat, EACCES), NOT(SYS_symlinkat, EACCES), NOT(SYS_fchmod, EPERM), NOT(SYS_fchown, EPERM), NOT(SYS_fsetxattr, EPERM), NOT(SYS_fremovexattr, EPERM),
#if defined(SYS_renameat)
        NOT(SYS_renameat, EACCES),
#endif
        // no network: Unix sockets only (broker socket, logd), none to listen on
        UNIXONLY(SYS_socket), NOT(bind_nr, EACCES), NOT(listen_nr, EACCES), NOT(SYS_io_uring_setup, EACCES),
        // other processes
        NOT(SYS_ptrace, EPERM), NOT(SYS_process_vm_readv, EPERM), NOT(SYS_process_vm_writev, EPERM), NOT(SYS_pidfd_open, EPERM),
        NOT(SYS_pidfd_getfd, EPERM), NOT(SYS_pidfd_send_signal, EPERM), NOT(SYS_tkill, EPERM), NOT(SYS_rt_sigqueueinfo, EPERM), NOT(SYS_kcmp, EPERM), OWN0(SYS_prlimit64), NOT_DUMPABLE,
        // namespaces, mounts
        NOT(SYS_unshare, EPERM), NOT(SYS_setns, EPERM), NOT(SYS_mount, EPERM), NOT(SYS_umount2, EPERM), NOT(SYS_pivot_root, EPERM), NOT(SYS_chroot, EPERM),
        NOT(SYS_move_mount, EPERM), NOT(SYS_open_tree, EPERM), NOT(SYS_fsopen, EPERM), NOT(SYS_fsmount, EPERM), NOT(SYS_mount_setattr, EPERM), NOT(SYS_clone3, ENOSYS),
        // metadata of files, truncate; SysV and POSIX ipc
        NOT(SYS_truncate, EPERM), NOT(SYS_fchmodat, EPERM), NOT(452 /* fchmodat2 */, EPERM), NOT(SYS_fchownat, EPERM), NOT(SYS_utimensat, EPERM), NOT(SYS_setxattr, EPERM),
        NOT(SYS_lsetxattr, EPERM), NOT(SYS_removexattr, EPERM), NOT(SYS_lremovexattr, EPERM),
        NOT(463 /* setxattrat */, EPERM), NOT(466 /* removexattrat */, EPERM), NOT(469 /* file_setattr */, EPERM), NOT_FLAGS, NOT(SYS_mknodat, EPERM), NOT(SYS_shmget, EPERM), NOT(SYS_shmat, EPERM),
        NOT(SYS_msgget, EPERM), NOT(SYS_semget, EPERM), NOT(SYS_mq_open, EPERM),
        // kernel interfaces a renderer never needs
        NOT(SYS_execve, EPERM), NOT(SYS_execveat, EPERM), NOT(SYS_bpf, EPERM), NOT(SYS_perf_event_open, EPERM), NOT(SYS_keyctl, EPERM), NOT(SYS_add_key, EPERM), NOT(SYS_request_key, EPERM),
        OWN(kill_nr), OWN(tgkill_nr), OWN(queue_nr), ONE(SYS_kill),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_clone, 0, 3), BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[0])),
        BPF_JUMP(BPF_JMP | BPF_JSET | BPF_K, CLONE_NEWUSER | CLONE_NEWNS | CLONE_NEWPID | CLONE_NEWNET | CLONE_NEWIPC | CLONE_NEWUTS | CLONE_NEWCGROUP, 0, 1),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW),
    };
    struct sock_fprog p = {sizeof f / sizeof f[0], f};
    if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0) return -1;
    return (int32_t)syscall(SYS_seccomp, SECCOMP_SET_MODE_FILTER, SECCOMP_FILTER_FLAG_TSYNC, &p);
}

// What confines an isolated process inside its app's sandbox, without namespaces and without privileges
// (libahl_d_appzygote isolate(), AHL draft 8.3 §6.3), at its fork, before any of its code: seccomp, always (no socket but a
// Unix one, no bind or listen, nothing opened for writing or changed on disk, no other process reached, no namespaces, no
// programs run ...), and Landlock in the highest version (ABI) the kernel has (files: everything not named is unreachable;
// no ptrace of, and no /proc/PID/{fd,mem,environ,root} of, any process outside; TCP from ABI 4; abstract sockets and
// signals from 6; the paths of Unix sockets from 9; UDP from 10). What an older ABI does not cover is left out; without
// Landlock the process can read what its app can (its data files) and reach the Unix sockets of its sandbox, no more: the
// broker serves no other uid's socket to it (aosp/vendor/ahl/rpc, Rpc.checked). seal_report names what is in effect.
#include <errno.h>
#include <fcntl.h>
#include <linux/audit.h>
#include <linux/filter.h>
#include <linux/landlock.h>
#include <linux/seccomp.h>
#include <sched.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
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

static int32_t seal_rule(int32_t rs, const char* path, uint64_t access) {
    int32_t fd = path ? open(path, O_PATH | O_CLOEXEC) : -1;
    if (fd < 0) return 0;   // not there: nothing to allow
    struct landlock_path_beneath_attr b = {.allowed_access = access, .parent_fd = fd};
    struct stat st;
    if (fstat(fd, &st) == 0 && !S_ISDIR(st.st_mode)) b.allowed_access &= ~(uint64_t)LANDLOCK_ACCESS_FS_READ_DIR;
    int32_t r = (int32_t)syscall(SYS_landlock_add_rule, rs, LANDLOCK_RULE_PATH_BENEATH, &b, 0);
    close(fd);
    return r;
}

// single-threaded only. ro: paths readable (and executable) with everything below them; devs: a directory of devices to use, or NULL;
// sockets: the only pathname UNIX sockets to connect to (where the kernel can confine that: ABI 9), NULL for no confinement of them
static int32_t seal_landlock(const char* const* ro, size_t n, const char* devs, const char* const* sockets, size_t ns) {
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
    e |= prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0);
    e |= (int32_t)syscall(SYS_landlock_restrict_self, rs, 0);
    close(rs);
    return e;
}

// The confinements seal_landlock gives with this kernel's ABI, and those it cannot: "full" or "reduced: ..." (the starter
// app's self-test shows it, ro.ahl.isolated_protection). seccomp is always in effect.
#define SEAL_LANDLOCK_FULL 10   // the highest ABI seal_landlock uses
static void seal_report(char* out, size_t n) {
    const long abi = seal_landlock_abi();
    if (abi >= SEAL_LANDLOCK_FULL) { snprintf(out, n, "full: seccomp, landlock %ld", abi); return; }
    if (abi < 1) { snprintf(out, n, "reduced: seccomp, no landlock (files and sockets of the app's sandbox reachable)"); return; }
    snprintf(out, n, "reduced: seccomp, landlock %ld (not confined:%s%s%s%s)", abi, abi < 4 ? " tcp," : "", abi < 6 ? " abstract sockets, signals," : "",
             abi < 9 ? " unix socket paths," : "", " udp");
}

// all threads (TSYNC); sockets: Unix ones only, which it may connect (Landlock ABI 9 confines their paths)
static int32_t seal_seccomp(void) {
    const uint32_t me = (uint32_t)getpid();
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
        // no network: Unix sockets only (its broker socket, logd), none to listen on
        UNIXONLY(SYS_socket), NOT(SYS_bind, EACCES), NOT(SYS_listen, EACCES), NOT(SYS_io_uring_setup, EACCES),
        // other processes
        NOT(SYS_ptrace, EPERM), NOT(SYS_process_vm_readv, EPERM), NOT(SYS_process_vm_writev, EPERM), NOT(SYS_pidfd_open, EPERM),
        NOT(SYS_pidfd_getfd, EPERM), NOT(SYS_pidfd_send_signal, EPERM), NOT(SYS_tkill, EPERM), NOT(SYS_rt_sigqueueinfo, EPERM), NOT(SYS_kcmp, EPERM), OWN0(SYS_prlimit64),
        // namespaces, mounts
        NOT(SYS_unshare, EPERM), NOT(SYS_setns, EPERM), NOT(SYS_mount, EPERM), NOT(SYS_umount2, EPERM), NOT(SYS_pivot_root, EPERM), NOT(SYS_chroot, EPERM),
        NOT(SYS_move_mount, EPERM), NOT(SYS_open_tree, EPERM), NOT(SYS_fsopen, EPERM), NOT(SYS_fsmount, EPERM), NOT(SYS_mount_setattr, EPERM), NOT(SYS_clone3, ENOSYS),
        // metadata of files, truncate; SysV and POSIX ipc
        NOT(SYS_truncate, EPERM), NOT(SYS_fchmodat, EPERM), NOT(452 /* fchmodat2 */, EPERM), NOT(SYS_fchownat, EPERM), NOT(SYS_utimensat, EPERM), NOT(SYS_setxattr, EPERM),
        NOT(SYS_lsetxattr, EPERM), NOT(SYS_removexattr, EPERM), NOT(SYS_lremovexattr, EPERM), NOT(SYS_mknodat, EPERM), NOT(SYS_shmget, EPERM), NOT(SYS_shmat, EPERM),
        NOT(SYS_msgget, EPERM), NOT(SYS_semget, EPERM), NOT(SYS_mq_open, EPERM),
        // kernel interfaces a renderer never needs
        NOT(SYS_execve, EPERM), NOT(SYS_execveat, EPERM), NOT(SYS_bpf, EPERM), NOT(SYS_perf_event_open, EPERM), NOT(SYS_keyctl, EPERM), NOT(SYS_add_key, EPERM), NOT(SYS_request_key, EPERM),
        OWN(SYS_kill), OWN(SYS_tgkill), OWN(SYS_rt_tgsigqueueinfo),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, SYS_clone, 0, 3), BPF_STMT(BPF_LD | BPF_W | BPF_ABS, offsetof(struct seccomp_data, args[0])),
        BPF_JUMP(BPF_JMP | BPF_JSET | BPF_K, CLONE_NEWUSER | CLONE_NEWNS | CLONE_NEWPID | CLONE_NEWNET | CLONE_NEWIPC | CLONE_NEWUTS | CLONE_NEWCGROUP, 0, 1),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ERRNO | EPERM),
        BPF_STMT(BPF_RET | BPF_K, SECCOMP_RET_ALLOW),
    };
    struct sock_fprog p = {sizeof f / sizeof f[0], f};
    if (prctl(PR_SET_NO_NEW_PRIVS, 1, 0, 0, 0) != 0) return -1;
    return (int32_t)syscall(SYS_seccomp, SECCOMP_SET_MODE_FILTER, SECCOMP_FILTER_FLAG_TSYNC, &p);
}

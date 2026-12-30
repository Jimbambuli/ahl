#!/bin/bash
# seal.sh: a process confined as an isolated one (broker/jni/seal.h, with this machine's C library and kernel) changes nothing about a file it could change before: not its
# mode, owner, times, length, attributes or flags, by no call for it, with Landlock and without. Needs a C compiler and a temporary directory with attributes (user.*)
R=$(cd "$(dirname "$0")/.." && pwd -P); D=$(mktemp -d); trap 'rm -rf --one-file-system $D' EXIT; cd $D || exit 1
cat > t.c <<C
#define _GNU_SOURCE
#include "$R/broker/jni/seal.h"
#include <linux/fs.h>
#include <sys/ioctl.h>
#include <sys/wait.h>
#include <sys/xattr.h>
#include <time.h>
static int32_t bad;
// (the filter is asked first: also on a kernel that has not the call)
static void refused(const char* name, long r) {
    if (r == -1 && (errno == EPERM || errno == EACCES)) return;
    printf("FAIL %s: %s\n", name, r == -1 ? strerror(errno) : "done");
    bad = 1;
}
static void confined(const char* f, int32_t fd, int32_t landlock) {
    const char* ro[] = {"/usr"};
    const struct { uint64_t value; uint32_t size, flags; } one = {(uintptr_t)"2", 1, 0};
    const struct timespec times[2] = {{1, 0}, {1, 0}};
    char flags[24] = {0};
    if (landlock && seal_landlock(ro, 1, NULL, NULL, 0, NULL) != 0) { puts("FAIL Landlock"); _exit(1); }
    if (seal_seccomp(0) != 0) { puts("FAIL seccomp"); _exit(1); }
    refused("fchmodat", syscall(SYS_fchmodat, AT_FDCWD, f, 0600));
    refused("fchmodat2", syscall(452, AT_FDCWD, f, 0600, 0));
    refused("fchownat", syscall(SYS_fchownat, AT_FDCWD, f, getuid(), getgid(), 0));
    refused("utimensat", syscall(SYS_utimensat, AT_FDCWD, f, times, 0));
    refused("truncate", syscall(SYS_truncate, f, 0L));
    refused("setxattr", syscall(SYS_setxattr, f, "user.a", "2", 1L, 0));
    refused("lsetxattr", syscall(SYS_lsetxattr, f, "user.a", "2", 1L, 0));
    refused("removexattr", syscall(SYS_removexattr, f, "user.a"));
    refused("setxattrat", syscall(463, AT_FDCWD, f, 0, "user.a", &one, sizeof(one)));
    refused("removexattrat", syscall(466, AT_FDCWD, f, 0, "user.a"));
    refused("file_setattr", syscall(469, AT_FDCWD, f, flags, sizeof(flags), 0));
    // (of an open file, which it may read)
    int32_t inode = 0;
    struct fsxattr x = {0};
    refused("fchmod", syscall(SYS_fchmod, fd, 0600));
    refused("fsetxattr", syscall(SYS_fsetxattr, fd, "user.a", "2", 1L, 0));
    refused("FS_IOC_SETFLAGS", syscall(SYS_ioctl, fd, FS_IOC_SETFLAGS, &inode));
    refused("FS_IOC_FSSETXATTR", syscall(SYS_ioctl, fd, FS_IOC_FSSETXATTR, &x));
    if (syscall(SYS_ioctl, fd, FIONREAD, &inode) != 0) { puts("FAIL another ioctl is refused"); bad = 1; }
    fflush(stdout);
    _exit(bad);
}
int main(void) {
    char now[8] = "";
    const int32_t f = open("file", O_CREAT | O_RDWR | O_CLOEXEC, 0644);
    if (f < 0 || setxattr("file", "user.a", "1", 1, 0) != 0) { perror("a file with an attribute"); return 2; }
    for (int32_t landlock = 0; landlock <= (seal_landlock_abi() >= 1); landlock++) {
        int32_t s = 1;
        if (setxattr("file", "user.a", "1", 1, 0) != 0) { perror("the attribute"); return 2; }
        fflush(stdout);
        const pid_t p = fork();
        if (p == 0) confined("file", open("file", O_RDONLY | O_CLOEXEC), landlock);
        if (waitpid(p, &s, 0) != p || s != 0) bad = 1;
        if (getxattr("file", "user.a", now, sizeof(now)) != 1 || now[0] != '1') { puts("FAIL the attribute is another"); bad = 1; }
        printf("%s %s Landlock\n", s == 0 ? "ok  " : "FAIL", landlock ? "with" : "without");
    }
    return bad;
}
C
${CC:-cc} -O2 -Wall -Wno-unused-function -o t t.c && ./t

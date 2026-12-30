#!/bin/bash
# zygote.sh: which refusals of the kernel AOSP's zygote is told are done (broker/jni/appzygote_device.c, its code as it is, with this machine's C library): those of a process'
# specialization alone; an app, and a program it runs, gets EPERM as on a device. Needs a C compiler; not as root, whom the kernel refuses nothing
R=$(cd "$(dirname "$0")/.." && pwd -P); D=$(mktemp -d); trap 'rm -rf --one-file-system $D' EXIT; cd $D || exit 1
[ "$(id -u)" != 0 ] || { echo "zygote.sh: not as root"; exit 2; }
mkdir sys; cat > sys/system_properties.h <<'H'
#include <stdint.h>
#define PROP_VALUE_MAX 92
typedef struct prop_info prop_info;
H
cat > t.c <<C
#define _GNU_SOURCE
#include <dirent.h>
#include <fcntl.h>
#include <grp.h>
#include <linux/sched.h>
#include <sched.h>
#include <sys/mount.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#include <stdlib.h>
#include <stdio.h>
#include <string.h>
// the library's functions by names of their own beside the C library's, whose declarations differ from bionic's
#define access lib_access
#define open lib_open
#define __open_2 lib_open_2
#define clone3 lib_clone3
#define setresuid lib_setresuid
#define setresgid lib_setresgid
#define getuid lib_getuid
#define geteuid lib_geteuid
#define getgid lib_getgid
#define getegid lib_getegid
#define readlink lib_readlink
#define readlinkat lib_readlinkat
#define getcwd lib_getcwd
#define connect lib_connect
#define setgroups lib_setgroups
#define unshare lib_unshare
#define mount lib_mount
#define mkdir lib_mkdir
#define prctl lib_prctl
#define chown lib_chown
#define lchown lib_lchown
#define fchown lib_fchown
#define chmod lib_chmod
#define capset lib_capset
#define setpriority lib_setpriority
#define accept lib_accept
#define getsockopt lib_getsockopt
#define execve lib_execve
#define fork lib_fork
#define setpgid lib_setpgid
int prctl(int, ...);
int open(const char*, int, ...);
int mkdir(const char*, mode_t);
uid_t getuid(void); uid_t geteuid(void); gid_t getgid(void); gid_t getegid(void);
#include "$R/broker/jni/appzygote_device.c"

static int32_t bad;
static void is(const char* who, const char* call, int32_t done, int32_t rc) {
    const int32_t e = errno;
    if (done ? rc == 0 : rc == -1 && e == EPERM) return;
    printf("FAIL %s: %s: %s\n", who, call, rc == 0 ? "done" : strerror(e));
    bad++;
}
static void calls(const char* who, int32_t done) {
    const gid_t group = 3003;
    struct __user_cap_header_struct h = {_LINUX_CAPABILITY_VERSION_3, 0};
    struct __user_cap_data_struct more[2] = {{.effective = 1, .permitted = 1}};
    const int32_t before = bad;
    is(who, "setgroups", done, setgroups(1, &group));
    is(who, "unshare(CLONE_NEWNS)", done, unshare(CLONE_NEWNS));
    is(who, "mount(/, MS_SLAVE)", done, mount(NULL, "/", NULL, MS_SLAVE | MS_REC, NULL));
    is(who, "capset", done, capset(&h, more));
    if (bad == before) printf("ok   %s: %s\n", who, done ? "told that it is done" : "EPERM");
}
int main(void) {
    zygote_process = 1;
    calls("the zygote", 1);
    specialized = 1;   // setresuid
    calls("a process between its uid and its context", 1);
    in_context = 1;    // selinux_android_setcontext
    calls("an app", 0);
    child_zygote = 1;
    calls("a child zygote, for its fork", 1);
    child_zygote = 0; zygote_process = 0; specialized = 0; in_context = 0;
    calls("a program an app runs", 0);
    return bad != 0;
}
C
${CC:-cc} -O1 -w -I. -I"$R/broker/jni" -o t t.c -ldl && ./t

/* AOSP's adbd, unchanged, in a test world (box.sh adbd): LD_PRELOAD for adbd alone, in the tree's test part, which no Flatpak has. On a device adbd starts as root and gives its rights up (daemon/main.cpp drop_privileges, minijail); the shell's sandbox has none to begin with, so the kernel refuses to give them up.
 * NAMED DEVIATION: such a refused step is reported as done, only without no_new_privs unset and without any capability; nothing is gained by it. */
#define _GNU_SOURCE
#include <errno.h>
#include <grp.h>
#include <linux/capability.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include <unistd.h>

/* no capability and none to be had: the rights adbd wants to give up are not there */
static int32_t powerless(void) {
    struct __user_cap_header_struct h = {.version = _LINUX_CAPABILITY_VERSION_3};
    struct __user_cap_data_struct d[2] = {{0}};
    return syscall(SYS_capget, &h, d) == 0 && (d[0].permitted | d[1].permitted) == 0 && syscall(SYS_prctl, PR_GET_NO_NEW_PRIVS, 0, 0, 0, 0) == 1;
}
static int32_t done(int64_t rc) {
    if (rc != 0 && errno == EPERM && powerless()) { errno = 0; return 0; }
    return (int32_t)rc;
}
int setgroups(size_t n, const gid_t* list) { return done(syscall(SYS_setgroups, n, list)); }
int capset(cap_user_header_t h, const cap_user_data_t d) { return done(syscall(SYS_capset, h, d)); }
int prctl(int op, ...) {
    va_list ap;
    va_start(ap, op);
    unsigned long a = va_arg(ap, unsigned long), b = va_arg(ap, unsigned long), c = va_arg(ap, unsigned long), d = va_arg(ap, unsigned long);
    va_end(ap);
    const int64_t rc = syscall(SYS_prctl, op, a, b, c, d);
    return op == PR_SET_SECUREBITS || op == PR_CAPBSET_DROP ? done(rc) : (int32_t)rc;
}

/* the programs adbd starts are the shell's: they get the shell's preload, not this one */
__attribute__((constructor)) static void adbd_only(void) {
    const char* rest = getenv("AHL_SHELL_PRELOAD");
    if (rest != NULL) setenv("LD_PRELOAD", rest, 1);
    else unsetenv("LD_PRELOAD");
    unsetenv("AHL_SHELL_PRELOAD");
}

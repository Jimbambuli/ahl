/* LD_PRELOAD of AOSP's unchanged adbd in a CTS test world (libahl_t_adbd, test part only). On a device adbd starts as root and gives its
 * rights up (daemon/main.cpp drop_privileges, minijail); the shell's sandbox has none, so the kernel refuses even that.
 * NAMED DEVIATION: these steps, and only these, are reported as done when refused: setgroups, prctl PR_SET_SECUREBITS and
 * PR_CAPBSET_DROP, capset. A process that does have a capability, or could gain one, does not start. */
#define _GNU_SOURCE
#include <errno.h>
#include <linux/capability.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/prctl.h>
#include <sys/syscall.h>
#include <unistd.h>

static int32_t powerless(void) {
    struct __user_cap_header_struct h = {.version = _LINUX_CAPABILITY_VERSION_3};
    struct __user_cap_data_struct d[2] = {{0}};
    if (syscall(SYS_capget, &h, d) != 0) return 0;
    for (uint32_t i = 0; i < 2; i++) if ((d[i].permitted | d[i].effective | d[i].inheritable) != 0) return 0;
    return syscall(SYS_prctl, PR_GET_NO_NEW_PRIVS, 0, 0, 0, 0) == 1;
}
static int32_t given_up(const char* what, int64_t rc) {
    if (rc == 0 || errno != EPERM || !powerless()) return (int32_t)rc;
    static uint32_t said;
    if (said++ < 4) fprintf(stderr, "ahl_t_adbd: %s refused, there is no such right to give up\n", what);
    errno = 0;
    return 0;
}
int setgroups(size_t n, const gid_t* list) { return given_up("setgroups", syscall(SYS_setgroups, n, list)); }
int capset(cap_user_header_t h, const cap_user_data_t d) { return given_up("capset", syscall(SYS_capset, h, d)); }
int prctl(int op, ...) {
    va_list ap;
    va_start(ap, op);
    const unsigned long a = va_arg(ap, unsigned long), b = va_arg(ap, unsigned long), c = va_arg(ap, unsigned long), d = va_arg(ap, unsigned long);
    va_end(ap);
    const int64_t rc = syscall(SYS_prctl, op, a, b, c, d);
    if (op == PR_SET_SECUREBITS) return given_up("PR_SET_SECUREBITS", rc);
    if (op == PR_CAPBSET_DROP) return given_up("PR_CAPBSET_DROP", rc);
    return (int32_t)rc;
}
__attribute__((constructor)) static void start(void) {
    char exe[64];
    const ssize_t n = readlink("/proc/self/exe", exe, sizeof(exe) - 1);
    if (n > 0) exe[n] = '\0';
    if (n <= 0 || strcmp(strrchr(exe, '/'), "/adbd") != 0) return;   // ahl_init_sockets before it
    if (!powerless()) {
        fprintf(stderr, "ahl_t_adbd: this process has rights, adbd does not start\n");
        _exit(1);
    }
    // the programs adbd starts are the shell's, with the shell's preload
    const char* shell = getenv("AHL_T_PRELOAD");
    if (shell != NULL) setenv("LD_PRELOAD", shell, 1); else unsetenv("LD_PRELOAD");
    unsetenv("AHL_T_PRELOAD");
}

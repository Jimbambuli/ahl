/* LD_PRELOAD of AOSP's unchanged adbd in a CTS test world (libahl_t_adbd, test part only). On a device adbd starts as root and gives its
 * rights up (daemon/main.cpp drop_privileges, minijail); the shell's sandbox has none, so the kernel refuses even that.
 * NAMED DEVIATION: these steps, and only these, are reported as done when refused: setgroups, prctl PR_SET_SECUREBITS and
 * PR_CAPBSET_DROP, capset. A process that does have a capability, or could gain one, does not start.
 * On a device the shell's uid keeps it from other processes; here all have one uid outside, so adbd and all it starts are a Landlock domain
 * that sends no signal out of itself (nor ptrace, as any domain). Without that (Landlock ABI 6) adbd does not start. */
#define _GNU_SOURCE
#include <errno.h>
#include <linux/capability.h>
#include <linux/landlock.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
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
static int32_t kept_apart(void) {
    const struct landlock_ruleset_attr a = {.scoped = LANDLOCK_SCOPE_SIGNAL};
    if (syscall(SYS_landlock_create_ruleset, NULL, 0, LANDLOCK_CREATE_RULESET_VERSION) < 6) return 0;
    const int fd = (int)syscall(SYS_landlock_create_ruleset, &a, sizeof(a), 0);
    const int32_t ok = fd >= 0 && syscall(SYS_landlock_restrict_self, fd, 0) == 0;
    if (fd >= 0) close(fd);
    return ok;
}
__attribute__((constructor)) static void start(void) {
    if (!powerless()) {
        fprintf(stderr, "ahl_t_adbd: this process has rights, adbd does not start\n");
        _exit(1);
    }
    if (!kept_apart()) {
        fprintf(stderr, "ahl_t_adbd: no Landlock domain for signals, adbd does not start\n");
        _exit(1);
    }
    // the programs adbd starts are the shell's, with the shell's preload
    const char* shell = getenv("AHL_T_PRELOAD");
    if (shell != NULL) setenv("LD_PRELOAD", shell, 1); else unsetenv("LD_PRELOAD");
    unsetenv("AHL_T_PRELOAD");
}

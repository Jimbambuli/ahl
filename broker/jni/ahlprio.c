/* setpriority() of a glibc process of the Android world (libahlprio.so, with prio.c: the glibc HALs): one path for thread priorities. Lowering a priority is the kernel's as before. A niceness below the current one needs RLIMIT_NICE or CAP_SYS_NICE (Android gives 40, a desktop 0): where the kernel refuses (EACCES), the process asks through the function set with ahl_set_raise:
 *   - an app process: the broker over binder (libahl_d_rt sets it once connected; before that, as in an app's zygote, the kernel's answer stands), which asks rtkit or the Realtime portal for exactly this thread (prio.c);
 *   - the broker: prio.c directly.
 * That function returns 0 (set) or an errno; the call then fails with the kernel's EACCES. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <stdint.h>
#include <sys/resource.h>
#include <sys/types.h>
#include <unistd.h>

typedef int32_t (*ahl_raise_fn)(pid_t tid, int32_t prio);
static ahl_raise_fn _Atomic raise_fn;
/* The process that set it: a forked child inherits the hook and the binder socket, and its request would interleave with the parent's traffic (the session breaks); a child gets the kernel's answer. */
static pid_t _Atomic raise_pid;
void ahl_set_raise(ahl_raise_fn f) { raise_pid = getpid(); raise_fn = f; }

static __thread int32_t raising;   /* the request itself does not ask again */

int setpriority(__priority_which_t which, id_t who, int prio) {
    int (*real)(__priority_which_t, id_t, int) = (int (*)(__priority_which_t, id_t, int))dlsym(RTLD_NEXT, "setpriority");
    int32_t r = real(which, who, prio);
    ahl_raise_fn f = raise_fn;
    if (r == 0 || errno != EACCES || which != PRIO_PROCESS || f == NULL || raising || getpid() != raise_pid) return r;
    raising = 1;
    int32_t e = f(who == 0 ? gettid() : (pid_t)who, (int32_t)prio);
    raising = 0;
    if (e == 0) return 0;
    errno = EACCES;
    return -1;
}

/* Test networks of the CTS setup (libahl_t_testtap, test part only): preloaded in the broker only with AHL_TEST_TAPS (tests/cts/session.sh), whose network namespace has persistent devices testtapN and testtunN, up and with multicast.
 * AOSP's TestNetworkService sets just these flags on the device it attached; the kernel refuses any change without CAP_NET_ADMIN, which the world never has. A refused request whose flags the device already has succeeds, every other one stays refused. */
#include <dlfcn.h>
#include <errno.h>
#include <linux/if.h>
#include <linux/sockios.h>
#include <stdarg.h>
#include <stdint.h>
#include <string.h>

typedef int (*ioctl_fn)(int, int, ...);
static ioctl_fn next_ioctl;

static ioctl_fn next(void) {
    ioctl_fn f = __atomic_load_n(&next_ioctl, __ATOMIC_ACQUIRE);
    if (f == NULL) { f = (ioctl_fn)dlsym(RTLD_NEXT, "ioctl"); __atomic_store_n(&next_ioctl, f, __ATOMIC_RELEASE); }
    return f;
}

/* <sys/ioctl.h> is not included: its overloads do not allow this definition */
int ioctl(int fd, int op, ...) {
    va_list ap;
    va_start(ap, op);
    void *arg = va_arg(ap, void *);
    va_end(ap);
    const int32_t r = next()(fd, op, arg);
    if (r == 0 || op != SIOCSIFFLAGS || errno != EPERM) return r;
    const struct ifreq *want = arg;
    if (strncmp(want->ifr_name, "testtap", 7) != 0 && strncmp(want->ifr_name, "testtun", 7) != 0) return r;
    struct ifreq now = *want;
    if (next()(fd, SIOCGIFFLAGS, &now) == 0 && (now.ifr_flags & want->ifr_flags) == want->ifr_flags) { errno = 0; return 0; }
    errno = EPERM;
    return r;
}

/* resolved while single-threaded (jni/prio_device.c) */
__attribute__((constructor)) static void init(void) { next(); }

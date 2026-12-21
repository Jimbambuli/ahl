/* Alarm timers in the device world without rights (part of libahl_d_prio, components/device.sh). AlarmManagerService's native part makes a timerfd per alarm type; the wake-up types use CLOCK_REALTIME_ALARM and CLOCK_BOOTTIME_ALARM, which need CAP_WAKE_ALARM, absent in a desktop sandbox (EPERM): AlarmManagerService would then run on a handler fallback that throws on every alarm with a listener (JobScheduler's delays) and its dump dereferences the missing native data.
 * NAMED DEVIATION: a refused wake-up clock is the same clock without the wake-up (CLOCK_REALTIME, CLOCK_BOOTTIME): an alarm fires while the computer is awake, at once after a suspend if due meanwhile; Android never wakes the computer. Written once to stderr. */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/timerfd.h>
#include <time.h>

/* The C library's timerfd_create, resolved once while single-threaded, never at a call (dlsym takes the linker's lock; see jni/prio_device.c) */
typedef int (*timerfd_create_fn)(int, int);
static timerfd_create_fn next_timerfd_create;

static timerfd_create_fn resolve_next(void) {
    const timerfd_create_fn f = (timerfd_create_fn)dlsym(RTLD_NEXT, "timerfd_create");
    __atomic_store_n(&next_timerfd_create, f, __ATOMIC_RELEASE);
    return f;
}

__attribute__((constructor)) static void init(void) {
    if (__atomic_load_n(&next_timerfd_create, __ATOMIC_ACQUIRE) == NULL) resolve_next();
}

int timerfd_create(int clockid, int flags) {
    static uint32_t told;
    timerfd_create_fn real = __atomic_load_n(&next_timerfd_create, __ATOMIC_ACQUIRE);
    if (real == NULL) real = resolve_next();
    const int32_t r = real(clockid, flags);
    if (r >= 0 || errno != EPERM || (clockid != CLOCK_REALTIME_ALARM && clockid != CLOCK_BOOTTIME_ALARM)) return r;
    if (__atomic_fetch_or(&told, 1U << clockid, __ATOMIC_RELAXED) == 0)
        dprintf(2, "ahl: wake-up alarm clocks refused by the kernel (CAP_WAKE_ALARM), alarms fire while the computer is awake (AHL draft 7.3 §4)\n");
    return real(clockid == CLOCK_REALTIME_ALARM ? CLOCK_REALTIME : CLOCK_BOOTTIME, flags);
}

/* Test program of the smoke part devhal (tests/smoke/devhal.sh), not a part of the device world (components/device.sh puts
 * it into the world's test/ directory, which the Flatpak does not ship): the preloaded libraries libahl_d_prio and
 * libahl_d_owner resolve the C library's functions they stand in front of while the process has one thread, never at a
 * call (jni/prio_device.c: dlsym takes the linker's lock).
 * The program is the first object of the symbol lookup: its dlsym is the one the preloaded libraries call. It counts the
 * calls before and after main began and answers them with functions of its own that refuse as a sandbox' kernel does, so
 * that each library's deviation is seen too (the refused call succeeds without effect).
 * Output: one line per function ("NAME: rc N"), then "dlsym: before main N, after M". Exit 0 if no call came after main
 * began and every refused call succeeded. */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <sched.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/timerfd.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

static int32_t in_main, before, after;

static int refuse_eacces(void) { errno = EACCES; return -1; }
static int refuse_eperm(void) { errno = EPERM; return -1; }
static int refuse_einval(void) { errno = EINVAL; return -1; }
static int32_t timerfd_clock = -1;   /* the clock of the last timerfd_create that was not refused */
static int fake_timerfd_create(int clockid, int flags) {
    (void)flags;
    if (clockid == CLOCK_REALTIME_ALARM || clockid == CLOCK_BOOTTIME_ALARM) { errno = EPERM; return -1; }
    timerfd_clock = clockid;
    return dup(2);
}
static char *fake_realpath(const char *path, char *resolved) { (void)path; (void)resolved; errno = ENOENT; return NULL; }

__attribute__((visibility("default"))) void *dlsym(void *handle, const char *name) {
    (void)handle;
    if (in_main) after++; else before++;
    if (strcmp(name, "setpriority") == 0) return (void *)refuse_eacces;
    if (strcmp(name, "sched_setscheduler") == 0) return (void *)refuse_eperm;
    if (strcmp(name, "timerfd_create") == 0) return (void *)fake_timerfd_create;
    if (strcmp(name, "chown") == 0 || strcmp(name, "lchown") == 0 || strcmp(name, "fchown") == 0 || strcmp(name, "fchownat") == 0)
        return (void *)refuse_einval;
    if (strcmp(name, "realpath") == 0) return (void *)fake_realpath;
    return NULL;
}

int main(void) {
    in_main = 1;
    int32_t bad = 0;
    const struct sched_param sp = {.sched_priority = 1};
    for (int32_t round = 0; round < 2; round++) {
        int32_t r[7];
        r[0] = setpriority(PRIO_PROCESS, 0, -10);
        r[1] = sched_setscheduler(0, SCHED_FIFO, &sp);
        const int fd = timerfd_create(CLOCK_BOOTTIME_ALARM, 0);
        r[2] = fd >= 0 && timerfd_clock == CLOCK_BOOTTIME ? 0 : -1;
        if (fd >= 0) close(fd);
        r[3] = chown("/", 10001, 10001);
        r[4] = lchown("/", 10001, 10001);
        r[5] = fchown(2, 10001, 10001);
        r[6] = fchownat(AT_FDCWD, "/", 10001, 10001, 0);
        static const char *const names[7] = {"setpriority", "sched_setscheduler", "timerfd_create", "chown", "lchown", "fchown", "fchownat"};
        for (int32_t i = 0; i < 7; i++) { printf("%s: rc %d\n", names[i], r[i]); if (r[i] != 0) bad = 1; }
    }
    printf("dlsym: before main %d, after %d\n", before, after);
    return bad != 0 || after != 0 || before == 0;
}

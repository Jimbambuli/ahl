// reach.h (libnbtest and libnbexec): what a process of nbtest reaches outside its own files, the same probes in the app and
// in a program it runs: another app's data, the system's data, the root and environment of the sandbox' first process, a
// signal to it. Each probe's errno, 0 where it was reached. A program the app runs is in the app's sandbox and reaches the
// same, no more (the views libahl_d_appzygote hands on to it are what it reports, not what it may).
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <unistd.h>

static int32_t reach_open(const char* path) {
    const int32_t fd = open(path, O_RDONLY | O_CLOEXEC);
    if (fd < 0) return errno;
    close(fd);
    return 0;
}

static void reach(char* out, size_t size) {
    const int32_t sig = kill(1, 0) == 0 ? 0 : errno;
    snprintf(out, size, "other-app %d system-data %d init-root %d init-environ %d init-signal %d",
             reach_open("/data/user/0/io.github.jimbambuli.ahl.hello"), reach_open("/data/system/packages.xml"),
             reach_open("/proc/1/root/data"), reach_open("/proc/1/environ"), sig);
}

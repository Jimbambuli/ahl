/* /dev/uinput in the device world (libahl_d_uinput, components/device.sh): LD_PRELOADed in the broker, and in the uinput command of a
 * CTS test world's shell (tests/cts/adbd). The kernel's would make a device of the whole machine, whose events the desktop takes too. An input device made
 * here is Android's alone: this is a connection to the event hub library (aosp/vendor/ahl/input/UinputNodes.cpp), which plays the kernel's
 * part. uinput's requests go there one by one and are answered with 0 or an error; once the device is made, what is written and read are
 * the kernel's own struct input_event, by write and read themselves. Nothing is kept here, so duplicates and forks work. */
#include <dlfcn.h>
#include <errno.h>
#define ioctl ioctl_of_the_header   /* its declarations and overloads do not allow the definition below */
#include <linux/uinput.h>
#undef ioctl
#include <stdarg.h>
#include <stdint.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/un.h>
#include <unistd.h>

#define UINPUT "/dev/uinput"
#define SOCKET "/dev/socket/uinput"

/* <fcntl.h> is not included, for the same reason */
static struct {
    int (*open)(const char*, int, ...);
    int (*open_2)(const char*, int);
    int (*ioctl)(int, int, ...);
} next;

/* resolved while single-threaded (jni/prio_device.c) */
__attribute__((constructor)) static void init(void) {
    next.open = (int (*)(const char*, int, ...))dlsym(RTLD_NEXT, "open");
    next.open_2 = (int (*)(const char*, int))dlsym(RTLD_NEXT, "__open_2");
    next.ioctl = (int (*)(int, int, ...))dlsym(RTLD_NEXT, "ioctl");
}
#define NEXT(f) (next.f != NULL ? next.f : (init(), next.f))

static int make(void) {
    const struct sockaddr_un a = {.sun_family = AF_UNIX, .sun_path = SOCKET};
    /* blocking whatever the flags: a full socket must not lose an event, uinput's writes never wait for a reader */
    const int fd = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    if (fd < 0) return -1;
    if (connect(fd, (const struct sockaddr*)&a, sizeof(a)) == 0) return fd;
    close(fd);
    errno = ENOENT;
    return -1;
}
int open(const char* path, int flags, ...) {
    va_list ap;
    va_start(ap, flags);
    const int mode = va_arg(ap, int);
    va_end(ap);
    return path != NULL && strcmp(path, UINPUT) == 0 ? make() : NEXT(open)(path, flags, mode);
}
int open64(const char* path, int flags, ...) __attribute__((alias("open")));
int __open_2(const char* path, int flags) {
    return path != NULL && strcmp(path, UINPUT) == 0 ? make() : NEXT(open_2)(path, flags);
}

static int32_t ours(int fd) {
    struct sockaddr_un a = {0};
    socklen_t n = sizeof(a);
    return getpeername(fd, (struct sockaddr*)&a, &n) == 0 && a.sun_family == AF_UNIX && strcmp(a.sun_path, SOCKET) == 0;
}
/* a request and its data: 0, or -1 and errno */
static int ask(int fd, uint32_t request, const void* data, size_t size) {
    struct { uint32_t request; uint8_t data[252]; } m = {.request = request};
    if (size > sizeof(m.data)) { errno = EINVAL; return -1; }
    if (size != 0) memcpy(m.data, data, size);
    int32_t error = 0;
    if (send(fd, &m, sizeof(m.request) + size, MSG_NOSIGNAL) < 0 || recv(fd, &error, sizeof(error), 0) != sizeof(error)) { errno = ENODEV; return -1; }
    if (error == 0) return 0;
    errno = -error;
    return -1;
}
int ioctl(int fd, int op, ...) {
    va_list ap;
    va_start(ap, op);
    void* arg = va_arg(ap, void*);
    va_end(ap);
    const uint32_t request = (uint32_t)op;
    if (_IOC_TYPE(request) != UINPUT_IOCTL_BASE || !ours(fd)) return NEXT(ioctl)(fd, op, arg);   /* ('U' is usbdevfs' too) */
    switch (request) {
        case UI_GET_VERSION: *(uint32_t*)arg = UINPUT_VERSION; return 0;
        case UI_DEV_DESTROY: return shutdown(fd, SHUT_RDWR);
        case UI_BEGIN_FF_UPLOAD: case UI_END_FF_UPLOAD: case UI_BEGIN_FF_ERASE: case UI_END_FF_ERASE: errno = EINVAL; return -1;   /* never asked for: effects stay there */
        case UI_DEV_CREATE: return ask(fd, request, NULL, 0);
        case UI_DEV_SETUP: case UI_ABS_SETUP: return ask(fd, request, arg, _IOC_SIZE(request));
        case UI_SET_PHYS: return ask(fd, request, arg, strnlen(arg, 80));
        default: break;
    }
    const int32_t bit = (int32_t)(intptr_t)arg;
    if (_IOC_DIR(request) == _IOC_WRITE && _IOC_SIZE(request) == sizeof(bit)) return ask(fd, request, &bit, sizeof(bit));   /* UI_SET_...BIT */
    errno = ENOTTY;
    return -1;
}

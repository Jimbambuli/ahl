/* The names of the machine for the device world's processes (part of libahl_d_prio and libahl_d_appzygote): init.rc's "hostname localhost" and "domainname localdomain", never the desktop's.
 * Natively the sandboxes have a UTS namespace with that host name as well (ahl, box.sh). A Flatpak has no such option: NAMED DEVIATION there, the system call itself and /proc/sys/kernel/hostname (whose open jni/storage_device.c refuses) still have the desktop's. */
#define _GNU_SOURCE
#include <errno.h>
#include <string.h>
#include <sys/syscall.h>
#include <sys/utsname.h>
#include <unistd.h>

int uname(struct utsname* u) {
    const int r = (int)syscall(SYS_uname, u);
    if (r == 0) { strcpy(u->nodename, "localhost"); strcpy(u->domainname, "localdomain"); }
    return r;
}

/* bionic's call its own uname */
static int copy(char* to, size_t n, const char* name, int too_long) {
    if (strlen(name) >= n) { errno = too_long; return -1; }
    strcpy(to, name);
    return 0;
}
int gethostname(char* to, size_t n) { return copy(to, n, "localhost", ENAMETOOLONG); }
int getdomainname(char* to, size_t n) { return copy(to, n, "localdomain", EINVAL); }

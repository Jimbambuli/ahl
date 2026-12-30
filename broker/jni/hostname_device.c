/* The names of the machine for the device world's processes (part of libahl_d_prio): init.rc's "hostname localhost" and "domainname localdomain", never the desktop's.
 * The sandboxes have a UTS namespace with that host name as well (rust/host/src/world.rs, ahl sandbox), without the domain name; the apps' have both (rust/storage). */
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

// storagemount SOCK UID DIR [PACKAGE...] -- COMMAND...: the shared storage for one sandbox: a FUSE mount at DIR (an empty directory) in a user and
// mount namespace of its own, its other end to SOCK (storage.c), then COMMAND, the sandbox's bwrap, which binds DIR. The mount is
// nowhere else, the sandbox cannot take it away, and /dev/fuse's descriptor stays with neither. UID: the app's Android uid, or "processes" (the system's packages:
// only the process the broker names has one); PACKAGE: has directories of its own mounted within. Waits up to 10 s for SOCK, which the broker serves anew when
// the program ended. Exit 71: there is no such mount on this system.
// Also a UTS namespace with init's domain name, which the sandbox' own takes over (bwrap sets the host name alone).
// AHL_STORAGE_SYSTEM: where the mount of the system's packages is (another process' /proc/PID/root/...): COMMAND gets a descriptor of its root (O_PATH) as
// SYSTEM_FD, for the Landlock rule by which an app opens a file handed to it from there again (jni/seal.h).
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mount.h>
#include <sys/prctl.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/un.h>
#include <unistd.h>
#include "storage.h"
#define SYSTEM_FD 99   // ahl sandbox: AHL_HANDED_FD

static int32_t failed(int32_t rc, const char* what) { fprintf(stderr, "storagemount: %s: %s\n", what, strerror(errno)); return rc; }
static int32_t put(const char* f, const char* s) {
    const int32_t fd = open(f, O_WRONLY | O_CLOEXEC); if (fd < 0) return -1;
    const ssize_t n = write(fd, s, strlen(s)); close(fd); return n < 0 ? -1 : 0;
}
static void system_mount(const char* p) {   // made at the world's start, at the latest a moment later
    struct stat s, up; char q[4096]; snprintf(q, sizeof q, "%s/..", p);
    for (int32_t i = 0; i < 100; i++, usleep(20000)) {
        const int32_t fd = open(p, O_PATH | O_DIRECTORY | O_CLOEXEC);
        if (fd >= 0 && !fstat(fd, &s) && !stat(q, &up) && s.st_dev != up.st_dev) { dup2(fd, SYSTEM_FD); close(fd); return; }
        if (fd >= 0) close(fd); else if (errno != ENOENT) break;
    }
    failed(0, p);
}
int32_t main(int32_t argc, char** argv) {
    struct sockaddr_un a = {.sun_family = AF_UNIX}; char b[8192], o[128]; size_t n = sizeof(struct storage_message); int32_t i = 4;
    if (argc < 6 || strlen(argv[1]) >= sizeof a.sun_path) { fprintf(stderr, "usage: storagemount SOCK UID|processes DIR [PACKAGE...] -- COMMAND...\n"); return 2; }
    struct storage_message* q = (void*)b; *q = (struct storage_message){.what = STORAGE_MOUNT, .uid = strcmp(argv[2], "processes") ? (uint32_t)strtoul(argv[2], NULL, 10) : STORAGE_BY_PROCESS};
    for (; i < argc && strcmp(argv[i], "--"); i++) { const size_t k = strlen(argv[i]) + 1; if (n + k > sizeof b) { errno = E2BIG; return failed(2, "packages"); } memcpy(b + n, argv[i], k); n += k; }
    if (++i >= argc) return 2;
    strcpy(a.sun_path, argv[1]); const int32_t s = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0); const struct timeval tv = {10, 0};
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
    for (int32_t k = 0; connect(s, (void*)&a, sizeof a); k++) { if (k == 200 || (errno != ENOENT && errno != ECONNREFUSED)) return failed(1, argv[1]); usleep(50000); }
    if (getenv("AHL_STORAGE_SYSTEM")) system_mount(getenv("AHL_STORAGE_SYSTEM"));
    const uid_t u = geteuid(); const gid_t g = getegid();
    if (unshare(CLONE_NEWUSER | CLONE_NEWNS | CLONE_NEWUTS)) return failed(71, "a user namespace");
    snprintf(o, sizeof o, "%u %u 1", u, u); if (put("/proc/self/uid_map", o)) return failed(71, "uid_map");
    if (put("/proc/self/setgroups", "deny")) return failed(71, "setgroups");
    snprintf(o, sizeof o, "%u %u 1", g, g); if (put("/proc/self/gid_map", o)) return failed(71, "gid_map");
    if (setdomainname("localdomain", 11)) return failed(71, "the domain name");
    const int32_t dev = open("/dev/fuse", O_RDWR | O_CLOEXEC); if (dev < 0) return failed(71, "/dev/fuse");
    snprintf(o, sizeof o, "fd=%d,rootmode=40000,user_id=%u,group_id=%u,max_read=131072", dev, u, g);
    if (mount("/dev/fuse", argv[3], "fuse", MS_NOSUID | MS_NODEV | MS_NOEXEC | MS_NOATIME, o)) return failed(71, "the FUSE mount");   // (the name as vold gives it: what reads df knows it)
    struct iovec v = {b, n}; char c[CMSG_SPACE(sizeof dev)] = {0};
    struct msghdr m = {.msg_iov = &v, .msg_iovlen = 1, .msg_control = c, .msg_controllen = sizeof c};
    struct cmsghdr* h = CMSG_FIRSTHDR(&m); h->cmsg_level = SOL_SOCKET; h->cmsg_type = SCM_RIGHTS; h->cmsg_len = CMSG_LEN(sizeof dev); memcpy(CMSG_DATA(h), &dev, sizeof dev);
    int32_t r = 0; if (sendmsg(s, &m, MSG_NOSIGNAL) < 0) return failed(1, "the storage's program");
    if (recv(s, &r, sizeof r, 0) != sizeof r) return failed(1, "the storage's program does not answer");
    if (r) { errno = r; return failed(1, "the storage's program refused the mount"); }
    for (int32_t k = 0; prctl(PR_CAPBSET_READ, k) >= 0; k++) if (prctl(PR_CAPBSET_DROP, k)) return failed(1, "the bounding set");   // full again in a new user namespace; no program run here gets a capability of it
    execvp(argv[i], argv + i); return failed(127, argv[i]);
}

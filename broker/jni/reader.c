// reader SOCK ROOT... : (box.sh reader) the reader of AHL 8.3 §15: in a sandbox of its own whose views of the shared storage
// and of the apps' data are read only, it opens again a file the broker hands it a descriptor of, so that a read-only
// descriptor given to an app of another uid group stays read only (a mount of this view refuses writing, chmod, utimes,
// xattr: EROFS). It decides nothing: it opens only below its roots, only the file of the descriptor that came with the
// request (same st_dev and st_ino), never through a magic link or out of a root.
// Request (SOCK_SEQPACKET, SOCK a listening socket): int32_t flags (0 or O_PATH), the path as the broker reads it of
// /proc/self/fd/N, and the owner's descriptor (SCM_RIGHTS). Answer: int32_t errno (0: the descriptor follows).
// ROOT: DIR (a path below DIR, as it is), PREFIX=DIR (PREFIX/X is DIR/X) or PREFIX=DIR=SUB (PREFIX/C/X is DIR/C/SUB/X:
// natively an app's /data/data/PKG is DIR/PKG/ce).
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <linux/openat2.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <sys/syscall.h>
#include <sys/un.h>
#include <unistd.h>

#define MAXROOTS 32
#define MAXCLIENTS 64
static struct { const char* prefix; const char* sub; int32_t fd; } roots[MAXROOTS];
static int32_t nroots;

static int32_t answer(int32_t s, int32_t err, int32_t fd) {
    char c[CMSG_SPACE(sizeof(int32_t))] = {0};
    struct iovec io = {&err, sizeof err};
    struct msghdr m = {.msg_iov = &io, .msg_iovlen = 1};
    if (fd >= 0) {
        m.msg_control = c; m.msg_controllen = sizeof c;
        struct cmsghdr* h = CMSG_FIRSTHDR(&m);
        h->cmsg_level = SOL_SOCKET; h->cmsg_type = SCM_RIGHTS; h->cmsg_len = CMSG_LEN(sizeof(int32_t));
        memcpy(CMSG_DATA(h), &fd, sizeof fd);
    }
    return sendmsg(s, &m, MSG_NOSIGNAL) < 0 ? -1 : 0;
}

// the file of path below root r if it is the owner's (o), read only; else -errno
static int32_t try_root(int32_t r, const char* path, int32_t flags, const struct stat* o) {
    size_t n = strlen(roots[r].prefix);
    if (strncmp(path, roots[r].prefix, n) != 0 || path[n] != '/' || path[n + 1] == 0) return -ENOENT;
    char rel[4096];
    const char* rest = path + n + 1;
    if (roots[r].sub != NULL) {
        const char* slash = strchr(rest, '/');
        if (slash == NULL) return -ENOENT;
        if (snprintf(rel, sizeof rel, "%.*s/%s%s", (int)(slash - rest), rest, roots[r].sub, slash) >= (int)sizeof rel) return -ENAMETOOLONG;
    } else if (snprintf(rel, sizeof rel, "%s", rest) >= (int)sizeof rel) {
        return -ENAMETOOLONG;
    }
    struct open_how how = {.flags = (uint64_t)(flags | O_RDONLY | O_CLOEXEC | O_NOCTTY | O_NOFOLLOW),
                           .resolve = RESOLVE_BENEATH | RESOLVE_NO_MAGICLINKS};
    int32_t fd = (int32_t)syscall(SYS_openat2, roots[r].fd, rel, &how, sizeof how);
    if (fd < 0) return -errno;
    struct stat st;
    struct statvfs v;
    if (fstat(fd, &st) != 0 || fstatvfs(fd, &v) != 0) { int32_t e = errno; close(fd); return -e; }
    if (st.st_dev != o->st_dev || st.st_ino != o->st_ino || !S_ISREG(st.st_mode)) { close(fd); return -EXDEV; }
    if ((v.f_flag & ST_RDONLY) == 0) { close(fd); return -EPERM; }   // a writable view would hand on what the owner's does
    return fd;
}

// one request of connection s; -1: it ended
static int32_t serve(int32_t s) {
    char path[4100], c[CMSG_SPACE(sizeof(int32_t))];
    int32_t flags = 0;
    struct iovec io[2] = {{&flags, sizeof flags}, {path, sizeof path - 1}};
    struct msghdr m = {.msg_iov = io, .msg_iovlen = 2, .msg_control = c, .msg_controllen = sizeof c};
    ssize_t k = recvmsg(s, &m, MSG_CMSG_CLOEXEC);
    if (k <= 0) return -1;
    int32_t owner = -1;
    struct cmsghdr* h = CMSG_FIRSTHDR(&m);
    if (h != NULL && h->cmsg_level == SOL_SOCKET && h->cmsg_type == SCM_RIGHTS && h->cmsg_len == CMSG_LEN(sizeof(int32_t))) memcpy(&owner, CMSG_DATA(h), sizeof owner);
    int32_t err = EINVAL, fd = -1;
    struct stat o;
    if (owner >= 0 && k > (ssize_t)sizeof flags && (m.msg_flags & (MSG_TRUNC | MSG_CTRUNC)) == 0 && (flags & ~O_PATH) == 0 && fstat(owner, &o) == 0) {
        path[k - sizeof flags] = 0;
        err = ENOENT;
        for (int32_t r = 0; r < nroots && fd < 0; r++) {
            int32_t f = try_root(r, path, flags, &o);
            if (f >= 0) fd = f; else if (f != -ENOENT) err = -f;
        }
    }
    if (owner >= 0) close(owner);
    int32_t r = answer(s, fd >= 0 ? 0 : err, fd);
    if (fd >= 0) close(fd);
    return r;
}

int main(int argc, char** argv) {
    if (argc < 3) { fprintf(stderr, "usage: reader SOCK ROOT...\n"); return 2; }
    for (int32_t i = 2; i < argc && nroots < MAXROOTS; i++) {
        char* a = strdup(argv[i]);
        char* dir = strchr(a, '=');
        const char* prefix = a;
        char* sub = NULL;
        if (dir != NULL) { *dir++ = 0; sub = strchr(dir, '='); if (sub != NULL) *sub++ = 0; } else dir = a;
        int32_t fd = open(dir, O_PATH | O_DIRECTORY | O_CLOEXEC);
        if (fd < 0) { fprintf(stderr, "reader: root %s: %s\n", dir, strerror(errno)); continue; }
        roots[nroots].prefix = prefix;
        roots[nroots].sub = sub;
        roots[nroots++].fd = fd;
    }
    int32_t l = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    struct sockaddr_un sa = {.sun_family = AF_UNIX};
    if (l < 0 || strlen(argv[1]) >= sizeof sa.sun_path) { perror("reader: socket"); return 1; }
    strcpy(sa.sun_path, argv[1]);
    unlink(argv[1]);
    if (bind(l, (struct sockaddr*)&sa, sizeof sa) != 0 || listen(l, 16) != 0) { perror("reader: bind"); return 1; }
    struct pollfd p[MAXCLIENTS + 1];
    int32_t n = 1;
    p[0] = (struct pollfd){.fd = l, .events = POLLIN};
    for (;;) {
        if (poll(p, (nfds_t)n, -1) < 0) { if (errno == EINTR) continue; perror("reader: poll"); return 1; }
        for (int32_t i = n - 1; i >= 1; i--) {
            if (p[i].revents == 0) continue;
            if ((p[i].revents & POLLIN) != 0 && serve(p[i].fd) == 0) continue;
            close(p[i].fd);
            p[i] = p[--n];
        }
        if ((p[0].revents & POLLIN) != 0) {
            int32_t c = accept4(l, NULL, NULL, SOCK_CLOEXEC);
            if (c >= 0 && n <= MAXCLIENTS) p[n++] = (struct pollfd){.fd = c, .events = POLLIN};
            else if (c >= 0) close(c);
        }
    }
}

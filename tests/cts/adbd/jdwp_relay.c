/* ahl_t_jdwp SOCKET: beside adbd in a CTS test world (test part only). ART of a debuggable app reaches the broker's jdwp-control
 * (ahl.Jdwp), adbd's own is an abstract socket of its sandbox. The broker sends each such connection here (a descriptor and the app's
 * pid as the broker knows it, for the app counts from 1 in its own sandbox); it is joined with one to adbd: the app's packets (its
 * ProcessInfo, a protobuf: the pid appended, a later field wins) to adbd, adbd's (debuggers' descriptors) to the app. */
#define _GNU_SOURCE
#include <poll.h>
#include <pthread.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <sys/un.h>
#include <unistd.h>

struct way { int32_t from, to; uint32_t pid; };   // pid: appended to each packet, 0: none

/* one packet with its descriptors; 0 at the end */
static int32_t pass(const struct way* w) {
    uint8_t b[8192 + 6];
    union { struct cmsghdr h; char b[CMSG_SPACE(8 * sizeof(int))]; } c;
    struct iovec v = {b, sizeof(b) - 6};
    struct msghdr m = {.msg_iov = &v, .msg_iovlen = 1, .msg_control = &c, .msg_controllen = sizeof(c)};
    ssize_t n = recvmsg(w->from, &m, MSG_CMSG_CLOEXEC);
    if (n <= 0) return 0;
    if (w->pid != 0) {
        b[n++] = 1 << 3;   // field 1, varint
        uint32_t p = w->pid;
        for (; p >= 0x80; p >>= 7) b[n++] = (uint8_t)(p | 0x80);
        b[n++] = (uint8_t)p;
    }
    v.iov_len = (size_t)n;
    m.msg_flags = 0;
    if (m.msg_controllen == 0) m.msg_control = NULL;
    const ssize_t s = sendmsg(w->to, &m, MSG_NOSIGNAL);
    for (struct cmsghdr* h = m.msg_control != NULL ? CMSG_FIRSTHDR(&m) : NULL; h != NULL; h = CMSG_NXTHDR(&m, h))
        if (h->cmsg_level == SOL_SOCKET && h->cmsg_type == SCM_RIGHTS)
            for (size_t i = 0; i < (h->cmsg_len - CMSG_LEN(0)) / sizeof(int); i++) { int fd; memcpy(&fd, CMSG_DATA(h) + i * sizeof(int), sizeof(fd)); close(fd); }
    return s == n;
}
static void* one_way(void* a) {
    const struct way* w = a;
    while (pass(w)) { }
    shutdown(w->from, SHUT_RDWR);
    shutdown(w->to, SHUT_RDWR);
    return NULL;
}
static void* app(void* a) {
    const int32_t c = (int32_t)(intptr_t)a;   // the broker's message: the pid in decimal, the app's connection
    char t[16];
    union { struct cmsghdr h; char b[CMSG_SPACE(sizeof(int))]; } k;
    struct iovec v = {t, sizeof(t) - 1};
    struct msghdr m = {.msg_iov = &v, .msg_iovlen = 1, .msg_control = &k, .msg_controllen = sizeof(k)};
    const ssize_t n = recvmsg(c, &m, MSG_CMSG_CLOEXEC);
    struct cmsghdr* h = n > 0 ? CMSG_FIRSTHDR(&m) : NULL;
    int fd = -1;
    uint32_t pid = 0;
    if (h != NULL && h->cmsg_type == SCM_RIGHTS) memcpy(&fd, CMSG_DATA(h), sizeof(fd));
    if (n > 0) { t[n] = '\0'; sscanf(t, "%u", &pid); }
    close(c);
    static const char name[] = "\0jdwp-control";
    struct sockaddr_un u = {.sun_family = AF_UNIX};
    memcpy(u.sun_path, name, sizeof(name) - 1);
    const int32_t d = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    int32_t rc = -1;
    for (uint32_t i = 0; fd >= 0 && i < 100 && rc != 0; i++) {   // adbd may still start
        rc = connect(d, (struct sockaddr*)&u, (socklen_t)(offsetof(struct sockaddr_un, sun_path) + sizeof(name) - 1));
        if (rc != 0) usleep(100000);
    }
    if (rc == 0 && pid != 0) {
        struct way to = {fd, d, pid}, back = {d, fd, 0};
        pthread_t p;
        if (pthread_create(&p, NULL, one_way, &back) == 0) { one_way(&to); pthread_join(p, NULL); }
    }
    if (fd >= 0) close(fd);
    close(d);
    return NULL;
}
int main(int argc, char** argv) {
    struct sockaddr_un u = {.sun_family = AF_UNIX};
    const int32_t s = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (argc != 2 || strlen(argv[1]) >= sizeof(u.sun_path)) return 2;
    strcpy(u.sun_path, argv[1]);
    unlink(argv[1]);
    if (bind(s, (struct sockaddr*)&u, sizeof(u)) != 0 || listen(s, 64) != 0) { perror("ahl_t_jdwp"); return 1; }
    // it ends with its parent, adbd: seen by a pidfd, as adbd's Landlock domain lets no parent-death signal out
    struct pollfd w[2] = {{s, POLLIN, 0}, {(int)syscall(SYS_pidfd_open, getppid(), 0), POLLIN, 0}};
    for (;;) {
        if (poll(w, 2, -1) < 0) continue;
        if (w[1].revents != 0) return 0;
        const int32_t c = accept4(s, NULL, NULL, SOCK_CLOEXEC);
        pthread_t p;
        if (c >= 0 && pthread_create(&p, NULL, app, (void*)(intptr_t)c) == 0) pthread_detach(p);
    }
}

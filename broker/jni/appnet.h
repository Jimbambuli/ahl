// A zygote gives the calls that make, bind and connect sockets of the internet to the program outside the sandbox (rust/appnet), whose door is at AT: the filter is the
// program's, the listener that the kernel makes for it goes there. Before anything of the app runs; the caller has CAP_SYS_ADMIN in its user namespace or no_new_privs.
// NULL: served, else what failed (errno). Nothing is left open.
#ifndef AHL_APPNET_H
#define AHL_APPNET_H
#include <errno.h>
#include <linux/filter.h>
#include <linux/seccomp.h>
#include <stdint.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <netinet/in.h>
#include <sys/un.h>
#include <unistd.h>

// What is sent to an address with sendmsg() goes to the program as well (its filter): by a bit above the flags, which the filter sees and the kernel does not, for the filter
// cannot see whether a message has an address, and most have none (each Binder call). Without the program it is the same call as ever. One without the bit is Landlock's to refuse.
static ssize_t appnet_sendmsg(int fd, const struct msghdr* m, int flags) {
    const struct sockaddr* const to = m != NULL && m->msg_namelen >= sizeof(to->sa_family) ? m->msg_name : NULL;
    const uint64_t served = to != NULL && (to->sa_family == AF_INET || to->sa_family == AF_INET6 || to->sa_family == AF_UNSPEC);
    return syscall(SYS_sendmsg, fd, m, served << 32 | (uint32_t)flags);
}
// As the kernel does it: message by message, an error is the first one's alone
static int appnet_sendmmsg(int fd, struct mmsghdr* m, unsigned int count, int flags) {
    unsigned int n = 0;
    for (; n < count; n++) {
        const ssize_t sent = appnet_sendmsg(fd, &m[n].msg_hdr, flags);
        if (sent < 0) break;
        m[n].msg_len = (unsigned int)sent;
    }
    return n > 0 || count == 0 ? (int)n : -1;
}

static const char* appnet_give(const char* at) {
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    if (strlen(at) >= sizeof(a.sun_path)) { errno = ENAMETOOLONG; return "its door"; }
    strcpy(a.sun_path, at);
    static struct sock_filter f[256];
    const char* failed = "its door";
    int32_t l = -1;
    const int32_t s = (int32_t)syscall(SYS_socket, AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    if (s < 0 || syscall(SYS_connect, s, &a, sizeof(a)) != 0) goto end;
    failed = "its filter";
    const ssize_t n = recv(s, f, sizeof(f), 0);
    if (n <= 0 || n % (ssize_t)sizeof(f[0]) != 0) { if (n >= 0) errno = EPROTO; goto end; }
    const struct sock_fprog p = {.len = (unsigned short)(n / (ssize_t)sizeof(f[0])), .filter = f};
    l = (int32_t)syscall(SYS_seccomp, SECCOMP_SET_MODE_FILTER, SECCOMP_FILTER_FLAG_NEW_LISTENER, &p);
    if (l < 0) goto end;
    failed = "its listener";
    char c[CMSG_SPACE(sizeof(l))] = {0}, word = 'l';
    struct iovec v = {.iov_base = &word, .iov_len = 1};
    struct msghdr m = {.msg_iov = &v, .msg_iovlen = 1, .msg_control = c, .msg_controllen = sizeof(c)};
    struct cmsghdr* h = CMSG_FIRSTHDR(&m);
    h->cmsg_level = SOL_SOCKET; h->cmsg_type = SCM_RIGHTS; h->cmsg_len = CMSG_LEN(sizeof(l));
    memcpy(CMSG_DATA(h), &l, sizeof(l));
    if (sendmsg(s, &m, MSG_NOSIGNAL) != 1) goto end;
    const ssize_t k = recv(s, &word, 1, 0);
    if (k == 1 && word == 'k') failed = NULL; else if (k >= 0) errno = EPROTO;
end:;
    const int32_t e = errno;
    if (l >= 0) close(l);
    if (s >= 0) close(s);
    errno = e;
    return failed;
}
#endif

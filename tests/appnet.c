// appnet DOOR DO [ARG...]: an app of tests/appnet.sh: in a user and network namespace of its own, with the zygote's own steps (broker/jni/appnet.h, seal.h), does DO.
// Each line: a name and what came of it. DOOR "-": in the caller's network, to compare with.
#define _GNU_SOURCE
#include "../broker/jni/seal.h"
#include "../broker/jni/appnet.h"
#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <sched.h>
#include <signal.h>
#include <sys/ioctl.h>
#include <sys/time.h>
#include <sys/wait.h>
#include <time.h>
#include <netinet/udp.h>

static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1e6 + t.tv_nsec / 1e3; }
static void line(const char* what, int32_t failed) { printf("%s: %s\n", what, failed ? strerror(errno) : "reached"); fflush(stdout); }
static struct sockaddr_storage address(const char* ip, uint16_t port, socklen_t* n) {
    struct sockaddr_storage s = {0};
    struct sockaddr_in6* six = (void*)&s; struct sockaddr_in* four = (void*)&s;
    if (strchr(ip, ':')) { six->sin6_family = AF_INET6; six->sin6_port = htons(port); inet_pton(AF_INET6, ip, &six->sin6_addr); *n = sizeof(*six); }
    else { four->sin_family = AF_INET; four->sin_port = htons(port); inet_pton(AF_INET, ip, &four->sin_addr); *n = sizeof(*four); }
    return s;
}
static int32_t tcp(const char* ip, uint16_t port) {   // -1, errno: not connected
    socklen_t n; struct sockaddr_storage a = address(ip, port, &n);
    const int32_t s = socket(a.ss_family, SOCK_STREAM, 0);
    if (s < 0) return -1;
    if (connect(s, (void*)&a, n) == 0) return s;
    const int32_t e = errno; close(s); errno = e; return -1;
}
// how: 'c' connect and send, 't' sendto, 'u' sendto an address of no family, 'm' sendmsg as the preloaded library does it, 'd' sendmsg itself. 0: an answer came
static int32_t udp(const char* ip, uint16_t port, char how) {
    socklen_t n; struct sockaddr_storage a = address(ip, port, &n);
    const int32_t s = socket(a.ss_family, SOCK_DGRAM, 0);
    const struct timeval t = {1, 0}; setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &t, sizeof(t));
    if (how == 'u') a.ss_family = AF_UNSPEC;
    struct iovec v = {"x", 1}; const struct msghdr m = {.msg_name = &a, .msg_namelen = n, .msg_iov = &v, .msg_iovlen = 1};
    char b[64];
    ssize_t r = how == 'c' ? connect(s, (void*)&a, n) == 0 ? send(s, "x", 1, 0) : -1 : how == 'm' ? appnet_sendmsg(s, &m, 0) : how == 'd' ? sendmsg(s, &m, 0) : sendto(s, "x", 1, 0, (void*)&a, n);
    if (r >= 0) r = recv(s, b, sizeof(b), 0);
    const int32_t e = errno; close(s); errno = e;
    return r < 0;
}
static int32_t listens(const char* ip, uint16_t port, int32_t type) {
    socklen_t n; struct sockaddr_storage a = address(ip, port, &n); const int32_t s = socket(a.ss_family, type, 0), one = 1;
    setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    if (bind(s, (void*)&a, n) != 0 || (type == SOCK_STREAM && listen(s, 512) != 0)) { perror("listens"); exit(1); }
    return s;
}

static void rules(void) {
    static const struct { const char* ip; uint16_t port; } to[] = {
        {"127.0.0.1", 7001}, {"127.0.1.1", 7002}, {"127.0.0.1", 7002}, {"0.0.0.0", 7002}, {"::ffff:127.0.0.1", 7001}, {"::1", 7003}, {"::1", 7004}, {"::", 7003}, {"192.0.2.1", 7002},
        {"2001:db8::1", 7003}, {"192.0.2.9", 7010}, {"2001:db8::9", 7010}, {"127.0.0.1", 7101}, {"127.0.0.1", 7999}};
    char what[99];
    for (size_t i = 0; i < sizeof(to) / sizeof(to[0]); i++) {
        snprintf(what, sizeof(what), "tcp %s %d", to[i].ip, to[i].port);
        const int32_t s = tcp(to[i].ip, to[i].port); line(what, s < 0); if (s >= 0) close(s);
    }
    static const struct { const char* ip; uint16_t port; const char* how; } sent[] = {{"127.0.0.1", 7001, "ctumd"}, {"::ffff:127.0.0.1", 7001, "ctm"}, {"127.0.0.1", 7101, "ctum"}, {"192.0.2.9", 7010, "ctm"}, {"192.0.2.1", 7002, "ctum"}};
    for (size_t i = 0; i < sizeof(sent) / sizeof(sent[0]); i++) for (const char* h = sent[i].how; *h; h++) {
        snprintf(what, sizeof(what), "udp %c %s %d", *h, sent[i].ip, sent[i].port); line(what, udp(sent[i].ip, sent[i].port, *h));
    }
    int32_t mine = listens("0.0.0.0", 7201, SOCK_STREAM), s = tcp("127.0.0.1", 7201); line("own server", s < 0); close(mine);
    struct sockaddr_un u = {.sun_family = AF_UNIX}; memcpy(u.sun_path, "\0ahl-appnet", 11);
    s = socket(AF_UNIX, SOCK_STREAM, 0); line("abstract socket", connect(s, (void*)&u, offsetof(struct sockaddr_un, sun_path) + 11));
    s = socket(AF_INET, SOCK_RAW, IPPROTO_TCP); line("raw", s < 0);
    s = socket(AF_INET, SOCK_STREAM, 262); line("mptcp", s < 0);
    s = socket(AF_INET, SOCK_STREAM, 132); line("sctp", s < 0);
    socklen_t n; struct sockaddr_storage a = address("127.0.0.1", 7001, &n); struct iovec v = {"x", 1}; const struct msghdr m = {.msg_name = &a, .msg_namelen = n, .msg_iov = &v, .msg_iovlen = 1};
    s = socket(AF_INET, SOCK_STREAM, 0); line("fast open", sendmsg(s, &m, MSG_FASTOPEN) < 0);
    const int32_t one = 1; setsockopt(s, IPPROTO_TCP, 30 /* TCP_FASTOPEN_CONNECT */, &one, sizeof(one)); line("fast open connect", connect(s, (void*)&a, n));
    static const char* const lists[] = {"tcp", "tcp6", "udp", "udp6", "unix"};
    for (size_t i = 0; i < 5; i++) {
        char p[40], l[512]; snprintf(p, sizeof(p), "/proc/net/%s", lists[i]); FILE* f = fopen(p, "re"); int32_t c = -1; while (f != NULL && fgets(l, sizeof(l), f)) if (i < 4 || strchr(l, '@') || strchr(l, '/')) c++;
        printf("/proc/net/%s: %d\n", lists[i], i < 4 ? c : c + 1); if (f != NULL) fclose(f);
    }
    struct ifaddrs *all, *x; char ip[99];
    if (getifaddrs(&all) == 0) for (x = all; x != NULL; x = x->ifa_next) if (x->ifa_addr != NULL && x->ifa_addr->sa_family == AF_INET) printf("interface %s %s\n", x->ifa_name, inet_ntop(AF_INET, &((struct sockaddr_in*)x->ifa_addr)->sin_addr, ip, sizeof(ip)));
    fflush(stdout);
}

// Where nobody listens (and an address of the other family): the same lines for an app as for a program of the computer
static void tried(const char* what, const char* ip, uint16_t port, int32_t family) {
    socklen_t n; struct sockaddr_storage a = address(ip, port, &n); int32_t so = -1; socklen_t m = sizeof(so);
    int32_t s = socket(family, SOCK_STREAM | SOCK_NONBLOCK, 0), r = connect(s, (void*)&a, n); printf("%s: tcp %s", what, r ? strerror(errno) : "reached");
    struct pollfd p = {s, POLLOUT, 0}; poll(&p, 1, 1000); getsockopt(s, SOL_SOCKET, SO_ERROR, &so, &m); printf(", events %x, then %s", p.revents, strerror(so));
    r = connect(s, (void*)&a, n); printf(", again %s", r ? strerror(errno) : "reached"); poll(&p, 1, 1000); getsockopt(s, SOL_SOCKET, SO_ERROR, &so, &m);
    const int32_t l = port ? listens("::", port, SOCK_STREAM) : -1; r = connect(s, (void*)&a, n); printf(", with a server %s", r ? strerror(errno) : "reached"); poll(&p, 1, 1000); getsockopt(s, SOL_SOCKET, SO_ERROR, &so, &m);
    printf(", then %s\n", strerror(so)); close(s); if (l >= 0) close(l);
    s = socket(family, SOCK_DGRAM | SOCK_NONBLOCK, 0); r = connect(s, (void*)&a, n); printf("%s: udp %s", what, r ? strerror(errno) : "connected");
    r = send(s, "x", 1, 0); printf(", sent %s", r < 0 ? strerror(errno) : "well"); r = send(s, "x", 1, 0); printf(", again %s", r < 0 ? strerror(errno) : "well"); close(s);
    s = socket(family, SOCK_DGRAM, 0); r = sendto(s, "x", 1, 0, (void*)&a, n); printf(", to it %s\n", r < 0 ? strerror(errno) : "well"); close(s);
}
static void nobody(void) {
    tried("IPv4", "127.0.0.1", 7999, AF_INET); tried("another of 127", "127.0.0.9", 7999, AF_INET); tried("all", "0.0.0.0", 7999, AF_INET); tried("IPv6", "::1", 7999, AF_INET6);
    tried("IPv4 in IPv6", "::ffff:127.0.0.1", 7999, AF_INET6); tried("port 0", "127.0.0.1", 0, AF_INET); tried("IPv6 on IPv4", "::1", 7999, AF_INET); tried("IPv4 on IPv6", "127.0.0.1", 7999, AF_INET6);
    fflush(stdout);
}
static void udp1(void) {
    line("udp c 127.0.0.1 999", udp("127.0.0.1", 999, 'c')); line("udp t 127.0.0.1 999", udp("127.0.0.1", 999, 't'));
    socklen_t n; struct sockaddr_storage a = address("127.0.0.1", 7001, &n); const int32_t s = socket(AF_INET, SOCK_STREAM | SOCK_NONBLOCK, 0), r = connect(s, (void*)&a, n), e = errno;
    struct pollfd p = {s, POLLOUT, 0}; poll(&p, 1, 1000); int32_t so = -1; n = sizeof(so); getsockopt(s, SOL_SOCKET, SO_ERROR, &so, &n); printf("does not wait: %s, then %s\n", r ? strerror(e) : "reached", strerror(so)); fflush(stdout);
}
// For 4 s connections to a port where a service of the computer comes and goes
static void comes(void) {
    socklen_t n; struct sockaddr_storage a = address("127.0.0.1", 7998, &n); int32_t tries = 0, in = 0;
    for (const double end = now() + 4e6; now() < end; tries++) { const int32_t s = socket(AF_INET, SOCK_STREAM, 0); in += connect(s, (void*)&a, n) == 0; close(s); }
    printf("tried: %s\nreached: %d\n", tries > 1000 ? "often" : "seldom", in); fflush(stdout);
}

// Another thread changes the address, or the socket that a number means, while the call is on its way
static volatile struct sockaddr_in flips; static volatile int32_t stop; static int32_t number, inet_socket, unix_socket;
static void* flip(void* x) { while (!stop) { flips.sin_port = htons(7101); flips.sin_port = htons(7001); } return x; }
static void* swap(void* x) { while (!stop) { dup2(unix_socket, number); dup2(inet_socket, number); } return x; }
static int32_t at_the_service(int32_t s) { struct sockaddr_in p; socklen_t n = sizeof(p); return getpeername(s, (void*)&p, &n) == 0 && p.sin_family == AF_INET && ntohs(p.sin_port) == 7001; }
static void races(void) {
    pthread_t t; int32_t in = 0, other = 0; socklen_t n; struct sockaddr_storage a = address("127.0.0.1", 7001, &n);
    memcpy((void*)&flips, &a, sizeof(flips)); pthread_create(&t, NULL, flip, NULL);
    for (int32_t i = 0; i < 20000; i++) { const int32_t s = socket(AF_INET, SOCK_STREAM, 0); other += connect(s, (void*)&flips, sizeof(flips)) == 0; in += at_the_service(s); close(s); }
    stop = 1; pthread_join(t, NULL); stop = 0;
    printf("race of the address: %d\nrace of the address, the other app: %d\n", in, other);
    unix_socket = socket(AF_UNIX, SOCK_STREAM, 0); number = dup(unix_socket); inet_socket = socket(AF_INET, SOCK_STREAM, 0); in = 0;
    pthread_create(&t, NULL, swap, NULL);
    for (int32_t i = 0; i < 100000 && !in; i++) { connect(number, (void*)&a, n); in = at_the_service(inet_socket); }
    stop = 1; pthread_join(t, NULL);
    printf("race of the number: %d\n", in); fflush(stdout);
}

static void nothing(int32_t s) { (void)s; }
static void* closes(void* s) { usleep(300000); shutdown(*(int32_t*)s, SHUT_RDWR); return NULL; }
static void waits(void) {   // 192.0.2.66 never answers
    socklen_t n; struct sockaddr_storage a = address("192.0.2.66", 1, &n);
    int32_t s = socket(AF_INET, SOCK_STREAM, 0); const struct timeval half = {0, 500000}; setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &half, sizeof(half));
    double t = now(); int32_t r = connect(s, (void*)&a, n); printf("connect with a limit: %s after %.1f s\n", r ? strerror(errno) : "reached", (now() - t) / 1e6); close(s);
    struct sigaction act = {.sa_handler = nothing}; sigaction(SIGALRM, &act, NULL); s = socket(AF_INET, SOCK_STREAM, 0);
    const struct itimerval it = {{0, 0}, {0, 300000}}; setitimer(ITIMER_REAL, &it, NULL);
    t = now(); r = connect(s, (void*)&a, n); printf("connect and a signal: %s after %.1f s\n", r ? strerror(errno) : "reached", (now() - t) / 1e6); close(s);
    s = socket(AF_INET, SOCK_STREAM, 0); pthread_t c; pthread_create(&c, NULL, closes, &s);
    t = now(); r = connect(s, (void*)&a, n); printf("connect and shutdown: %s after %.1f s\n", r ? "ended" : "reached", (now() - t) / 1e6); pthread_join(c, NULL); close(s);
    s = listens("127.0.0.1", 7202, SOCK_STREAM); pthread_create(&c, NULL, closes, &s);
    t = now(); r = accept(s, NULL, NULL); printf("accept and shutdown: %s after %.1f s\n", r < 0 ? "ended" : "accepted", (now() - t) / 1e6); pthread_join(c, NULL); close(s);
    s = socket(AF_INET, SOCK_STREAM | SOCK_NONBLOCK, 0); a = address("192.0.2.9", 7010, &n); r = connect(s, (void*)&a, n); const int32_t e = errno;
    struct pollfd p = {s, POLLOUT, 0}; poll(&p, 1, 2000); int32_t so = -1; n = sizeof(so); getsockopt(s, SOL_SOCKET, SO_ERROR, &so, &n);
    printf("connect that does not wait: %s, then %d\n", r ? strerror(e) : "reached", so); fflush(stdout);
    // signals all the time, which start calls anew
    act.sa_flags = SA_RESTART; sigaction(SIGALRM, &act, NULL); const struct itimerval often = {{0, 300}, {0, 300}}; setitimer(ITIMER_REAL, &often, NULL);
    int32_t bad = 0; for (int32_t i = 0; i < 10000; i++) { s = tcp("127.0.0.1", 7101); if (s < 0) { if (!bad++) perror("under signals"); } else close(s); }
    const struct itimerval off = {0}; setitimer(ITIMER_REAL, &off, NULL); printf("connections under signals that failed: %d\n", bad); fflush(stdout);
}

static void* one_of(void* bad) { const int32_t s = tcp("192.0.2.9", 7010); char b = 'x'; if (s < 0 || write(s, &b, 1) != 1 || read(s, &b, 1) != 1) __atomic_add_fetch((int32_t*)bad, 1, __ATOMIC_RELAXED); usleep(200000); if (s >= 0) close(s); return NULL; }
static void many(void) {
    pthread_t t[200]; int32_t bad = 0; const double from = now();
    for (int32_t i = 0; i < 200; i++) pthread_create(&t[i], NULL, one_of, &bad);
    for (int32_t i = 0; i < 200; i++) pthread_join(t[i], NULL);
    printf("200 connections that failed: %d (%.0f ms)\n", bad, (now() - from) / 1e3);
}

static void group(const char* what, const char* ip, uint16_t port, int32_t join) {   // a question to a group; join: the answer comes to the group
    socklen_t n; struct sockaddr_storage a = address(ip, port, &n); const int32_t s = join ? listens("0.0.0.0", port, SOCK_DGRAM) : socket(AF_INET, SOCK_DGRAM, 0);
    struct ip_mreqn m = {.imr_multiaddr = ((struct sockaddr_in*)&a)->sin_addr}; inet_pton(AF_INET, "192.0.2.1", &m.imr_address);
    setsockopt(s, IPPROTO_IP, IP_MULTICAST_IF, &m, sizeof(m)); if (join && setsockopt(s, IPPROTO_IP, IP_ADD_MEMBERSHIP, &m, sizeof(m)) != 0) perror("group");
    const struct timeval t = {2, 0}; setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &t, sizeof(t)); char b[64] = ""; struct sockaddr_in from; n = sizeof(from);
    int32_t r = sendto(s, "ask", 3, 0, (void*)&a, sizeof(from)) < 0;
    while (!r && !(r = recvfrom(s, b, sizeof(b), 0, (void*)&from, &n) < 0) && b[0] != '!') { }
    line(what, r);
}

// As a QUIC library does: one socket without a peer, sendmsg and sendmmsg with ECN, segments of one buffer (UDP_SEGMENT) and the address to send from. The service says of each
// datagram its size, its ECN and where it came from; it is asked by a second socket's question
static struct msghdr message(struct sockaddr_storage* to, socklen_t n, struct iovec* v, char* control) {
    return (struct msghdr){.msg_name = to, .msg_namelen = n, .msg_iov = v, .msg_iovlen = 1, .msg_control = control};
}
static void with(struct msghdr* m, int32_t level, int32_t type, const void* value, size_t size) {
    struct cmsghdr h = {.cmsg_len = CMSG_LEN(size), .cmsg_level = level, .cmsg_type = type}; char* at = (char*)m->msg_control + m->msg_controllen;
    memset(at, 0, CMSG_SPACE(size)); memcpy(at, &h, sizeof(h)); memcpy(at + CMSG_LEN(0), value, size); m->msg_controllen += CMSG_SPACE(size);
}
static void heard(const char* what) {
    char b[256] = ""; const int32_t s = socket(AF_INET, SOCK_DGRAM, 0); const struct timeval t = {2, 0}; setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &t, sizeof(t));
    socklen_t n; struct sockaddr_storage to = address("192.0.2.9", 7013, &n); usleep(100000);
    if (sendto(s, "?", 1, 0, (void*)&to, n) != 1 || recv(s, b, sizeof(b) - 1, 0) < 0) perror("heard");
    printf("%s: %s\n", what, b); fflush(stdout); close(s);
}
static void quic(void) {
    static char data[65000]; char control[256] __attribute__((aligned(8))); socklen_t n; struct sockaddr_storage to = address("192.0.2.9", 7012, &n), six = address("2001:db8::9", 7012, &n);
    const int32_t s = socket(AF_INET, SOCK_DGRAM, 0), s6 = socket(AF_INET6, SOCK_DGRAM, 0), ecn = 1; const uint16_t size = 1200; struct iovec v = {data, 1200};
    struct msghdr m = message(&to, sizeof(struct sockaddr_in), &v, control);
    with(&m, IPPROTO_IP, IP_TOS, &ecn, sizeof(ecn)); line("quic: ECN", appnet_sendmsg(s, &m, 0) != 1200); heard("... heard");
    v.iov_len = 12500; with(&m, IPPROTO_UDP, UDP_SEGMENT, &size, sizeof(size)); line("quic: segments", appnet_sendmsg(s, &m, 0) != 12500); heard("... heard");
    v.iov_len = 100; m = message(&to, sizeof(struct sockaddr_in), &v, control); struct in_pktinfo from = {0}; inet_pton(AF_INET, "192.0.2.2", &from.ipi_spec_dst);
    with(&m, IPPROTO_IP, IP_PKTINFO, &from, sizeof(from)); line("quic: from another address", appnet_sendmsg(s, &m, 0) != 100); heard("... heard");
    m = message(&six, sizeof(struct sockaddr_in6), &v, control); with(&m, IPPROTO_IPV6, IPV6_TCLASS, &ecn, sizeof(ecn)); line("quic: IPv6, ECN", appnet_sendmsg(s6, &m, 0) != 100); heard("... heard");
    struct iovec two[2] = {{data, 60}, {data + 60, 40}}; m = message(&to, sizeof(struct sockaddr_in), two, control); m.msg_iovlen = 2; line("quic: two pieces", appnet_sendmsg(s, &m, 0) != 100); heard("... heard");
    struct mmsghdr many[17]; for (int32_t i = 0; i < 17; i++) many[i] = (struct mmsghdr){.msg_hdr = message(&to, sizeof(struct sockaddr_in), &v, control)};
    int32_t r = appnet_sendmmsg(s, many, 16, 0); printf("quic: 16 at once: %d, the last of %u\n", r, many[15].msg_len); heard("... heard");
    struct sockaddr_storage service = address("127.0.0.1", 7001, &n); many[2].msg_hdr.msg_name = &service; r = appnet_sendmmsg(s, many, 4, 0); printf("quic: the third to a service of the computer: %d\n", r); heard("... heard");
    r = appnet_sendmmsg(s, many + 2, 2, 0); printf("quic: the first to one: %d %s\n", r, strerror(errno));
    r = appnet_sendmsg(s, NULL, 0) < 0 ? errno : 0; printf("quic: no message: %s\n", strerror(r));
    m = message(&to, sizeof(struct sockaddr_in), &v, control); v.iov_len = 1 << 20; r = appnet_sendmsg(s, &m, 0) < 0 ? errno : 0; printf("quic: too long: %s\n", strerror(r));
    // more than fits: a socket that waits for room loses none on the way out
    const int32_t small = 1; setsockopt(s, SOL_SOCKET, SO_SNDBUF, &small, sizeof(small)); v.iov_len = 1000; int32_t bad = 0; const double t = now();
    for (int32_t i = 0; i < 20000; i++) bad += appnet_sendmsg(s, &m, 0) != 1000; printf("quic: 20000 with little room, that failed: %d (%.1f us each)\n", bad, (now() - t) / 20000); fflush(stdout);
}

static void speed(const char* ip) {
    const double t0 = now(); for (int32_t i = 0; i < 5000; i++) close(socket(AF_INET, SOCK_STREAM, 0)); const double a = (now() - t0) / 5000;
    double c = 0, l = 0, t; for (int32_t i = 0; i < 1000; i++) { t = now(); int32_t s = tcp("127.0.0.1", 7101); c += now() - t; close(s); t = now(); s = tcp(ip, 7010); l += now() - t; close(s); }
    socklen_t n; struct sockaddr_storage to = address(ip, 9, &n); const int32_t u = socket(AF_INET, SOCK_DGRAM, 0); t = now(); for (int32_t i = 0; i < 5000; i++) sendto(u, "x", 1, 0, (void*)&to, n); const double d = (now() - t) / 5000;
    const int32_t s = tcp(ip, 7011); static char b[1 << 17]; double bytes = 0; t = now(); while (now() - t < 2e6) { const ssize_t w = write(s, b, sizeof(b)); if (w <= 0) break; bytes += w; }
    printf("socket %.1f us, connect: localhost %.1f us, LAN %.1f us, sendto %.1f us, TCP %.1f Gbit/s\n", a, c / 1000, l / 1000, d, bytes * 8 / (now() - t) / 1e3); fflush(stdout);
}

static void server(void) {
    int32_t t = listens("127.0.0.1", 7101, SOCK_STREAM), u = listens("127.0.0.1", 7101, SOCK_DGRAM); char b[64]; puts("serves"); fflush(stdout);
    for (;;) {
        struct pollfd f[2] = {{t, POLLIN, 0}, {u, POLLIN, 0}}; poll(f, 2, -1); struct sockaddr_storage w; socklen_t n = sizeof(w);
        if (f[0].revents) { const int32_t c = accept(t, NULL, NULL); if (c >= 0) close(c); }
        if (f[1].revents && recvfrom(u, b, sizeof(b), 0, (void*)&w, &n) > 0) sendto(u, "y", 1, 0, (void*)&w, n);
    }
}

// the program ends meanwhile: no socket any more, but what is connected goes on
static void end(void) {
    char b = 'x'; const int32_t s = tcp("192.0.2.9", 7010); puts("connected"); fflush(stdout); if (read(0, &b, 1) != 1) exit(1);
    line("a socket without the program", socket(AF_INET, SOCK_STREAM, 0) < 0); line("a connection from before", write(s, &b, 1) != 1 || read(s, &b, 1) != 1);
    const int32_t x = socket(AF_UNIX, SOCK_STREAM, 0); line("a Unix socket", x < 0);
}
// a network that comes while the app runs: a VPN's interface
static void later(void) {
    char b; int32_t s; puts("waits"); fflush(stdout); if (read(0, &b, 1) != 1) exit(1);
    s = tcp("198.51.100.1", 7002); line("with the interface", s < 0); struct sockaddr_in a; socklen_t n = sizeof(a); char ip[64];
    s = socket(AF_INET, SOCK_DGRAM, 0); struct sockaddr_storage to = address("203.0.113.5", 9, &n); connect(s, (void*)&to, n); n = sizeof(a); getsockname(s, (void*)&a, &n); printf("address towards the internet: %s\n", inet_ntop(AF_INET, &a.sin_addr, ip, sizeof(ip))); fflush(stdout);
}

// as DownloadManager's: a socket, named as an app's by whoever made it (the test), then connected
static void download(void) {
    char b; const int32_t s = socket(AF_INET, SOCK_STREAM, 0); uint64_t cookie; socklen_t n = sizeof(cookie); getsockopt(s, SOL_SOCKET, SO_COOKIE, &cookie, &n);
    printf("socket %llu\n", (unsigned long long)cookie); fflush(stdout); if (read(0, &b, 1) != 1) exit(1);
    struct sockaddr_storage a = address("127.0.0.1", 7001, &n); line("download", connect(s, (void*)&a, n));
}

int main(int c, char** v) {
    if (c < 3) return 2;
    const char* const door = v[1]; const char* what = v[2];
    if (strcmp(door, "-") != 0 && getenv("IN") == NULL) {   // as bwrap: a program started in the user namespace, whose memory then belongs to that
        char m[32]; const int32_t id = getuid(); if (unshare(CLONE_NEWUSER) != 0) { perror("a user namespace"); return 1; }
        const int32_t f = open("/proc/self/uid_map", O_WRONLY); if (write(f, m, snprintf(m, sizeof(m), "0 %d 1", id)) < 0) { perror("uid_map"); return 1; }
        close(f); setenv("IN", "1", 1); execv("/proc/self/exe", v); return 1;
    }
    if (getenv("IN") != NULL) {
        struct ifreq lo = {.ifr_name = "lo", .ifr_flags = IFF_UP}; char none[1] = "";
        if (unshare(CLONE_NEWNET) != 0) { perror("a network namespace"); return 1; }
        const int32_t s = socket(AF_INET, SOCK_DGRAM, 0); if (ioctl(s, SIOCSIFFLAGS, &lo) != 0) perror("lo"); close(s);
        const int32_t served = getenv("WITHOUT_LANDLOCK") == NULL, view = served ? seal_sys_view(none, -1, -1, NULL, NULL, 1) : 1;
        if (view < 0) { perror("Landlock"); return 1; }
        const char* failed = appnet_give(door); if (failed != NULL) { printf("%s: %s\n", failed, strerror(errno)); return 3; }
        prctl(PR_SET_DUMPABLE, 0, 0, 0, 0);
    }
    if (!strcmp(what, "rules")) rules(); else if (!strcmp(what, "nobody")) nobody(); else if (!strcmp(what, "comes")) comes(); else if (!strcmp(what, "udp1")) udp1(); else if (!strcmp(what, "races")) races(); else if (!strcmp(what, "waits")) waits(); else if (!strcmp(what, "many")) many();
    else if (!strcmp(what, "server")) server(); else if (!strcmp(what, "end")) end(); else if (!strcmp(what, "later")) later(); else if (!strcmp(what, "speed")) speed("192.0.2.9");
    else if (!strcmp(what, "groups")) { group("mDNS, answered to the group", "224.0.0.251", 5353, 1); group("SSDP, answered to the asker", "239.255.255.250", 1900, 0); }
    else if (!strcmp(what, "quic")) quic(); else if (!strcmp(what, "download")) download(); else if (!strcmp(what, "nothing")) puts("lives"); else return 2;
    return 0;
}

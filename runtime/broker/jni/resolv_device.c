// ahl_resolv NETDIR: hosts AOSP's DnsResolver module (APEX com.android.resolv, libnetd_resolv.so, unchanged) as netd does on a device
// (system/netd/server/main.cpp: initDnsResolver); started by the broker as a native service (data/ahl_resolv.rc). netd itself is not
// run: it programs routing, firewall and BPF, which belong to the desktop's NetworkManager. What the module asks of netd here:
//   dnsproxyd socket (init's, made by ahl_init_sockets), get_network_context without fwmarks: NETID_UNSET goes to the default
//     network, whose netId the broker writes as NETDIR/networks first line "default NETID" (ahl.StandIns.Netd); sockets stay unmarked
//   check_calling_permission: system uids (below the first app uid) hold NETWORK_STACK & co, apps do not
//   tagSocket: no traffic accounting; evaluate_domain_name: a uid may use the network
// An app sandbox's dnsproxyd is the broker's (RpcLoader.cpp serveDns), which refuses isolated processes, unknown in this pid
// namespace. It hands the others' connections on here (socket dnsrelay), each relayed to the module's own dnsproxyd.
// And netd's fwmark server (netd.rc "socket fwmarkd"), to which bionic's netd client sends sockets bound to a network.
// Without fwmarks a socket of a network is bound to its interface (SO_BINDTOIFINDEX; NETDIR/networks "NETID IFINDEX ..."), which an app may do
// itself, so the server grants nothing more. A stream socket is bound when it connects (ON_CONNECT) and not to an address of this
// machine (on Android those use the local table first); until then it may move to another network (choice kept by socket cookie).
// Datagram sockets are bound at once. NAMED DEVIATION: a bound socket cannot be rebound or unbound (the kernel wants CAP_NET_RAW)
// and reaches only addresses over its network. VpnService.protect fails (EPERM), as for an app that is no VPN on Android: nothing here
// takes a socket past the desktop's VPN. The other commands (reports, tags) answer 0; a tag's uid goes to rust/appnet (socket_of).
#define _GNU_SOURCE
#include <android/binder_ibinder.h>
#include <android/log.h>
#include <dlfcn.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <errno.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <poll.h>
#include <pthread.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <sys/un.h>
#include <unistd.h>

#define TAG "ahl_resolv"
#define NETID_UNSET 0u
#define MARK_UNSET 0u
#define FIRST_APPLICATION_UID 10000u

// packages/modules/DnsResolver/include/netd_resolv/resolv.h (the members; initializers and the non-virtual toString do not change the layout)
struct android_net_context {
    uint32_t app_netid;
    uint32_t app_mark;
    uint32_t dns_netid;
    uint32_t dns_mark;
    uid_t uid;
    uint32_t flags;
    pid_t pid;
};
struct ResolverNetdCallbacks {
    bool (*check_calling_permission)(const char* permission);
    void (*get_network_context)(uint32_t netid, uid_t uid, struct android_net_context* netcontext);
    void (*log)(const char* msg);
    int (*tagSocket)(int sockFd, uint32_t tag, uid_t uid, pid_t pid);
    bool (*evaluate_domain_name)(const struct android_net_context* netcontext, const char* host);   // a C++ reference
};

static char networks[256];

// "default NETID" of NETDIR/networks, else NETID_UNSET (no default network)
static uint32_t default_netid(void) {
    FILE* f = fopen(networks, "re");
    if (f == NULL) return NETID_UNSET;
    uint32_t id = NETID_UNSET;
    char line[512];
    if (fgets(line, sizeof(line), f) != NULL && sscanf(line, "default %u", &id) != 1) id = NETID_UNSET;
    fclose(f);
    return id;
}

// "NETID IFINDEX ..." of NETDIR/networks: the network's interface, 0 if it has none here, -1 if there is no such network
static int32_t network_ifindex(uint32_t netid) {
    FILE* f = fopen(networks, "re");
    if (f == NULL) return -1;
    int32_t r = -1;
    char line[512];
    while (fgets(line, sizeof(line), f) != NULL) {
        uint32_t id, i;
        if (sscanf(line, "%u %u", &id, &i) == 2 && id == netid) { r = (int32_t)i; break; }
    }
    fclose(f);
    return r;
}

// system/netd/include/FwmarkCommand.h
enum { FWMARK_ON_CONNECT = 1, FWMARK_SELECT_NETWORK = 2, FWMARK_PROTECT_FROM_VPN = 3, FWMARK_TAG_SOCKET = 5 };
union fwmark_address { struct sockaddr s; struct sockaddr_in sin; struct sockaddr_in6 sin6; };   // connect()'s; family 0: none
struct fwmark_command { int32_t cmd; uint32_t netid; uint32_t uid; uint32_t tag; union fwmark_address addr; };

// stream sockets of a network not connected yet, by cookie (SO_COOKIE): bound when they connect. A ring: the oldest choice of a never-connected socket goes first
#define CHOSEN 4096
static struct { uint64_t cookie; uint32_t netid; } chosen[CHOSEN];
static uint32_t chosen_next;
static pthread_mutex_t chosen_lock = PTHREAD_MUTEX_INITIALIZER;

static void choose(uint64_t cookie, uint32_t netid) {
    pthread_mutex_lock(&chosen_lock);
    uint32_t i = 0;
    while (i < CHOSEN && chosen[i].cookie != cookie) i++;
    if (i == CHOSEN && netid != NETID_UNSET) { i = chosen_next; chosen_next = (chosen_next + 1) % CHOSEN; }
    if (i < CHOSEN) { chosen[i].cookie = netid != NETID_UNSET ? cookie : 0; chosen[i].netid = netid; }
    pthread_mutex_unlock(&chosen_lock);
}

static uint32_t taken(uint64_t cookie) {   // the socket's network, and its entry gone
    uint32_t r = NETID_UNSET;
    pthread_mutex_lock(&chosen_lock);
    for (uint32_t i = 0; i < CHOSEN; i++) if (chosen[i].cookie == cookie) { r = chosen[i].netid; chosen[i].cookie = 0; break; }
    pthread_mutex_unlock(&chosen_lock);
    return r;
}

static bool local_address(const union fwmark_address* c) {
    const int32_t f = c->s.sa_family;
    if (f == AF_INET && (ntohl(c->sin.sin_addr.s_addr) >> 24) == 127) return true;
    if (f == AF_INET6 && (IN6_IS_ADDR_LOOPBACK(&c->sin6.sin6_addr)
            || (IN6_IS_ADDR_V4MAPPED(&c->sin6.sin6_addr) && c->sin6.sin6_addr.s6_addr[12] == 127))) return true;
    if (f != AF_INET && f != AF_INET6) return false;
    const int t = socket(f, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    if (t < 0) return false;
    struct sockaddr_in6 a;
    memcpy(&a, c, f == AF_INET ? sizeof(struct sockaddr_in) : sizeof(struct sockaddr_in6));
    if (f == AF_INET) ((struct sockaddr_in*)&a)->sin_port = 0; else a.sin6_port = 0;
    const bool r = bind(t, (struct sockaddr*)&a, f == AF_INET ? sizeof(struct sockaddr_in) : sizeof(struct sockaddr_in6)) == 0;
    close(t);
    return r;
}

static int32_t bind_network(int fd, uint32_t netid) {
    const int32_t ifindex = network_ifindex(netid);
    if (ifindex < 0) return -ENONET;   // netd: an unknown network
    if (ifindex == 0) return 0;        // a network with no interface in this namespace
    int32_t now = 0;
    socklen_t len = sizeof(now);
    if (getsockopt(fd, SOL_SOCKET, SO_BINDTOIFINDEX, &now, &len) == 0 && now == ifindex) return 0;
    return setsockopt(fd, SOL_SOCKET, SO_BINDTOIFINDEX, &ifindex, sizeof(ifindex)) == 0 ? 0 : -errno;
}

static int32_t select_network(int fd, uint32_t netid) {
    struct stat st;
    int32_t domain = 0, type = 0;
    uint64_t cookie = 0;
    socklen_t len = sizeof(domain), tlen = sizeof(type), clen = sizeof(cookie);
    if (fstat(fd, &st) != 0 || !S_ISSOCK(st.st_mode) || getsockopt(fd, SOL_SOCKET, SO_DOMAIN, &domain, &len) != 0
            || getsockopt(fd, SOL_SOCKET, SO_TYPE, &type, &tlen) != 0) return -EBADF;
    if (domain != AF_INET && domain != AF_INET6) return 0;   // netd's client sends only these (FwmarkCommand::isSupportedFamily)
    if (netid != NETID_UNSET && network_ifindex(netid) < 0) return -ENONET;
    struct sockaddr_storage peer;
    socklen_t plen = sizeof(peer);
    if (type == SOCK_STREAM && getsockopt(fd, SOL_SOCKET, SO_COOKIE, &cookie, &clen) == 0
            && getpeername(fd, (struct sockaddr*)&peer, &plen) != 0) {   // not connected: bound when it connects
        choose(cookie, netid);
        return 0;
    }
    if (netid == NETID_UNSET) {   // unbinding: only what is not bound already (CAP_NET_RAW)
        int32_t now = 0;
        len = sizeof(now);
        return getsockopt(fd, SOL_SOCKET, SO_BINDTOIFINDEX, &now, &len) == 0 && now == 0 ? 0 : -EPERM;
    }
    return bind_network(fd, netid);
}

static int32_t on_connect(int fd, const union fwmark_address* c) {
    uint64_t cookie = 0;
    socklen_t clen = sizeof(cookie);
    if (getsockopt(fd, SOL_SOCKET, SO_COOKIE, &cookie, &clen) != 0) return 0;
    const uint32_t netid = taken(cookie);
    if (netid == NETID_UNSET || local_address(c)) return 0;
    return bind_network(fd, netid);
}

// The app a socket is for (TrafficStats.setThreadStatsUid: DownloadManager's are for the app that asked), where the program that connects the apps' sockets runs (rust/appnet,
// SOCKET_OF): it lets the socket reach what that app may. Said before the client goes on, so before it connects. Whose word counts is the program's to know: the shared
// sandbox' of the system's packages, as netd takes another's uid only from who has UPDATE_DEVICE_STATS
static void socket_of(int fd, uint32_t uid) {
    const struct sockaddr_un a = {.sun_family = AF_UNIX, .sun_path = "/dev/socket/appnet/sock"};
    const struct timeval limit = {.tv_sec = 2};
    uint64_t cookie = 0;
    socklen_t n = sizeof(cookie);
    if (uid == UINT32_MAX || getsockopt(fd, SOL_SOCKET, SO_COOKIE, &cookie, &n) != 0) return;
    const int s = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
    char m[13] = "s", k;
    memcpy(m + 1, &cookie, sizeof(cookie)); memcpy(m + 9, &uid, sizeof(uid));
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &limit, sizeof(limit));
    if (connect(s, (const struct sockaddr*)&a, sizeof(a)) == 0 ? send(s, m, sizeof(m), MSG_NOSIGNAL) != sizeof(m) || recv(s, &k, 1, 0) != 1 : errno != ENOENT)
        __android_log_print(ANDROID_LOG_WARN, TAG, "a socket's app: %s", strerror(errno));   // (it then reaches what an app without a choice does)
    if (s >= 0) close(s);
}

// one client's command (and its socket), the answer an int32 as FwmarkServer's
static void* fwmark_client(void* arg) {
    const int c = (int)(intptr_t)arg;
    const struct timeval wait = {.tv_sec = 5};   // netd's client sends its command with the connection
    setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof(wait));
    struct fwmark_command cmd;
    struct iovec iov = {&cmd, sizeof(cmd)};
    union { struct cmsghdr h; char b[CMSG_SPACE(sizeof(int))]; } cm;
    struct msghdr m = {.msg_iov = &iov, .msg_iovlen = 1, .msg_control = cm.b, .msg_controllen = sizeof(cm.b)};
    int fd = -1;
    int32_t error = -EBADMSG;
    const ssize_t n = recvmsg(c, &m, MSG_CMSG_CLOEXEC);
    for (struct cmsghdr* h = n > 0 ? CMSG_FIRSTHDR(&m) : NULL; h != NULL; h = CMSG_NXTHDR(&m, h))
        if (h->cmsg_level == SOL_SOCKET && h->cmsg_type == SCM_RIGHTS && h->cmsg_len >= CMSG_LEN(sizeof(int))) {
            int more;   // the room of one takes two (its alignment)
            memcpy(&fd, CMSG_DATA(h), sizeof(int));
            if (h->cmsg_len >= CMSG_LEN(2 * sizeof(int))) { memcpy(&more, CMSG_DATA(h) + sizeof(int), sizeof(int)); close(more); }
        }
    if (n > 0 && (n != (ssize_t)sizeof(cmd) || (m.msg_flags & MSG_TRUNC))) __android_log_print(ANDROID_LOG_ERROR, TAG, "fwmarkd: a command of %zd bytes, not %zu", n, sizeof(cmd));
    else if (n > 0) {
        if (cmd.cmd == FWMARK_SELECT_NETWORK) error = fd < 0 ? -EBADF : select_network(fd, cmd.netid);
        else if (cmd.cmd == FWMARK_ON_CONNECT) error = fd < 0 ? 0 : on_connect(fd, &cmd.addr);
        else {
            if (cmd.cmd == FWMARK_TAG_SOCKET && fd >= 0) socket_of(fd, cmd.uid);
            error = cmd.cmd == FWMARK_PROTECT_FROM_VPN ? -EPERM : 0;
        }
    }
    if (fd >= 0) close(fd);
    (void)!send(c, &error, sizeof(error), MSG_NOSIGNAL);   // (the client may be gone)
    close(c);
    return NULL;
}

static void* fwmark_server(void* arg) {
    const int s = (int)(intptr_t)arg;
    if (listen(s, 64) != 0) { __android_log_print(ANDROID_LOG_ERROR, TAG, "fwmarkd: listen: %s", strerror(errno)); return NULL; }
    int32_t failed = 0;   // the last error, logged once
    for (;;) {
        const int c = accept4(s, NULL, NULL, SOCK_CLOEXEC);
        if (c < 0) {
            if (errno == EINTR || errno == ECONNABORTED) continue;
            const int32_t e = errno;
            if (e != failed) __android_log_print(ANDROID_LOG_ERROR, TAG, "fwmarkd: %s", strerror(e));
            failed = e;
            usleep(10000);   // no descriptor free: until a client's connection ends
            continue;
        }
        failed = 0;
        pthread_t t;
        if (pthread_create(&t, NULL, fwmark_client, (void*)(intptr_t)c) == 0) pthread_detach(t); else close(c);
    }
}

// the app connections relayed to the module, by uid: as many for one uid as the module takes queries of it (MAX_QUERIES_PER_UID)
#define RELAYS 2048
#define RELAYS_PER_UID 256
struct relay { bool used; uint32_t uid; int32_t app; };
static struct relay relays[RELAYS];
static pthread_mutex_t relays_lock = PTHREAD_MUTEX_INITIALIZER;
static struct sockaddr_un module_address;   // the module's dnsproxyd

static struct relay* relay_of(uint32_t uid) {
    struct relay* r = NULL;
    uint32_t n = 0;
    pthread_mutex_lock(&relays_lock);
    for (uint32_t i = 0; i < RELAYS; i++) {
        if (!relays[i].used) r = &relays[i];
        else if (relays[i].uid == uid) n++;
    }
    if (n >= RELAYS_PER_UID) r = NULL;
    if (r != NULL) { r->used = true; r->uid = uid; }
    pthread_mutex_unlock(&relays_lock);
    return r;
}

static void relay_free(struct relay* r) {
    pthread_mutex_lock(&relays_lock);
    r->used = false;
    pthread_mutex_unlock(&relays_lock);
}

// what comes on one of the two goes to the other; false: no more comes, or the other is closed
static bool relay_some(int32_t from, int32_t to) {
    char b[4096];
    const ssize_t n = TEMP_FAILURE_RETRY(recv(from, b, sizeof(b), 0));
    for (ssize_t at = 0; at < n; ) {
        const ssize_t w = TEMP_FAILURE_RETRY(send(to, b + at, (size_t)(n - at), MSG_NOSIGNAL));
        if (w <= 0) return false;
        at += w;
    }
    return n > 0;
}

static void* dns_relay(void* arg) {
    struct relay* r = arg;
    const int32_t m = socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0);
    if (m >= 0 && connect(m, (const struct sockaddr*)&module_address, sizeof(module_address)) == 0) {
        struct pollfd p[2] = {{.fd = r->app, .events = POLLIN}, {.fd = m, .events = POLLIN}};
        while (TEMP_FAILURE_RETRY(poll(p, 2, -1)) > 0) {
            if (p[1].revents != 0 && !relay_some(m, r->app)) break;
            if (p[0].revents == 0) continue;
            if (p[0].events == 0) break;   // the app's end is closed
            // the app has asked all it wants (resNetworkSend's shutdown) and still waits for the answer
            if (!relay_some(r->app, m)) { shutdown(m, SHUT_WR); p[0].events = 0; }
        }
    } else __android_log_print(ANDROID_LOG_ERROR, TAG, "dnsrelay: %s", strerror(errno));
    if (m >= 0) close(m);
    close(r->app);
    relay_free(r);
    return NULL;
}

// the broker's messages: a uid and its connection
static void* dns_server(void* arg) {
    const int32_t s = (int32_t)(intptr_t)arg;
    if (listen(s, 4) != 0) { __android_log_print(ANDROID_LOG_ERROR, TAG, "dnsrelay: listen: %s", strerror(errno)); return NULL; }
    for (;;) {
        const int32_t broker = accept4(s, NULL, NULL, SOCK_CLOEXEC);
        if (broker < 0) { usleep(10000); continue; }
        for (;;) {
            uint32_t uid;
            struct iovec v = {&uid, sizeof(uid)};
            union { struct cmsghdr h; char b[CMSG_SPACE(sizeof(int32_t))]; } cm;
            struct msghdr h = {.msg_iov = &v, .msg_iovlen = 1, .msg_control = cm.b, .msg_controllen = sizeof(cm.b)};
            const ssize_t n = TEMP_FAILURE_RETRY(recvmsg(broker, &h, MSG_CMSG_CLOEXEC));
            if (n <= 0) break;
            const struct cmsghdr* c = CMSG_FIRSTHDR(&h);
            if (n != sizeof(uid) || c == NULL || c->cmsg_type != SCM_RIGHTS) continue;   // no descriptor was free: the app's connection closes
            int32_t app;
            memcpy(&app, CMSG_DATA(c), sizeof(app));
            struct relay* r = relay_of(uid);
            pthread_t t;
            if (r != NULL) r->app = app;
            if (r != NULL && pthread_create(&t, NULL, dns_relay, r) == 0) { pthread_detach(t); continue; }
            if (r != NULL) relay_free(r);
            close(app);
        }
        close(broker);
    }
}

static void get_network_context(uint32_t netid, uid_t uid, struct android_net_context* c) {
    const uint32_t id = netid != NETID_UNSET ? netid : default_netid();
    *c = (struct android_net_context){.app_netid = id, .app_mark = MARK_UNSET, .dns_netid = id, .dns_mark = MARK_UNSET,
                                      .uid = uid, .flags = 0, .pid = -1};
}

static bool check_calling_permission(const char* permission) {
    (void)permission;
    return (uint32_t)AIBinder_getCallingUid() < FIRST_APPLICATION_UID;
}

static void log_line(const char* msg) { __android_log_write(ANDROID_LOG_INFO, TAG, msg); }

static int tag_socket(int fd, uint32_t tag, uid_t uid, pid_t pid) {
    (void)fd; (void)tag; (void)uid; (void)pid;
    return 0;
}

static bool evaluate_domain_name(const struct android_net_context* c, const char* host) {
    (void)c; (void)host;
    return true;
}

int main(int argc, char** argv) {
    if (argc != 2) { fprintf(stderr, "usage: ahl_resolv NETDIR\n"); return 2; }
    snprintf(networks, sizeof(networks), "%s/networks", argv[1]);
    // the module's library through the linker namespace of the APEX
    void* lib = dlopen("libnetd_resolv.so", RTLD_NOW);
    bool (*init)(const struct ResolverNetdCallbacks*) = lib != NULL ? (bool (*)(const struct ResolverNetdCallbacks*))dlsym(lib, "resolv_init") : NULL;
    if (init == NULL) { __android_log_print(ANDROID_LOG_ERROR, TAG, "libnetd_resolv.so: %s", dlerror()); return 1; }
    const struct ResolverNetdCallbacks callbacks = {
        .check_calling_permission = check_calling_permission,
        .get_network_context = get_network_context,
        .log = log_line,
        .tagSocket = tag_socket,
        .evaluate_domain_name = evaluate_domain_name,
    };
    if (!init(&callbacks)) { __android_log_write(ANDROID_LOG_ERROR, TAG, "resolv_init failed"); return 1; }
    // init's socket of netd.rc's "socket fwmarkd" (ANDROID_SOCKET_fwmarkd)
    const char* fs = getenv("ANDROID_SOCKET_fwmarkd");
    pthread_t ft;
    if (fs != NULL && pthread_create(&ft, NULL, fwmark_server, (void*)(intptr_t)atoi(fs)) == 0) pthread_detach(ft);
    else __android_log_write(ANDROID_LOG_ERROR, TAG, "no fwmarkd socket");
    // the module's own socket, by the name it is bound to, and the broker's
    const char* ds = getenv("ANDROID_SOCKET_dnsproxyd");
    const char* rs = getenv("ANDROID_SOCKET_dnsrelay");
    socklen_t length = sizeof(module_address);
    if (ds != NULL && rs != NULL && getsockname(atoi(ds), (struct sockaddr*)&module_address, &length) == 0
            && pthread_create(&ft, NULL, dns_server, (void*)(intptr_t)atoi(rs)) == 0) pthread_detach(ft);
    else __android_log_write(ANDROID_LOG_ERROR, TAG, "no dnsrelay socket");
    __android_log_print(ANDROID_LOG_INFO, TAG, "DnsResolver up: dnsresolver, /dev/socket/dnsproxyd, /dev/socket/fwmarkd");
    // the module started the binder thread pool; this thread joins it as netd's main does (not in the NDK's stubs, so looked up)
    void (*join)(void) = (void (*)(void))dlsym(RTLD_DEFAULT, "ABinderProcess_joinThreadPool");
    if (join != NULL) join(); else pause();
    return 1;
}

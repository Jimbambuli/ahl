// ahl_resolv NETDIR: hosts AOSP's DnsResolver module (APEX com.android.resolv, libnetd_resolv.so, unchanged) as netd does on a device
// (system/netd/server/main.cpp: initDnsResolver); started by the broker as a native service (data/ahl_resolv.rc). netd itself is not
// run: it programs routing, firewall and BPF, which belong to the desktop's NetworkManager. What the module asks of netd here:
//   dnsproxyd socket (init's, made by ahl_init_sockets), get_network_context without fwmarks: NETID_UNSET goes to the default
//     network, whose netId the broker writes as NETDIR/networks first line "default NETID" (ahl.StandIns.Netd); sockets stay unmarked
//   check_calling_permission: system uids (below the first app uid) hold NETWORK_STACK & co, apps do not
//   tagSocket: no traffic accounting; evaluate_domain_name: a uid may use the network
// and netd's fwmark server (netd.rc "socket fwmarkd"), to which bionic's netd client sends sockets bound to a network.
// Without fwmarks a socket of a network is bound to its interface (SO_BINDTOIFINDEX; NETDIR/networks "NETID IFINDEX ..."), which an app may do
// itself, so the server grants nothing more. A stream socket is bound when it connects (ON_CONNECT) and not to an address of this
// machine (on Android those use the local table first); until then it may move to another network (choice kept by socket cookie).
// Datagram sockets are bound at once. NAMED DEVIATION: a bound socket cannot be rebound or unbound (the kernel wants CAP_NET_RAW)
// and reaches only addresses over its network. VpnService.protect fails (EPERM), as for an app that is no VPN on Android: nothing here
// takes a socket past the desktop's VPN. The other commands (reports, tags) answer 0.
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
#include <pthread.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/time.h>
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
enum { FWMARK_ON_CONNECT = 1, FWMARK_SELECT_NETWORK = 2, FWMARK_PROTECT_FROM_VPN = 3 };
struct fwmark_command { int32_t cmd; uint32_t netid; uint32_t uid; uint32_t traffic_ctrl_info; };
struct fwmark_connect_info { int32_t error; uint32_t latency_ms; union { struct sockaddr s; struct sockaddr_in sin; struct sockaddr_in6 sin6; } addr; };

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

static bool local_address(const struct fwmark_connect_info* c) {
    const int32_t f = c->addr.s.sa_family;
    if (f == AF_INET && (ntohl(c->addr.sin.sin_addr.s_addr) >> 24) == 127) return true;
    if (f == AF_INET6 && (IN6_IS_ADDR_LOOPBACK(&c->addr.sin6.sin6_addr)
            || (IN6_IS_ADDR_V4MAPPED(&c->addr.sin6.sin6_addr) && c->addr.sin6.sin6_addr.s6_addr[12] == 127))) return true;
    if (f != AF_INET && f != AF_INET6) return false;
    const int t = socket(f, SOCK_DGRAM | SOCK_CLOEXEC, 0);
    if (t < 0) return false;
    struct sockaddr_in6 a;
    memcpy(&a, &c->addr, f == AF_INET ? sizeof(struct sockaddr_in) : sizeof(struct sockaddr_in6));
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

static int32_t on_connect(int fd, const struct fwmark_connect_info* c, bool has_address) {
    uint64_t cookie = 0;
    socklen_t clen = sizeof(cookie);
    if (getsockopt(fd, SOL_SOCKET, SO_COOKIE, &cookie, &clen) != 0) return 0;
    const uint32_t netid = taken(cookie);
    if (netid == NETID_UNSET || (has_address && local_address(c))) return 0;
    return bind_network(fd, netid);
}

// one client's command (and its socket), the answer an int32 as FwmarkServer's
static void* fwmark_client(void* arg) {
    const int c = (int)(intptr_t)arg;
    const struct timeval wait = {.tv_sec = 5};   // netd's client sends its command with the connection
    setsockopt(c, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof(wait));
    struct fwmark_command cmd;
    struct fwmark_connect_info info;
    struct iovec iov[2] = {{&cmd, sizeof(cmd)}, {&info, sizeof(info)}};
    union { struct cmsghdr h; char b[CMSG_SPACE(sizeof(int))]; } cm;
    struct msghdr m = {.msg_iov = iov, .msg_iovlen = 2, .msg_control = cm.b, .msg_controllen = sizeof(cm.b)};
    int fd = -1;
    int32_t error = -EBADMSG;
    const ssize_t n = recvmsg(c, &m, MSG_CMSG_CLOEXEC);
    for (struct cmsghdr* h = n > 0 ? CMSG_FIRSTHDR(&m) : NULL; h != NULL; h = CMSG_NXTHDR(&m, h))
        if (h->cmsg_level == SOL_SOCKET && h->cmsg_type == SCM_RIGHTS && h->cmsg_len == CMSG_LEN(sizeof(int))) memcpy(&fd, CMSG_DATA(h), sizeof(int));
    if (n >= (ssize_t)sizeof(cmd)) {
        if (cmd.cmd == FWMARK_SELECT_NETWORK) error = fd < 0 ? -EBADF : select_network(fd, cmd.netid);
        else if (cmd.cmd == FWMARK_ON_CONNECT) error = fd < 0 ? 0 : on_connect(fd, &info, n >= (ssize_t)(sizeof(cmd) + offsetof(struct fwmark_connect_info, addr) + sizeof(struct sockaddr_in)));
        else error = cmd.cmd == FWMARK_PROTECT_FROM_VPN ? -EPERM : 0;
    }
    if (fd >= 0) close(fd);
    (void)!write(c, &error, sizeof(error));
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
    __android_log_print(ANDROID_LOG_INFO, TAG, "DnsResolver up: dnsresolver, /dev/socket/dnsproxyd, /dev/socket/fwmarkd");
    // the module started the binder thread pool; this thread joins it as netd's main does (not in the NDK's stubs, so looked up)
    void (*join)(void) = (void (*)(void))dlsym(RTLD_DEFAULT, "ABinderProcess_joinThreadPool");
    if (join != NULL) join(); else pause();
    return 1;
}

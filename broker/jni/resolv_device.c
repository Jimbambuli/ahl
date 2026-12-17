// ahl_resolv NETDIR: the host of AOSP's DnsResolver module (APEX com.android.resolv, libnetd_resolv.so, unchanged) as
// netd hosts it on a device (system/netd/server/main.cpp: initDnsResolver), for the device world (AHL draft 7.2 §4 Netz;
// data/ahl_resolv.rc, started by the broker as a native service, ahl.Hals). netd itself is not run: it programs the
// kernel's routing, firewall and BPF, which a desktop's network belongs to (NetworkManager; netd is a stand-in in the
// broker). What the module asks of netd here:
//   (init's part of netd.rc "socket dnsproxyd", the socket of DnsProxyListener, the resolver of every bionic process
//     (getaddrinfo, gethostbyname, res_nsend over libnetd_client): made as init's sockets of every service, ahl_init_sockets)
//   get_network_context    netd's NetworkController::getNetworkContext without fwmarks: a lookup without a network
//     (NETID_UNSET) goes to the default network, whose netId the broker writes as netd would know it from
//     ConnectivityService (networkSetDefault): NETDIR/networks, first line "default NETID" (ahl.NetworkAgents). No marks:
//     Linux routes by the desktop's tables, the sockets stay unmarked (MARK_UNSET, res_send.cpp sets none then)
//   check_calling_permission  the caller's uid instead of IPermissionController: system uids (below the first app uid)
//     hold NETWORK_STACK, MAINLINE_NETWORK_STACK and CONNECTIVITY_USE_RESTRICTED_NETWORKS on a device, apps do not
//   tagSocket              no traffic accounting (no BPF cookie tag map): the socket stays untagged
//   evaluate_domain_name   netd's: a uid may use the network (no per-uid network restrictions here)
// and netd's fwmark server (system/netd/server/FwmarkServer.cpp; netd.rc "socket fwmarkd"), which bionic's netd client
// (libnetd_client: Network.bindSocket, bindProcessToNetwork, every socket of a process bound to a network) sends a socket to.
// Without fwmarks and netd's routing rules a socket of a network is bound to that network's interface (SO_BINDTOIFINDEX),
// NETDIR/networks "NETID IFINDEX ...": what an app may do to its own socket itself (allowed without CAP_NET_RAW on a socket
// not bound to an interface yet), so the server grants nothing an app has not. NAMED DEVIATION: a socket bound to one
// network cannot be bound to another one or unbound (the kernel wants CAP_NET_RAW for that: EPERM), where netd changes its
// mark. The other commands (connect and send reports, protect, tags) answer 0 as netd's do without traffic accounting.
#define _GNU_SOURCE
#include <android/binder_ibinder.h>
#include <android/log.h>
#include <dlfcn.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <errno.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <unistd.h>

#define TAG "ahl_resolv"
#define NETID_UNSET 0u
#define MARK_UNSET 0u
#define FIRST_APPLICATION_UID 10000u

// packages/modules/DnsResolver/include/netd_resolv/resolv.h (the members; the C++ struct's initializers and its non-virtual
// toString do not change the layout)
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

// "default NETID" of NETDIR/networks, else NETID_UNSET (no default network: the module answers as netd's would)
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
enum { FWMARK_SELECT_NETWORK = 2 };
struct fwmark_command { int32_t cmd; uint32_t netid; uint32_t uid; uint32_t traffic_ctrl_info; };

// a socket of the caller to the interface of network netid (NETID_UNSET: no network); 0 or -errno, as netd answers
static int32_t select_network(int fd, uint32_t netid) {
    struct stat st;
    int32_t domain = 0;
    socklen_t len = sizeof(domain);
    if (fstat(fd, &st) != 0 || !S_ISSOCK(st.st_mode) || getsockopt(fd, SOL_SOCKET, SO_DOMAIN, &domain, &len) != 0) return -EBADF;
    if (domain != AF_INET && domain != AF_INET6) return 0;   // netd's client sends only these (FwmarkCommand::isSupportedFamily)
    int32_t ifindex = 0;
    if (netid != NETID_UNSET && (ifindex = network_ifindex(netid)) < 0) return -ENONET;   // netd: an unknown network
    int32_t now = 0;
    len = sizeof(now);
    if (getsockopt(fd, SOL_SOCKET, SO_BINDTOIFINDEX, &now, &len) == 0 && now == ifindex) return 0;
    return setsockopt(fd, SOL_SOCKET, SO_BINDTOIFINDEX, &ifindex, sizeof(ifindex)) == 0 ? 0 : -errno;
}

// one client's command (and its socket), the answer an int32 as FwmarkServer's
static void* fwmark_client(void* arg) {
    const int c = (int)(intptr_t)arg;
    struct fwmark_command cmd;
    char extra[256];   // FwmarkConnectInfo of ON_CONNECT_COMPLETE: not used
    struct iovec iov[2] = {{&cmd, sizeof(cmd)}, {extra, sizeof(extra)}};
    union { struct cmsghdr h; char b[CMSG_SPACE(sizeof(int))]; } cm;
    struct msghdr m = {.msg_iov = iov, .msg_iovlen = 2, .msg_control = cm.b, .msg_controllen = sizeof(cm.b)};
    int fd = -1;
    int32_t error = -EBADMSG;
    const ssize_t n = recvmsg(c, &m, MSG_CMSG_CLOEXEC);
    for (struct cmsghdr* h = n > 0 ? CMSG_FIRSTHDR(&m) : NULL; h != NULL; h = CMSG_NXTHDR(&m, h))
        if (h->cmsg_level == SOL_SOCKET && h->cmsg_type == SCM_RIGHTS && h->cmsg_len == CMSG_LEN(sizeof(int))) memcpy(&fd, CMSG_DATA(h), sizeof(int));
    if (n >= (ssize_t)sizeof(cmd)) error = cmd.cmd != FWMARK_SELECT_NETWORK ? 0 : fd < 0 ? -EBADF : select_network(fd, cmd.netid);
    if (fd >= 0) close(fd);
    (void)!write(c, &error, sizeof(error));
    close(c);
    return NULL;
}

static void* fwmark_server(void* arg) {
    const int s = (int)(intptr_t)arg;
    if (listen(s, 64) != 0) { __android_log_print(ANDROID_LOG_ERROR, TAG, "fwmarkd: listen: %s", strerror(errno)); return NULL; }
    for (;;) {
        const int c = accept4(s, NULL, NULL, SOCK_CLOEXEC);
        if (c < 0) { if (errno == EINTR || errno == ECONNABORTED) continue; __android_log_print(ANDROID_LOG_ERROR, TAG, "fwmarkd: %s", strerror(errno)); return NULL; }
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
    // the module's library through the linker namespace of the APEX (the system's default namespace links it)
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
    // init's socket of netd.rc's "socket fwmarkd" (ANDROID_SOCKET_fwmarkd, ahl_init_sockets: listening)
    const char* fs = getenv("ANDROID_SOCKET_fwmarkd");
    pthread_t ft;
    if (fs != NULL && pthread_create(&ft, NULL, fwmark_server, (void*)(intptr_t)atoi(fs)) == 0) pthread_detach(ft);
    else __android_log_write(ANDROID_LOG_ERROR, TAG, "no fwmarkd socket");
    __android_log_print(ANDROID_LOG_INFO, TAG, "DnsResolver up: dnsresolver, /dev/socket/dnsproxyd, /dev/socket/fwmarkd");
    // the module started the binder thread pool (DnsResolverService::start); this thread joins it as netd's main does
    // (libbinder_ndk's ABinderProcess_joinThreadPool: not in the NDK's stubs, so looked up)
    void (*join)(void) = (void (*)(void))dlsym(RTLD_DEFAULT, "ABinderProcess_joinThreadPool");
    if (join != NULL) join(); else pause();
    return 1;
}

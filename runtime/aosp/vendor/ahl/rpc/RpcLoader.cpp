// JNI_OnLoad of libahl_d_rt, loaded by the broker (app_process64 of the device build): the ahl.Rpc natives, the RPC binder
// sessions between the processes of the world. Each socket of an app sandbox serves only processes the system zygote
// forked for its uid (the kernel reports the sandbox's one uid for all), so the caller identity is the SO_PEERCRED pid as
// seen here plus that uid; the pid is never the app's own, every sandbox counts from 1.
// innerPid: a pid's value in its own pid namespace; raise: jni/prio_device.c's ahl_raise; mayFind/mayAdd: servicemanager's Access.
#include <android-base/logging.h>
#include <android-base/properties.h>
#include <android-base/unique_fd.h>
#include <android/os/BnServiceManager.h>
#include <android/os/IServiceManager.h>
#include <binder/IServiceManager.h>
#include <binder/Parcel.h>
#include <binder/RpcServer.h>
#include <binder/RpcSession.h>
#include <ahl/RpcBinder.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <jni.h>
#include <limits.h>
#include <linux/magic.h>
#include <log/log.h>
#include <selinux/android.h>
#include <selinux/label.h>
#include <selinux/selinux.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/inotify.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/statfs.h>
#include <sys/statvfs.h>
#include <sys/time.h>
#include <sys/un.h>
#include <private/android_filesystem_config.h>
#include <unistd.h>
#include <algorithm>
#include <chrono>
#include <condition_variable>
#include <list>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <set>
#include <string>
#include <thread>
#include <vector>

namespace android {
// android_util_Binder.h (frameworks/base/core/jni), exported by libandroid_runtime
extern jobject javaObjectForIBinder(JNIEnv* env, const sp<IBinder>& val);
extern sp<IBinder> ibinderForJavaObject(JNIEnv* env, jobject obj);
// libs/binder/IServiceManager.cpp: the C++ service manager API on an AIDL one
extern sp<IServiceManager> getServiceManagerShimFromAidlServiceManagerForTests(const sp<os::IServiceManager>& sm);
// core/jni/android_os_Debug.cpp (frameworks/base memory-of-a-sandboxed-process): where Debug reads the memory of a process this one may not open
extern void setHandedOverSmaps(int (*source)(pid_t pid));
} // namespace android

using namespace android;

namespace {
// thread priority above what this process may set itself, asked of the broker (ahl.Priority); no VM code here, setpriority() runs in ART with its thread list locked
int32_t raiseByBroker(pid_t tid, int32_t prio) {
    static const sp<IBinder> service = defaultServiceManager()->checkService(String16("ahl.thread_priority"));
    if (service == nullptr) return EACCES;
    Parcel data, reply;
    data.markForBinder(service);
    data.writeInterfaceToken(String16("ahl.IThreadPriority"));
    data.writeInt32(tid);
    data.writeInt32(prio);
    if (service->transact(IBinder::FIRST_CALL_TRANSACTION, data, &reply) != OK) return EACCES;
    int32_t r = EACCES;
    return reply.readInt32(&r) == OK ? r : EACCES;
}

jobject rpcConnect(JNIEnv* env, jclass, jstring path, jint peerUid, jboolean threadPool) {
    const char* p = env->GetStringUTFChars(path, nullptr);
    sp<RpcSession> session = RpcSession::make();
    // a process that takes no calls has no threads for them, as one that never starts ProcessState's thread pool
    session->setMaxIncomingThreads(threadPool ? ahl::kConnections : 0);
    session->setMaxOutgoingConnections(ahl::kConnections);
    session->setFileDescriptorTransportMode(RpcSession::FileDescriptorTransportMode::UNIX); // fds as SCM_RIGHTS
    status_t st = session->setupUnixDomainClient(p);
    env->ReleaseStringUTFChars(path, p);
    if (st != OK) { LOG(ERROR) << "setupUnixDomainClient: " << statusToString(st); return nullptr; }
    ahl::setCallerIdentity(session, 0, peerUid, "u:r:system_server:s0"); // the broker; its pid is outside our pid namespace
    ahl::setTrustForwardedCaller(session, true);  // the broker forwards other apps' calls with their identity
    // every remote binder of this process comes through this session, so Parcels without a target are crafted for it
    ahl::setDefaultRpcSession(session);
    sp<IBinder> root = session->getRootObject();
    setDefaultServiceManager(getServiceManagerShimFromAidlServiceManagerForTests(os::IServiceManager::asInterface(root)));
    if (auto set = reinterpret_cast<void (*)(int32_t (*)(pid_t, int32_t))>(dlsym(RTLD_DEFAULT, "ahl_set_raise"))) set(raiseByBroker);
    return javaObjectForIBinder(env, root);
}

// the pid in its own (innermost) pid namespace, from /proc/PID/status NSpid; -1 if unreadable
pid_t ownNamespacePid(pid_t pid) {
    char name[64];
    snprintf(name, sizeof name, "/proc/%d/status", pid);
    FILE* f = fopen(name, "re");
    if (f == nullptr) return -1;
    char line[256];
    pid_t r = -1;
    while (fgets(line, sizeof line, f) != nullptr) {
        if (strncmp(line, "NSpid:", 6) != 0) continue;
        char* save = nullptr;
        for (char* t = strtok_r(line + 6, " \t\n", &save); t != nullptr; t = strtok_r(nullptr, " \t\n", &save)) r = atoi(t);
        break;
    }
    fclose(f);
    return r;
}

// apps know themselves by their pid in their own pid namespace (Process.myPid()), PID if unknown
pid_t innermostPid(pid_t pid) {
    const pid_t r = ownNamespacePid(pid);
    return r > 0 ? r : pid;
}

std::mutex gServersMutex;
std::map<std::string, sp<RpcServer>> gServers;   // by socket path
// a session's peer: its sandbox and its pid in its own namespace, read when it opens the session and kept for its life
struct Peer {
    int32_t sandbox;
    pid_t own;
};
std::map<pid_t, Peer> gPeers;                    // with gServersMutex: by the peer's pid as seen here

// A process is its pid with its start time (/proc/PID/stat): a pid an ended process had names another process later.
// The uid of a sandbox's process is known from its fork alone, as the kernel reports one uid for all of them.
struct Forked {
    uid_t uid;
    uint64_t start;   // in clock ticks after boot, /proc/PID/stat field 22
};
std::set<int32_t> gCheckedSandboxes;             // with gServersMutex
std::map<pid_t, Forked> gForkedUid;              // with gServersMutex: pid (as seen here) -> its fork
std::condition_variable gForked;
// forks the system zygote asked an app's zygote for and not recorded yet; each has the number it was asked with
uint64_t gForkSeq;
std::set<uint64_t> gForking;

bool statOf(pid_t pid, pid_t* parent, uint64_t* start) {
    char name[64], line[1024];
    snprintf(name, sizeof name, "/proc/%d/stat", pid);
    FILE* f = fopen(name, "re");
    if (f == nullptr) return false;
    const bool read = fgets(line, sizeof line, f) != nullptr;
    fclose(f);
    const char* c = read ? strrchr(line, ')') : nullptr;   // after the command, which may hold spaces and parentheses
    int32_t pp = -1;
    unsigned long long st = 0;
    // state ppid pgrp session tty_nr tpgid flags minflt cminflt majflt cmajflt utime stime cutime cstime priority nice
    // num_threads itrealvalue starttime
    if (c == nullptr || sscanf(c + 1, " %*c %d %*d %*d %*d %*d %*u %*u %*u %*u %*u %*u %*u %*d %*d %*d %*d %*d %*d %llu", &pp, &st) != 2) return false;
    *parent = pp;
    *start = st;
    return true;
}

pid_t processOf(pid_t tid) {
    char name[64], line[256];
    snprintf(name, sizeof name, "/proc/%d/status", tid);
    FILE* f = fopen(name, "re");
    if (f == nullptr) return 0;
    pid_t r = 0;
    while (fgets(line, sizeof line, f) != nullptr) if (strncmp(line, "Tgid:", 5) == 0) { r = atoi(line + 5); break; }
    fclose(f);
    return r;
}

// the uid pid or its nearest forked ancestor was forked for (a thread's is its process'); an entry of a reused pid is dropped
bool recordedUid(pid_t pid, uid_t* uid) {
    pid_t parent = -1;
    uint64_t start = 0;
    for (pid_t p = processOf(pid); p > 1 && statOf(p, &parent, &start); p = parent) {
        auto it = gForkedUid.find(p);
        if (it == gForkedUid.end()) continue;
        if (it->second.start != start) { gForkedUid.erase(it); continue; }
        *uid = it->second.uid;
        return true;
    }
    return false;
}

// a process just forked may connect before ahl.SystemZygote has its pid: waits (5 s at most) while an earlier fork is not
// recorded yet; with none pending a process without an entry is no fork of the system zygote
bool forkedUid(pid_t pid, uid_t* uid) {
    std::unique_lock<std::mutex> l(gServersMutex);
    const uint64_t asked = gForkSeq;
    gForked.wait_for(l, std::chrono::seconds(5),
                     [pid, uid, asked] { return recordedUid(pid, uid) || gForking.empty() || *gForking.begin() > asked; });
    return recordedUid(pid, uid);
}

jlong rpcForking(JNIEnv*, jclass) {
    std::lock_guard<std::mutex> l(gServersMutex);
    gForking.insert(++gForkSeq);
    return static_cast<jlong>(gForkSeq);
}

void rpcForkEnded(JNIEnv*, jclass, jlong seq) {
    {
        std::lock_guard<std::mutex> l(gServersMutex);
        gForking.erase(static_cast<uint64_t>(seq));
    }
    gForked.notify_all();
}

jint rpcUidOf(JNIEnv*, jclass, jint pid) {
    std::lock_guard<std::mutex> l(gServersMutex);
    uid_t uid = 0;
    return recordedUid(pid, &uid) ? static_cast<jint>(uid) : -1;
}

void rpcChecked(JNIEnv*, jclass, jint sandbox) {
    std::lock_guard<std::mutex> l(gServersMutex);
    gCheckedSandboxes.insert(sandbox);
}

// smaps descriptors processes handed over (ahl.ProcessMemory): sent at the zygote's specialization, before any code of the app,
// so the first one of a forked process is its own (no process may open another's smaps); a later one comes from the app and is refused
struct HandedOver {
    uint64_t start;
    android::base::unique_fd fd;
    uint32_t sandbox;   // the socket it came on (serveSmaps)
};
std::map<pid_t, HandedOver> gSmaps;   // with gServersMutex: pid (as seen here) -> its smaps
constexpr size_t kMaxUnforkedSmaps = 64;

void dropEndedSmaps() {
    for (auto it = gSmaps.begin(); it != gSmaps.end();) {
        pid_t parent = -1;
        uint64_t start = 0;
        if (statOf(it->first, &parent, &start) && start == it->second.start) { ++it; continue; }
        LOG(INFO) << "smaps of pid " << it->first << ": closed, the process ended";
        it = gSmaps.erase(it);
    }
}

// a read-only procfs descriptor of /INNER/smaps (opened as /proc/self/smaps by that process), else why not
const char* notOwnSmaps(int32_t fd, pid_t inner) {
    struct statfs fs;
    struct stat st;
    if (fstatfs(fd, &fs) != 0 || fs.f_type != PROC_SUPER_MAGIC) return "not a file of procfs";
    const int32_t flags = fcntl(fd, F_GETFL);
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || flags < 0 || (flags & O_ACCMODE) != O_RDONLY) return "not a file opened for reading";
    char link[64], path[PATH_MAX];
    snprintf(link, sizeof link, "/proc/self/fd/%d", fd);
    const ssize_t n = readlink(link, path, sizeof path - 1);
    if (n <= 0) return "no path";
    path[n] = '\0';
    const std::string own = "/" + std::to_string(inner) + "/smaps";
    if (static_cast<size_t>(n) < own.size() || strcmp(path + n - own.size(), own.c_str()) != 0) return "not its own smaps";
    return nullptr;
}

const char* takeSmaps(pid_t pid, android::base::unique_fd f, uint32_t sandbox) {
    pid_t parent = -1;
    uint64_t start = 0;
    const char* why = notOwnSmaps(f.get(), innermostPid(pid));
    if (why == nullptr && !statOf(pid, &parent, &start)) why = "the process ended";
    if (why != nullptr) return why;
    std::lock_guard<std::mutex> l(gServersMutex);
    dropEndedSmaps();
    auto isForked = [](pid_t p, uint64_t s) { auto r = gForkedUid.find(p); return r != gForkedUid.end() && r->second.start == s; };
    size_t unforked = 0;
    for (const auto& [p, h] : gSmaps) if (h.sandbox == sandbox && !isForked(p, h.start)) unforked++;
    if (gSmaps.count(pid) != 0) return "it handed one over already";
    if (!isForked(pid, start) && unforked >= kMaxUnforkedSmaps) return "too many of processes not forked";
    gSmaps.emplace(pid, HandedOver{start, std::move(f), sandbox});
    return nullptr;
}

// one datagram socket per app sandbox (ahl sandbox appzygote): no sender waits and one sandbox's messages fill its own queue only;
// one thread serves the ready sockets in turn, so a sandbox that sends without end delays no other
std::mutex gSmapsSocketsMutex;
std::map<std::string, std::pair<int32_t, uint32_t>> gSmapsSockets;   // with gSmapsSocketsMutex: path -> its socket, its number
uint32_t gSmapsSandboxes;                                         // with gSmapsSocketsMutex: numbers given
int32_t gSmapsEpoll = -1;
std::map<pid_t, uint32_t> gSmapsRefusals;   // the receiving thread's: refusals logged per pid (the first ones only)

void receiveSmaps(int32_t sock, uint32_t sandbox) {
    char byte;
    struct iovec v = {.iov_base = &byte, .iov_len = 1};
    union { struct cmsghdr h; char c[CMSG_SPACE(sizeof(struct ucred)) + CMSG_SPACE(sizeof(int32_t) * 4)]; } u;
    struct msghdr m = {};
    m.msg_iov = &v;
    m.msg_iovlen = 1;
    m.msg_control = u.c;
    m.msg_controllen = sizeof u.c;
    if (recvmsg(sock, &m, MSG_DONTWAIT | MSG_CMSG_CLOEXEC) < 0) return;
    pid_t pid = 0;
    std::vector<android::base::unique_fd> fds;
    for (struct cmsghdr* c = CMSG_FIRSTHDR(&m); c != nullptr; c = CMSG_NXTHDR(&m, c)) {
        if (c->cmsg_level != SOL_SOCKET) continue;
        if (c->cmsg_type == SCM_CREDENTIALS) { struct ucred cr; memcpy(&cr, CMSG_DATA(c), sizeof cr); pid = cr.pid; }
        if (c->cmsg_type == SCM_RIGHTS)
            for (size_t i = 0; i < (c->cmsg_len - CMSG_LEN(0)) / sizeof(int32_t); i++) {
                int32_t fd;
                memcpy(&fd, CMSG_DATA(c) + i * sizeof fd, sizeof fd);
                fds.emplace_back(fd);
            }
    }
    const char* why = pid <= 0 ? "no sender" : fds.size() != 1 || (m.msg_flags & MSG_CTRUNC) != 0 ? "not one descriptor"
                                                                                                  : takeSmaps(pid, std::move(fds[0]), sandbox);
    if (why == nullptr) { LOG(INFO) << "process memory: pid " << pid << ": its smaps kept"; return; }
    if (gSmapsRefusals.size() > 1024) gSmapsRefusals.clear();
    const uint32_t n = ++gSmapsRefusals[pid];
    if (n <= 16) LOG(INFO) << "process memory: pid " << pid << ": its smaps refused: " << why;
    if (n == 16) LOG(INFO) << "process memory: pid " << pid << ": further refusals not logged";
}

void receiveSmapsLoop() {
    for (;;) {
        struct epoll_event e[16];
        const int32_t n = epoll_wait(gSmapsEpoll, e, 16, -1);
        for (int32_t i = 0; i < n; i++) {
            std::lock_guard<std::mutex> l(gSmapsSocketsMutex);   // the socket is still served (stopSmaps)
            for (const auto& [path, s] : gSmapsSockets) {
                if (s.first == e[i].data.fd) { receiveSmaps(s.first, s.second); break; }
            }
        }
    }
}

jboolean rpcServeSmaps(JNIEnv* env, jclass, jstring path) {
    const char* c = env->GetStringUTFChars(path, nullptr);
    const std::string p(c);
    env->ReleaseStringUTFChars(path, c);
    struct sockaddr_un a = {.sun_family = AF_UNIX};
    if (p.size() >= sizeof a.sun_path) return JNI_FALSE;
    strcpy(a.sun_path, p.c_str());
    std::lock_guard<std::mutex> l(gSmapsSocketsMutex);
    if (gSmapsEpoll < 0) {
        gSmapsEpoll = epoll_create1(EPOLL_CLOEXEC);
        if (gSmapsEpoll < 0) return JNI_FALSE;
        std::thread(receiveSmapsLoop).detach();
    }
    auto old = gSmapsSockets.find(p);   // a sandbox started again under its name
    if (old != gSmapsSockets.end()) { close(old->second.first); gSmapsSockets.erase(old); }
    unlink(a.sun_path);
    const int32_t on = 1;
    const int32_t s = socket(AF_UNIX, SOCK_DGRAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
    struct epoll_event e = {.events = EPOLLIN};
    e.data.fd = s;
    if (s < 0 || setsockopt(s, SOL_SOCKET, SO_PASSCRED, &on, sizeof on) != 0 || bind(s, reinterpret_cast<sockaddr*>(&a), sizeof a) != 0 ||
        epoll_ctl(gSmapsEpoll, EPOLL_CTL_ADD, s, &e) != 0) {
        PLOG(ERROR) << "smaps socket " << p;
        if (s >= 0) close(s);
        return JNI_FALSE;
    }
    gSmapsSockets[p] = {s, ++gSmapsSandboxes};
    return JNI_TRUE;
}

void rpcStopSmaps(JNIEnv* env, jclass, jstring path) {
    const char* c = env->GetStringUTFChars(path, nullptr);
    const std::string p(c);
    env->ReleaseStringUTFChars(path, c);
    std::lock_guard<std::mutex> l(gSmapsSocketsMutex);
    auto it = gSmapsSockets.find(p);
    if (it == gSmapsSockets.end()) return;
    close(it->second.first);   // also leaves the epoll set
    gSmapsSockets.erase(it);
    unlink(p.c_str());
}

// An app sandbox's dnsproxyd. The resolver (ahl_resolv) has a pid namespace of its own and cannot tell who asks, so the
// connections come here: one of a process forked for an isolated uid, or not by the system zygote, closes, the others are the
// resolver's. A fork not recorded yet is waited for, as in forkedUid, but by none of the others.
constexpr size_t kMaxDnsWaiting = 64;   // of a socket
struct DnsConnection {
    int32_t socket;   // it came on
    android::base::unique_fd fd;
    pid_t pid;
    std::chrono::steady_clock::time_point until;
};
std::mutex gDnsMutex;
std::map<std::string, android::base::unique_fd> gDnsSockets;   // with gDnsMutex: by path
int32_t gDnsEpoll = -1;                                        // with gDnsMutex: set once

void toResolver(int32_t fd, uid_t uid) {
    static android::base::unique_fd resolver;   // the one thread's
    for (int32_t tries = 0; tries < 2; tries++) {
        if (!resolver.ok()) {
            sockaddr_un a = {.sun_family = AF_UNIX, .sun_path = "/dev/socket/dnsrelay"};
            resolver.reset(socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC | SOCK_NONBLOCK, 0));
            if (!resolver.ok() || connect(resolver.get(), reinterpret_cast<sockaddr*>(&a), sizeof a) != 0) break;
        }
        uint32_t u = uid;
        iovec v{&u, sizeof u};
        alignas(cmsghdr) char c[CMSG_SPACE(sizeof(int32_t))] = {};
        msghdr m = {};
        m.msg_iov = &v;
        m.msg_iovlen = 1;
        m.msg_control = c;
        m.msg_controllen = sizeof c;
        cmsghdr* h = CMSG_FIRSTHDR(&m);
        h->cmsg_level = SOL_SOCKET;
        h->cmsg_type = SCM_RIGHTS;
        h->cmsg_len = CMSG_LEN(sizeof(int32_t));
        memcpy(CMSG_DATA(h), &fd, sizeof fd);
        if (TEMP_FAILURE_RETRY(sendmsg(resolver.get(), &m, MSG_NOSIGNAL)) >= 0) return;
        if (errno == EAGAIN) break;
        resolver.reset();   // it was started again
    }
    PLOG(ERROR) << "dns: a connection of uid " << uid << " not handed on";
    resolver.reset();
}

// false: its fork may not be recorded yet
bool dnsDone(const DnsConnection& c) {
    uid_t uid = 0;
    {
        std::lock_guard<std::mutex> l(gServersMutex);
        if (!recordedUid(c.pid, &uid)) {
            if (!gForking.empty() && std::chrono::steady_clock::now() < c.until) return false;
            uid = AID_ISOLATED_START;
        }
    }
    if (uid % AID_USER_OFFSET >= AID_ISOLATED_START) LOG(INFO) << "dns: pid " << c.pid << " refused: isolated, or not forked by the system zygote";
    else toResolver(c.fd.get(), uid);
    return true;
}

void dnsLoop() {
    std::list<DnsConnection> waiting;
    for (;;) {
        epoll_event e[16];
        const int32_t n = epoll_wait(gDnsEpoll, e, 16, waiting.empty() ? -1 : 10);
        for (int32_t i = 0; i < n; i++) {
            DnsConnection c{e[i].data.fd, {}, 0, std::chrono::steady_clock::now() + std::chrono::seconds(5)};
            {
                std::lock_guard<std::mutex> l(gDnsMutex);   // the socket is still served (stopDns)
                if (std::none_of(gDnsSockets.begin(), gDnsSockets.end(), [&c](const auto& s) { return s.second.get() == c.socket; })) continue;
                c.fd.reset(accept4(c.socket, nullptr, nullptr, SOCK_CLOEXEC));
            }
            if (!c.fd.ok()) {
                if (errno == EMFILE || errno == ENFILE) usleep(10000);
                continue;
            }
            ucred peer{};
            socklen_t len = sizeof peer;
            if (getsockopt(c.fd.get(), SOL_SOCKET, SO_PEERCRED, &peer, &len) != 0 || peer.pid <= 0) continue;
            c.pid = peer.pid;
            if (dnsDone(c)) continue;
            const auto same = std::count_if(waiting.begin(), waiting.end(), [&c](const DnsConnection& w) { return w.socket == c.socket; });
            if (static_cast<size_t>(same) < kMaxDnsWaiting) waiting.push_back(std::move(c));
        }
        waiting.remove_if(dnsDone);
    }
}

void stopDns(const std::string& path) {   // with gDnsMutex
    if (gDnsSockets.erase(path) != 0) unlink(path.c_str());   // closed, it leaves the epoll set
}

jboolean rpcServeDns(JNIEnv* env, jclass, jstring path) {
    const char* c = env->GetStringUTFChars(path, nullptr);
    const std::string p(c);
    env->ReleaseStringUTFChars(path, c);
    sockaddr_un a = {.sun_family = AF_UNIX};
    if (p.size() >= sizeof a.sun_path) return JNI_FALSE;
    strcpy(a.sun_path, p.c_str());
    std::lock_guard<std::mutex> l(gDnsMutex);
    if (gDnsEpoll < 0) {
        gDnsEpoll = epoll_create1(EPOLL_CLOEXEC);
        if (gDnsEpoll < 0) return JNI_FALSE;
        std::thread(dnsLoop).detach();
    }
    stopDns(p);   // a sandbox started again under its name
    unlink(a.sun_path);
    android::base::unique_fd s(socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0));
    epoll_event e = {.events = EPOLLIN};
    e.data.fd = s.get();
    if (!s.ok() || bind(s.get(), reinterpret_cast<sockaddr*>(&a), sizeof a) != 0 || listen(s.get(), 128) != 0 ||
        epoll_ctl(gDnsEpoll, EPOLL_CTL_ADD, s.get(), &e) != 0) {
        PLOG(ERROR) << "dns socket " << p;
        return JNI_FALSE;
    }
    gDnsSockets[p] = std::move(s);
    return JNI_TRUE;
}

void rpcStopDns(JNIEnv* env, jclass, jstring path) {
    const char* c = env->GetStringUTFChars(path, nullptr);
    std::lock_guard<std::mutex> l(gDnsMutex);
    stopDns(c);
    env->ReleaseStringUTFChars(path, c);
}

int32_t copyToEnd(int32_t fd, int32_t c);

// a memfd with what the smaps pid handed over say now, while its fork record names the same process, else -1: libmeminfo
// reopens it by its path /proc/self/fd/N, which the kernel refuses for that smaps (its open checks access to the process)
int handedOverSmaps(pid_t pid) {
    android::base::unique_fd smaps;
    {
        std::lock_guard<std::mutex> l(gServersMutex);
        auto h = gSmaps.find(pid);
        auto forked = gForkedUid.find(pid);
        if (h == gSmaps.end() || forked == gForkedUid.end() || forked->second.start != h->second.start) return -1;
        smaps.reset(fcntl(h->second.fd.get(), F_DUPFD_CLOEXEC, 0));
    }
    android::base::unique_fd copy(memfd_create("ahl-smaps", MFD_CLOEXEC));
    if (!smaps.ok() || !copy.ok() || copyToEnd(smaps.get(), copy.get()) != 0 || lseek(copy.get(), 0, SEEK_END) <= 0) return -1;
    return copy.release();
}

void rpcForked(JNIEnv*, jclass, jint pid, jint uid) {
    pid_t parent = -1;
    uint64_t start = 0;
    const bool alive = uid >= 0 && statOf(pid, &parent, &start);   // ended already: nothing to record
    {
        std::lock_guard<std::mutex> l(gServersMutex);
        if (alive) gForkedUid[pid] = Forked{static_cast<uid_t>(uid), start}; else gForkedUid.erase(pid);
        if (!alive && gSmaps.erase(pid) != 0) LOG(INFO) << "smaps of pid " << pid << ": closed, the process ended";
    }
    gForked.notify_all();
}

// ahl::setForwardedPidMapper: the pid a forwarded call's receiver gets for its caller (the kernel's, never the caller's say).
//  - A receiver of no app sandbox gets the caller's pid as seen here, the one ActivityManagerService knows; in a pid namespace of
//    its own only its own pid is valid (AOSP's services take a call with their own pid for their own), the rest gets 0.
//  - A receiver in an app sandbox gets the pid of that sandbox' namespace if the caller is in it, else 0, as the kernel's binder.
// A pid's entry is that of the last session it opened, so a reused pid replaces it before it can call or be called.
pid_t forwardedPid(pid_t callerPid, pid_t receiverPid) {
    std::lock_guard<std::mutex> l(gServersMutex);
    auto caller = gPeers.find(callerPid);
    auto receiver = gPeers.find(receiverPid);
    if (callerPid <= 0 || receiverPid <= 0 || caller == gPeers.end() || receiver == gPeers.end()) return 0;
    if (receiver->second.sandbox == 0) {
        const pid_t own = receiver->second.own;
        return own > 0 && (own != callerPid || callerPid == receiverPid) ? callerPid : 0;
    }
    if (caller->second.sandbox != receiver->second.sandbox) return 0;
    // an app sandbox always has a pid namespace of its own: the same pid means NSpid was not readable
    const pid_t inner = caller->second.own;
    return inner > 0 && inner != callerPid ? inner : 0;
}

// ahl::setFileDescriptorFilter: a read-only regular file going to an app's process of another uid group stays read only
// there, as all processes of the world have one kernel uid and /proc/self/fd/N would reopen it writable. In this order:
// unchanged (read-only mount or sealed memfd), the reader's descriptor (ahl sandbox reader), a sealed private copy (memfd or file).
constexpr off_t kCopyMax = 64 << 20;
// broker/jni/storage.h: the ioctl of a file open at a shared storage mount: the lower file, zeros if MediaProvider changes what is read. No other file has it
struct StorageFile { uint64_t dev, ino; };
constexpr int32_t kStorageFile = _IOR('A', 0xf5, StorageFile);
std::mutex gReaderMutex;
int32_t gReader = -1;   // with gReaderMutex: the connection to the reader

int32_t askReader(int32_t fd, const char* path, int32_t flags) {
    const char* sock = getenv("AHL_READER");
    if (sock == nullptr) return -ENOENT;
    std::lock_guard<std::mutex> l(gReaderMutex);
    for (int32_t attempt = 0; attempt < 2; attempt++) {
        if (gReader < 0) {
            int32_t s = socket(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0);
            sockaddr_un a = {};
            a.sun_family = AF_UNIX;
            strlcpy(a.sun_path, sock, sizeof a.sun_path);
            const timeval t = {2, 0};   // a reader that hangs costs a call no more (sending: also the connect)
            if (s < 0 || setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &t, sizeof t) != 0 ||
                setsockopt(s, SOL_SOCKET, SO_SNDTIMEO, &t, sizeof t) != 0 ||
                connect(s, reinterpret_cast<sockaddr*>(&a), sizeof a) != 0) {
                const int32_t e = errno;
                if (s >= 0) close(s);
                return -e;
            }
            gReader = s;
        }
        char c[CMSG_SPACE(sizeof(int32_t))] = {};
        iovec out[2] = {{&flags, sizeof flags}, {const_cast<char*>(path), strlen(path)}};
        msghdr m = {};
        m.msg_iov = out;
        m.msg_iovlen = 2;
        m.msg_control = c;
        m.msg_controllen = sizeof c;
        cmsghdr* h = CMSG_FIRSTHDR(&m);
        h->cmsg_level = SOL_SOCKET;
        h->cmsg_type = SCM_RIGHTS;
        h->cmsg_len = CMSG_LEN(sizeof(int32_t));
        memcpy(CMSG_DATA(h), &fd, sizeof fd);
        int32_t err = 0;
        iovec in{&err, sizeof err};
        char ci[CMSG_SPACE(sizeof(int32_t))] = {};
        msghdr r = {};
        r.msg_iov = &in;
        r.msg_iovlen = 1;
        r.msg_control = ci;
        r.msg_controllen = sizeof ci;
        if (sendmsg(gReader, &m, MSG_NOSIGNAL) < 0 || recvmsg(gReader, &r, MSG_CMSG_CLOEXEC) != static_cast<ssize_t>(sizeof err)) {
            close(gReader);   // the reader started anew, or gone: one new connection
            gReader = -1;
            continue;
        }
        int32_t got = -1;
        cmsghdr* g = CMSG_FIRSTHDR(&r);
        if (g != nullptr && g->cmsg_type == SCM_RIGHTS && g->cmsg_len == CMSG_LEN(sizeof(int32_t))) memcpy(&got, CMSG_DATA(g), sizeof got);
        if (got >= 0 && err == 0) return got;
        if (got >= 0) close(got);
        return -(err != 0 ? err : EIO);
    }
    return -EIO;
}

// got, if it is the file fd is (or of, for one at a storage mount) and can only be read
int32_t sameReadOnly(int32_t fd, int32_t got, const StorageFile* of = nullptr) {
    if (got < 0) return got;
    struct stat a, b;
    struct statvfs v;
    if (fstat(fd, &a) == 0 && fstat(got, &b) == 0 && fstatvfs(got, &v) == 0 && (of ? of->dev : a.st_dev) == b.st_dev &&
        (of ? of->ino : a.st_ino) == b.st_ino && (v.f_flag & ST_RDONLY) != 0) {
        return got;
    }
    close(got);
    return -EXDEV;
}

// The private copies alive, by the app sandbox their files came from. A copy has no name, so its inode ends with its last
// descriptor in any process: inotify says so (IN_IGNORED).
std::mutex gCopiesMutex;
struct Copy { int32_t sandbox; uint64_t bytes; bool memory; };
std::map<int32_t, Copy> gCopies;   // with gCopiesMutex: inotify watch -> the copy
int32_t gCopiesWatch = -1;         // with gCopiesMutex: set once

void copiesLoop() {
    alignas(inotify_event) char b[4096];
    for (;;) {
        const ssize_t n = TEMP_FAILURE_RETRY(read(gCopiesWatch, b, sizeof b));
        if (n <= 0) { PLOG(ERROR) << "rpc: the copies' inotify"; return; }
        std::lock_guard<std::mutex> l(gCopiesMutex);
        for (ssize_t at = 0; at < n;) {
            const auto* e = reinterpret_cast<const inotify_event*>(b + at);
            if ((e->mask & IN_IGNORED) != 0) gCopies.erase(e->wd);
            at += sizeof *e + e->len;
        }
    }
}

// counts the copy c of bytes for sandbox: false if that sandbox' copies alive would be more than the product allows
bool countCopy(int32_t c, int32_t sandbox, uint64_t bytes, bool memory) {
    if (sandbox <= 1) return true;   // the system's, as in fdFilter
    static const uint64_t memoryMax = android::base::GetUintProperty<uint64_t>("ro.ahl.copies.memory_mb", 256) << 20;
    static const uint64_t max = android::base::GetUintProperty<uint64_t>("ro.ahl.copies.total_mb", 4096) << 20;
    std::lock_guard<std::mutex> l(gCopiesMutex);
    if (gCopiesWatch < 0) {
        gCopiesWatch = inotify_init1(IN_CLOEXEC);
        if (gCopiesWatch < 0) return false;
        std::thread(copiesLoop).detach();
    }
    uint64_t all = bytes, inMemory = memory ? bytes : 0;
    for (const auto& [wd, o] : gCopies) {
        if (o.sandbox != sandbox) continue;
        all += o.bytes;
        if (o.memory) inMemory += o.bytes;
    }
    if (all > max || inMemory > memoryMax) return false;
    const int32_t wd = inotify_add_watch(gCopiesWatch, ("/proc/self/fd/" + std::to_string(c)).c_str(), IN_DELETE_SELF);
    if (wd < 0) return false;
    gCopies[wd] = Copy{sandbox, bytes, memory};
    return true;
}

// what fd has from at on: the next data in [*at, *end), false at the end; a file system without SEEK_DATA has data only
bool nextData(int32_t fd, off_t size, off_t* at, off_t* end) {
    const off_t was = lseek(fd, 0, SEEK_CUR);   // the sender's offset stays
    const off_t data = lseek(fd, *at, SEEK_DATA);
    const bool none = data < 0 && errno == ENXIO;
    if (data >= 0) *at = data;
    const off_t hole = data >= 0 ? lseek(fd, data, SEEK_HOLE) : -1;
    *end = hole > *at ? hole : size;
    if (was >= 0) lseek(fd, was, SEEK_SET);
    return !none && *at < size;
}

// a file that does not tell its size (procfs), to its end; 0 or -errno
int32_t copyToEnd(int32_t fd, int32_t c) {
    char buf[65536];
    for (off_t at = 0;;) {
        const ssize_t n = pread(fd, buf, sizeof buf, at);
        if (n < 0 && errno == EINTR) continue;
        if (n <= 0) return n < 0 ? -errno : 0;
        if (at + n > kCopyMax) return -EFBIG;
        const ssize_t w = pwrite(c, buf, n, at);
        if (w != n) return w < 0 ? -errno : -ENOSPC;
        at += n;
    }
}

// fd's bytes at c, its holes as holes; 0 or -errno
int32_t copyData(int32_t fd, int32_t c, off_t size) {
    char buf[65536];
    if (ftruncate(c, size) != 0) return -errno;
    for (off_t at = 0, end = 0; nextData(fd, size, &at, &end);) {
        while (at < end) {
            const ssize_t n = pread(fd, buf, std::min<off_t>(sizeof buf, end - at), at);
            if (n < 0 && errno == EINTR) continue;
            if (n < 0) return -errno;
            if (n == 0) return 0;   // shorter meanwhile
            const ssize_t w = pwrite(c, buf, n, at);
            if (w != n) return w < 0 ? -errno : -ENOSPC;
            at += n;
        }
    }
    return 0;
}

uint64_t dataOf(int32_t fd, off_t size) {
    uint64_t r = 0;
    for (off_t at = 0, end = 0; nextData(fd, size, &at, &end); at = end) r += end - at;
    return r;
}

int32_t privateCopy(int32_t fd, off_t size, int32_t sandbox) {
    char p[PATH_MAX];
    const uint64_t bytes = size > 0 ? dataOf(fd, size) : pread(fd, p, 1, 0) == 0 ? 0 : kCopyMax;
    if (size <= kCopyMax) {
        int32_t m = memfd_create("ahl-copy", MFD_CLOEXEC | MFD_ALLOW_SEALING);
        if (m < 0) return -errno;
        if (countCopy(m, sandbox, bytes, true)) {
            int32_t r = size > 0 ? copyData(fd, m, size) : copyToEnd(fd, m);
            if (r == 0 && fcntl(m, F_ADD_SEALS, F_SEAL_SHRINK | F_SEAL_GROW | F_SEAL_WRITE | F_SEAL_SEAL) != 0) r = -errno;
            if (r == 0) {
                snprintf(p, sizeof p, "/proc/self/fd/%d", m);
                r = open(p, O_RDONLY | O_CLOEXEC);
                if (r < 0) r = -errno;
            }
            close(m);
            return r;
        }
        close(m);   // too much in memory: a file
    }
    if (size == 0) return -EDQUOT;
    const char* dir = getenv("AHL_READER_COPIES");
    if (dir == nullptr) return -ENOENT;
    snprintf(p, sizeof p, "%s/copy-%d-XXXXXX", dir, getpid());
    int32_t c = mkostemp(p, O_CLOEXEC);
    if (c < 0) return -errno;
    int32_t r = countCopy(c, sandbox, bytes, false) ? copyData(fd, c, size) : -EDQUOT;
    if (r == 0) r = sameReadOnly(c, askReader(c, p, 0));
    unlink(p);
    close(c);
    return r;
}

int fdFilter(int fd, pid_t receiverPid, uid_t receiverUid, pid_t senderPid, uid_t senderUid) {
    int32_t from = 0;   // the sender's sandbox
    {
        std::lock_guard<std::mutex> l(gServersMutex);
        auto receiver = gPeers.find(receiverPid);
        // a native service (0), the system's packages (SystemZygote.SYSTEM, 1): not an app
        if (receiver == gPeers.end() || receiver->second.sandbox <= 1) return fd;
        auto sender = senderPid > 0 ? gPeers.find(senderPid) : gPeers.end();
        if (sender != gPeers.end()) from = sender->second.sandbox;
        if (sender != gPeers.end() && from == receiver->second.sandbox && senderUid == receiverUid) return fd;
    }
    const int32_t flags = fcntl(fd, F_GETFL);
    struct stat st;
    struct statfs fs;
    if (flags < 0) return fd;   // not sent anyway
    if (fstat(fd, &st) != 0 || fstatfs(fd, &fs) != 0) return -errno;   // a file at a FUSE mount that does not answer: what it is remains unknown
    // a directory of another view would show what is above it (openat ".."), which no mount of the receiver's sandbox hides
    if (S_ISDIR(st.st_mode)) {
        LOG(INFO) << "rpc: a descriptor of a directory for pid " << receiverPid << ": not handed on";
        return -EACCES;
    }
    if (!S_ISREG(st.st_mode) || fs.f_type == ANON_INODE_FS_MAGIC || fs.f_type == DMA_BUF_MAGIC) return fd;
    const bool path = (flags & O_PATH) != 0;
    if ((flags & O_ACCMODE) != O_RDONLY && !path) return fd;   // handed on for writing: it may
    if ((fs.f_flags & ST_RDONLY) != 0) return fd;
    const int32_t seals = fcntl(fd, F_GET_SEALS);
    if (seals > 0 && (seals & (F_SEAL_WRITE | F_SEAL_FUTURE_WRITE)) != 0) return fd;
    char l[PATH_MAX];
    const std::string proc = "/proc/self/fd/" + std::to_string(fd);
    const ssize_t n = readlink(proc.c_str(), l, sizeof l - 1);
    l[n > 0 ? n : 0] = 0;
    int32_t r = -ENOENT;
    // MediaProvider's openWithFuse: a file at the system's packages' mount, where the storage's program (rust/storage) answers MediaProvider's process
    // alone: the receiver opens it again only by its own right
    if (fs.f_type == FUSE_SUPER_MAGIC && !path && strncmp(l, "/mnt/user/", 10) == 0) return fd;
    StorageFile of = {};
    const bool stored = fs.f_type == FUSE_SUPER_MAGIC && !path && ioctl(fd, kStorageFile, &of) == 0;
    if (l[0] == '/') {
        r = sameReadOnly(fd, askReader(fd, l, path ? O_PATH : 0), stored ? &of : nullptr);
    }
    if (r >= 0) return r;
    // an app's file the reader does not have as the app reads it (changed by MediaProvider, removed): the storage's program lets no process outside the app's
    // sandbox do more with it than read
    if (stored) return fd;
    const int32_t c = path ? -EACCES : privateCopy(fd, st.st_size, from);
    LOG(INFO) << "rpc: a read-only descriptor of " << l << " for pid " << receiverPid << ": not the reader's ("
              << strerror(-r) << "), " << (c >= 0 ? std::string("a private copy") : std::string("not handed on: ") + strerror(-c));
    return c;
}

jint rpcConnectTo(JNIEnv* env, jclass, jstring path, jint peer, jboolean packets, jint ms) {
    const char* p = env->GetStringUTFChars(path, nullptr);
    if (p == nullptr) return -ENOMEM;
    sockaddr_un a = {};
    a.sun_family = AF_UNIX;
    const bool fits = strlcpy(a.sun_path, p, sizeof a.sun_path) < sizeof a.sun_path;
    env->ReleaseStringUTFChars(path, p);
    if (!fits) return -ENAMETOOLONG;
    android::base::unique_fd s(socket(AF_UNIX, (packets ? SOCK_SEQPACKET : SOCK_STREAM) | SOCK_CLOEXEC, 0));
    const timeval t = {ms / 1000, ms % 1000 * 1000};
    ucred c = {};
    socklen_t n = sizeof c;
    if (!s.ok() || setsockopt(s.get(), SOL_SOCKET, SO_SNDTIMEO, &t, sizeof t) != 0 || setsockopt(s.get(), SOL_SOCKET, SO_RCVTIMEO, &t, sizeof t) != 0 ||
        connect(s.get(), reinterpret_cast<sockaddr*>(&a), sizeof a) != 0 || getsockopt(s.get(), SOL_SOCKET, SO_PEERCRED, &c, &n) != 0) {
        return -errno;
    }
    return peer == 0 || c.pid == peer ? s.release() : -EPERM;
}

jint rpcInnerPid(JNIEnv*, jclass, jint pid) { return innermostPid(static_cast<pid_t>(pid)); }

jstring rpcRaise(JNIEnv* env, jclass, jint pid, jint tid, jint prio) {
    static const auto raise = reinterpret_cast<int32_t (*)(pid_t, pid_t, int32_t, char*, size_t)>(dlsym(RTLD_DEFAULT, "ahl_raise"));
    if (raise == nullptr) return nullptr;   // not preloaded (jni/prio_device.c)
    char msg[400];
    int32_t r = raise(pid, tid, prio, msg, sizeof msg);
    return env->NewStringUTF(r == 0 ? msg : (std::string("error ") + msg).c_str());
}

// frameworks/native/cmds/servicemanager/Access.cpp: actionAllowedFromLookup(ctx, name, PERM) for "find" and "add"
static jboolean mayAccess(JNIEnv* env, jstring context, jstring name, const char* perm) {
    static selabel_handle* const handle = selinux_android_service_context_handle();
    if (handle == nullptr || context == nullptr || name == nullptr) return JNI_FALSE;
    const char* c = env->GetStringUTFChars(context, nullptr);
    const char* n = env->GetStringUTFChars(name, nullptr);
    char* tctx = nullptr;
    bool allowed = false;
    static std::mutex lock;   // servicemanager decides on one thread; the label handle is not shared across threads there
    std::lock_guard<std::mutex> l(lock);
    if (selabel_lookup(handle, &tctx, n, SELABEL_CTX_ANDROID_SERVICE) != 0) {
        LOG(ERROR) << "SELinux: No match for " << n << " in service_contexts.";
    } else {
        allowed = selinux_check_access(c, tctx, "service_manager", perm, nullptr) == 0;
        freecon(tctx);
    }
    env->ReleaseStringUTFChars(name, n);
    env->ReleaseStringUTFChars(context, c);
    return allowed ? JNI_TRUE : JNI_FALSE;
}
jboolean rpcMayFind(JNIEnv* env, jclass, jstring context, jstring name) { return mayAccess(env, context, name, "find"); }
jboolean rpcMayAdd(JNIEnv* env, jclass, jstring context, jstring name) { return mayAccess(env, context, name, "add"); }

// init's domain of a service whose rc names no seclabel (ComputeContextFromExecutable): the type transition on its executable's
// label, which a device's files carry as xattr; an APEX program has the label of file_contexts lines the world records for its paths
jstring rpcExecDomain(JNIEnv* env, jclass, jstring path) {
    static selabel_handle* const handle = selinux_android_file_context_handle();
    static selabel_handle* const apexHandle = [] {
        const selinux_opt opts[] = {{SELABEL_OPT_PATH, "/apex/apex_file_contexts"}};
        return selabel_open(SELABEL_CTX_FILE, opts, 1);
    }();
    if (handle == nullptr || path == nullptr) return nullptr;
    constexpr const char* kInit = "u:r:init:s0";
    const char* p = env->GetStringUTFChars(path, nullptr);
    char* fcon = nullptr;
    char* domain = nullptr;
    static std::mutex lock;   // init computes on one thread
    {
        std::lock_guard<std::mutex> l(lock);
        selabel_handle* const h = strncmp(p, "/apex/", 6) == 0 ? apexHandle : handle;
        if (h == nullptr || selabel_lookup(h, &fcon, p, S_IFREG) != 0) {
            LOG(ERROR) << "SELinux: no label for " << p << " in file_contexts";
        } else if (security_compute_create(kInit, fcon, string_to_security_class("process"), &domain) != 0) {
            LOG(ERROR) << "SELinux: no domain for " << p << " (" << fcon << ")";
        } else if (strcmp(domain, kInit) == 0) {
            LOG(ERROR) << "SELinux: " << p << " (labeled " << fcon << ") has no domain transition from " << kInit;
            freecon(domain);
            domain = nullptr;
        }
    }
    env->ReleaseStringUTFChars(path, p);
    jstring r = domain != nullptr ? env->NewStringUTF(domain) : nullptr;
    freecon(fcon);
    freecon(domain);
    return r;
}

// Root object of a refused session: servicemanager's answers to a caller its SELinux policy denies (ServiceManager.cpp)
class DeniedServiceManager : public os::BnServiceManager {
public:
    binder::Status getService(const std::string&, sp<IBinder>* out) override { *out = nullptr; return binder::Status::ok(); }
    binder::Status checkService(const std::string&, sp<IBinder>* out) override { *out = nullptr; return binder::Status::ok(); }
    binder::Status getService2(const std::string&, os::Service* out) override { return none(out); }
    binder::Status checkService2(const std::string&, os::Service* out) override { return none(out); }
    binder::Status addService(const std::string&, const sp<IBinder>&, bool, int32_t) override { return denied(); }
    binder::Status listServices(int32_t, std::vector<std::string>*) override { return denied(); }
    binder::Status registerForNotifications(const std::string&, const sp<os::IServiceCallback>&) override { return denied(); }
    binder::Status unregisterForNotifications(const std::string&, const sp<os::IServiceCallback>&) override { return denied(); }
    binder::Status isDeclared(const std::string&, bool*) override { return denied(); }
    binder::Status getDeclaredInstances(const std::string&, std::vector<std::string>*) override { return denied(); }
    binder::Status updatableViaApex(const std::string&, std::optional<std::string>*) override { return denied(); }
    binder::Status getUpdatableNames(const std::string&, std::vector<std::string>*) override { return denied(); }
    binder::Status getConnectionInfo(const std::string&, std::optional<os::ConnectionInfo>*) override { return denied(); }
    binder::Status registerClientCallback(const std::string&, const sp<IBinder>&, const sp<os::IClientCallback>&) override { return denied(); }
    binder::Status tryUnregisterService(const std::string&, const sp<IBinder>&) override { return denied(); }
    binder::Status getServiceDebugInfo(std::vector<os::ServiceDebugInfo>*) override { return denied(); }
    binder::Status checkServiceAccess(const CallerContext&, const std::string&, const std::string&, bool*) override { return denied(); }

private:
    static binder::Status none(os::Service* out) {
        *out = os::Service::make<os::Service::Tag::serviceWithMetadata>(os::ServiceWithMetadata{});
        return binder::Status::ok();
    }
    static binder::Status denied() { return binder::Status::fromExceptionCode(binder::Status::EX_SECURITY, "SELinux denied."); }
};

// The sockets of the app sandboxes: libbinder gives every connection a thread, which waits for its header without a limit. So one
// thread here accepts them, waits for the header of each and hands the connection on (RpcServer's bootstrap socket). A socket has
// at most kMaxWaiting connections without a header, the next ones wait in its queue, and as many sessions as its processes need.
constexpr size_t kMaxWaiting = 64;
constexpr auto kHeaderTime = std::chrono::seconds(30);
struct Waiting {
    android::base::unique_fd fd;
    std::chrono::steady_clock::time_point until;
};
struct Gate {
    std::string path;
    android::base::unique_fd listener, server;   // server: the other end of the RpcServer's bootstrap socket
    size_t maxSessions;
    bool accepting = true;
    std::list<Waiting> waiting;
    wp<RpcServer> rpc;
    std::list<std::chrono::steady_clock::time_point> asked;   // new sessions handed on, not made yet
};
std::mutex gGatesMutex;
std::map<std::string, std::shared_ptr<Gate>> gGates;   // with gGatesMutex: by socket path
int32_t gGateEpoll = -1;                               // with gGatesMutex: set once

// libbinder's RpcConnectionHeader (RpcWireFormat.h): 16 bytes, the size of the session's id (0: a new one) in the last two, then the id
enum class Header { kPart, kNew, kKnown, kEnded };
Header headerOf(int32_t fd) {
    uint8_t h[16 + 32];
    const ssize_t n = recv(fd, h, sizeof h, MSG_PEEK | MSG_DONTWAIT);
    if (n == 0 || (n < 0 && errno != EAGAIN && errno != EINTR)) return Header::kEnded;
    if (n < 16) return Header::kPart;
    uint16_t id;
    memcpy(&id, h + 14, sizeof id);
    if (id == 0) return Header::kNew;
    return n < 16 + std::min<ssize_t>(id, 32) ? Header::kPart : Header::kKnown;
}

// Without gGatesMutex (the server may call gateSession with its own lock): how many sessions are about to be, and how many the server has.
// Its list, not the objects alive: those of processes that ended stay as long as any service holds a binder of theirs.
size_t sessionsOf(Gate& g) {
    size_t asked;
    {
        std::lock_guard<std::mutex> l(gGatesMutex);
        const auto old = std::chrono::steady_clock::now() - std::chrono::seconds(10);
        while (!g.asked.empty() && g.asked.front() < old) g.asked.pop_front();   // failed before it was made
        asked = g.asked.size();
    }
    const sp<RpcServer> rpc = g.rpc.promote();
    return asked + (rpc != nullptr ? rpc->listSessions().size() : 0);
}

void gateSession(const std::string& path) {
    std::lock_guard<std::mutex> l(gGatesMutex);
    auto g = gGates.find(path);
    if (g != gGates.end() && !g->second->asked.empty()) g->second->asked.pop_front();
}

// hands fd on to the socket's RpcServer, without gGatesMutex
void handOn(Gate& g, int32_t fd, bool isNew) {
    if (isNew && sessionsOf(g) >= g.maxSessions) {
        LOG(ERROR) << "rpc: " << g.path << " has " << g.maxSessions << " sessions: no more";
        return;
    }
    int32_t zero = 0;
    iovec v{&zero, sizeof zero};
    char c[CMSG_SPACE(sizeof(int32_t))] = {};
    msghdr m = {};
    m.msg_iov = &v;
    m.msg_iovlen = 1;
    m.msg_control = c;
    m.msg_controllen = sizeof c;
    cmsghdr* h = CMSG_FIRSTHDR(&m);
    h->cmsg_level = SOL_SOCKET;
    h->cmsg_type = SCM_RIGHTS;
    h->cmsg_len = CMSG_LEN(sizeof(int32_t));
    memcpy(CMSG_DATA(h), &fd, sizeof fd);
    std::lock_guard<std::mutex> l(gGatesMutex);   // asked before the server has made it
    if (TEMP_FAILURE_RETRY(sendmsg(g.server.get(), &m, MSG_NOSIGNAL | MSG_DONTWAIT)) < 0) {
        PLOG(ERROR) << "rpc: a connection to " << g.path << " not handed on";
    } else if (isNew) {
        g.asked.push_back(std::chrono::steady_clock::now());
    }
}

void gateLoop() {
    for (bool some = false;;) {   // some: connections wait, whose time ends
        epoll_event e[32];
        const int32_t n = epoll_wait(gGateEpoll, e, 32, some ? 1000 : -1);
        const auto now = std::chrono::steady_clock::now();
        bool full = false;
        some = false;
        struct Ready { std::shared_ptr<Gate> gate; android::base::unique_fd fd; bool isNew; };
        std::vector<Ready> ready;
        {
            std::lock_guard<std::mutex> l(gGatesMutex);
            for (auto& [path, g] : gGates) {
                for (int32_t i = 0; i < n; i++) {
                    if (e[i].data.fd != g->listener.get()) continue;
                    android::base::unique_fd c(accept4(e[i].data.fd, nullptr, nullptr, SOCK_CLOEXEC | SOCK_NONBLOCK));
                    if (!c.ok()) { full |= errno == EMFILE || errno == ENFILE; continue; }
                    epoll_event w = {.events = EPOLLIN | EPOLLRDHUP | EPOLLET};
                    w.data.fd = c.get();
                    if (epoll_ctl(gGateEpoll, EPOLL_CTL_ADD, c.get(), &w) != 0) continue;
                    g->waiting.push_back({std::move(c), now + kHeaderTime});
                }
                for (auto w = g->waiting.begin(); w != g->waiting.end();) {
                    const bool told = std::any_of(e, e + std::max(n, 0), [&w](const epoll_event& x) { return x.data.fd == w->fd.get(); });
                    const Header h = told ? headerOf(w->fd.get()) : Header::kPart;
                    if (h == Header::kPart && now < w->until) { ++w; continue; }
                    epoll_ctl(gGateEpoll, EPOLL_CTL_DEL, w->fd.get(), nullptr);
                    if (h == Header::kNew || h == Header::kKnown) ready.push_back({g, std::move(w->fd), h == Header::kNew});
                    w = g->waiting.erase(w);
                }
                some |= !g->waiting.empty();
                if (const bool more = g->waiting.size() < kMaxWaiting; more != g->accepting) {
                    epoll_event a = {.events = more ? EPOLLIN : 0u};
                    a.data.fd = g->listener.get();
                    if (epoll_ctl(gGateEpoll, EPOLL_CTL_MOD, a.data.fd, &a) == 0) g->accepting = more;
                }
            }
        }
        for (const Ready& c : ready) handOn(*c.gate, c.fd.get(), c.isNew);
        if (full) usleep(10000);   // no descriptor free: until another connection ends
    }
}

// path served through the gate: the bootstrap socket for its RpcServer, or -1
android::base::unique_fd openGate(const std::string& path, size_t maxSessions, const sp<RpcServer>& rpc) {
    auto g = std::make_shared<Gate>();
    g->rpc = rpc;
    g->path = path;
    g->maxSessions = maxSessions;
    sockaddr_un a = {};
    a.sun_family = AF_UNIX;
    if (path.size() >= sizeof a.sun_path) return {};
    strcpy(a.sun_path, path.c_str());
    const int32_t on = 1;   // as libbinder's own listening socket (RpcServer::setupRawSocketServer)
    int32_t pair[2];
    g->listener.reset(socket(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0));
    if (!g->listener.ok() || setsockopt(g->listener.get(), SOL_SOCKET, SO_PASSCRED, &on, sizeof on) != 0 ||
        bind(g->listener.get(), reinterpret_cast<sockaddr*>(&a), sizeof a) != 0 || listen(g->listener.get(), 50) != 0 ||
        socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, pair) != 0) {
        PLOG(ERROR) << "rpc: " << path;
        return {};
    }
    g->server.reset(pair[0]);
    android::base::unique_fd bootstrap(pair[1]);
    std::lock_guard<std::mutex> l(gGatesMutex);
    if (gGateEpoll < 0) {
        gGateEpoll = epoll_create1(EPOLL_CLOEXEC);
        if (gGateEpoll < 0) return {};
        std::thread(gateLoop).detach();
    }
    epoll_event e = {.events = EPOLLIN};
    e.data.fd = g->listener.get();
    if (epoll_ctl(gGateEpoll, EPOLL_CTL_ADD, g->listener.get(), &e) != 0) return {};
    gGates[path] = g;
    return bootstrap;
}

void closeGate(const std::string& path) {
    std::lock_guard<std::mutex> l(gGatesMutex);
    gGates.erase(path);   // its descriptors close and leave the epoll set
}

jboolean rpcServe(JNIEnv* env, jclass, jstring path, jobject root, jint uid, jint sandbox, jstring context) {
    ahl::setForwardForeignBinders(true);   // binders of one app handed to another go through us (broker)
    ahl::setForwardedPidMapper(forwardedPid);
    ahl::setFileDescriptorFilter(fdFilter);   // read-only descriptors stay read only
    const char* c = env->GetStringUTFChars(path, nullptr);
    const std::string p(c);
    env->ReleaseStringUTFChars(path, c);
    std::optional<std::string> sid;
    if (context != nullptr) {
        c = env->GetStringUTFChars(context, nullptr);
        sid = c;
        env->ReleaseStringUTFChars(context, c);
    }
    sp<RpcServer> server = RpcServer::make();
    const bool app = sandbox > 1;   // as in fdFilter
    status_t st;
    if (app) {
        static const size_t ofUid = android::base::GetUintProperty<size_t>("ro.ahl.rpc.sessions", 128);
        static const size_t ofIsolated = android::base::GetUintProperty<size_t>("ro.ahl.rpc.sessions_isolated", 8);
        android::base::unique_fd bootstrap = openGate(p, uid % AID_USER_OFFSET >= AID_ISOLATED_START ? ofIsolated : ofUid, server);
        st = bootstrap.ok() ? server->setupUnixDomainSocketBootstrapServer(std::move(bootstrap)) : UNKNOWN_ERROR;
    } else {
        st = server->setupUnixDomainServer(p.c_str());
    }
    if (st != OK) {
        LOG(ERROR) << "rpc: no server at " << p << ": " << statusToString(st);
        if (app) closeGate(p);
        return JNI_FALSE;
    }
    sp<IBinder> rootBinder = ibinderForJavaObject(env, root);
    sp<IBinder> denied = sp<DeniedServiceManager>::make();
    server->setMaxThreads(ahl::kConnections);   // per session: what its client connects (rpcConnect, libbinder's UDS service manager)
    server->setSupportedFileDescriptorTransportModes({RpcSession::FileDescriptorTransportMode::UNIX});
    server->setPerSessionRootObject([rootBinder, denied, uid, sandbox, sid, app, p](wp<RpcSession> weak, const void*, size_t) {
        if (app) gateSession(p);
        sp<RpcSession> session = weak.promote();
        pid_t pid = 0;
        uid_t peerUid = 0;
        if (session == nullptr || !ahl::getCallerIdentity(session, &pid, &peerUid)) return denied;   // no peer: refused
        bool checked;
        {
            std::lock_guard<std::mutex> l(gServersMutex);
            checked = gCheckedSandboxes.count(sandbox) != 0;
        }
        uid_t forked = 0;
        if (checked && (!forkedUid(pid, &forked) || forked != static_cast<uid_t>(uid))) {
            LOG(ERROR) << "rpc: pid " << pid << " refused at the socket of uid " << uid << ": "
                       << (forked != 0 ? "forked for uid " + std::to_string(forked) : std::string("not forked by the system zygote"));
            return denied;
        }
        ahl::setCallerIdentity(session, pid, uid, sid ? sid->c_str() : nullptr);
        // a socket of no app sandbox is one process' (a native service's, the shell's): its uid is recorded at that start
        // (Process.getUidForPid); a peer in a pid namespace not seen here has no pid (0), nothing to record
        uint64_t start = 0;
        pid_t parent = -1;
        const bool record = sandbox == 0 && pid > 0 && statOf(pid, &parent, &start);
        const pid_t own = pid > 0 ? ownNamespacePid(pid) : -1;
        {
            std::lock_guard<std::mutex> l(gServersMutex);
            gPeers[pid] = Peer{sandbox, own};
            if (record) gForkedUid[pid] = Forked{static_cast<uid_t>(uid), start};
        }
        if (record) gForked.notify_all();
        return rootBinder;
    });
    std::lock_guard<std::mutex> l(gServersMutex);
    gServers[p] = server;
    server->start();
    return JNI_TRUE;
}

JavaVM* gVm;

// This thread's JNIEnv; a native thread (libbinder's, libgui's) is attached as a daemon thread.
JNIEnv* attachedEnv() {
    JNIEnv* env = nullptr;
    if (gVm->GetEnv(reinterpret_cast<void**>(&env), JNI_VERSION_1_6) == JNI_OK) return env;
    JavaVMAttachArgs args{JNI_VERSION_1_6, "ahl-sm-native", nullptr};
    return gVm->AttachCurrentThreadAsDaemon(&env, &args) == JNI_OK ? env : nullptr;
}

std::mutex gNotifyMutex;
std::map<std::string, std::vector<sp<os::IServiceCallback>>> gNotify;

// the broker's service manager (a Java object of this process) for its native code: calls go straight to it, as a service of an
// RPC session cannot be written into the Parcel of an in-process call (kernel binder: "Sending a socket binder ... prohibited")
class InProcessServiceManager : public os::BnServiceManager {
public:
    InProcessServiceManager(JNIEnv* env, jobject sm) : mSm(env->NewGlobalRef(sm)) {
        jclass c = env->GetObjectClass(sm);
        mGetService = env->GetMethodID(c, "getService", "(Ljava/lang/String;)Landroid/os/IBinder;");
        mCheckService = env->GetMethodID(c, "checkService", "(Ljava/lang/String;)Landroid/os/IBinder;");
        mAddService = env->GetMethodID(c, "addService", "(Ljava/lang/String;Landroid/os/IBinder;ZI)V");
        mListServices = env->GetMethodID(c, "listServices", "(I)[Ljava/lang/String;");
        mIsDeclared = env->GetMethodID(c, "isDeclared", "(Ljava/lang/String;)Z");
        mGetDeclaredInstances = env->GetMethodID(c, "getDeclaredInstances", "(Ljava/lang/String;)[Ljava/lang/String;");
        mUpdatableViaApex = env->GetMethodID(c, "updatableViaApex", "(Ljava/lang/String;)Ljava/lang/String;");
        mGetUpdatableNames = env->GetMethodID(c, "getUpdatableNames", "(Ljava/lang/String;)[Ljava/lang/String;");
    }
    binder::Status getService(const std::string& name, sp<IBinder>* out) override { return binderCall(mGetService, name, out); }
    binder::Status checkService(const std::string& name, sp<IBinder>* out) override { return binderCall(mCheckService, name, out); }
    binder::Status getService2(const std::string& name, os::Service* out) override { return serviceCall(mGetService, name, out); }
    binder::Status checkService2(const std::string& name, os::Service* out) override { return serviceCall(mCheckService, name, out); }
    binder::Status addService(const std::string& name, const sp<IBinder>& service, bool allowIsolated, int32_t dumpPriority) override {
        JNIEnv* env = attachedEnv();
        jstring n = env->NewStringUTF(name.c_str());
        jobject b = javaObjectForIBinder(env, service);
        env->CallVoidMethod(mSm, mAddService, n, b, static_cast<jboolean>(allowIsolated), static_cast<jint>(dumpPriority));
        env->DeleteLocalRef(b);
        env->DeleteLocalRef(n);
        return pendingException(env);
    }
    binder::Status listServices(int32_t dumpPriority, std::vector<std::string>* out) override {
        JNIEnv* env = attachedEnv();
        return strings(env, static_cast<jobjectArray>(env->CallObjectMethod(mSm, mListServices, static_cast<jint>(dumpPriority))), out);
    }
    // called directly, without a Parcel, when the Java service manager adds the service (an RPC binder cannot go through one)
    binder::Status registerForNotifications(const std::string& name, const sp<os::IServiceCallback>& cb) override {
        std::lock_guard<std::mutex> l(gNotifyMutex);
        gNotify[name].push_back(cb);
        return binder::Status::ok();
    }
    binder::Status unregisterForNotifications(const std::string& name, const sp<os::IServiceCallback>& cb) override {
        std::lock_guard<std::mutex> l(gNotifyMutex);
        auto& v = gNotify[name];
        for (auto i = v.begin(); i != v.end(); ++i) {
            if (IInterface::asBinder(*i) == IInterface::asBinder(cb)) { v.erase(i); break; }
        }
        return binder::Status::ok();
    }
    binder::Status isDeclared(const std::string& name, bool* out) override {
        JNIEnv* env = attachedEnv();
        jstring n = env->NewStringUTF(name.c_str());
        *out = env->CallBooleanMethod(mSm, mIsDeclared, n);
        env->DeleteLocalRef(n);
        return pendingException(env);
    }
    binder::Status getDeclaredInstances(const std::string& iface, std::vector<std::string>* out) override {
        return stringsCall(mGetDeclaredInstances, iface, out);
    }
    binder::Status updatableViaApex(const std::string& name, std::optional<std::string>* out) override {
        JNIEnv* env = attachedEnv();
        jstring n = env->NewStringUTF(name.c_str());
        jstring r = static_cast<jstring>(env->CallObjectMethod(mSm, mUpdatableViaApex, n));
        env->DeleteLocalRef(n);
        binder::Status s = pendingException(env);
        if (r != nullptr) {
            const char* c = env->GetStringUTFChars(r, nullptr);
            *out = std::string(c);
            env->ReleaseStringUTFChars(r, c);
            env->DeleteLocalRef(r);
        } else *out = std::nullopt;
        return s;
    }
    binder::Status getUpdatableNames(const std::string& apex, std::vector<std::string>* out) override {
        return stringsCall(mGetUpdatableNames, apex, out);
    }
    // no lazy services and no accessors here; access checks are the Java service manager's (Broker.Sm.canFind)
    binder::Status getConnectionInfo(const std::string&, std::optional<os::ConnectionInfo>* out) override {
        *out = std::nullopt;
        return binder::Status::ok();
    }
    binder::Status registerClientCallback(const std::string&, const sp<IBinder>&, const sp<os::IClientCallback>&) override {
        return binder::Status::fromExceptionCode(binder::Status::EX_UNSUPPORTED_OPERATION);
    }
    binder::Status tryUnregisterService(const std::string&, const sp<IBinder>&) override {
        return binder::Status::fromExceptionCode(binder::Status::EX_UNSUPPORTED_OPERATION);
    }
    binder::Status getServiceDebugInfo(std::vector<os::ServiceDebugInfo>* out) override {
        out->clear();
        return binder::Status::ok();
    }
    binder::Status checkServiceAccess(const CallerContext&, const std::string&, const std::string&, bool*) override {
        return binder::Status::fromExceptionCode(binder::Status::EX_UNSUPPORTED_OPERATION);
    }

private:
    static binder::Status pendingException(JNIEnv* env) {
        jthrowable e = env->ExceptionOccurred();
        if (e == nullptr) return binder::Status::ok();
        env->ExceptionClear();
        env->PushLocalFrame(8);   // a native thread's references would stay for its life
        int32_t code = binder::Status::EX_ILLEGAL_STATE;
        if (env->IsInstanceOf(e, env->FindClass("java/lang/SecurityException"))) code = binder::Status::EX_SECURITY;
        else if (env->IsInstanceOf(e, env->FindClass("java/lang/IllegalArgumentException"))) code = binder::Status::EX_ILLEGAL_ARGUMENT;
        else if (env->IsInstanceOf(e, env->FindClass("java/lang/NullPointerException"))) code = binder::Status::EX_NULL_POINTER;
        else if (env->IsInstanceOf(e, env->FindClass("java/lang/UnsupportedOperationException"))) code = binder::Status::EX_UNSUPPORTED_OPERATION;
        jstring m = static_cast<jstring>(env->CallObjectMethod(e, env->GetMethodID(env->FindClass("java/lang/Throwable"), "toString", "()Ljava/lang/String;")));
        std::string msg;
        if (m != nullptr) {
            const char* c = env->GetStringUTFChars(m, nullptr);
            msg = c;
            env->ReleaseStringUTFChars(m, c);
        }
        env->PopLocalFrame(nullptr);
        env->DeleteLocalRef(e);
        return binder::Status::fromExceptionCode(code, String8(msg.c_str()));
    }
    binder::Status binderCall(jmethodID m, const std::string& name, sp<IBinder>* out) {
        JNIEnv* env = attachedEnv();
        jstring n = env->NewStringUTF(name.c_str());
        jobject b = env->CallObjectMethod(mSm, m, n);
        env->DeleteLocalRef(n);
        binder::Status s = pendingException(env);
        *out = s.isOk() && b != nullptr ? ibinderForJavaObject(env, b) : nullptr;
        if (b != nullptr) env->DeleteLocalRef(b);
        return s;
    }
    binder::Status serviceCall(jmethodID m, const std::string& name, os::Service* out) {
        sp<IBinder> b;
        binder::Status s = binderCall(m, name, &b);
        os::ServiceWithMetadata w;
        w.service = b;   // null: not found, as servicemanager answers
        w.isLazyService = false;
        *out = os::Service::make<os::Service::Tag::serviceWithMetadata>(w);
        return s;
    }
    binder::Status stringsCall(jmethodID m, const std::string& arg, std::vector<std::string>* out) {
        JNIEnv* env = attachedEnv();
        jstring a = env->NewStringUTF(arg.c_str());
        jobjectArray r = static_cast<jobjectArray>(env->CallObjectMethod(mSm, m, a));
        env->DeleteLocalRef(a);
        return strings(env, r, out);
    }
    static binder::Status strings(JNIEnv* env, jobjectArray r, std::vector<std::string>* out) {
        binder::Status s = pendingException(env);
        out->clear();
        if (r == nullptr) return s;
        for (jsize i = 0; i < env->GetArrayLength(r); i++) {
            jstring e = static_cast<jstring>(env->GetObjectArrayElement(r, i));
            const char* c = env->GetStringUTFChars(e, nullptr);
            out->emplace_back(c);
            env->ReleaseStringUTFChars(e, c);
            env->DeleteLocalRef(e);
        }
        env->DeleteLocalRef(r);
        return s;
    }
    const jobject mSm;
    jmethodID mGetService, mCheckService, mAddService, mListServices, mIsDeclared, mGetDeclaredInstances, mUpdatableViaApex,
            mGetUpdatableNames;
};

bool gServiceManagerInProcess = false;
void rpcSetServiceManager(JNIEnv* env, jclass, jobject sm) {
    gServiceManagerInProcess = true;
    setDefaultServiceManager(getServiceManagerShimFromAidlServiceManagerForTests(sp<InProcessServiceManager>::make(env, sm)));
}

void rpcServiceAdded(JNIEnv* env, jclass, jstring name, jobject service) {
    const char* c = env->GetStringUTFChars(name, nullptr);
    const std::string n(c);
    env->ReleaseStringUTFChars(name, c);
    std::vector<sp<os::IServiceCallback>> cbs;
    {
        std::lock_guard<std::mutex> l(gNotifyMutex);
        auto i = gNotify.find(n);
        if (i != gNotify.end()) cbs = i->second;
    }
    if (cbs.empty()) return;
    const sp<IBinder> b = ibinderForJavaObject(env, service);
    for (const auto& cb : cbs) (void)cb->onRegistration(n, b);
}

// as android_os_ServiceManager.cpp has it, but the native wait would pass an RPC binder through an in-process Parcel, which libbinder
// refuses: so it asks the Java service manager itself, as often as libbinder would (and starts a declared HAL)
jobject serviceManagerWaitForService(JNIEnv* env, jclass clazz, jstring name) {
    if (gServiceManagerInProcess) {
        const jmethodID check = env->GetStaticMethodID(clazz, "checkService", "(Ljava/lang/String;)Landroid/os/IBinder;");
        for (uint32_t i = 0;; i++) {
            jobject b = env->CallStaticObjectMethod(clazz, check, name);
            if (env->ExceptionCheck() || b != nullptr) return b;
            usleep(i < 10 ? 10000 : 100000);   // 10 ms at first, then 100 ms
        }
    }
    const char* c = env->GetStringUTFChars(name, nullptr);
    const String16 n(c);
    env->ReleaseStringUTFChars(name, c);
    sp<IBinder> service = defaultServiceManager()->waitForService(n);
    return service == nullptr ? nullptr : javaObjectForIBinder(env, service);
}

// a native reference of the broker's service manager to a service with client callbacks, as servicemanager holds one, so that
// the Java proxy lives only while this process uses the service; the binder's death runs the Java Runnable
struct HeldService : public IBinder::DeathRecipient {
    sp<IBinder> binder;
    jobject died = nullptr;   // global
    ~HeldService() override { if (died != nullptr) attachedEnv()->DeleteGlobalRef(died); }
    void binderDied(const wp<IBinder>&) override {
        JNIEnv* env = attachedEnv();
        env->CallVoidMethod(died, env->GetMethodID(env->FindClass("java/lang/Runnable"), "run", "()V"));
        if (env->ExceptionCheck()) {
            env->ExceptionDescribe();
            env->ExceptionClear();
        }
    }
};

jlong rpcHold(JNIEnv* env, jclass, jobject binder, jobject died) {
    auto* h = new sp<HeldService>(sp<HeldService>::make());
    (*h)->binder = ibinderForJavaObject(env, binder);
    (*h)->died = env->NewGlobalRef(died);
    if ((*h)->binder == nullptr || (*h)->binder->linkToDeath(*h) != OK) {
        delete h;
        return 0;
    }
    return reinterpret_cast<jlong>(h);
}

jobject rpcHeld(JNIEnv* env, jclass, jlong handle) {
    return javaObjectForIBinder(env, (*reinterpret_cast<sp<HeldService>*>(handle))->binder);
}

jint rpcHeldReferences(JNIEnv*, jclass, jlong handle) {
    return (*reinterpret_cast<sp<HeldService>*>(handle))->binder->getStrongCount();
}

void rpcRelease(JNIEnv*, jclass, jlong handle) {
    auto* h = reinterpret_cast<sp<HeldService>*>(handle);
    (void)(*h)->binder->unlinkToDeath(*h, nullptr, 0);
    delete h;
}

void rpcStop(JNIEnv* env, jclass, jstring path) {
    const char* c = env->GetStringUTFChars(path, nullptr);
    const std::string p(c);
    env->ReleaseStringUTFChars(path, c);
    std::lock_guard<std::mutex> l(gServersMutex);
    auto it = gServers.find(p);
    if (it == gServers.end()) return;
    unlink(p.c_str());
    closeGate(p);
    std::thread([server = it->second]() mutable {
        server->shutdown();   // waits for its sessions' threads
        (void)attachedEnv();   // the last reference ends the root object, a Java one: ~JavaBBinder needs this thread's JNIEnv
        server.clear();
        gVm->DetachCurrentThread();
    }).detach();
    gServers.erase(it);
}

void rpcEndSessions(JNIEnv* env, jclass, jstring path, jint pid) {
    std::vector<sp<RpcServer>> servers;
    {
        std::lock_guard<std::mutex> l(gServersMutex);
        if (path == nullptr) {
            for (const auto& [p, s] : gServers) servers.push_back(s);
        } else {
            const char* c = env->GetStringUTFChars(path, nullptr);
            auto it = gServers.find(c);
            env->ReleaseStringUTFChars(path, c);
            if (it != gServers.end()) servers.push_back(it->second);
        }
        gPeers.erase(pid);
    }
    for (const sp<RpcServer>& server : servers) {
        for (const sp<RpcSession>& session : server->listSessions()) {
            pid_t peer = 0;
            uid_t uid = 0;
            if (ahl::getCallerIdentity(session, &peer, &uid) && peer == static_cast<pid_t>(pid)) (void)session->shutdownAndWait(false);
        }
    }
}

const JNINativeMethod gRpc[] = {
        {"connect", "(Ljava/lang/String;IZ)Landroid/os/IBinder;", (void*)rpcConnect},
        {"serve", "(Ljava/lang/String;Landroid/os/IBinder;IILjava/lang/String;)Z", (void*)rpcServe},
        {"stop", "(Ljava/lang/String;)V", (void*)rpcStop},
        {"connectTo", "(Ljava/lang/String;IZI)I", (void*)rpcConnectTo},
        {"checked", "(I)V", (void*)rpcChecked},
        {"forking", "()J", (void*)rpcForking},
        {"forked", "(II)V", (void*)rpcForked},
        {"forkEnded", "(J)V", (void*)rpcForkEnded},
        {"uidOf", "(I)I", (void*)rpcUidOf},
        {"endSessions", "(Ljava/lang/String;I)V", (void*)rpcEndSessions},
        {"setServiceManager", "(Landroid/os/IBinder;)V", (void*)rpcSetServiceManager},
        {"serviceAdded", "(Ljava/lang/String;Landroid/os/IBinder;)V", (void*)rpcServiceAdded},
        {"innerPid", "(I)I", (void*)rpcInnerPid},
        {"serveSmaps", "(Ljava/lang/String;)Z", (void*)rpcServeSmaps},
        {"stopSmaps", "(Ljava/lang/String;)V", (void*)rpcStopSmaps},
        {"serveDns", "(Ljava/lang/String;)Z", (void*)rpcServeDns},
        {"stopDns", "(Ljava/lang/String;)V", (void*)rpcStopDns},
        {"raise", "(III)Ljava/lang/String;", (void*)rpcRaise},
        {"mayFind", "(Ljava/lang/String;Ljava/lang/String;)Z", (void*)rpcMayFind},
        {"mayAdd", "(Ljava/lang/String;Ljava/lang/String;)Z", (void*)rpcMayAdd},
        {"execDomain", "(Ljava/lang/String;)Ljava/lang/String;", (void*)rpcExecDomain},
        {"hold", "(Landroid/os/IBinder;Ljava/lang/Runnable;)J", (void*)rpcHold},
        {"held", "(J)Landroid/os/IBinder;", (void*)rpcHeld},
        {"heldReferences", "(J)I", (void*)rpcHeldReferences},
        {"release", "(J)V", (void*)rpcRelease},
};
const JNINativeMethod gServiceManager[] = {
        {"waitForServiceNative", "(Ljava/lang/String;)Landroid/os/IBinder;", (void*)serviceManagerWaitForService},
};
} // namespace

JNIEXPORT jint JNI_OnLoad(JavaVM* vm, void*) {
    JNIEnv* env = nullptr;
    gVm = vm;
    if (vm->GetEnv(reinterpret_cast<void**>(&env), JNI_VERSION_1_6) != JNI_OK) return JNI_ERR;
    if (env->RegisterNatives(env->FindClass("ahl/Rpc"), gRpc, sizeof gRpc / sizeof gRpc[0]) != 0) return JNI_ERR;
    if (env->RegisterNatives(env->FindClass("android/os/ServiceManager"), gServiceManager, 1) != 0) return JNI_ERR;
    setHandedOverSmaps(handedOverSmaps);
    return JNI_VERSION_1_6;
}

// JNI_OnLoad of libahl_d_rt, loaded by the broker as a process of the device build (app_process64, which has started
// AndroidRuntime): the ahl.Rpc natives
//   IBinder connect(String socketPath, int peerUid, boolean threadPool)
//       RpcSession::setupUnixDomainClient -> root object as BinderProxy, and as the process's C++ service manager; calls from the peer (broker) arrive
//       with Binder.getCallingUid() == peerUid; the session's connections: RpcSession::kConnections in both directions
//       (threadPool false: none for calls into this process)
//   boolean serve(String socketPath, IBinder root, int uid, int sandbox)
//       RpcServer::setupUnixDomainServer, root = Java Binder; listens when it returns. Every session of this socket gets the
//       (an app sandbox, checked(): each of its sockets serves only a process the system zygote forked for the socket's
//       uid, forked(), or a descendant of one; any other peer gets no root object: another uid's process of a sandbox
//       with several uids, an isolated process at its app's socket, an app's process at an isolated one's)
//       caller identity (SO_PEERCRED pid as this process sees it, uid): the socket is bound into one app sandbox only,
//       whose user namespace uid the kernel reports as our own uid. The pid is never the app's pid in its own pid
//       namespace: every sandbox counts from 1 there, so that pid may be this process' own (ActivityManagerService
//       grants MY_PID everything) or another app's. Binders of one session handed to another are forwarded
//       (RpcSession::setForwardForeignBinders) with the original caller's uid, and with its pid as the kernel's binder
//       gives it where the receiver is an app's process: the one of its own pid namespace when the receiver is in the
//       same app sandbox (sandbox, the same non-zero number for the sockets of one sandbox), else 0; a native service
//       (sandbox 0) gets the pid as this process sees it (forwardedPid). RPC threads are attached to the VM by libbinder (patch frameworks/native).
//   void stop(String socketPath)   ends serving: the socket is removed at once, its sessions and threads end
//   void endSessions(String socketPath, int pid)   ends the sessions of the socket whose peer is PID (as this process sees
//       it), of every socket for socketPath null: a process' session ends with the process, also where another process holds
//       duplicates of its descriptors (whose data no server reads anyway: libbinder RpcTransportRaw reads only the peer's)
//   void setServiceManager(IBinder sm)   sm (the broker's) as the process's C++ service manager
// and android.os.ServiceManager.waitForServiceNative for a service manager in the process (serviceManagerWaitForService)
//   int innerPid(int pid)   the pid that process PID (as this process sees it) has in its own pid namespace, PID if unknown
//   boolean serveSmaps(String path), void stopSmaps(String path)   the datagram socket of an app sandbox on which its processes
//       hand over a descriptor of their own /proc/self/smaps (ahl.ProcessMemory), kept with the record of each one's fork for
//       Debug.getMemoryInfo and Debug.getPss of this process (frameworks-base-0026); each kept or refused one logged
//   String raise(int pid, int tid, int prio)   thread priority (ahl.Priority): jni/prio.c's ahl_raise, null without it
//   long hold(IBinder b, Runnable died), IBinder held(long), int heldReferences(long), void release(long)   the service
//       manager's native reference to a service with client callbacks (ahl.ClientCallbacks), and the count of its clients
//   boolean mayFind(String context, String name)   servicemanager's Access::canFind for a caller of that context: the
//       service's context from service_contexts, the decision from AOSP's compiled policy (AHL_SELINUX_POLICY,
//       external-selinux-0001)
//   boolean mayAdd(String context, String name)    its Access::canAdd: the same for adding the service
// and, once connected (an app process), the thread priority request to the broker for setpriority() of libahluid.so
// (jni/ahlprio.c): service "ahl.thread_priority" (ahl.Priority), transaction 1 (tid, niceness) -> 0 or an errno.
#include <android-base/logging.h>
#include <android-base/unique_fd.h>
#include <android/os/BnServiceManager.h>
#include <android/os/IServiceManager.h>
#include <binder/IServiceManager.h>
#include <binder/Parcel.h>
#include <binder/RpcServer.h>
#include <binder/RpcSession.h>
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
#include <sys/mman.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/statfs.h>
#include <sys/statvfs.h>
#include <sys/time.h>
#include <sys/un.h>
#include <unistd.h>
#include <chrono>
#include <condition_variable>
#include <map>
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
// core/jni/android_os_Debug.cpp (frameworks-base-0026): where Debug reads the memory of a process this one may not open
extern void setHandedOverSmaps(int (*source)(pid_t pid));
} // namespace android

using namespace android;

namespace {
// Thread priority above what this process may set itself: asked of the broker for this thread (jni/ahlprio.c). Runs
// where setpriority() is called (in ART with its thread list locked): native binder only, nothing of the VM.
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
    // the connections of a process of the kernel's binder, in both directions (RpcSession::kConnections); a process
    // that takes no calls has no threads for them, as one that never starts ProcessState's thread pool
    session->setMaxIncomingThreads(threadPool ? RpcSession::kConnections : 0);
    session->setMaxOutgoingConnections(RpcSession::kConnections);
    session->setFileDescriptorTransportMode(RpcSession::FileDescriptorTransportMode::UNIX); // fds as SCM_RIGHTS
    status_t st = session->setupUnixDomainClient(p);
    env->ReleaseStringUTFChars(path, p);
    if (st != OK) { LOG(ERROR) << "setupUnixDomainClient: " << statusToString(st); return nullptr; }
    session->setCallerIdentity(0, peerUid); // peer pid is outside our pid namespace
    session->setTrustForwardedCaller(true);  // the broker forwards other apps' calls with their identity
    // every remote binder of this process comes through this session: Parcels without a target (Parcel.obtain() in
    // app-compiled AIDL proxies) are crafted for it
    Parcel::setDefaultRpcSession(session);
    sp<IBinder> root = session->getRootObject();
    // native code (libandroid, libbinder_ndk): the same service manager, as defaultServiceManager() on a device
    setDefaultServiceManager(getServiceManagerShimFromAidlServiceManagerForTests(os::IServiceManager::asInterface(root)));
    // thread priority over the broker (libahluid.so's setpriority; not there: as the kernel answers)
    if (auto set = reinterpret_cast<void (*)(int32_t (*)(pid_t, int32_t))>(dlsym(RTLD_DEFAULT, "ahl_set_raise"))) set(raiseByBroker);
    return javaObjectForIBinder(env, root);
}

// The pid a process has in its own (innermost) pid namespace, from /proc/PID/status "NSpid:" (pid as seen here first),
// -1 if that is not readable.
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

// ... PID if unknown: apps run in their own pid namespace and know themselves by that pid (Process.myPid()).
pid_t innermostPid(pid_t pid) {
    const pid_t r = ownNamespacePid(pid);
    return r > 0 ? r : pid;
}

std::mutex gServersMutex;
std::map<std::string, sp<RpcServer>> gServers;   // by socket path
// A session's peer: its sandbox (0: none, ahl.Rpc.serve), and its pid in its own pid namespace (ownNamespacePid), read
// when it opens the session: a process keeps both for its life.
struct Peer {
    int32_t sandbox;
    pid_t own;
};
std::map<pid_t, Peer> gPeers;                    // with gServersMutex: by the peer's pid as seen here

// The sockets of an app sandbox serve the processes AOSP's zygote forked for their uid (ahl.SystemZygote): which uid a
// process of the sandbox has is known from its fork alone. The kernel reports the sandbox's one uid for all of them
// (SO_PEERCRED): the app's processes, its isolated processes (their own sockets), and in the shared sandbox the processes
// of all the system's packages. A process is its pid together with its start time (/proc/PID/stat): a pid an ended process
// had names another process later (pid reuse), which the record of the fork does not describe.
struct Forked {
    uid_t uid;
    uint64_t start;   // in clock ticks after boot, /proc/PID/stat field 22
};
std::set<int32_t> gCheckedSandboxes;             // with gServersMutex
std::map<pid_t, Forked> gForkedUid;              // with gServersMutex: pid (as seen here) -> its fork
std::condition_variable gForked;
// The forks the system zygote has asked an app's zygote for and not recorded yet (rpcForking, rpcForkEnded), with
// gServersMutex: each has the number it was asked with, gForkSeq the last one given.
uint64_t gForkSeq;
std::set<uint64_t> gForking;

// /proc/PID/stat: the parent and the start time, false when there is no such process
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

// /proc/TID/status "Tgid:": the process of thread tid (as seen here), tid itself for a process' main thread; 0 if none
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

// The uid pid or its nearest forked ancestor (a process an app started itself) was forked for, with gServersMutex held; a
// thread's is its process' (Process.getUidForPid of a tid, as the kernel's Uid of /proc/TID/status). An entry of a pid that
// names another process now (its start time differs) is dropped.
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

// recordedUid; a process just forked may connect before ahl.SystemZygote has its pid: waits for the entry while a fork
// that was asked for before is not recorded yet (the process that connects exists, so a fork asked for later is not its
// own), 5 s at most (an app's zygote that does not answer). With none of those there is nothing to wait for: a process
// without an entry is no fork of the system zygote.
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

// Process.getUidForPid in this process (frameworks-base-0022): the uid of the record, -1 without one
jint rpcUidOf(JNIEnv*, jclass, jint pid) {
    std::lock_guard<std::mutex> l(gServersMutex);
    uid_t uid = 0;
    return recordedUid(pid, &uid) ? static_cast<jint>(uid) : -1;
}

void rpcChecked(JNIEnv*, jclass, jint sandbox) {
    std::lock_guard<std::mutex> l(gServersMutex);
    gCheckedSandboxes.insert(sandbox);
}

// The descriptors processes handed over of their own /proc/self/smaps (ahl.ProcessMemory): libahl_d_appzygote opens and
// sends it at the zygote's specialization, before any code of the app, so the first one of a process the system zygote
// forked is its own (it can open no other process' smaps: its processes are not dumpable). Each is kept with the process'
// start time; it is read for that process only while the record of its fork names the same process (pid reuse), and
// closed when the process ends: its end reported (rpcForked), or found at the next hand-over. A process' later one comes
// from the app's own code and is refused; so is one of a process not (yet) recorded as forked beyond kMaxUnforkedSmaps of
// its sandbox (a sandbox fills its own share only).
struct HandedOver {
    uint64_t start;
    android::base::unique_fd fd;
    uint32_t sandbox;   // the socket it came on (serveSmaps)
};
std::map<pid_t, HandedOver> gSmaps;   // with gServersMutex: pid (as seen here) -> its smaps
constexpr size_t kMaxUnforkedSmaps = 64;

// Drops the descriptors of processes that ended (their pid gone or another process' now), with gServersMutex held.
void dropEndedSmaps() {
    for (auto it = gSmaps.begin(); it != gSmaps.end();) {
        pid_t parent = -1;
        uint64_t start = 0;
        if (statOf(it->first, &parent, &start) && start == it->second.start) { ++it; continue; }
        LOG(INFO) << "smaps of pid " << it->first << ": closed, the process ended";
        it = gSmaps.erase(it);
    }
}

// A descriptor of a /proc/PID/smaps file of procfs, read only, of the process inner (its pid in its own pid namespace):
// the path the kernel gives for it ends in /INNER/smaps (opened as /proc/self/smaps by that process). Else why not.
const char* notOwnSmaps(int fd, pid_t inner) {
    struct statfs fs;
    struct stat st;
    if (fstatfs(fd, &fs) != 0 || fs.f_type != PROC_SUPER_MAGIC) return "not a file of procfs";
    const int flags = fcntl(fd, F_GETFL);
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

// The descriptor process pid (as seen here, from the kernel's credentials of the message) handed over on the socket of
// sandbox: kept (nullptr), else why not (closed).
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

// The sockets the hand-overs come on, one per app sandbox (ahl.ProcessMemory; box.sh appzygote: /dev/socket/ahl_smaps):
// datagrams, so that no sender waits (libahl_d_appzygote sends without blocking; a full queue refuses it at once) and one
// sandbox's messages fill its own queue only. The sender is the kernel's credentials of each message (SO_PASSCRED), its pid
// as seen here. One thread takes one message of each ready socket in turn: a sandbox that sends without end delays no other.
std::mutex gSmapsSocketsMutex;
std::map<std::string, std::pair<int, uint32_t>> gSmapsSockets;   // with gSmapsSocketsMutex: path -> its socket, its number
uint32_t gSmapsSandboxes;                                         // with gSmapsSocketsMutex: numbers given
int gSmapsEpoll = -1;
std::map<pid_t, uint32_t> gSmapsRefusals;   // the receiving thread's: refusals logged per pid (the first ones only)

void receiveSmaps(int sock, uint32_t sandbox) {
    char byte;
    struct iovec v = {.iov_base = &byte, .iov_len = 1};
    union { struct cmsghdr h; char c[CMSG_SPACE(sizeof(struct ucred)) + CMSG_SPACE(sizeof(int) * 4)]; } u;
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
            for (size_t i = 0; i < (c->cmsg_len - CMSG_LEN(0)) / sizeof(int); i++) {
                int fd;
                memcpy(&fd, CMSG_DATA(c) + i * sizeof(int), sizeof fd);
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
        const int n = epoll_wait(gSmapsEpoll, e, 16, -1);
        for (int i = 0; i < n; i++) {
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
    const int on = 1;
    const int s = socket(AF_UNIX, SOCK_DGRAM | SOCK_CLOEXEC | SOCK_NONBLOCK, 0);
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

// setHandedOverSmaps' source: a duplicate of the descriptor pid handed over, while the record of its fork names the
// same process; -1 for any other
int handedOverSmaps(pid_t pid) {
    std::lock_guard<std::mutex> l(gServersMutex);
    auto h = gSmaps.find(pid);
    auto forked = gForkedUid.find(pid);
    if (h == gSmaps.end() || forked == gForkedUid.end() || forked->second.start != h->second.start) return -1;
    return fcntl(h->second.fd.get(), F_DUPFD_CLOEXEC, 0);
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

// RpcSession::setForwardedPidMapper: the pid a forwarded call's receiver gets for its caller (AHL 8.3 §5: the kernel's pid
// of the peer, never what the caller says). Every sandbox has a pid namespace of its own inside this process' one.
//  - The receiver is a process of no app sandbox (ahl.Hals: a native service, in its own pid namespace or in this one):
//    the caller's pid as this process sees it, the one ActivityManagerService knows the process by (a native service
//    asks it about its clients: ProcessInfoService). In a pid namespace of its own the receiver has that number for one
//    process only, itself (AOSP's services take a call with their own pid for their own): another process whose number
//    is the receiver's own pid there has pid 0, and so has every caller of a receiver whose own pid is not known.
//  - The receiver is a process of an app sandbox: the caller's pid of that sandbox' namespace if it is in the same one,
//    else 0, as the kernel's binder gives a caller without a pid in the receiver's namespace.
// A pid's entry is that of the last session it opened: a process that reuses a pid replaces it with its first session,
// before it can call or be called.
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

// RpcSession::setFileDescriptorFilter (frameworks-native-0051), AHL 8.3 §15: a read-only descriptor of a regular file that
// goes to an app's process (an app sandbox, its isolated processes included) and is not its own uid group's stays read only
// there. Every process of the world has one kernel uid, so owner and mode bits do not keep it read only: opened again by
// /proc/self/fd/N it would be writable. In this order: unchanged where its mount is read only or it is a memfd sealed for
// writing; else the reader's descriptor of the same file (box.sh reader: a view of the storage and the apps' data that is
// read only, same st_dev and st_ino); else a private copy, sealed (a memfd up to kCopyMax, above a file of the copies'
// directory the reader opens, then removed). Nothing is decided about who may read what: that was the sender's.
constexpr off_t kCopyMax = 64 << 20;
std::mutex gReaderMutex;
int32_t gReader = -1;   // with gReaderMutex: the connection to the reader

// the reader's descriptor of the file of fd (path as /proc/self/fd shows it), or -errno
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
            const timeval t = {2, 0};   // a reader that hangs costs a call no more
            if (s < 0 || setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &t, sizeof t) != 0 ||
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

// fd's file, the same and read only: the descriptor (fd's, as the reader's) or -errno
int32_t sameReadOnly(int32_t fd, int32_t got) {
    if (got < 0) return got;
    struct stat a, b;
    struct statvfs v;
    if (got >= 0 && fstat(fd, &a) == 0 && fstat(got, &b) == 0 && fstatvfs(got, &v) == 0 && a.st_dev == b.st_dev &&
        a.st_ino == b.st_ino && (v.f_flag & ST_RDONLY) != 0) {
        return got;
    }
    close(got);
    return -EXDEV;
}

// a private copy of fd's content (size bytes), sealed, read only: the descriptor or -errno
int32_t privateCopy(int32_t fd, off_t size) {
    char buf[65536];
    if (size <= kCopyMax) {
        int32_t m = memfd_create("ahl-copy", MFD_CLOEXEC | MFD_ALLOW_SEALING);
        if (m < 0) return -errno;
        for (off_t at = 0;;) {
            const ssize_t n = pread(fd, buf, sizeof buf, at);   // pread: the sender's offset stays
            if (n < 0 && errno == EINTR) continue;
            if (n < 0 || (n > 0 && write(m, buf, n) != n)) { const int32_t e = errno; close(m); return -e; }
            if (n == 0) break;
            at += n;
        }
        int32_t r = -EIO;
        if (fcntl(m, F_ADD_SEALS, F_SEAL_SHRINK | F_SEAL_GROW | F_SEAL_WRITE | F_SEAL_SEAL) == 0) {
            const std::string p = "/proc/self/fd/" + std::to_string(m);
            r = open(p.c_str(), O_RDONLY | O_CLOEXEC);
            if (r < 0) r = -errno;
        } else {
            r = -errno;
        }
        close(m);
        return r;
    }
    const char* dir = getenv("AHL_READER_COPIES");
    if (dir == nullptr) return -ENOENT;
    char p[PATH_MAX];
    snprintf(p, sizeof p, "%s/copy-%d-XXXXXX", dir, getpid());
    int32_t c = mkostemp(p, O_CLOEXEC);
    if (c < 0) return -errno;
    int32_t r = 0;
    for (off_t at = 0;;) {
        const ssize_t n = pread(fd, buf, sizeof buf, at);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0 || (n > 0 && write(c, buf, n) != n)) { r = -errno; break; }
        if (n == 0) break;
        at += n;
    }
    if (r == 0) r = sameReadOnly(c, askReader(c, p, 0));
    unlink(p);
    close(c);
    return r;
}

int fdFilter(int fd, pid_t receiverPid, uid_t receiverUid, pid_t senderPid, uid_t senderUid) {
    {
        std::lock_guard<std::mutex> l(gServersMutex);
        auto receiver = gPeers.find(receiverPid);
        // a native service (0), the system's packages (SystemZygote.SYSTEM, 1): not an app
        if (receiver == gPeers.end() || receiver->second.sandbox <= 1) return fd;
        auto sender = senderPid > 0 ? gPeers.find(senderPid) : gPeers.end();
        if (sender != gPeers.end() && sender->second.sandbox == receiver->second.sandbox && senderUid == receiverUid) return fd;
    }
    const int32_t flags = fcntl(fd, F_GETFL);
    struct stat st;
    struct statfs fs;
    if (flags < 0 || fstat(fd, &st) != 0 || fstatfs(fd, &fs) != 0) return fd;   // not sent anyway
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
    if (l[0] == '/') {
        r = sameReadOnly(fd, askReader(fd, l, path ? O_PATH : 0));
    }
    if (r >= 0) return r;
    const int32_t c = path ? -EACCES : privateCopy(fd, st.st_size);
    LOG(INFO) << "rpc: a read-only descriptor of " << l << " for pid " << receiverPid << ": not the reader's ("
              << strerror(-r) << "), " << (c >= 0 ? std::string("a private copy") : std::string("not handed on: ") + strerror(-c));
    return c;
}

// ahl.Fuse's large copies: the reader's view of the file at path (fd), as privateCopy's
jint rpcReaderView(JNIEnv* env, jclass, jint fd, jstring path) {
    const char* p = env->GetStringUTFChars(path, nullptr);
    if (p == nullptr) return -ENOMEM;
    const int32_t r = sameReadOnly(fd, askReader(fd, p, 0));
    env->ReleaseStringUTFChars(path, p);
    return r;
}

jint rpcInnerPid(JNIEnv*, jclass, jint pid) { return innermostPid(static_cast<pid_t>(pid)); }

jstring rpcRaise(JNIEnv* env, jclass, jint pid, jint tid, jint prio) {
    static const auto raise = reinterpret_cast<int32_t (*)(pid_t, pid_t, int32_t, char*, size_t)>(dlsym(RTLD_DEFAULT, "ahl_raise"));
    if (raise == nullptr) return nullptr;   // not preloaded (jni/prio.c)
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

// init's domain of a service whose rc file names no seclabel (system/core/init/service.cpp, ComputeContextFromExecutable): the
// policy's type transition from init's domain on the label of its executable, which file_contexts gives (the device's files
// carry it as their xattr; the world's files carry none). A program of an APEX has the label its image gives it, which the
// world records as file_contexts lines of its paths (/apex/apex_file_contexts, components/device.sh); the partitions'
// file_contexts do not label APEX files. Null where there is no transition (init refuses to start such a service) or the
// executable has no label here.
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

jboolean rpcServe(JNIEnv* env, jclass, jstring path, jobject root, jint uid, jint sandbox) {
    RpcSession::setForwardForeignBinders(true);   // binders of one app handed to another go through us (broker)
    RpcSession::setForwardedPidMapper(forwardedPid);
    RpcSession::setFileDescriptorFilter(fdFilter);   // read-only descriptors stay read only (AHL 8.3 §15)
    const char* c = env->GetStringUTFChars(path, nullptr);
    const std::string p(c);
    env->ReleaseStringUTFChars(path, c);
    sp<RpcServer> server = RpcServer::make();
    if (status_t st = server->setupUnixDomainServer(p.c_str()); st != OK) {
        LOG(ERROR) << "setupUnixDomainServer " << p << ": " << statusToString(st);
        return JNI_FALSE;
    }
    sp<IBinder> rootBinder = ibinderForJavaObject(env, root);
    sp<IBinder> denied = sp<DeniedServiceManager>::make();
    server->setMaxThreads(RpcSession::kConnections);   // per session: what its client connects (rpcConnect, libbinder's UDS service manager)
    server->setSupportedFileDescriptorTransportModes({RpcSession::FileDescriptorTransportMode::UNIX});
    server->setPerSessionRootObject([rootBinder, denied, uid, sandbox](wp<RpcSession> weak, const void*, size_t) {
        sp<RpcSession> session = weak.promote();
        pid_t pid = 0;
        uid_t peerUid = 0;
        if (session == nullptr || !session->getCallerIdentity(&pid, &peerUid)) return denied;   // no peer: refused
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
        session->setCallerIdentity(pid, uid);
        // A socket of no app sandbox is one process' (ahl.Hals: a native service's, the shell's, the desktop bridge's), which
        // the broker started with it: the uid of the socket is the process' (and its children's), its record of that
        // start (Process.getUidForPid, frameworks-base-0022), as the zygote's forks are for an app's processes. A peer in a
        // pid namespace this process does not see has no pid here (0): nothing to record, no pid to ask about either.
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

// The broker's service manager (Broker.Sm, a Java object of this process) for the broker's own native code
// (defaultServiceManager(): libgui, libbinder_ndk, ...). Each call goes straight to the Java object, without a Parcel:
// through a Parcel (the AIDL proxy on the Java Binder) an in-process call is a kernel binder transaction, and a service
// of an RPC session (another process', e.g. SurfaceFlinger's) cannot be written into it ("Sending a socket binder over
// kernel binder is prohibited"). On a device servicemanager is a process of its own and every Parcel crosses the driver.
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
    // The callbacks of this process' native code (libbinder's waitForService): called directly, without a Parcel, when
    // the Java service manager adds the service (rpcServiceAdded); a Parcel could not carry an RPC session's binder (above)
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
    // No service is reached over a network (Broker.Sm: no accessor); this process' native code registers no lazy service
    // (the client callbacks of other processes' services: ahl.ClientCallbacks); access checks are the Java service
    // manager's own (Broker.Sm.canFind)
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
    // A Java exception of the call as the status a Parcel would have carried (Parcel.writeException's codes).
    static binder::Status pendingException(JNIEnv* env) {
        jthrowable e = env->ExceptionOccurred();
        if (e == nullptr) return binder::Status::ok();
        env->ExceptionClear();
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

// The broker's own native code (android.os.ServiceManager.waitForService, libbinder_ndk, libgui) reaches its service
// manager (Broker.Sm, a Java object) as defaultServiceManager(), as native code on a device reaches servicemanager.
bool gServiceManagerInProcess = false;
void rpcSetServiceManager(JNIEnv* env, jclass, jobject sm) {
    gServiceManagerInProcess = true;
    setDefaultServiceManager(getServiceManagerShimFromAidlServiceManagerForTests(sp<InProcessServiceManager>::make(env, sm)));
}

// The Java service manager has added a service: the native callbacks registered for its name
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

// android.os.ServiceManager.waitForServiceNative as frameworks/base/core/jni/android_os_ServiceManager.cpp has it: the
// wait on defaultServiceManager().
// In the broker the service manager is a Java object of the same process: the native wait would pass the service as a
// binder of an RPC session through an in-process (kernel binder) Parcel, which libbinder refuses ("Sending a socket binder
// over kernel binder is prohibited"). There the wait asks the Java service manager itself, as often as libbinder's wait
// asks again (and starts a declared HAL: ServiceManager.checkService -> Broker.Sm).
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

// A reference of the broker's service manager to a service with client callbacks (ahl.ClientCallbacks), as servicemanager
// holds one to every service: native, so that the binder's Java proxy lives only while this process uses the service or
// hands it out. The strong references to the binder are then what servicemanager reads from the kernel for a node: this
// one, and one per holder in this process (the Java proxy; the forwarder of the processes of other sessions, libbinder's
// RpcForwarder; native code). The death of the binder's process runs the Java Runnable of the reference.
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
    std::thread([server = it->second] { server->shutdown(); }).detach();   // waits for its sessions' threads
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
            if (session->getCallerIdentity(&peer, &uid) && peer == static_cast<pid_t>(pid)) (void)session->shutdownAndWait(false);
        }
    }
}

const JNINativeMethod gRpc[] = {
        {"connect", "(Ljava/lang/String;IZ)Landroid/os/IBinder;", (void*)rpcConnect},
        {"serve", "(Ljava/lang/String;Landroid/os/IBinder;II)Z", (void*)rpcServe},
        {"stop", "(Ljava/lang/String;)V", (void*)rpcStop},
        {"checked", "(I)V", (void*)rpcChecked},
        {"forking", "()J", (void*)rpcForking},
        {"forked", "(II)V", (void*)rpcForked},
        {"forkEnded", "(J)V", (void*)rpcForkEnded},
        {"uidOf", "(I)I", (void*)rpcUidOf},
        {"endSessions", "(Ljava/lang/String;I)V", (void*)rpcEndSessions},
        {"setServiceManager", "(Landroid/os/IBinder;)V", (void*)rpcSetServiceManager},
        {"serviceAdded", "(Ljava/lang/String;Landroid/os/IBinder;)V", (void*)rpcServiceAdded},
        {"innerPid", "(I)I", (void*)rpcInnerPid},
        {"readerView", "(ILjava/lang/String;)I", (void*)rpcReaderView},
        {"serveSmaps", "(Ljava/lang/String;)Z", (void*)rpcServeSmaps},
        {"stopSmaps", "(Ljava/lang/String;)V", (void*)rpcStopSmaps},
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

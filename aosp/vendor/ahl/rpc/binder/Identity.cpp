// SPDX-License-Identifier: Apache-2.0
// Who calls: the identity of a session's peer, and that only the peer writes on its connections.
#define LOG_TAG "libbinder.RpcIdentity"

#include "RpcExtension.h"

#include <log/log.h>

#include "BuildFlags.h"
#include "OS.h"
#include "RpcWireFormat.h"
#include "Utils.h"

#include <errno.h>
#include <poll.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include <set>

#ifndef SO_PEERPIDFD
#define SO_PEERPIDFD 77 // asm-generic/socket.h since Linux 6.5
#endif

namespace android {

using android::binder::unique_fd;

void ahl::setCallerIdentity(const sp<RpcSession>& session, pid_t pid, uid_t uid, const char* sid) {
    // Kept for good, so that getCallingSid's pointer stays valid; there are few contexts.
    static auto* lock = new RpcMutex();
    static auto* sids = new std::set<std::string>();
    if (sid != nullptr) {
        RpcMutexLockGuard guard(*lock);
        sid = sids->insert(sid).first->c_str();
    }
    RpcSessionExtension& x = RpcExtension::of(*session);
    x.callerSid.store(sid);
    x.caller.store(static_cast<uint64_t>(uid) << 32 | static_cast<uint32_t>(pid));
    x.hasCaller.store(true);
}

bool ahl::getCallerIdentity(const sp<RpcSession>& session, pid_t* pid, uid_t* uid, const char** sid) {
    return RpcExtension::getCallerIdentity(*session, pid, uid, sid);
}

void ahl::setTrustForwardedCaller(const sp<RpcSession>& session, bool trust) {
    RpcExtension::of(*session).trustForwardedCaller.store(trust);
}

bool RpcExtension::getCallerIdentity(RpcSession& session, pid_t* pid, uid_t* uid, const char** sid) {
    const RpcSessionExtension& x = of(session);
    if (!x.hasCaller.load()) return false;
    const uint64_t c = x.caller.load();
    *pid = static_cast<pid_t>(c & 0xffffffffu);
    *uid = static_cast<uid_t>(c >> 32);
    if (sid != nullptr) *sid = x.callerSid.load();
    return true;
}

bool RpcExtension::trustsForwardedCaller(RpcSession& session) {
    return of(session).trustForwardedCaller.load();
}

#ifdef __linux__
static bool getPeer(int fd, const sockaddr* addr, ucred* peer) {
    socklen_t len = sizeof(*peer);
    return addr->sa_family == AF_UNIX && getsockopt(fd, SOL_SOCKET, SO_PEERCRED, peer, &len) == 0;
}

void RpcExtension::identifyPeer(RpcSession& session, int fd, const RpcTransport& transport, const sockaddr* addr) {
    ucred peer{};
    if (!getPeer(fd, addr, &peer)) return;
    ahl::setCallerIdentity(sp<RpcSession>::fromExisting(&session), peer.pid, peer.uid);
    RpcSessionExtension& x = of(session);
    x.peerPid = peer.pid;
    x.queuesCommands = kEnableRpcThreads && transport.writeCanStop();
    int pidFd = -1;
    socklen_t len = sizeof(pidFd);
    if (getsockopt(fd, SOL_SOCKET, SO_PEERPIDFD, &pidFd, &len) == 0) x.peerPidFd.reset(pidFd);
}

bool RpcExtension::mayAddConnection(RpcSession& session, int fd, const sockaddr* addr, bool incoming) {
    const RpcSessionExtension& x = of(session);
    if (x.peerPid == -1) return true;
    // Only from the process that made the session, while it lives: a child knows the session's id too.
    ucred peer{};
    const bool hasPeer = getPeer(fd, addr, &peer);
    bool same = hasPeer && peer.pid == x.peerPid;
    if (same) {
        RpcMutexLockGuard _l(session.mMutex); // shutDown closes it
        pollfd ended{.fd = x.peerPidFd.get(), .events = POLLIN, .revents = 0};
        same = !x.ended && (!x.peerPidFd.ok() || TEMP_FAILURE_RETRY(poll(&ended, 1, 0)) == 0);
    }
    if (!same) {
        ALOGE("Connection of pid %d for the session of pid %d refused", hasPeer ? peer.pid : -1, x.peerPid);
        return false;
    }
    if (!incoming) return true;
    size_t have;
    {
        RpcMutexLockGuard _l(session.mMutex);
        have = session.mConnections.mOutgoing.size();
    }
    if (have < ahl::kConnections) return true;
    ALOGE("Connection for calls to the client of a session that has %zu of them refused", have);
    return false;
}
#else
void RpcExtension::identifyPeer(RpcSession&, int, const RpcTransport&, const sockaddr*) {}

bool RpcExtension::mayAddConnection(RpcSession&, int, const sockaddr*, bool) {
    return true;
}
#endif // __linux__

void RpcExtension::beforeListen(const unique_fd& socket) {
    // SO_PASSCRED from the start of each connection, before it is accepted.
    const int on = 1;
    (void)setsockopt(socket.get(), SOL_SOCKET, SO_PASSCRED, &on, sizeof(on));
}

static constexpr pid_t kWriterUnknown = -2;

pid_t RpcExtension::onlyWriter(const RpcTransportFd& socket) {
    ucred c{};
    socklen_t len = sizeof(c);
    if (getsockopt(socket.fd.get(), SOL_SOCKET, SO_PEERCRED, &c, &len) != 0) return kAnyWriter;
    const int on = 1;
    if (setsockopt(socket.fd.get(), SOL_SOCKET, SO_PASSCRED, &on, sizeof(on)) != 0) {
        ALOGE("RPC connection of pid %d: no SO_PASSCRED (%s): refused", c.pid, strerror(errno));
        return kWriterUnknown;
    }
    return c.pid;
}

// binder::os::receiveMessageFromSocket with the writer's credentials: with SO_PASSCRED a read returns the data of one writer
ssize_t RpcExtension::receiveFrom(pid_t writer, const RpcTransportFd& socket, iovec* iovs, int niovs, Fds* ancillaryFds) {
    constexpr size_t kMaxFds = 253; // OS_unix_base.cpp kMaxFdsPerMsg
    alignas(struct cmsghdr) char control[CMSG_SPACE(sizeof(int) * kMaxFds) + CMSG_SPACE(sizeof(ucred))];
    msghdr msg{
            .msg_iov = iovs,
            .msg_iovlen = static_cast<decltype(msg.msg_iovlen)>(niovs),
            .msg_control = control,
            .msg_controllen = sizeof(control),
    };
    ssize_t size = TEMP_FAILURE_RETRY(recvmsg(socket.fd.get(), &msg, MSG_CMSG_CLOEXEC));
    if (size < 0) return -1;
    std::vector<unique_fd> fds;
    bool hasCredentials = false;
    ucred credentials{};
    for (cmsghdr* cmsg = CMSG_FIRSTHDR(&msg); cmsg != nullptr; cmsg = CMSG_NXTHDR(&msg, cmsg)) {
        if (cmsg->cmsg_level != SOL_SOCKET) continue;
        if (cmsg->cmsg_type == SCM_RIGHTS) {
            const size_t n = (cmsg->cmsg_len - CMSG_LEN(0)) / sizeof(int);
            for (size_t i = 0; i < n; i++) {
                int fd;
                memcpy(&fd, CMSG_DATA(cmsg) + i * sizeof(int), sizeof(int));
                fds.emplace_back(fd);
            }
        } else if (cmsg->cmsg_type == SCM_CREDENTIALS && cmsg->cmsg_len >= CMSG_LEN(sizeof(ucred))) {
            memcpy(&credentials, CMSG_DATA(cmsg), sizeof(credentials));
            hasCredentials = true;
        }
    }
    if (size > 0 && (writer == kWriterUnknown || !hasCredentials || credentials.pid != writer)) {
        ALOGE("RPC connection of pid %d: data written by pid %d refused", writer, hasCredentials ? credentials.pid : -1);
        errno = EPERM;
        return -1; // the descriptors that came with it are closed
    }
    if (msg.msg_flags & MSG_CTRUNC) {
        errno = EPIPE;
        return -1;
    }
    if (ancillaryFds != nullptr) {
        for (unique_fd& fd : fds) ancillaryFds->emplace_back(std::move(fd));
    }
    return size;
}

#ifdef BINDER_WITH_KERNEL_IPC
RpcExtension::CallingIdentity::CallingIdentity(uid_t uid, pid_t pid, const char* sid) {
    IPCThreadState* ipc = IPCThreadState::self();
    mUid = ipc->mCallingUid.value_or(getuid());
    mPid = ipc->mCallingPid;
    mSid = ipc->mCallingSid;
    mExplicit = ipc->mHasExplicitIdentity;
    ipc->mCallingUid = uid;
    ipc->mCallingPid = pid;
    ipc->mCallingSid = sid;
    ipc->mHasExplicitIdentity = false;
}

RpcExtension::CallingIdentity::~CallingIdentity() {
    IPCThreadState* ipc = IPCThreadState::self();
    ipc->mCallingUid = mUid;
    ipc->mCallingPid = mPid;
    ipc->mCallingSid = mSid;
    ipc->mHasExplicitIdentity = mExplicit;
}

RpcExtension::CallerScope::CallerScope(RpcSession& session, uint32_t command, const void* stackPointer) {
    pid_t pid;
    uid_t uid;
    const char* sid = nullptr;
    if (!getCallerIdentity(session, &pid, &uid, &sid)) return;
    mIpc = IPCThreadState::self();
    mGuard = mIpc->pushGetCallingSpGuard(nullptr);
    // The peer is the caller of its transactions only, as with BR_DEAD_BINDER and BR_RELEASE.
    if (command != RPC_COMMAND_TRANSACT) return;
    mCaller.emplace(uid, pid, sid);
    mServingStackPointer = mIpc->mServingStackPointer;
    mIpc->mServingStackPointer = stackPointer;
}

RpcExtension::CallerScope::~CallerScope() {
    if (mIpc == nullptr) return;
    if (mCaller.has_value()) {
        mCaller.reset();
        mIpc->mServingStackPointer = mServingStackPointer;
    }
    mIpc->restoreGetCallingSpGuard(mGuard);
}

bool IPCThreadState::isServingKnownCaller() const {
    return mServingStackPointer != nullptr &&
            (mServingStackPointerGuard == nullptr || mServingStackPointerGuard->address >= mServingStackPointer);
}
#endif // BINDER_WITH_KERNEL_IPC

} // namespace android

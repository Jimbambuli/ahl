// SPDX-License-Identifier: Apache-2.0
// Binders handed on between the sessions of a process, as a service manager that passes calls on needs it: a local forwarder
// stands in for each. The receiver sees the binder as with the kernel's: the original caller, the target's stability,
// extension and death.
#define LOG_TAG "libbinder.RpcForwarding"

#include "RpcExtension.h"

#include <binder/Binder.h>
#include <binder/BpBinder.h>
#include <log/log.h>

#include "Constants.h"
#include "RpcState.h"
#include "RpcWireFormat.h"
#include "Utils.h"

#include <inttypes.h>
#include <string.h>

#include <algorithm>
#include <mutex>
#include <set>
#include <thread>

namespace android {

using android::binder::borrowed_fd;
using android::binder::unique_fd;

// What a session's oneway calls may take here while they wait for an earlier one: far more than kernel binder has for them,
// as the peer's session ends beyond it. A descriptor counts as a page.
static constexpr size_t kOnewayHeldBytes = 4 * binder::kRpcTransactionLimitBytes;
static constexpr size_t kOnewayBytesPerFd = 4096;

// Obituaries kept for binders that are still to come, the latest ones.
static constexpr size_t kDeadAddresses = 1024;

namespace {
// RpcWireTransaction::reserved[0] of a forwarded call: the magic, below it the size of the original
// caller's SELinux context (with its NUL, 0: none), which ends the body; [1] and [2]: its uid and pid
constexpr uint32_t kForwardedCallerMagic = 0x63670000;
constexpr uint32_t kForwardedCallerSidMask = 0xffff;
std::atomic<bool> gForwardForeignBinders = false;
std::atomic<pid_t (*)(pid_t, pid_t)> gForwardedPidMapper = nullptr;
std::atomic<int (*)(int, pid_t, uid_t, pid_t, uid_t)> gFileDescriptorFilter = nullptr;

bool isForwarded(const RpcWireTransaction& transaction) {
    return (transaction.reserved[0] & ~kForwardedCallerSidMask) == kForwardedCallerMagic;
}

// set by a forwarder for the reply it returns: the target whose descriptors it holds
struct ForwardedReply {
    const IBinder* forwarder = nullptr;
    pid_t pid = 0;
    uid_t uid = 0;
};
thread_local ForwardedReply tForwardedReply;

// The descriptor as the session's peer gets it (setFileDescriptorFilter): fd, a new one or -errno.
class DescriptorFilter {
public:
    explicit DescriptorFilter(RpcSession& session)
          : mFilter(RpcExtension::getCallerIdentity(session, &mPid, &mUid) ? gFileDescriptorFilter.load() : nullptr) {}
    bool isSet() const { return mFilter != nullptr; }
    int operator()(int fd, pid_t senderPid, uid_t senderUid) const {
        const int r = mFilter(fd, mPid, mUid, senderPid, senderUid);
        ALOGE_IF(r < 0, "Descriptor %d not handed to pid %d (uid %d): %s", fd, mPid, mUid, strerror(-r));
        return r;
    }

private:
    pid_t mPid = 0;
    uid_t mUid = 0;
    int (*const mFilter)(int, pid_t, uid_t, pid_t, uid_t);
};

int rawFd(const std::variant<unique_fd, borrowed_fd>& v) {
    return std::visit([](const auto& f) { return f.get(); }, v);
}

class RpcForwarder;
std::mutex& gForwardersMutex = *new std::mutex;
auto& gForwarders = *new std::map<const IBinder*, wp<RpcForwarder>>;     // remote binder -> its forwarder
auto& gForwarderTargets = *new std::map<const BBinder*, const IBinder*>; // forwarder -> its remote binder
// Dead forwarders and the sessions to tell; one notice (sendForwarderObituaries) tells of all there are.
auto& gObituaries = *new std::map<sp<RpcSession>, std::set<sp<IBinder>>>; // with gForwardersMutex
bool gObituariesPosted = false;                                           // with gForwardersMutex
void sendForwarderObituaries();

// Local stand-in for a binder of another session: calls go on to the target with the caller's
// identity, the target's death to every session it was sent to.
class RpcForwarder : public BBinder, public IBinder::DeathRecipient {
public:
    RpcForwarder(const sp<IBinder>& target, const sp<RpcSession>& targetSession)
          : mTarget(target), mTargetSession(targetSession) {}
    // Not under gForwardersMutex: linkToDeath may call back.
    status_t link() { return mTarget->linkToDeath(sp<RpcForwarder>::fromExisting(this), this); }
    // gForwardersMutex held, and *live to be let go of without it. false: the target is dead, the caller sends the obituary.
    bool sentTo(const sp<RpcSession>& session, std::vector<sp<RpcSession>>* live) {
        if (mDead) return false;
        if (mSessions.insert(session).second && mSessions.size() > mTidyAbove) {
            std::erase_if(mSessions, [live](const wp<RpcSession>& w) {
                sp<RpcSession> s = w.promote();
                if (s == nullptr) return true;
                live->push_back(std::move(s));
                return false;
            });
            mTidyAbove = std::max(kTidyAbove, 2 * mSessions.size());
        }
        return true;
    }
    void binderDied(const wp<IBinder>&) override { died(); }
    void died() {
        std::set<wp<RpcSession>> sessions;
        {
            std::lock_guard<std::mutex> l(gForwardersMutex);
            mDead = true;
            sessions.swap(mSessions);
        }
        for (const wp<RpcSession>& w : sessions) {
            if (sp<RpcSession> s = w.promote(); s != nullptr) obituary(s);
        }
    }
    // Not on the thread that ends the target's session (a peer may be busy), not under a mutex.
    void obituary(const sp<RpcSession>& session) {
        {
            std::lock_guard<std::mutex> l(gForwardersMutex);
            gObituaries[session].insert(sp<RpcForwarder>::fromExisting(this));
            if (gObituariesPosted) return;
            gObituariesPosted = true;
        }
        RpcExtension::postNotice(sendForwarderObituaries);
    }
    ~RpcForwarder() override {
        mTarget->unlinkToDeath(nullptr, this);
        std::lock_guard<std::mutex> l(gForwardersMutex);
        auto it = gForwarders.find(mTarget.get());
        if (it != gForwarders.end() && it->second.unsafe_get() == this) gForwarders.erase(it);
        gForwarderTargets.erase(this);
    }

protected:
    status_t onTransact(uint32_t code, const Parcel& data, Parcel* reply, uint32_t flags) override {
        Parcel d;
        d.markForBinder(mTarget);
        if (status_t st = d.appendFrom(&data, 0, data.dataSize()); st != OK) return st;
        IPCThreadState* ipc = IPCThreadState::self();
        pid_t pid = 0;
        pid_t receiverPid;
        uid_t receiverUid;
        if (auto map = gForwardedPidMapper.load(); map != nullptr) {
            if (sp<RpcSession> s = mTargetSession.promote();
                s != nullptr && RpcExtension::getCallerIdentity(*s, &receiverPid, &receiverUid)) {
                pid = map(ipc->getCallingPid(), receiverPid);
            }
        }
        auto& tForwardedCaller = RpcExtension::tForwardedCaller;
        const RpcExtension::ForwardedCaller saved = tForwardedCaller;
        tForwardedCaller = {true, ipc->getCallingUid(), pid, ipc->getCallingSid(), ipc->getCallingPid()};
        Parcel r;
        status_t st = mTarget->transact(code, d, &r, flags);
        tForwardedCaller = saved;
        if (st != OK || (flags & IBinder::FLAG_ONEWAY) || reply == nullptr) return st;
        tForwardedReply = {this, 0, 0};
        if (sp<RpcSession> s = mTargetSession.promote(); s != nullptr) {
            RpcExtension::getCallerIdentity(*s, &tForwardedReply.pid, &tForwardedReply.uid);
        }
        return reply->appendFrom(&r, 0, r.dataSize());
    }

private:
    friend status_t transactTo(const sp<IBinder>&, uint32_t, const Parcel&, Parcel*, uint32_t);
    const sp<IBinder> mTarget;
    const wp<RpcSession> mTargetSession;
    static constexpr size_t kTidyAbove = 16;
    std::set<wp<RpcSession>> mSessions; // with gForwardersMutex
    size_t mTidyAbove = kTidyAbove;     // with gForwardersMutex: with more sessions, those that ended go
    bool mDead = false;                 // with gForwardersMutex
};

// BBinder answers EXTENSION_TRANSACTION itself; a forwarder's extension is its target's.
status_t transactTo(const sp<IBinder>& target, uint32_t code, const Parcel& data, Parcel* reply, uint32_t flags) {
    if (code == IBinder::EXTENSION_TRANSACTION && reply != nullptr) {
        BBinder* local = target->localBinder();
        bool forwarder;
        {
            std::lock_guard<std::mutex> l(gForwardersMutex);
            forwarder = gForwarderTargets.count(local) != 0;
        }
        if (forwarder) return static_cast<RpcForwarder*>(local)->onTransact(code, data, reply, flags);
    }
    return target->transact(code, data, reply, flags);
}

void sendForwarderObituaries() {
    // session -> its dead forwarders, with the tries to find each
    std::map<sp<RpcSession>, std::map<sp<IBinder>, int>> pending;
    while (true) {
        {
            std::lock_guard<std::mutex> l(gForwardersMutex);
            for (const auto& [session, forwarders] : gObituaries) {
                for (const auto& f : forwarders) pending[session].emplace(f, 0);
            }
            gObituaries.clear();
            if (pending.empty()) {
                gObituariesPosted = false;
                return;
            }
        }
        for (auto it = pending.begin(); it != pending.end();) {
            auto& [session, forwarders] = *it;
            RpcExtension::sendObituaries(session, &forwarders);
            // The others may still be on their way into this session, or it does not hold them (any more).
            std::erase_if(forwarders, [](auto& f) { return ++f.second > 20; });
            it = forwarders.empty() ? pending.erase(it) : std::next(it);
        }
        if (!pending.empty()) std::this_thread::sleep_for(std::chrono::milliseconds(5));
    }
}
} // namespace

void ahl::setForwardForeignBinders(bool enable) {
    gForwardForeignBinders.store(enable);
}

void ahl::setForwardedPidMapper(pid_t (*mapper)(pid_t callerPid, pid_t receiverPid)) {
    gForwardedPidMapper.store(mapper);
}

void ahl::setFileDescriptorFilter(int (*filter)(int, pid_t, uid_t, pid_t, uid_t)) {
    gFileDescriptorFilter.store(filter);
}

sp<IBinder> RpcExtension::binderForSession(const sp<RpcSession>& session, const sp<IBinder>& binder) {
    if (binder == nullptr || !gForwardForeignBinders.load()) return binder;
    sp<RpcForwarder> created, dead; // handled after the unlock
    std::vector<sp<RpcSession>> live;
    sp<IBinder> result = binder;
    {
        std::lock_guard<std::mutex> l(gForwardersMutex);
        if (BpBinder* bp = binder->remoteBinder(); bp != nullptr && bp->isRpcBinder()) {
            if (bp->getPrivateAccessor().rpcSession() == session) return binder;
            sp<RpcForwarder> f;
            if (auto it = gForwarders.find(binder.get()); it != gForwarders.end()) f = it->second.promote();
            if (f != nullptr) {
                if (!f->sentTo(session, &live)) dead = f;
            } else {
                f = sp<RpcForwarder>::make(binder, bp->getPrivateAccessor().rpcSession());
                f->sentTo(session, &live);
                gForwarders[binder.get()] = f;
                gForwarderTargets[f.get()] = binder.get();
                created = f;
            }
            result = f;
        } else if (BBinder* local = binder->localBinder(); local != nullptr) {
            if (auto it = gForwarderTargets.find(local); it != gForwarderTargets.end()) {
                BpBinder* target = const_cast<IBinder*>(it->second)->remoteBinder();
                if (target->getPrivateAccessor().rpcSession() == session) return sp<IBinder>::fromExisting(target);
                auto* f = static_cast<RpcForwarder*>(local);
                if (!f->sentTo(session, &live)) dead = sp<RpcForwarder>::fromExisting(f);
            }
        }
    }
    if (created != nullptr) {
        if (status_t st = created->link(); st != OK) {
            ALOGW("Forwarded binder: linkToDeath of its target: %s, counted as dead", statusToString(st).c_str());
            created->died();
        }
    }
    if (dead != nullptr) dead->obituary(session);
    return result;
}

sp<IBinder> RpcExtension::binderFromSession(const sp<IBinder>& binder) {
    if (binder == nullptr) return binder;
    BBinder* local = binder->localBinder();
    if (local == nullptr) return binder;
    std::lock_guard<std::mutex> l(gForwardersMutex);
    // alive while the forwarder is: binder holds it
    if (auto it = gForwarderTargets.find(local); it != gForwarderTargets.end()) {
        return sp<IBinder>::fromExisting(const_cast<IBinder*>(it->second));
    }
    return binder;
}

thread_local constinit RpcExtension::ForwardedCaller RpcExtension::tForwardedCaller;

void RpcExtension::Outgoing::takeCaller() {
    mForwarded = true;
    mUid = tForwardedCaller.uid;
    mPid = tForwardedCaller.pid;
    mSid = tForwardedCaller.sid;
    mSenderPid = tForwardedCaller.senderPid;
    mSidSize = mSid != nullptr ? strlen(mSid) + 1 : 0;
    LOG_ALWAYS_FATAL_IF(mSidSize > kForwardedCallerSidMask, "SELinux context of %zu bytes", mSidSize);
}

status_t RpcExtension::Outgoing::checkAll(RpcSession& session, uint32_t code, uint32_t flags, size_t bodySize, const Fds** fds) {
    if (*fds != nullptr && !(*fds)->empty()) {
        if (const DescriptorFilter filter(session); filter.isSet()) {
            for (const auto& v : **fds) {
                const int fd = rawFd(v);
                const int r = filter(fd, mSenderPid, mUid);
                if (r < 0) return PERMISSION_DENIED;
                if (r == fd) {
                    mFiltered.emplace_back(borrowed_fd(fd));
                } else {
                    mFiltered.emplace_back(unique_fd(r));
                }
            }
            *fds = &mFiltered;
        }
    }
    if ((flags & IBinder::FLAG_ONEWAY) &&
        !hasOnewaySpace(session, bodySize + (*fds != nullptr ? (*fds)->size() * kOnewayBytesPerFd : 0))) {
        // as kernel binder when the receiver's space for oneway calls is full
        ALOGE("Oneway call for code %" PRIu32 " of %zu bytes failed: too many wait", code, bodySize);
        return FAILED_TRANSACTION;
    }
    return OK;
}

void RpcExtension::Outgoing::writeForwardedCaller(RpcWireTransaction* transaction) const {
    transaction->reserved[0] = kForwardedCallerMagic | static_cast<uint32_t>(mSidSize);
    transaction->reserved[1] = static_cast<uint32_t>(mUid);
    transaction->reserved[2] = static_cast<uint32_t>(mPid);
    tForwardedCaller.set = false; // not for nested calls of this thread
}

bool RpcExtension::Incoming::takeCaller(const RpcWireTransaction& transaction, Span<const uint8_t>* body) {
    if (!isForwarded(transaction)) return true;
    const size_t sidSize = transaction.reserved[0] & kForwardedCallerSidMask;
    if (sidSize == 0) return true;
    if (sidSize > body->size || body->data[body->size - 1] != 0) {
        ALOGE("Bad SELinux context of %zu bytes in a forwarded call. Terminating!", sidSize);
        return false;
    }
    body->size -= sidSize;
    mSid = reinterpret_cast<const char*>(body->data + body->size);
    return true;
}

status_t RpcExtension::Incoming::transact(RpcSession& session, const RpcWireTransaction& transaction,
                                          const sp<IBinder>& target, const Parcel& data, Parcel* reply) {
#ifdef BINDER_WITH_KERNEL_IPC
    const bool oneway = transaction.flags & IBinder::FLAG_ONEWAY;
    pid_t pid = 0;
    uid_t uid = 0;
    const char* sid = nullptr;
    std::optional<CallingIdentity> caller; // else the peer's (CallerScope)
    // As the kernel's binder: a oneway call has no sender to reply to, so its receiver gets no pid.
    if (isForwarded(transaction) && trustsForwardedCaller(session)) {
        caller.emplace(static_cast<uid_t>(transaction.reserved[1]),
                       oneway ? 0 : static_cast<pid_t>(transaction.reserved[2]), mSid);
    } else if (oneway && getCallerIdentity(session, &pid, &uid, &sid)) {
        caller.emplace(uid, 0, sid);
    }
    // As IPCThreadState::executeCommand: StrictMode policy and WorkSource for this call only.
    IPCThreadState* ipc = IPCThreadState::self();
    const int32_t origStrictModePolicy = ipc->getStrictModePolicy();
    const int32_t origTransactionBinderFlags = ipc->getLastTransactionBinderFlags();
    const int64_t origWorkSource = ipc->clearCallingWorkSource();
    ipc->setLastTransactionBinderFlags(static_cast<int32_t>(transaction.flags));
#endif // BINDER_WITH_KERNEL_IPC
    tForwardedReply = {};
    const status_t status = transactTo(target, transaction.code, data, reply, transaction.flags);
    if (tForwardedReply.forwarder == target.get()) {
        mReplySenderPid = tForwardedReply.pid;
        mReplySenderUid = tForwardedReply.uid;
    }
    tForwardedReply = {};
#ifdef BINDER_WITH_KERNEL_IPC
    caller.reset();
    ipc->setStrictModePolicy(origStrictModePolicy);
    ipc->setLastTransactionBinderFlags(origTransactionBinderFlags);
    ipc->restoreCallingWorkSource(origWorkSource);
#else
    (void)session;
#endif // BINDER_WITH_KERNEL_IPC
    return status;
}

bool RpcExtension::Incoming::filterReply(RpcSession& session, Fds* fds) const {
    if (fds->empty()) return true;
    const DescriptorFilter filter(session);
    if (!filter.isSet()) return true;
    for (auto& v : *fds) {
        const int fd = rawFd(v);
        const int r = filter(fd, mReplySenderPid, mReplySenderUid);
        if (r < 0) {
            fds->clear();
            return false;
        }
        if (r != fd) v = unique_fd(r);
    }
    return true;
}

void RpcExtension::sendObituaries(const sp<RpcSession>& session, std::map<sp<IBinder>, int>* dead) {
    struct Obituary {
        RpcWireHeader command;
        RpcDecStrong body;
    };
    static_assert(sizeof(Obituary) == sizeof(RpcWireHeader) + sizeof(RpcDecStrong));
    std::vector<Obituary> obituaries;
    {
        RpcState* state = session->state().get();
        RpcMutexLockGuard _l(state->mNodeMutex);
        if (state->mTerminated) {
            dead->clear();
            return;
        }
        for (const auto& [addr, node] : state->mNodeForAddress) {
            auto it = node.sentRef != nullptr ? dead->find(node.sentRef) : dead->end();
            if (it == dead->end()) continue;
            dead->erase(it); // the node holds it
            obituaries.push_back({{.command = RPC_COMMAND_OBITUARY, .bodySize = sizeof(RpcDecStrong)},
                                  {.address = RpcWireAddress::fromRaw(addr)}});
        }
    }
    if (obituaries.empty()) return;
    RpcSession::ExclusiveConnection connection;
    status_t st = RpcSession::ExclusiveConnection::find(session.get(), ConnectionUse::CLIENT_ASYNC, &connection);
    if (st == OK) {
        iovec iov{obituaries.data(), obituaries.size() * sizeof(Obituary)};
        st = send(orNone(connection.get()), *session, "obituaries", &iov, 1, std::nullopt, nullptr, false /*hasReply*/,
                  connection.nested());
    }
    ALOGW_IF(st != OK, "%zu obituaries of forwarded binders not sent: %s", obituaries.size(), statusToString(st).c_str());
}

status_t RpcExtension::processObituary(Connection& connection, RpcSession& session, const RpcWireHeader& command) {
    if (command.bodySize != sizeof(RpcDecStrong) || !trustsForwardedCaller(session)) {
        ALOGE("Unexpected obituary of %" PRId32 " bytes. Terminating!", command.bodySize);
        (void)session.shutdownAndWait(false);
        return BAD_VALUE;
    }
    RpcState& state = *session.state();
    RpcDecStrong body;
    iovec iov{&body, sizeof(RpcDecStrong)};
    if (status_t status = state.rpcRec(connection, session, "obituary body", &iov, 1, nullptr); status != OK) return status;
    sp<IBinder> binder;
    {
        RpcMutexLockGuard _l(state.mNodeMutex);
        auto it = state.mNodeForAddress.find(RpcWireAddress::toRaw(body.address));
        if (it != state.mNodeForAddress.end()) {
            binder = it->second.binder.promote();
        } else {
            // It came before the binder, on another connection; or after the binder's release, and stays.
            if (state.mDeadAddresses.size() == kDeadAddresses) state.mDeadAddresses.pop_front();
            state.mDeadAddresses.push_back(RpcWireAddress::toRaw(body.address));
        }
    }
    if (binder != nullptr && binder->remoteBinder() != nullptr) binder->remoteBinder()->sendObituary();
    return OK;
}

void RpcExtension::onProxyMade(RpcState& state, uint64_t address, const sp<IBinder>& proxy) {
    if (std::erase(state.mDeadAddresses, address) != 0) proxy->remoteBinder()->sendObituary();
}

bool RpcExtension::hold(RpcState& state, size_t dataSize, size_t fds) {
    state.mHeldBytes += sizeof(RpcState::BinderNode::AsyncTodo) + dataSize + fds * kOnewayBytesPerFd;
    if (state.mHeldBytes <= kOnewayHeldBytes) return true;
    ALOGE("%zu bytes of oneway calls wait for earlier ones. Terminating!", state.mHeldBytes);
    return false;
}

void RpcExtension::unhold(RpcState& state, size_t dataSize, size_t fds) {
    state.mHeldBytes -= sizeof(RpcState::BinderNode::AsyncTodo) + dataSize + fds * kOnewayBytesPerFd;
}

} // namespace android

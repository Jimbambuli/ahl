// SPDX-License-Identifier: Apache-2.0
// Connections of a session as the kernel's binder has threads: added on demand, apart for oneway calls and calls with a
// reply, and no sender of a command without a reply waits for a peer that does not read.
#define LOG_TAG "libbinder.RpcConnections"

#include "RpcExtension.h"

#include <log/log.h>

#include "BuildFlags.h"
#include "Constants.h"
#include "FdTrigger.h"
#include "RpcSocketAddress.h"
#include "RpcState.h"
#include "Utils.h"

#include <errno.h>
#include <fcntl.h>
#include <pthread.h>
#include <string.h>

#include <algorithm>
#include <limits>
#include <mutex>

namespace android {

using namespace android::binder::impl;
using android::binder::unique_fd;

// As kernel binder, which keeps half of a process's space (BINDER_VM_SIZE) for oneway calls: more than this does not wait for a
// peer that does not read. A descriptor counts as a page.
static constexpr size_t kOnewaySpaceBytes = (1024 * 1024 - 2 * 4096) / 2;
static constexpr size_t kOnewayBytesPerFd = 4096;

// The far side reads a connection command after command: calls with a reply must not wait behind a oneway call's handler.
// Every kStride-th connection carries the oneway calls, by index so that it keeps its part while the far side still adds
// connections. A step is a oneway connection and the ones for calls with a reply up to the next one.
static constexpr size_t kStride = ahl::kConnectionStep;

// exclusiveTid of a connection a writer has (writeOn): no thread's
static constexpr uint64_t kWriterTid = std::numeric_limits<uint64_t>::max();

// A forked child must not use its parent's sessions, as ProcessState after fork.
static std::atomic<uint32_t> gForkGeneration{0};

static void childPostFork() {
    gForkGeneration.fetch_add(1, std::memory_order_relaxed);
}

std::unique_ptr<RpcSessionExtension> RpcExtension::make() {
#if defined(__ANDROID__) || defined(__linux__)
    static std::once_flag atFork;
    std::call_once(atFork, [] {
        int ret = pthread_atfork(nullptr, nullptr, childPostFork);
        LOG_ALWAYS_FATAL_IF(ret != 0, "pthread_atfork error %s", strerror(ret));
    });
#endif
    auto x = std::make_unique<RpcSessionExtension>();
    x->forkGeneration = gForkGeneration.load(std::memory_order_relaxed);
    return x;
}

bool RpcExtension::forkedSince(const RpcSession& session) {
    if (of(session).forkGeneration == gForkGeneration.load(std::memory_order_relaxed)) [[likely]] return false;
    ALOGE("libbinder RpcSession can not be used after fork");
    return true;
}

status_t RpcExtension::setupUnixDomainClient(RpcSession& session, const char* path) {
    RpcSessionExtension& x = of(session);
    if constexpr (kEnableRpcThreads) x.path = path;
    const status_t status = session.setupSocketClient(UnixSocketAddress(path));
    x.path.reset(); // set for this setup only
    return status;
}

size_t RpcExtension::outgoingAtOnce(const RpcSession& session, size_t limit) {
    return of(session).path.has_value() ? std::min(limit, ahl::kFirstOutgoingSteps * ahl::kConnectionStep) : limit;
}

size_t RpcExtension::incomingAtOnce(const RpcSession& session) {
    const size_t limit = session.mMaxIncomingThreads;
    return of(session).path.has_value() ? std::min(limit, ahl::kConnectionStep) : limit;
}

void RpcExtension::setUp(RpcSession& session, size_t outgoingLimit) {
    RpcSessionExtension& x = of(session);
    if (!x.path.has_value()) return;
    RpcMutexLockGuard _l(session.mMutex);
    x.outgoingLimit = outgoingLimit;
    // Without incoming ones the sender itself reads what the peer sends meanwhile (altPoll).
    x.queuesCommands = session.mMaxIncomingThreads != 0 && !session.mConnections.mOutgoing.empty() &&
            session.mConnections.mOutgoing[0]->rpcTransport->writeCanStop();
    x.connect = [&session, addr = std::make_shared<UnixSocketAddress>(x.path->c_str())](bool incoming) {
        return session.setupOneSocketConnection(*addr, session.mId, incoming);
    };
}

void RpcExtension::shutDown(RpcSession& session) {
    of(session).waitingCommands.clear();
}

static bool carriesOneway(size_t index, size_t count) {
    return count == 1 || index % kStride == 0;
}

bool RpcExtension::carries(ConnectionUse use, size_t index, size_t count) {
    return use == ConnectionUse::CLIENT_ASYNC ? carriesOneway(index, count) : count == 1 || index % kStride != 0;
}

size_t RpcExtension::behind(const RpcSession& session, const Connection* connection) {
    const auto& outgoing = session.mConnections.mOutgoing;
    const auto it = std::find(outgoing.begin(), outgoing.end(), connection);
    return (static_cast<size_t>(it - outgoing.begin()) + 1) % outgoing.size();
}

size_t RpcExtension::WaitingCommand::size() const {
    return data.size() + fds.size() * kOnewayBytesPerFd;
}

bool RpcExtension::hasOnewaySpace(const RpcSession& session, size_t size) {
    const size_t waiting = of(session).waitingBytes.load();
    return waiting == 0 || waiting + size <= kOnewaySpaceBytes;
}

bool RpcExtension::hasWaiting(const RpcSession& session) {
    return !of(session).waitingCommands.empty();
}

bool RpcExtension::goesWithout(RpcSession& session, ConnectionUse use, sp<Connection>* connection) {
    addConnections(session, false /*incoming*/);
    if (use == ConnectionUse::CLIENT || !of(session).queuesCommands.load()) return false;
    static auto* none = new sp<Connection>(sp<Connection>::make());
    *connection = *none;
    return true;
}

// MUST ALWAYS SHUTDOWN ON ERROR, as RpcState::rpcSend
status_t RpcExtension::send(Connection& connection, RpcSession& session, const char* what, iovec* iovs, int niovs,
                            const std::optional<SmallFunction<status_t()>>& altPoll, const Fds* fds, bool hasReply,
                            bool nested) {
    if (hasReply || !of(session).queuesCommands.load()) {
        return session.state()->rpcSend(connection, session, what, iovs, niovs, altPoll, fds);
    }
    const status_t status = sendWithoutReply(connection, session, nested, iovs, niovs, fds);
    if (status == OK) return OK;
    ALOGE_IF(status != DEAD_OBJECT && status != -ECONNRESET, "Failed to write %s (%d iovs) on RpcTransport %p, error: %s",
             what, niovs, connection.rpcTransport.get(), statusToString(status).c_str());
    (void)session.shutdownAndWait(false);
    return status == -ECONNRESET ? DEAD_OBJECT : status;
}

status_t RpcExtension::sendWithoutReply(Connection& connection, RpcSession& session, bool nested, iovec* iovs, int niovs,
                                        const Fds* fds) {
    RpcSessionExtension& x = of(session);
    auto left = [&] {
        size_t n = 0;
        for (int i = 0; i < niovs; i++) n += iovs[i].iov_len;
        return n;
    };
    const size_t size = left();
    size_t rest = size;
    if (connection.rpcTransport != nullptr) {
        const status_t status = connection.rpcTransport->interruptableWriteFully(
                session.mShutdownTrigger.get(), iovs, niovs,
                SmallFunction<status_t()>([]() -> status_t { return WOULD_BLOCK; }), fds);
        if (status != WOULD_BLOCK) return status;
        rest = left();
        if (nested && rest != size) {
            // The call up this stack goes on with this connection: the command has to end first.
            return connection.rpcTransport->interruptableWriteFully(session.mShutdownTrigger.get(), iovs, niovs,
                                                                    std::nullopt, nullptr);
        }
    }

    WaitingCommand command;
    command.data.reserve(rest);
    for (int i = 0; i < niovs; i++) {
        const auto* b = static_cast<const uint8_t*>(iovs[i].iov_base);
        if (iovs[i].iov_len != 0) command.data.insert(command.data.end(), b, b + iovs[i].iov_len);
    }
    if (fds != nullptr && rest == size) { // else they went with its first byte
        for (const auto& fd : *fds) {
            const int raw = std::visit([](const auto& f) { return f.get(); }, fd);
            unique_fd own(fcntl(raw, F_DUPFD_CLOEXEC, 0));
            if (!own.ok()) return -errno;
            command.fds.emplace_back(std::move(own));
        }
    }

    RpcMutexLockGuard _l(session.mMutex);
    if (session.mShutdownTrigger->isTriggered()) return DEAD_OBJECT;
    x.waitingBytes += command.size();
    if (rest != size) {
        writeOn(session, sp<Connection>::fromExisting(&connection), std::move(command)); // its end comes next on this connection
    } else {
        x.waitingCommands.push_back(std::move(command));
    }
    writeWaiting(session);
    return OK;
}

void RpcExtension::writeWaiting(RpcSession& session) {
    auto& outgoing = session.mConnections.mOutgoing;
    auto& commands = of(session).waitingCommands;
    for (size_t i = 0; i < outgoing.size() && !commands.empty(); i++) {
        if (!carriesOneway(i, outgoing.size()) || outgoing[i]->exclusiveTid.has_value()) continue;
        writeOn(session, outgoing[i], std::move(commands.front()));
        commands.pop_front();
    }
}

// mMutex held: a thread writes first on connection, then others that wait
void RpcExtension::writeOn(RpcSession& thisSession, const sp<Connection>& connection, WaitingCommand&& first) {
    connection->exclusiveTid = kWriterTid;
    // On a thread of its own: a session has no more of them than connections.
    postNotice([session = sp<RpcSession>::fromExisting(&thisSession), connection,
                command = std::make_shared<WaitingCommand>(std::move(first))] {
        do {
            iovec iov{command->data.data(), command->data.size()};
            if (session->mShutdownTrigger->isTriggered()) return;
            if (connection->rpcTransport->interruptableWriteFully(session->mShutdownTrigger.get(), &iov, 1, std::nullopt,
                                                                  &command->fds) != OK) {
                (void)session->shutdownAndWait(false);
                return;
            }
        } while (nextWaiting(*session, connection, command.get()));
    });
}

// command is written on connection: true with the next one for it, else the connection is free.
bool RpcExtension::nextWaiting(RpcSession& session, const sp<Connection>& connection, WaitingCommand* command) {
    RpcMutexUniqueLock _l(session.mMutex);
    RpcSessionExtension& x = of(session);
    x.waitingBytes -= command->size();
    auto& outgoing = session.mConnections.mOutgoing;
    const auto it = std::find(outgoing.begin(), outgoing.end(), connection);
    if (!x.waitingCommands.empty() && it != outgoing.end() &&
        carriesOneway(static_cast<size_t>(it - outgoing.begin()), outgoing.size())) {
        *command = std::move(x.waitingCommands.front());
        x.waitingCommands.pop_front();
        return true;
    }
    connection->exclusiveTid = std::nullopt;
    if (session.mConnections.mWaitingThreads > 0) {
        _l.unlock();
        session.mAvailableConnectionCv.notify_all();
    }
    return false;
}

// The connections for oneway calls among the first count.
static size_t onewaysOf(size_t count) {
    return (count + kStride - 1) / kStride;
}

RpcExtension::Busy::Busy(RpcSession& session, const Connection& connection)
      : mSession(session), mIncomingIndex(connection.incomingIndex) {
    if (!mIncomingIndex.has_value()) return;
    RpcMutexLockGuard _l(session.mMutex);
    const size_t count = session.mConnections.mIncoming.size();
    const size_t oneways = onewaysOf(count);
    const bool oneway = *mIncomingIndex % kStride == 0;
    if (++of(session).incomingBusy[oneway] >= (oneway ? oneways : count - oneways)) {
        addConnections(session, true /*incoming*/);
    }
}

RpcExtension::Busy::~Busy() {
    if (!mIncomingIndex.has_value()) return;
    RpcMutexLockGuard _l(mSession.mMutex);
    --of(mSession).incomingBusy[*mIncomingIndex % kStride == 0];
}

// mMutex held: starts a thread that adds a step of connections, if needed
void RpcExtension::addConnections(RpcSession& thisSession, bool incoming) {
#if defined(__ANDROID__) || defined(__linux__)
    RpcSessionExtension& x = of(thisSession);
    const auto& c = thisSession.mConnections;
    const size_t have = incoming ? c.mIncoming.size() : c.mOutgoing.size();
    const size_t limit = incoming ? thisSession.mMaxIncomingThreads : x.outgoingLimit;
    if (x.connect == nullptr || x.growing[incoming] || have >= limit) return;
    // not for a session that is ending
    if (thisSession.mShutdownTrigger->isTriggered() || c.mIncoming.size() < c.mMaxIncoming) return;
    const auto now = std::chrono::steady_clock::now();
    if (now < x.growNotBefore[incoming]) return;

    // A thread of its own connects, so that the caller does not wait for it. The threads of new
    // incoming connections inherit its name and priority, those of the serving thread that asked.
    const int error = startThread([session = sp<RpcSession>::fromExisting(&thisSession), incoming]() mutable {
        grow(std::move(session), incoming);
    });
    if (error != 0) {
        ALOGE_IF(!x.growFailureLogged, "No thread to add connections to an RPC session: %s", strerror(error));
        x.growFailureLogged = true;
        x.growNotBefore[incoming] = now + std::chrono::seconds(1);
        return;
    }
    x.growing[incoming] = true;
#else
    (void)thisSession;
    (void)incoming;
#endif
}

void RpcExtension::grow(sp<RpcSession> session, bool incoming) {
    RpcSessionExtension& x = of(*session);
    auto& c = session->mConnections;
    RpcMutexUniqueLock _l(session->mMutex);
    status_t status = OK;
    size_t have;
    while (true) {
        have = incoming ? c.mIncoming.size() : c.mOutgoing.size();
        const size_t limit = incoming ? session->mMaxIncomingThreads : x.outgoingLimit;
        const size_t target = std::min(limit, (have / ahl::kConnectionStep + 1) * ahl::kConnectionStep);
        _l.unlock();
        // As at the session's setup, one after the other: the server has them in this order.
        for (; have < target && status == OK; have++) status = x.connect(incoming);
        _l.lock();
        // Serving threads that became busy meanwhile asked in vain: the next step if needed.
        const size_t count = c.mIncoming.size();
        const size_t oneways = onewaysOf(count);
        if (!incoming || status != OK || count >= limit || count < c.mMaxIncoming ||
            session->mShutdownTrigger->isTriggered() ||
            (x.incomingBusy[1] < oneways && x.incomingBusy[0] < count - oneways)) {
            break;
        }
    }
    x.growing[incoming] = false;
    if (status != OK) {
        // The calls wait for the connections the session has, as at its limit.
        if (!x.growFailureLogged && !session->mShutdownTrigger->isTriggered()) {
            ALOGE("Could not add %s connections to an RPC session that has %zu of them: %s",
                  incoming ? "incoming" : "outgoing", have - 1, statusToString(status).c_str());
            x.growFailureLogged = true;
        }
        x.growNotBefore[incoming] = std::chrono::steady_clock::now() + std::chrono::seconds(1);
    }
    _l.unlock();
    // Calls still waiting asked in vain while this thread was at it.
    if (!incoming) session->mAvailableConnectionCv.notify_all();
}

} // namespace android

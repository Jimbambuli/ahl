// SPDX-License-Identifier: Apache-2.0
// The hooks libbinder calls (patch frameworks/native rpc-hooks) and the state they keep for a session. Internal to libbinder.
#pragma once

#include <ahl/RpcBinder.h>
#include <binder/Functional.h>
#include <binder/IPCThreadState.h>
#include <binder/Parcel.h>
#include <binder/RpcSession.h>
#include <binder/RpcThreads.h>
#include <binder/RpcTransport.h>
#include <binder/unique_fd.h>

#include "RpcState.h"

#include <sys/uio.h>

#include <atomic>
#include <chrono>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <variant>
#include <vector>

struct sockaddr;

namespace android {
struct RpcSessionExtension;
struct RpcWireHeader;
struct RpcWireTransaction;
template <typename T>
struct Span;

// A friend of the classes of libbinder it extends. What every call passes is inline here, and always: libbinder is built with
// a profile (afdo) that does not know these functions and would leave them out of line as cold.
struct RpcExtension {
    using Connection = RpcSession::RpcConnection;
    using ConnectionUse = RpcSession::ConnectionUse;
    using Fds = std::vector<std::variant<binder::unique_fd, binder::borrowed_fd>>;

    static RpcSessionExtension& of(const RpcSession& session) { return *session.mExtension; }

    // Threads.cpp: RPC binder's own threads end joined, never detached: a detached thread frees its stack itself after
    // set_tid_address(NULL) (bionic's pthread_exit), which a service's seccomp policy need not allow (mediaextractor's for
    // x86_64). A thread of the process that does not end joins them.
    // A thread joined at its end; 0 or the error of pthread_create.
    static int startThread(std::function<void()> function);
    // The calling thread's own, which is at its end.
    static void joinWhenEnded(RpcMaybeThread&& thread);
    // Runs notice on a thread of its own, attached to the Java VM: what tells of a session's end, or lets go of one, may call
    // into Java and take the caller's locks.
    static void postNotice(std::function<void()> notice);
    // Tells the proxies of the session that it ended.
    static void postObituaries(RpcSession& session, std::vector<sp<IBinder>>&& proxies);
    // Runs release attached to the Java VM; false: the VM ended, no Java object may be released any more.
    static bool releaseOnJavaThread(const std::function<void()>& release);

    // Identity.cpp
    static bool getCallerIdentity(RpcSession& session, pid_t* pid, uid_t* uid, const char** sid = nullptr);
    static bool trustsForwardedCaller(RpcSession& session);
    // A server's new session: its peer is the caller, and the only process that may add connections.
    static void identifyPeer(RpcSession& session, int fd, const RpcTransport& transport, const sockaddr* addr);
    static bool mayAddConnection(RpcSession& session, int fd, const sockaddr* addr, bool incoming);
    static void beforeListen(const binder::unique_fd& socket);
    // The process whose data a server reads from a connection: the socket identifies the caller, and a descriptor of it may be
    // in another process. kAnyWriter: not a Unix socket.
    static constexpr pid_t kAnyWriter = -1;
    static pid_t onlyWriter(const RpcTransportFd& socket);
    static ssize_t receiveFrom(pid_t writer, const RpcTransportFd& socket, iovec* iovs, int niovs, Fds* ancillaryFds);
    // The calling identity of this thread while it lives (sid is not copied).
    class CallingIdentity {
    public:
        CallingIdentity(uid_t uid, pid_t pid, const char* sid);
        ~CallingIdentity();
        CallingIdentity(const CallingIdentity&) = delete;
        void operator=(const CallingIdentity&) = delete;

    private:
        uid_t mUid;
        pid_t mPid;
        const char* mSid;
        bool mExplicit;
    };
    // The caller of a command while it is processed.
    class CallerScope {
    public:
        CallerScope(RpcSession& session, uint32_t command, const void* stackPointer);
        ~CallerScope();
        CallerScope(const CallerScope&) = delete;
        void operator=(const CallerScope&) = delete;

    private:
        IPCThreadState* mIpc = nullptr; // null: the session does not know its peer
        const IPCThreadState::SpGuard* mGuard = nullptr;
        std::optional<CallingIdentity> mCaller; // in a transaction only
        const void* mServingStackPointer = nullptr;
    };

    // Connections.cpp
    static std::unique_ptr<RpcSessionExtension> make();
    static bool forkedSince(const RpcSession& session);
    static status_t setupUnixDomainClient(RpcSession& session, const char* path);
    // Of the connections a client's setup makes, those it makes at once.
    static size_t outgoingAtOnce(const RpcSession& session, size_t limit);
    static size_t incomingAtOnce(const RpcSession& session);
    static void setUp(RpcSession& session, size_t outgoingLimit);
    // mMutex held: the session has just been shut down
    static void shutDown(RpcSession& session);
    // Whether the connection at index of count is one for this use.
    // The far side reads a connection command after command: calls with a reply must not wait behind a oneway call's handler.
    // Every kStride-th connection carries the oneway calls, by index so that it keeps its part while the far side still adds
    // connections. A step is a oneway connection and the ones for calls with a reply up to the next one.
    static constexpr size_t kStride = ahl::kConnectionStep;
    [[gnu::always_inline]] static bool carries(ConnectionUse use, size_t index, size_t count) {
        return count == 1 || (index % kStride == 0) == (use == ConnectionUse::CLIENT_ASYNC);
    }
    // mMutex held: the index behind connection, at which the next oneway call looks for one
    [[gnu::always_inline]] static size_t behind(const RpcSession& session, const Connection* connection) {
        const auto& outgoing = session.mConnections.mOutgoing;
        size_t i = session.mConnections.mOutgoingOffset; // from which it was looked for
        while (outgoing[i].get() != connection) i = i + 1 == outgoing.size() ? 0 : i + 1;
        return i + 1 == outgoing.size() ? 0 : i + 1;
    }
    // mMutex held: writes waiting commands on the free connections that carry them
    [[gnu::always_inline]] static void writeWaiting(RpcSession& session);
    // mMutex held: all connections for this use are taken. Asks for more; a command without a reply need not wait for one.
    static bool goesWithout(RpcSession& session, ConnectionUse use);
    // The connection to send() on: for a command that goes without one, one that has no transport and is nobody's.
    [[gnu::always_inline]] static Connection& orNone(const sp<Connection>& connection) {
        return connection != nullptr ? *connection : none();
    }
    static bool hasWaiting(const RpcSession& session);
    // As RpcState::rpcSend. A command without a reply does not wait for a peer that does not read, where the session can keep
    // it. nested: a call up this stack has the connection.
    [[gnu::always_inline]] static status_t send(Connection& connection, RpcSession& session, const char* what, iovec* iovs,
                                                int niovs,
                                                const std::optional<binder::impl::SmallFunction<status_t()>>& altPoll,
                                                const Fds* fds, bool hasReply, bool nested);
    // A command being processed: a client keeps an incoming connection of each kind ahead, as the server cannot ask for one.
    class Busy {
    public:
        Busy(RpcSession& session, const Connection& connection);
        ~Busy();
        Busy(const Busy&) = delete;
        void operator=(const Busy&) = delete;

    private:
        RpcSession& mSession;
        const std::optional<size_t> mIncomingIndex;
    };

    // Parcels.cpp
    static void kernelBinderAbsent();
    // Makes an empty Parcel one of the process's default session, or of none; false: it is one of the kernel's binder.
    [[gnu::always_inline]] static bool initParcel(Parcel& parcel) {
        std::lock_guard<std::mutex> _l(sDefaultSessionMutex);
        if (sDefaultSession == nullptr && !sKernelBinderAbsent.load(std::memory_order_relaxed)) return false;
        parcel.mVariantFields.emplace<Parcel::RpcFields>(sp<RpcSession>(sDefaultSession));
        return true;
    }
    // Writes what an RPC Parcel does not write itself: a binder without a session, or one of another session.
    static std::optional<status_t> flattenBinder(Parcel& parcel, const sp<IBinder>& binder);
    // The session ended: null in place of the binder begun at pos. The call fails, not the writing.
    static status_t flattenNull(Parcel& parcel, size_t pos);
    // Without binders and descriptors, whose data has the same format in all contexts and sessions.
    static bool isDataOnly(const Parcel& parcel, size_t offset, size_t len);
    // appendFrom for a Parcel of another session, or of none: writes the objects again.
    static status_t appendFrom(Parcel& parcel, const Parcel& from, size_t offset, size_t len);
    static status_t hasBinders(const Parcel& parcel, size_t offset, size_t limit, bool* result);
    // The Parcel to send on session for data: data itself if it was made for the session, else crafted, data written again.
    static status_t craftParcel(RpcSession& session, const Parcel& data, Parcel* crafted, const Parcel** sent);
    // The reply a target filled, which may have passed it on to a call of its own: written again for this session.
    static status_t craftReply(RpcSession& session, Parcel* reply);

    // Forwarding.cpp
    static sp<IBinder> binderForSession(const sp<RpcSession>& session, const sp<IBinder>& binder);
    // The binder to read from a parcel for binder: itself, or the one a forwarder of ours stands in for.
    static sp<IBinder> binderFromSession(const sp<IBinder>& binder);
    // set by a forwarder for the one transaction it sends
    struct ForwardedCaller {
        bool set = false;
        uid_t uid = 0;
        pid_t pid = 0;
        const char* sid = nullptr;
        pid_t senderPid = 0; // the caller's pid as this process sees it: whose descriptors they are
    };
    static thread_local constinit ForwardedCaller tForwardedCaller;
    // A transaction to send: with the original caller, if a forwarder sends it.
    class Outgoing {
    public:
        [[gnu::always_inline]] Outgoing() {
            if (tForwardedCaller.set) [[unlikely]] takeCaller();
        }
        size_t callerSize() const { return mSidSize; }
        iovec callerIov() const { return {const_cast<char*>(mSid), mSidSize}; }
        // Whether the peer may have it: *fds as the peer gets them.
        [[gnu::always_inline]] status_t check(RpcSession& session, uint32_t code, uint32_t flags, size_t bodySize,
                                              const Fds** fds);
        [[gnu::always_inline]] void writeCaller(RpcWireTransaction* transaction) const {
            if (mForwarded) [[unlikely]] writeForwardedCaller(transaction);
        }

    private:
        void takeCaller();
        void writeForwardedCaller(RpcWireTransaction* transaction) const;
        status_t checkAll(RpcSession& session, uint32_t code, uint32_t flags, size_t bodySize, const Fds** fds);

        bool mForwarded = false;
        uid_t mUid = 0;
        pid_t mPid = 0;
        pid_t mSenderPid = 0;
        const char* mSid = nullptr;
        size_t mSidSize = 0;
        Fds mFiltered;
    };
    // A transaction being processed.
    class Incoming {
    public:
        // Takes the original caller's context off the end of the body; false: it is malformed.
        bool takeCaller(const RpcWireTransaction& transaction, Span<const uint8_t>* body);
        status_t transact(RpcSession& session, const RpcWireTransaction& transaction, const sp<IBinder>& target,
                          const Parcel& data, Parcel* reply);
        // The descriptors of the reply as the peer gets them; false: refused.
        bool filterReply(RpcSession& session, Fds* fds) const;

    private:
        const char* mSid = nullptr;
        pid_t mReplySenderPid = 0; // whose descriptors the reply holds: a forwarder's target, else this process
        uid_t mReplySenderUid = 0;
    };
    static status_t processObituary(Connection& connection, RpcSession& session, const RpcWireHeader& command);
    // RpcState::mNodeMutex held: a proxy whose obituary came first is dead from the start
    static void onProxyMade(RpcState& state, uint64_t address, const sp<IBinder>& proxy);
    static void sendObituaries(const sp<RpcSession>& session, std::map<sp<IBinder>, int>* dead);
    // RpcState::mNodeMutex held: a oneway call of this size waits for an earlier one; false: too much waits
    static bool hold(RpcState& state, size_t dataSize, size_t fds);
    static void unhold(RpcState& state, size_t dataSize, size_t fds);

    // Process.cpp: the service manager on a Unix socket in the place of the kernel's binder
    static bool hasServiceManagerSocket();
    static void prepareServiceManagerSession(RpcSession& session);
    // Returns its root object.
    static sp<IBinder> useServiceManagerSession(const sp<RpcSession>& session);
    // The root object of that session, or null.
    static sp<IBinder> contextObject();
    // Does not return in a process whose calls arrive on the threads of that session.
    static void waitForCalls();
    // Its threads leave, as the kernel binder's when the driver is closed.
    static void shutdownServiceManagerSession();
    // The descriptor at a number a program does not take or close as its own (a shell's redirections: 0-31, bash 255).
    static binder::unique_fd apartFromProgram(binder::unique_fd fd);

private:
    static std::mutex sDefaultSessionMutex;
    static sp<RpcSession> sDefaultSession; // with sDefaultSessionMutex
    static std::atomic<bool> sKernelBinderAbsent;
    friend void ahl::setDefaultRpcSession(const sp<RpcSession>& session);

    struct WaitingCommand;
    static Connection& none();
    static void writeWaitingCommands(RpcSession& session);
    static status_t sendOrKeep(Connection& connection, RpcSession& session, const char* what, iovec* iovs, int niovs,
                               const Fds* fds, bool nested);
    static void writeOn(RpcSession& session, const sp<Connection>& connection, WaitingCommand&& first);
    static bool nextWaiting(RpcSession& session, const sp<Connection>& connection, WaitingCommand* command);
    static status_t sendWithoutReply(Connection& connection, RpcSession& session, bool nested, iovec* iovs, int niovs,
                                     const Fds* fds);
    static bool hasOnewaySpace(const RpcSession& session, size_t size);
    static void addConnections(RpcSession& session, bool incoming);
    static void grow(sp<RpcSession> session, bool incoming);
    static status_t flatten(Parcel& parcel, const sp<IBinder>& sent, const sp<IBinder>& stability);
    friend RpcSessionExtension;
};

// A command without a reply that its peer's socket did not take.
struct RpcExtension::WaitingCommand {
    std::vector<uint8_t> data;
    Fds fds; // all unique
    size_t size() const;
};

struct RpcSessionExtension {
    // Read for every command without a lock.
    std::atomic<uint64_t> caller = 0; // uid << 32 | pid
    std::atomic<const char*> callerSid = nullptr;
    std::atomic<bool> hasCaller = false;
    std::atomic<bool> trustForwardedCaller = false;

    // a server's session: the process that made it
    pid_t peerPid = -1;
    binder::unique_fd peerPidFd; // with RpcSession::mMutex once others know the session, as ended
    bool ended = false;

    uint32_t forkGeneration = 0; // in which the session was made

    // a Unix domain client's: where to connect
    std::optional<std::string> path;

    // Below with RpcSession::mMutex. [0]: outgoing, [1]: incoming.
    std::function<status_t(bool incoming)> connect; // makes one more connection; null: none on demand
    size_t outgoingLimit = 0;
    bool growing[2] = {false, false};
    std::chrono::steady_clock::time_point growNotBefore[2];
    bool growFailureLogged = false;
    size_t incomingBusy[2] = {0, 0}; // serving threads busy with a command: [0] calls with a reply, [1] oneway calls
    std::deque<RpcExtension::WaitingCommand> waitingCommands;

    // Whether a command without a reply waits here, not its sender, while the peer does not read.
    std::atomic<bool> queuesCommands = false;
    std::atomic<size_t> waitingBytes = 0; // of waitingCommands and of what is being written of them
};

inline void RpcExtension::writeWaiting(RpcSession& session) {
    if (!of(session).waitingCommands.empty()) [[unlikely]] writeWaitingCommands(session);
}

inline status_t RpcExtension::send(Connection& connection, RpcSession& session, const char* what, iovec* iovs, int niovs,
                                   const std::optional<binder::impl::SmallFunction<status_t()>>& altPoll, const Fds* fds,
                                   bool hasReply, bool nested) {
    if (hasReply || !of(session).queuesCommands.load()) {
        return session.state()->rpcSend(connection, session, what, iovs, niovs, altPoll, fds);
    }
    return sendOrKeep(connection, session, what, iovs, niovs, fds, nested);
}

inline status_t RpcExtension::Outgoing::check(RpcSession& session, uint32_t code, uint32_t flags, size_t bodySize,
                                              const Fds** fds) {
    if ((*fds == nullptr || (*fds)->empty()) &&
        (!(flags & IBinder::FLAG_ONEWAY) || of(session).waitingBytes.load() == 0)) [[likely]] {
        return OK;
    }
    return checkAll(session, code, flags, bodySize, fds);
}
} // namespace android

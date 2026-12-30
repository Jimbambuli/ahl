/*
 * Sessions of RPC binder as AHL's processes set them up (ahl::kConnections in each direction), server and client
 * in this process.
 *
 * oneway: the client sends a oneway call whose handler waits (HOLD), then in turn a numbered oneway call (NOTE) and a
 * call with a reply (COUNT), more often than the session has connections. Every COUNT has to be answered while HOLD is
 * still held; after RELEASE the notes arrive, all of them and in their order.
 *
 * nested: the server calls the client's callback (CALLBACK, with a reply), whose handler calls the server again (WAIT,
 * nested on the calling thread) and waits there. Meanwhile another thread of the server calls the client with a reply
 * and oneway (PING): both have to be taken. The same with a single incoming thread, as a session without the rule: the
 * second call has to wait, which shows that the case tells the difference.
 *
 * hand-written: a proxy written by hand for the kernel's binder fills its Parcel without naming the target
 * (Parcel::markForBinder). Such a call (ECHO: interface token, a number, and with objects their length as a parcelable
 * writes it before its fields, a binder of this process, the target's own proxy, a file descriptor and the number
 * again) has to arrive as it was written
 *   - with objects, when the Parcel was made for the process's session (ahl::setDefaultRpcSession, as the world's
 *     processes have it once they reached their service manager);
 *   - with objects, when it was made for another session: written again for the target's
 *     (patch frameworks/native rpc-hooks). A proxy of that other session in it does not get into the target's
 *     session: the call is refused, as from a proxy that marks its Parcel;
 *   - without objects, when it has the kernel's format (made before the process knew that it has no kernel binder).
 * A Parcel of the kernel's format with objects is refused, as it was. And what the writing again costs: the time of a
 * call whose Parcel is marked for the target against one that is written again (CPU time of the calling thread).
 *
 * without session: a process without the kernel's binder that has no default session (the broker: one session per
 * process of the world) makes its Parcels in the RPC format for no session (patch frameworks/native rpc-hooks). Such
 * a Parcel with the same objects
 *   - is read back and appended in the process with the binders that were written;
 *   - arrives as written at two sessions and at the first again (each is sent a copy with its own addresses);
 *   - arrives after it was appended to another Parcel;
 *   - carries the target's own proxy back to it, and no proxy of another session into the target's session, unless the
 *     process forwards (ahl::setForwardForeignBinders): then the target reaches the other session's service
 *     through what it got.
 * And the time of a call whose Parcel is marked for the target against one of no session.
 *
 * on demand (patch frameworks/native rpc-hooks): a session starts with two steps of ahl::kConnectionStep
 * connections for the client's calls and one for the server's, and adds a step when those of a kind are all in use, up to
 * its limit and never beyond it.
 *   - More calls with a reply at once than it has connections for (BLOCK, whose handler waits): 16 of 20 are in their
 *     handlers at once, the session then has 20 connections for the client's calls, the other 4 calls wait and are
 *     answered afterwards. The same for the server's calls into the client. The threads of the added connections have
 *     the name and the nice value of the first ones, whatever thread made the calls.
 *   - Calls nested deeper than the first step (RECURSE: service and callback call each other on the calling threads)
 *     need no further connection.
 *   - A chain over a process in the middle and back (CHAIN: the client's binder goes through a forwarding session to a
 *     second server, which calls it), 10 at once from sessions at their start: all arrive.
 *   - The oneway case above while the session grows; and a oneway call to another binder beside a held one is handled
 *     at once, as with the kernel's binder (the session starts with two oneway connections for the client's calls).
 *   - Connections that cannot be added (the socket's path removed; no descriptor left): the calls beyond the
 *     connections wait and are answered when one is free; with descriptors again the session grows.
 *   - A session shut down, and a process forked, while connections are being added: no abort, the child's call on the
 *     inherited session is refused.
 *   - A session whose root object the server's factory is still making (RpcServer::setPerSessionRootObject; the broker's
 *     waits for the record of a process' start): another client's session is set up meanwhile
 *     (patch frameworks/native rpc-root-object-without-the-lock).
 *
 * death: a call whose server process ends while it handles it (serve, S_END), the client's thread for the server's calls
 * busy meanwhile (in a callback the server called), so the caller's thread is the one that finds the session's end. The
 * caller holds a lock throughout its call, which the death recipient on the server's root object takes. The call returns
 * an error, and the recipient is told on another thread than the caller's, as with the kernel's binder (BR_DEAD_BINDER on
 * a thread of the pool, patch frameworks/native rpc-hooks); on the caller's thread a recipient that takes another lock
 * deadlocks with whoever holds that one and waits for the caller's (system_server: WindowManagerService's lock over a call
 * to a dead app's window, ActivityManagerService's AppDeathRecipient).
 *
 * large: a reply as large as the kernel's binder delivers arrives (keystore2 lists as many aliases at once as it takes,
 * patch frameworks/native rpc-hooks), a larger one is refused and the session goes on.
 *
 * sent again: a Parcel is sent as often as with the kernel's binder (patch frameworks/native rpc-hooks). One made for a
 * session, with a binder only the Parcel holds and a file descriptor,
 *   - arrives twice at its session, at another session and at the first again; oneway likewise;
 *   - arrives after it was emptied and filled again;
 *   - received by a handler, it is handed on to the caller's own binder on the same session, with the reply Parcel
 *     (RELAY), as a proxy written by hand does; a received reply is sent on;
 *   - with the target's own proxy in it, which another session refuses, the call there returns an error, and the Parcel
 *     arrives at its session again.
 * Afterwards nothing is left of it: the binder is gone and the process has as many descriptors as before.
 *
 * callers (patch frameworks/native rpc-hooks): the uid and the SELinux context the service
 * gets of its caller. Those its server gave the session; over a forwarding process in the middle those the middle gave its
 * own caller, also for a oneway call, and no context (not the middle's) for a caller without one; from a peer the service
 * does not trust with that, the peer's own.
 *
 * renewed: a service that calls the binder it is given twice oneway and keeps no reference to it gets that binder again and again,
 * each time from the handler of its own first call (AGAIN); the same with a call with a reply behind the two. The binder stays the same at its process, the service's proxy
 * is a new one each time. As with the kernel's binder all calls arrive, in their order and one after the other (patch
 * frameworks/native rpc-oneway-calls-keep-the-senders-proxy). And two threads give it one binder over and over, so that the proxy goes
 * while the binder is on its way again, and the new one's calls overtake each other: all arrive (patch
 * frameworks/native rpc-oneway-numbering-of-a-new-node).
 *
 * refused oneway: a oneway call refused for its size, then numbered oneway calls on the same binder: all arrive, in their order (patch
 * frameworks/native rpc-oneway-number-behind-the-checks).
 *
 * appended descriptor: of a Parcel with two descriptors, the range with the second appended to another Parcel: that one reads it back (patch
 * frameworks/native rpc-append-fd-index).
 *
 * frozen callback: a frozen state callback on a proxy of a session is taken and removed, the process goes on (patch frameworks/native
 * rpc-frozen-callback).
 *
 * The program has to run where there is no /dev/binder, as the world's processes do.
 *
 * exit 0 if all of that holds; one line per case on stdout.
 *
 * ahl_rpcbinder serve PATH: a server at PATH until its standard input ends, for a peer that breaks the protocol on purpose
 * (tests/smoke/rpcrace.py, ways late, window, unread and orphans): its handlers wait until the peer lets them go on, so the peer's commands
 * reach the server at moments that are otherwise a matter of timing. And the server of the case death (S_END).
 */
#include <binder/Binder.h>
#include <binder/IPCThreadState.h>
#include <binder/IServiceManager.h>
#include <binder/Parcel.h>
#include <binder/ProcessState.h>
#include <binder/RpcServer.h>
#include <binder/RpcSession.h>
#include <ahl/RpcBinder.h>

#include <android-base/unique_fd.h>
#include <android/log.h>

#include <dirent.h>
#include <sys/prctl.h>
#include <sys/resource.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <sys/wait.h>

#include <algorithm>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <condition_variable>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <inttypes.h>
#include <malloc.h>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <vector>
#include <time.h>
#include <unistd.h>

using namespace android;
using namespace std::chrono_literals;

namespace {
enum : uint32_t { HOLD = IBinder::FIRST_CALL_TRANSACTION, NOTE, COUNT, RELEASE, SET_CALLBACK, WAIT, ECHO,
                  BLOCK, RECURSE, CHAIN, CHAIN_END, OTHER, FILL, RELAY, AGAIN };                                      // the service
enum : uint32_t { CALLBACK = IBinder::FIRST_CALL_TRANSACTION, PING, C_BLOCK, C_RECURSE };               // the client's callback
constexpr auto kHold = 10s;         // a waiting handler waits for its release at most that long
constexpr int32_t kRounds = 64;     // more than the session has connections
constexpr int64_t kAtOnceMs = 1000; // answered "at once": far below kHold
constexpr int32_t kNumber = 7;      // ECHO's number
const String16 kInterface("ahl.tests.IRpcBinder");

bool send(const sp<IBinder>& binder, uint32_t code, int32_t number, uint32_t flags);

// handlers that wait here until it opens, and how many are waiting
class Gate {
  public:
    void block() {
        std::unique_lock l(mLock);
        ++mBlocked;
        mCv.notify_all();
        mCv.wait_for(l, kHold, [&] { return mOpen; });
        --mBlocked;
    }
    // true: n handlers were waiting within ms
    bool reached(int32_t n, int64_t ms) {
        std::unique_lock l(mLock);
        return mCv.wait_for(l, std::chrono::milliseconds(ms), [&] { return mBlocked >= n; });
    }
    int32_t blocked() {
        std::lock_guard l(mLock);
        return mBlocked;
    }
    void open() {
        std::lock_guard l(mLock);
        mOpen = true;
        mCv.notify_all();
    }

  private:
    std::mutex mLock;
    std::condition_variable mCv;
    int32_t mBlocked = 0;
    bool mOpen = false;
};

// RECURSE, C_RECURSE: `left` more calls to and fro below this one, each from the handler of the one before; the reply:
// how many handlers ran from here down
status_t recurse(const sp<IBinder>& other, uint32_t code, const Parcel& data, Parcel* reply) {
    const int32_t left = data.readInt32();
    int32_t below = 0;
    if (left > 0) {
        if (other == nullptr) return UNEXPECTED_NULL;
        Parcel down, up;
        down.markForBinder(other);
        down.writeInt32(left - 1);
        if (status_t st = other->transact(code, down, &up); st != OK) return st;
        below = up.readInt32();
    }
    return reply->writeInt32(below + 1);
}

class Service : public BBinder {
  public:
    sp<IBinder> callback() {
        std::lock_guard l(mLock);
        return mCallback;
    }
    bool waiting() {
        std::lock_guard l(mLock);
        return mWaiting;
    }
    void release() {
        std::lock_guard l(mLock);
        mReleased = true;
        mCv.notify_all();
    }
    int32_t notes() {
        std::lock_guard l(mLock);
        return mNotes;
    }

    Gate gate;            // BLOCK's handlers
    sp<IBinder> next;     // CHAIN: the service the caller's binder goes on to
    sp<Service> other;    // OTHER: another binder of this server

  private:
    status_t onTransact(uint32_t code, const Parcel& data, Parcel* reply, uint32_t flags) override {
        switch (code) {   // the ones that wait or call out, without mLock
            case BLOCK:
                gate.block();
                return OK;
            case RECURSE:
                return recurse(callback(), C_RECURSE, data, reply);
            case CHAIN: {
                Parcel on, back;
                on.markForBinder(next);
                on.writeStrongBinder(data.readStrongBinder());
                return next->transact(CHAIN_END, on, &back);
            }
            case CHAIN_END:
                return send(data.readStrongBinder(), C_BLOCK, 0, 0) ? OK : UNKNOWN_ERROR;
            case OTHER:
                return reply->writeStrongBinder(other);
            case AGAIN: {
                const int32_t first = data.readInt32(), calls = data.readInt32();
                const bool withReply = data.readBool();
                const sp<IBinder> caller = data.readStrongBinder();
                bool ok = caller != nullptr;
                for (int32_t i = 0; ok && i < calls; ++i) ok = send(caller, NOTE, first + i, IBinder::FLAG_ONEWAY);
                return ok && (!withReply || send(caller, COUNT, 0, 0)) ? OK : UNKNOWN_ERROR;
            }
            case RELAY:   // the call's own Parcels to the callback, whose ECHO answers
                return callback()->transact(ECHO, data, reply);
            case FILL: {
                const int32_t size = data.readInt32();
                void* p = size < 0 ? nullptr : reply->writeInplace(static_cast<size_t>(size));
                if (p == nullptr) return BAD_VALUE;
                memset(p, 'x', static_cast<size_t>(size));
                return OK;
            }
            default:
                break;
        }
        std::unique_lock l(mLock);
        switch (code) {
            case HOLD:
                mHeld = true;
                mCv.wait_for(l, kHold, [&] { return mReleased; });
                mHeld = false;
                return OK;
            case NOTE:
                if (data.readInt32() != mNotes) mOrdered = false;
                ++mNotes;
                return OK;
            case COUNT:
                reply->writeBool(mHeld);
                reply->writeInt32(mNotes);
                reply->writeBool(mOrdered);
                return OK;
            case RELEASE:
                mReleased = true;
                mCv.notify_all();
                return OK;
            case SET_CALLBACK:
                mCallback = data.readStrongBinder();
                return OK;
            case WAIT:
                mWaiting = true;
                mCv.wait_for(l, kHold, [&] { return mReleased; });
                mWaiting = false;
                return OK;
            case ECHO: {   // what arrived: the number; with objects whether the callback took a call, the second binder
                           // is this service, the descriptor's byte could be read, the length led to the closing number
                l.unlock();
                if (!data.enforceInterface(kInterface)) return BAD_TYPE;
                reply->writeInt32(data.readInt32());
                if (!data.readBool()) return OK;
                const size_t start = data.dataPosition();
                const int32_t size = data.readInt32();
                const sp<IBinder> callback = data.readStrongBinder();
                const sp<IBinder> self = data.readStrongBinder();
                const int fd = data.readFileDescriptor();   // the Parcel's
                const bool sized = size > 0 && data.dataPosition() == start + static_cast<size_t>(size) && data.readInt32() == kNumber;
                char c = 0;
                reply->writeBool(callback != nullptr && send(callback, PING, 0, 0));
                reply->writeBool(self.get() == this);
                reply->writeBool(fd >= 0 && read(fd, &c, 1) == 1 && c == 'x');
                reply->writeBool(sized);
                return OK;
            }
            default:
                return BBinder::onTransact(code, data, reply, flags);
        }
    }

    std::mutex mLock;
    std::condition_variable mCv;
    bool mHeld = false;      // HOLD's handler is waiting
    bool mWaiting = false;   // WAIT's handler is waiting
    bool mReleased = false;
    int32_t mNotes = 0;      // the notes handled
    bool mOrdered = true;    // each with the number of its turn
    sp<IBinder> mCallback;
};

// the client's callback: CALLBACK calls the service again and returns when that call does
class Callback : public BBinder {
  public:
    explicit Callback(const sp<IBinder>& service) : mService(service) {}

    Gate gate;   // C_BLOCK's handlers

  private:
    status_t onTransact(uint32_t code, const Parcel& data, Parcel* reply, uint32_t flags) override {
        switch (code) {
            case C_BLOCK:
                gate.block();
                return OK;
            case C_RECURSE:
                return recurse(mService, RECURSE, data, reply);
            case CALLBACK: {
                Parcel again, answer;
                again.markForBinder(mService);
                return mService->transact(WAIT, again, &answer);
            }
            case PING:
                return OK;
            default:
                return BBinder::onTransact(code, data, reply, flags);
        }
    }

    const sp<IBinder> mService;
};

struct Counts {
    bool held = false;
    int32_t notes = 0;
    bool ordered = false;
};

bool count(const sp<IBinder>& service, Counts* c) {
    Parcel data, reply;
    data.markForBinder(service);
    return service->transact(COUNT, data, &reply) == OK && reply.readBool(&c->held) == OK &&
            reply.readInt32(&c->notes) == OK && reply.readBool(&c->ordered) == OK;
}

bool send(const sp<IBinder>& binder, uint32_t code, int32_t number, uint32_t flags) {
    Parcel data, reply;
    data.markForBinder(binder);
    data.writeInt32(number);
    return binder->transact(code, data, &reply, flags) == OK;
}

int64_t msSince(std::chrono::steady_clock::time_point t) {
    return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - t).count();
}

constexpr char kServerThreads[] = "rpcb-server", kClientThreads[] = "rpcb-client";

// a server with a new service on a socket of its own, and a client's session to it with incomingThreads
struct Pair {
    sp<Service> service = sp<Service>::make();
    sp<RpcServer> server = RpcServer::make();
    sp<RpcSession> session = RpcSession::make();
    sp<IBinder> remote;   // the service as the client has it
    std::string path;
    bool connected = false;

    bool connect(const std::string& dir, const char* name, size_t incomingThreads) {
        path = dir + "/" + name;
        server->setRootObject(service);
        server->setMaxThreads(ahl::kConnections);
        server->setSupportedFileDescriptorTransportModes({RpcSession::FileDescriptorTransportMode::UNIX});
        if (server->setupUnixDomainServer(path.c_str()) != OK) return false;
        // a thread has the name of the one that started it: the server's threads kServerThreads (the one that accepts,
        // one per connection for the client's calls), the client's kClientThreads (one per connection for the server's calls)
        prctl(PR_SET_NAME, kServerThreads);
        server->start();
        session->setMaxIncomingThreads(incomingThreads);
        session->setMaxOutgoingConnections(ahl::kConnections);
        session->setFileDescriptorTransportMode(RpcSession::FileDescriptorTransportMode::UNIX);
        prctl(PR_SET_NAME, kClientThreads);
        // as the world's processes: the calls into the client have the server's identity (aosp/vendor/ahl/rpc: Rpc.connect)
        ahl::setCallerIdentity(session, 0, getuid());
        const status_t status = session->setupUnixDomainClient(path.c_str());
        prctl(PR_SET_NAME, "ahl_rpcbinder");
        if (status != OK) return false;
        connected = true;
        remote = session->getRootObject();
        return remote != nullptr;
    }
    ~Pair() {
        if (connected) (void)session->shutdownAndWait(true);
        (void)server->shutdown();
        unlink(path.c_str());
    }
};

// more calls with a reply at once than a session has connections for at its start (8)
constexpr int32_t kGrowingCallers = 9;

// growing: with calls with a reply at once that make the session add connections meanwhile
bool oneway(const std::string& dir, bool growing) {
    Pair p;
    p.service->other = sp<Service>::make();
    bool ok = p.connect(dir, "oneway", ahl::kConnections) && send(p.remote, HOLD, 0, IBinder::FLAG_ONEWAY);
    sp<IBinder> other;
    {
        Parcel data, reply;
        data.markForBinder(p.remote);
        ok = ok && p.remote->transact(OTHER, data, &reply) == OK && (other = reply.readStrongBinder()) != nullptr;
    }
    Counts c;
    for (int32_t i = 0; ok && i < 500 && !c.held; ++i) {   // up to 5 s for HOLD's handler to begin
        ok = count(p.remote, &c);
        if (!c.held) std::this_thread::sleep_for(10ms);
    }
    ok = ok && c.held;
    // a oneway call to another binder of the server beside the held one: the kernel's binder runs it at once; here it
    // runs at once if it goes on another connection than the held call's
    ok = ok && send(other, NOTE, 0, IBinder::FLAG_ONEWAY);
    for (int32_t i = 0; ok && i < 20 && p.service->other->notes() == 0; ++i) std::this_thread::sleep_for(10ms);
    const bool otherAtOnce = p.service->other->notes() == 1;
    std::vector<std::thread> callers;
    for (int32_t i = 0; ok && growing && i < kGrowingCallers; ++i) callers.emplace_back([&] { send(p.remote, BLOCK, 0, 0); });
    int64_t longest = 0;
    bool heldThroughout = ok;
    for (int32_t i = 0; ok && i < kRounds; ++i) {
        const auto t = std::chrono::steady_clock::now();
        ok = send(p.remote, NOTE, i, IBinder::FLAG_ONEWAY) && count(p.remote, &c);
        longest = std::max(longest, msSince(t));
        heldThroughout = heldThroughout && c.held;
    }
    ok = ok && send(p.remote, RELEASE, 0, 0);
    for (int32_t i = 0; ok && i < 500 && c.notes < kRounds; ++i) {   // up to 5 s for the notes behind HOLD
        std::this_thread::sleep_for(10ms);
        ok = count(p.remote, &c);
    }
    const bool grown = !growing || p.service->gate.reached(kGrowingCallers, 5000);
    p.service->gate.open();
    for (std::thread& t : callers) t.join();
    for (int32_t i = 0; ok && i < 500 && p.service->other->notes() == 0; ++i) std::this_thread::sleep_for(10ms);
    printf("rpcbinder oneway%s: %d calls with a reply beside a held oneway call, the longest %lld ms (held throughout: %s); "
           "%d of %d notes, %s\n",
           growing ? " while the session grows" : "", kRounds, static_cast<long long>(longest), heldThroughout ? "yes" : "no",
           c.notes, kRounds, c.ordered ? "in order" : "out of order");
    if (!growing) {
        printf("rpcbinder oneway to another binder beside a held oneway call, in a session at its start: %s\n",
               otherAtOnce ? "handled at once" : p.service->other->notes() == 1 ? "handled after the held call" : "lost");
    }
    return ok && grown && otherAtOnce && heldThroughout && longest < kAtOnceMs && c.notes == kRounds && c.ordered &&
            p.service->other->notes() == 1;
}

// true: the client took a call with a reply and a oneway call while one of its threads was in CALLBACK
bool nested(const std::string& dir, const char* name, size_t incomingThreads) {
    Pair p;
    if (!p.connect(dir, name, incomingThreads)) return false;
    {
        Parcel data, reply;
        data.markForBinder(p.remote);
        data.writeStrongBinder(sp<Callback>::make(p.remote));
        if (p.remote->transact(SET_CALLBACK, data, &reply) != OK) return false;
    }
    const sp<IBinder> callback = p.service->callback();   // the callback as the server has it
    if (callback == nullptr) return false;
    std::thread first([&] { send(callback, CALLBACK, 0, 0); });
    for (int32_t i = 0; i < 500 && !p.service->waiting(); ++i) std::this_thread::sleep_for(10ms);
    const bool waiting = p.service->waiting();
    std::atomic<bool> taken = false;
    std::thread second([&] { taken = send(callback, PING, 0, 0) && send(callback, PING, 0, IBinder::FLAG_ONEWAY); });
    const auto t = std::chrono::steady_clock::now();
    while (!taken && msSince(t) < kAtOnceMs) std::this_thread::sleep_for(10ms);
    const bool atOnce = taken;
    p.service->release();
    first.join();
    second.join();
    printf("rpcbinder nested: %zu incoming threads, one in a callback that calls back (%s): further calls %s\n",
           incomingThreads, waiting ? "waiting there" : "not reached", atOnce ? "taken at once" : "not taken until it returned");
    return waiting && atOnce;
}

// a pipe with `bytes` bytes to read
struct Pipe {
    android::base::unique_fd in, out;
    bool make(size_t bytes) {
        int fds[2];
        if (pipe2(fds, O_CLOEXEC) != 0) return false;
        in.reset(fds[0]);
        out.reset(fds[1]);
        const std::string x(bytes, 'x');
        return write(out.get(), x.data(), x.size()) == static_cast<ssize_t>(x.size());
    }
};

// ECHO's Parcel as a hand-written proxy fills it: not marked for a target. With objects: their length up to the closing
// number, `callback` (a binder of this process), `proxy` (the service's own, or none) and the descriptor `fd`.
bool fill(Parcel* data, bool objects, const sp<IBinder>& callback, const sp<IBinder>& proxy, int fd) {
    if (data->writeInterfaceToken(kInterface) != OK || data->writeInt32(kNumber) != OK || data->writeBool(objects) != OK) return false;
    if (!objects) return true;
    const size_t start = data->dataPosition();
    if (data->writeInt32(0) != OK || data->writeStrongBinder(callback) != OK || data->writeStrongBinder(proxy) != OK ||
        data->writeDupFileDescriptor(fd) != OK) {
        return false;
    }
    const size_t end = data->dataPosition();
    data->setDataPosition(start);
    if (data->writeInt32(static_cast<int32_t>(end - start)) != OK) return false;
    data->setDataPosition(end);
    return data->writeInt32(kNumber) == OK;
}

// true: ECHO with `data` arrived at the service as fill wrote it; self: with the service's own proxy
bool arrived(const sp<IBinder>& service, const Parcel& data, bool objects, bool self) {
    Parcel reply;
    if (service->transact(ECHO, data, &reply) != OK) return false;
    int32_t number = 0;
    bool called = false, same = false, byte = false, sized = false;
    if (reply.readInt32(&number) != OK || number != kNumber) return false;
    if (!objects) return true;
    return reply.readBool(&called) == OK && reply.readBool(&same) == OK && reply.readBool(&byte) == OK &&
            reply.readBool(&sized) == OK && called && same == self && byte && sized;
}

// a new Parcel with objects, `proxy` among them, sent to the service
bool echo(const sp<IBinder>& service, const sp<IBinder>& proxy) {
    Pipe pipe;
    Parcel data;
    return pipe.make(1) && fill(&data, true, sp<Callback>::make(nullptr), proxy, pipe.in.get()) &&
            arrived(service, data, true, proxy != nullptr);
}

// this thread's CPU time so far in ns
int64_t threadCpuNs() {
    timespec t = {};
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t);
    return static_cast<int64_t>(t.tv_sec) * 1000000000 + t.tv_nsec;
}

// the mean CPU time in ns that the calling thread spends on a call SET_CALLBACK (with a binder) or COUNT (without), from
// the making of its Parcel to the reply (what the machine does besides does not count); marked: the Parcel is marked for
// the service
int64_t callNs(const sp<IBinder>& service, bool marked, bool withBinder) {
    constexpr int32_t kCalls = 2000;
    const sp<IBinder> local = sp<BBinder>::make();
    const int64_t t = threadCpuNs();
    for (int32_t i = 0; i < kCalls; ++i) {
        Parcel data, reply;
        if (marked) data.markForBinder(service);
        if (withBinder) {
            data.writeStrongBinder(local);
        } else {
            data.writeInt32(i);
        }
        if (service->transact(withBinder ? SET_CALLBACK : COUNT, data, &reply) != OK) return -1;
    }
    return (threadCpuNs() - t) / kCalls;
}

// early, earlyObjects: ECHO's Parcels in the kernel's format, without and with objects
bool handWritten(const std::string& dir, const Parcel& early, const Parcel& earlyObjects) {
    Pair p, q;
    if (!p.connect(dir, "hand", ahl::kConnections) || !q.connect(dir, "other", ahl::kConnections)) return false;
    const bool kernelPlain = arrived(p.remote, early, false, false);
    const bool kernelObjectsRefused = !arrived(p.remote, earlyObjects, true, false);
    ahl::setDefaultRpcSession(p.session);
    const bool own = echo(p.remote, p.remote);
    ahl::setDefaultRpcSession(q.session);
    const bool other = echo(p.remote, nullptr);
    Parcel foreign, reply;   // made for q's session, with q's proxy: not to p's service
    const bool refused = foreign.writeStrongBinder(q.remote) == OK && p.remote->transact(SET_CALLBACK, foreign, &reply) != OK &&
            p.service->callback() == nullptr;
    const int64_t binderMarked = callNs(p.remote, true, true), binderOther = callNs(p.remote, false, true);
    ahl::setDefaultRpcSession(nullptr);
    printf("rpcbinder hand-written: unmarked Parcels: made for the process's session, with objects: %s; made for another "
           "session, with objects: %s; a proxy of that session in it: %s; the kernel's format without objects: %s; with "
           "objects: %s\n",
           own ? "arrived" : "failed", other ? "arrived" : "failed", refused ? "refused" : "not refused",
           kernelPlain ? "arrived" : "failed", kernelObjectsRefused ? "refused" : "not refused");
    printf("rpcbinder cost: the caller's CPU time in ns per call, Parcel marked / made for another session: with a binder %lld / %lld\n",
           static_cast<long long>(binderMarked), static_cast<long long>(binderOther));
    return own && other && refused && kernelPlain && kernelObjectsRefused && binderMarked > 0 && binderOther > 0;
}

// a reply of keystore2's listEntriesBatched at its own limit (358400 bytes of aliases, UTF-16 in the Parcel), and one beyond the kernel's buffer
bool large(const std::string& dir) {
    constexpr int32_t kList = 2 * 358400 + 16 * 1024, kBeyond = 1024 * 1024;
    Pair p;
    if (!p.connect(dir, "large", ahl::kConnections)) return false;
    auto fill = [&](int32_t size) {
        Parcel data, reply;
        data.markForBinder(p.remote);
        data.writeInt32(size);
        const status_t st = p.remote->transact(FILL, data, &reply);
        return st == OK && reply.dataSize() != static_cast<size_t>(size) ? BAD_VALUE : st;
    };
    const status_t list = fill(kList), beyond = fill(kBeyond), after = fill(16);
    printf("rpcbinder large: a reply of %d bytes: %s; of %d bytes, more than the kernel's binder takes: %s; the next call: %s\n", kList,
           list == OK ? "arrived" : "failed", kBeyond, beyond == FAILED_TRANSACTION ? "refused" : "not refused", after == OK ? "answered" : "failed");
    return list == OK && beyond == FAILED_TRANSACTION && after == OK;
}

// a oneway call refused for its size (beyond kRpcTransactionLimitBytes), then numbered oneway calls on the same binder: all of these arrive, in
// their order (patch frameworks/native rpc-oneway-number-behind-the-checks; a number taken by the refused call held back every later one)
bool refusedOneway(const std::string& dir) {
    constexpr int32_t kTooLarge = 2 * 1024 * 1024, kNotes = 4;
    Pair p;
    if (!p.connect(dir, "refused", ahl::kConnections)) return false;
    Parcel big, reply;
    big.markForBinder(p.remote);
    const std::string x(kTooLarge, 'x');
    const bool filled = big.writeInt32(0) == OK && big.write(x.data(), x.size()) == OK;
    const status_t refused = p.remote->transact(NOTE, big, &reply, IBinder::FLAG_ONEWAY);
    bool ok = filled;
    for (int32_t i = 0; ok && i < kNotes; ++i) ok = send(p.remote, NOTE, i, IBinder::FLAG_ONEWAY);
    Counts c;
    for (int32_t i = 0; ok && i < 200 && c.notes < kNotes; ++i) {   // up to 2 s
        ok = count(p.remote, &c);
        if (c.notes < kNotes) std::this_thread::sleep_for(10ms);
    }
    printf("rpcbinder refused oneway: a oneway call of %d bytes: %s; then %d of %d oneway calls arrived, %s\n", kTooLarge,
           refused == FAILED_TRANSACTION ? "refused" : "not refused", c.notes, kNotes, c.ordered ? "in order" : "out of order");
    return ok && refused == FAILED_TRANSACTION && c.notes == kNotes && c.ordered;
}

// a range of a Parcel appended to another one with fewer descriptors than the whole (a Bundle still parcelled): its descriptor is the one the
// range held (patch frameworks/native rpc-append-fd-index; the index was the source's last, beyond the target's list)
bool appendedDescriptor(const std::string& dir) {
    Pair p;
    Pipe first, second;
    if (!p.connect(dir, "append", ahl::kConnections) || !first.make(1) || !second.make(1)) return false;
    Parcel source, target;
    source.markForBinder(p.remote);
    target.markForBinder(p.remote);
    bool ok = source.writeInt32(1) == OK && source.writeFileDescriptor(first.in.get()) == OK;
    const size_t start = source.dataPosition();
    ok = ok && source.writeFileDescriptor(second.in.get()) == OK;
    ok = ok && target.appendFrom(&source, start, source.dataPosition() - start) == OK;
    target.setDataPosition(0);
    const int fd = ok ? target.readFileDescriptor() : -1;
    struct stat want = {}, got = {};
    const bool same = fd >= 0 && fstat(second.in.get(), &want) == 0 && fstat(fd, &got) == 0 && want.st_ino == got.st_ino;
    printf("rpcbinder appended descriptor: the second of two descriptors appended alone: %s\n",
           same ? "read back" : fd < 0 ? "not readable" : "another file");
    return same;
}

// a frozen state callback on a proxy of a session (CameraService's and SensorService's listeners): taken, and removed again, the process goes
// on (patch frameworks/native rpc-frozen-callback; it aborted)
bool frozenCallback(const std::string& dir) {
    struct Frozen : IBinder::FrozenStateChangeCallback {
        void onStateChanged(const wp<IBinder>&, State) override {}
    };
    Pair p;
    if (!p.connect(dir, "frozen", ahl::kConnections)) return false;
    const sp<Frozen> callback = sp<Frozen>::make();
    const status_t added = p.remote->addFrozenStateChangeCallback(callback);
    const status_t removed = p.remote->removeFrozenStateChangeCallback(callback);
    const bool answered = send(p.remote, NOTE, 0, 0);
    printf("rpcbinder frozen callback: added %s, removed %s, the next call %s\n", added == OK ? "ok" : statusToString(added).c_str(),
           removed == OK ? "ok" : statusToString(removed).c_str(), answered ? "answered" : "failed");
    return added == OK && removed == OK && answered;
}

bool withoutSession(const std::string& dir) {
    Pair q, p;   // p ends first: what it was sent (the forwarder to q's service) goes before q does
    if (!p.connect(dir, "first", ahl::kConnections) || !q.connect(dir, "second", ahl::kConnections)) return false;
    const sp<IBinder> callback = sp<Callback>::make(nullptr);
    Pipe pipe;
    if (!pipe.make(4)) return false;

    // in the process: what was written is read, also from a Parcel it was appended to
    Parcel local, copy;
    bool binders = false;
    const bool written = local.writeInt32(kNumber) == OK && local.writeStrongBinder(callback) == OK &&
            local.writeStrongBinder(q.remote) == OK && local.writeStrongBinder(nullptr) == OK &&
            local.writeDupFileDescriptor(pipe.in.get()) == OK && copy.writeInt32(1) == OK &&
            copy.appendFrom(&local, 0, local.dataSize()) == OK;
    copy.setDataPosition(0);
    const bool readBack = written && copy.readInt32() == 1 && copy.readInt32() == kNumber && copy.readStrongBinder() == callback && copy.readStrongBinder() == q.remote &&
            copy.readStrongBinder() == nullptr && copy.readFileDescriptor() >= 0 && copy.hasFileDescriptors() &&
            copy.hasBinders(&binders) == OK && binders;

    Parcel data, appended;
    if (!fill(&data, true, callback, nullptr, pipe.in.get())) return false;
    const bool first = arrived(p.remote, data, true, false);
    const bool second = arrived(q.remote, data, true, false);
    const bool again = arrived(p.remote, data, true, false);
    const bool afterAppend = appended.appendFrom(&data, 0, data.dataSize()) == OK && arrived(q.remote, appended, true, false);
    const bool own = echo(p.remote, p.remote);

    Parcel foreign, forwarded, reply;   // q's proxy to p's service
    const bool refused = foreign.writeStrongBinder(q.remote) == OK && p.remote->transact(SET_CALLBACK, foreign, &reply) != OK &&
            p.service->callback() == nullptr;
    ahl::setForwardForeignBinders(true);
    Counts c;
    const bool reaches = send(q.remote, NOTE, 0, 0) && forwarded.writeStrongBinder(q.remote) == OK &&
            p.remote->transact(SET_CALLBACK, forwarded, &reply) == OK && p.service->callback() != nullptr &&
            count(p.service->callback(), &c) && c.notes == 1;   // q's service has a note, p's has none
    ahl::setForwardForeignBinders(false);

    const int64_t plainMarked = callNs(q.remote, true, false), plainNone = callNs(q.remote, false, false);
    const int64_t binderMarked = callNs(q.remote, true, true), binderNone = callNs(q.remote, false, true);
    printf("rpcbinder without session: Parcels of no session (binders, a file descriptor, their length before them): read "
           "back and appended in the process: %s; sent to two sessions and to the first again: %s, %s, %s; appended to "
           "another Parcel and sent: %s; the target's own proxy in it: %s; a proxy of the other session in it: %s; from a "
           "process that forwards: %s\n",
           readBack ? "as written" : "failed", first ? "arrived" : "failed", second ? "arrived" : "failed",
           again ? "arrived" : "failed", afterAppend ? "arrived" : "failed", own ? "arrived" : "failed",
           refused ? "refused" : "not refused", reaches ? "the target reaches that session's service" : "failed");
    printf("rpcbinder cost: the caller's CPU time in ns per call, Parcel marked / of no session: without objects %lld / %lld, with a binder %lld / %lld\n",
           static_cast<long long>(plainMarked), static_cast<long long>(plainNone), static_cast<long long>(binderMarked),
           static_cast<long long>(binderNone));
    return readBack && first && second && again && afterAppend && own && refused && reaches && plainMarked > 0 &&
            plainNone > 0 && binderMarked > 0 && binderNone > 0;
}

// The bytes of a Parcel's objects are not overwritten (CTS BinderAcquireObjectTest, b/402319736: appendFrom into an object
// refused): data appended where an object's bytes are is refused in the RPC format too (Parcel::validateRpcReadData), whose
// objects are smaller than the kernel's flat_binder_object (24 bytes): a file descriptor 8 (its type, its index), a binder
// 12 (its type, its address). Appended after an object, the object stays as it was.
bool objectsKept() {
    Pipe pipe;
    Parcel src;
    if (!pipe.make(1) || src.writeInt32(kNumber) != OK) return false;
    uint32_t tried = 0, refused = 0;
    for (uint32_t at = 0; at < 8; at += 4) {
        Parcel p;
        if (p.writeDupFileDescriptor(pipe.in.get()) != OK || !p.isForRpc()) return false;
        p.setDataPosition(at);
        tried++;
        if (p.appendFrom(&src, 0, src.dataSize()) != OK) refused++;
    }
    for (uint32_t at = 0; at < 12; at += 4) {
        Parcel p;
        if (p.writeStrongBinder(sp<Callback>::make(nullptr)) != OK) return false;
        p.setDataPosition(at);
        tried++;
        if (p.appendFrom(&src, 0, src.dataSize()) != OK) refused++;
    }
    Parcel after;
    if (after.writeDupFileDescriptor(pipe.in.get()) != OK) return false;
    after.setDataPosition(8);
    const bool appended = after.appendFrom(&src, 0, src.dataSize()) == OK;
    after.setDataPosition(0);
    const bool kept = appended && after.readFileDescriptor() >= 0 && after.readInt32() == kNumber;
    printf("rpcbinder objects: data appended into the bytes of a file descriptor or a binder (RPC format): %u of %u refused; "
           "appended after a file descriptor: %s\n",
           refused, tried, kept ? "the descriptor and the data read back" : "failed");
    return refused == tried && kept;
}
// the threads of this process named `name`; nice (if not null): their nice value if all have the same, else INT32_MIN
size_t threadsNamed(const char* name, int32_t* nice = nullptr) {
    size_t n = 0;
    DIR* d = opendir("/proc/self/task");
    if (d == nullptr) return SIZE_MAX;
    while (dirent* e = readdir(d)) {
        if (e->d_name[0] == '.') continue;
        char comm[32] = {}, stat[512] = {};
        const std::string task = std::string("/proc/self/task/") + e->d_name;
        FILE* f = fopen((task + "/comm").c_str(), "re");
        if (f == nullptr) continue;   // ended meanwhile
        const bool named = fgets(comm, sizeof(comm), f) != nullptr && std::string(comm) == std::string(name) + "\n";
        fclose(f);
        if (!named) continue;
        ++n;
        if (nice == nullptr || (f = fopen((task + "/stat").c_str(), "re")) == nullptr) continue;
        long value = 0;   // field 19, behind the name in brackets
        const char* behind = fgets(stat, sizeof(stat), f) != nullptr ? strrchr(stat, ')') : nullptr;
        fclose(f);
        if (behind == nullptr || sscanf(behind + 1, " %*c %*d %*d %*d %*d %*d %*u %*u %*u %*u %*u %*u %*u %*d %*d %*d %ld", &value) != 1) continue;
        *nice = n == 1 || *nice == static_cast<int32_t>(value) ? static_cast<int32_t>(value) : INT32_MIN;
    }
    closedir(d);
    return n;
}

int32_t openDescriptors() {
    DIR* d = opendir("/proc/self/fd");
    if (d == nullptr) return -1;
    int32_t n = 0;
    while (readdir(d) != nullptr) ++n;
    closedir(d);
    return n;
}

bool sentAgain(const std::string& dir) {
    Pair p, q;
    if (!p.connect(dir, "again", ahl::kConnections) || !q.connect(dir, "elsewhere", ahl::kConnections)) return false;
    const sp<Service> own = sp<Service>::make();   // RELAY's callback
    Parcel set, none;
    set.markForBinder(p.remote);
    set.writeStrongBinder(own);
    Pipe pipe;
    if (p.remote->transact(SET_CALLBACK, set, &none) != OK || !pipe.make(32)) return false;
    const int32_t before = openDescriptors();
    wp<IBinder> held;
    bool twice, elsewhere, back, oneway, relayed, reply, refused, afterRefused, refilled;
    {
        sp<IBinder> callback = sp<Callback>::make(nullptr);
        held = callback;
        Parcel data, proxy, answer;
        data.markForBinder(p.remote);
        proxy.markForBinder(p.remote);
        if (!fill(&data, true, callback, nullptr, pipe.in.get()) || !fill(&proxy, true, callback, p.remote, pipe.in.get())) return false;
        callback.clear();
        twice = arrived(p.remote, data, true, false) && arrived(p.remote, data, true, false);
        elsewhere = arrived(q.remote, data, true, false);
        back = arrived(p.remote, data, true, false);
        oneway = p.remote->transact(ECHO, data, nullptr, IBinder::FLAG_ONEWAY) == OK &&
                p.remote->transact(ECHO, data, nullptr, IBinder::FLAG_ONEWAY) == OK && arrived(p.remote, data, true, false);
        relayed = p.remote->transact(RELAY, data, &answer) == OK && answer.readInt32() == kNumber && answer.readBool() &&
                !answer.readBool() && answer.readBool() && answer.readBool();
        Parcel other, on;   // a reply with a binder, received and sent on, twice
        other.markForBinder(p.remote);
        p.service->other = sp<Service>::make();
        reply = p.remote->transact(OTHER, other, &on) == OK && p.remote->transact(SET_CALLBACK, on, &none) == OK &&
                p.remote->transact(SET_CALLBACK, on, &none) == OK && p.service->callback() == p.service->other;
        refused = arrived(p.remote, proxy, true, true) && q.remote->transact(ECHO, proxy, &none) != OK;
        afterRefused = arrived(p.remote, proxy, true, true);
        data.setDataSize(0);
        refilled = fill(&data, true, sp<Callback>::make(nullptr), nullptr, pipe.in.get()) && arrived(p.remote, data, true, false) &&
                arrived(p.remote, data, true, false);
    }
    bool gone = false;
    for (int32_t i = 0; i < 300 && !gone; ++i) {   // the far side gives its references back on threads of its own
        std::this_thread::sleep_for(10ms);
        gone = held.promote() == nullptr && openDescriptors() == before;
    }
    auto text = [](bool ok) { return ok ? "arrived" : "failed"; };
    printf("rpcbinder sent again: a Parcel with a binder and a file descriptor twice to its session: %s; to another one: %s; to "
           "the first again: %s; oneway twice: %s; handed on by the handler that received it: %s; a received reply sent on "
           "twice: %s; emptied, filled and sent twice: %s\n",
           text(twice), text(elsewhere), text(back), text(oneway), text(relayed), text(reply), text(refilled));
    printf("rpcbinder sent again: with a proxy the other session does not take: %s, then to its own session: %s; afterwards "
           "its binder and descriptors: %s\n",
           refused ? "refused" : "not refused", text(afterRefused), gone ? "released" : "NOT released");
    return twice && elsewhere && back && oneway && relayed && reply && refused && afterRefused && refilled && gone;
}

// true: within 3 s the process has `server` threads of the servers and `client` threads of the clients, and still has 300 ms later
bool settled(size_t server, size_t client) {
    for (int32_t i = 0; i < 300; ++i) {
        if (threadsNamed(kServerThreads) == server && threadsNamed(kClientThreads) == client) {
            std::this_thread::sleep_for(300ms);
            return threadsNamed(kServerThreads) == server && threadsNamed(kClientThreads) == client;
        }
        std::this_thread::sleep_for(10ms);
    }
    return false;
}

// n threads named "caller" with the nice value 10, each with one call `code` with a reply on `binder`
struct Callers {
    std::vector<std::thread> threads;
    std::atomic<int32_t> answered = 0;
    void start(int32_t n, const sp<IBinder>& binder, uint32_t code) {
        for (int32_t i = 0; i < n; ++i) {
            threads.emplace_back([this, binder, code] {
                prctl(PR_SET_NAME, "caller");
                setpriority(PRIO_PROCESS, 0, 10);   // on Linux: this thread
                if (send(binder, code, 0, 0)) ++answered;
            });
        }
    }
    int32_t join() {
        for (std::thread& t : threads) t.join();
        threads.clear();
        return answered;
    }
};

constexpr size_t kStep = ahl::kConnectionStep, kAll = ahl::kConnections;
constexpr size_t kFirstOut = ahl::kFirstOutgoingSteps * kStep;   // the client's connections for its calls at the start
constexpr int32_t kFirstOutReplies = static_cast<int32_t>(kFirstOut - ahl::kFirstOutgoingSteps);   // those for calls with a reply
constexpr int32_t kReplies = static_cast<int32_t>(ahl::kReplyConnections);

// more calls with a reply at once than the session has connections for, in both directions; and the nesting
bool onDemandGrows(const std::string& dir) {
    int32_t mine = 0, nice = 0;
    {
        errno = 0;
        mine = getpriority(PRIO_PROCESS, 0);
    }
    Pair p;
    if (!p.connect(dir, "grow", kAll)) return false;
    const sp<Callback> local = sp<Callback>::make(p.remote);
    {
        Parcel data, reply;
        data.markForBinder(p.remote);
        data.writeStrongBinder(local);
        if (p.remote->transact(SET_CALLBACK, data, &reply) != OK) return false;
    }
    const sp<IBinder> callback = p.service->callback();   // the callback as the server has it
    const bool first = settled(1 + kFirstOut, kStep);
    printf("rpcbinder on demand: a session of at most %zu connections in each direction starts with %zu for the client's calls "
           "and %zu for the server's: %s\n", kAll, kFirstOut, kStep, first ? "yes" : "no");

    // nested deeper than the step has connections for calls with a reply, on the two calling threads
    int32_t levels = 0;
    {
        Parcel data, reply;
        data.markForBinder(p.remote);
        data.writeInt32(11);
        if (p.remote->transact(RECURSE, data, &reply) == OK) levels = reply.readInt32();
    }
    const bool nestedFlat = levels == 12 && settled(1 + kFirstOut, kStep);
    printf("rpcbinder on demand: 12 calls nested in each other to and fro: %d handlers ran, %s\n", levels,
           nestedFlat ? "no connection added" : "connections added");

    // the client's calls
    Callers out;
    const auto t = std::chrono::steady_clock::now();
    out.start(1, p.remote, BLOCK);
    const bool one = p.service->gate.reached(1, 5000);
    const int64_t withConnection = std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - t).count();
    out.start(kFirstOutReplies - 1, p.remote, BLOCK);
    bool ok = one && p.service->gate.reached(kFirstOutReplies, 5000);
    const auto t2 = std::chrono::steady_clock::now();
    out.start(1, p.remote, BLOCK);   // the first one beyond the connections
    ok = ok && p.service->gate.reached(kFirstOutReplies + 1, 5000);
    const int64_t withStep = std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now() - t2).count();
    out.start(static_cast<int32_t>(kAll) - kFirstOutReplies - 1, p.remote, BLOCK);
    const bool outReached = ok && p.service->gate.reached(kReplies, 5000);
    const bool outGrown = settled(1 + kAll, kStep);   // and the client's side as it was
    const int32_t outAtOnce = p.service->gate.blocked();
    const bool outNice = threadsNamed(kServerThreads, &nice) == 1 + kAll && nice == mine;
    p.service->gate.open();
    const int32_t outAnswered = out.join();
    const bool outKept = settled(1 + kAll, kStep);
    printf("rpcbinder on demand: %zu calls with a reply at once: %d in their handlers at once, %zu connections for the client's calls then "
           "(%s), their threads with the first ones' nice value (%s); all %d answered, the connections stay (%s)\n",
           kAll, outAtOnce, kAll, outGrown ? "yes" : "no", outNice ? "yes" : "no", outAnswered, outKept ? "yes" : "no");
    printf("rpcbinder cost: a call into its handler in %lld us with a connection free, in %lld us when a step of %zu connections "
           "is added for it first (server in this process)\n",
           static_cast<long long>(withConnection), static_cast<long long>(withStep), kStep);

    // the server's calls into the client
    Callers in;
    in.start(static_cast<int32_t>(kAll), callback, C_BLOCK);
    const bool inReached = local->gate.reached(kReplies, 5000);
    const bool inGrown = settled(1 + kAll, kAll);
    const int32_t inAtOnce = local->gate.blocked();
    const bool inNice = threadsNamed(kClientThreads, &nice) == kAll && nice == mine;
    local->gate.open();
    const int32_t inAnswered = in.join();
    printf("rpcbinder on demand: %zu calls of the server with a reply at once: %d in their handlers at once, %zu connections for the "
           "server's calls then (%s), their threads with the first ones' name and nice value (%s); all %d answered\n",
           kAll, inAtOnce, kAll, inGrown ? "yes" : "no", inNice ? "yes" : "no", inAnswered);
    return first && nestedFlat && outReached && outGrown && outAtOnce == kReplies && outNice && outAnswered == static_cast<int32_t>(kAll) &&
            outKept && inReached && inGrown && inAtOnce == kReplies && inNice && inAnswered == static_cast<int32_t>(kAll);
}

// 10 chains at once: client -> first server -> second server -> back through the first (its forwarder) -> the client's binder
bool onDemandChain(const std::string& dir) {
    constexpr int32_t kChains = 10;   // more than a session has connections for calls with a reply at its start, either way
    Pair ab, bc;
    if (!ab.connect(dir, "chain1", kAll) || !bc.connect(dir, "chain2", kAll)) return false;
    ahl::setForwardForeignBinders(true);
    ab.service->next = bc.remote;
    const sp<Callback> local = sp<Callback>::make(nullptr);
    std::vector<std::thread> chains;
    std::atomic<int32_t> answered = 0;
    for (int32_t i = 0; i < kChains; ++i) {
        chains.emplace_back([&] {
            Parcel data, reply;
            data.markForBinder(ab.remote);
            data.writeStrongBinder(local);
            if (ab.remote->transact(CHAIN, data, &reply) == OK) ++answered;
        });
    }
    const bool reached = local->gate.reached(kChains, 5000);
    const int32_t atOnce = local->gate.blocked();
    local->gate.open();
    for (std::thread& t : chains) t.join();
    ahl::setForwardForeignBinders(false);
    ab.service->next = nullptr;
    printf("rpcbinder on demand: %d chains at once over a forwarding process and back, from sessions at their start: %d arrived "
           "at once, %d answered\n",
           kChains, atOnce, answered.load());
    return reached && atOnce == kChains && answered == kChains;
}

// connections that cannot be added: the socket's path is gone; no descriptor is left
bool onDemandFails(const std::string& dir) {
    constexpr int32_t kFree = kFirstOutReplies;   // the client's connections for calls with a reply at the start
    bool gone;
    int32_t goneAnswered;
    {
        Pair p;
        if (!p.connect(dir, "gone", kAll)) return false;
        unlink(p.path.c_str());
        Callers c;
        c.start(kFree + 2, p.remote, BLOCK);
        gone = p.service->gate.reached(kFree, 5000) && !p.service->gate.reached(kFree + 1, 500) && settled(1 + kFirstOut, kStep);
        p.service->gate.open();
        goneAnswered = c.join();
    }
    printf("rpcbinder on demand: the socket's path removed, %d calls with a reply at once: %s, all %d answered\n", kFree + 2,
           gone ? "the ones beyond the connections wait, none added" : "FAILED", goneAnswered);

    Pair p;
    if (!p.connect(dir, "nofd", kAll)) return false;
    rlimit limit = {}, none = {};
    const int next = dup(0);   // the lowest free descriptor: with it as the limit there is no new one
    if (next < 0 || close(next) != 0 || getrlimit(RLIMIT_NOFILE, &limit) != 0) return false;
    none = limit;
    none.rlim_cur = static_cast<rlim_t>(next);
    Callers c;
    if (setrlimit(RLIMIT_NOFILE, &none) != 0) return false;
    c.start(kFree + 1, p.remote, BLOCK);
    const bool waits = p.service->gate.reached(kFree, 5000) && !p.service->gate.reached(kFree + 1, 500);
    if (setrlimit(RLIMIT_NOFILE, &limit) != 0) return false;
    std::this_thread::sleep_for(1100ms);   // a failed attempt is not repeated at once
    c.start(1, p.remote, BLOCK);           // the next call that finds none free
    const bool grows = p.service->gate.reached(kFree + 2, 5000);
    p.service->gate.open();
    const int32_t answered = c.join();
    printf("rpcbinder on demand: no descriptor left, %d calls with a reply at once: %s; with descriptors again and one more "
           "call: %s, all %d answered\n",
           kFree + 1, waits ? "the one beyond the connections waits" : "FAILED", grows ? "connections added" : "FAILED", answered);
    return gone && goneAnswered == kFree + 2 && waits && grows && answered == kFree + 2;
}

// a session shut down while it adds connections; a process forked while it adds them
bool onDemandEnds(const std::string& dir) {
    constexpr int32_t kTimes = 20;
    for (int32_t i = 0; i < kTimes; ++i) {
        Pair p;
        if (!p.connect(dir, "end", kAll)) return false;
        Callers c;
        c.start(kFirstOutReplies + 3, p.remote, BLOCK);
        if (i % 2 == 0) (void)p.service->gate.reached(1, 1000);
        (void)p.session->shutdownAndWait(true);
        p.connected = false;
        p.service->gate.open();
        (void)c.join();
    }
    Pair p;
    if (!p.connect(dir, "fork", kAll)) return false;
    Callers c;
    c.start(kFirstOutReplies + 3, p.remote, BLOCK);
    const pid_t child = fork();
    if (child == 0) {   // the inherited session takes no call (patch frameworks/native rpc-hooks)
        Parcel data, reply;
        data.markForBinder(p.remote);
        _exit(p.remote->transact(COUNT, data, &reply) == OK ? 1 : 0);
    }
    int status = -1;
    for (int32_t i = 0; child > 0 && i < 1000 && waitpid(child, &status, WNOHANG) == 0; ++i) std::this_thread::sleep_for(10ms);
    const bool refused = WIFEXITED(status) && WEXITSTATUS(status) == 0;
    if (!refused && child > 0) kill(child, SIGKILL);
    const bool grown = p.service->gate.reached(kFirstOutReplies + 3, 5000);
    p.service->gate.open();
    const int32_t answered = c.join();
    printf("rpcbinder on demand: %d sessions shut down while they add connections: no abort; a process forked meanwhile: the "
           "child's call %s, the parent's session grows (%s), all %d answered\n",
           kTimes, refused ? "refused" : "NOT refused", grown ? "yes" : "no", answered);
    return refused && grown && answered == kFirstOutReplies + 3;
}
}  // namespace

// a session whose root object the server's factory is still making, and another client that connects meanwhile
bool rootWithoutLock(const std::string& dir) {
    const std::string path = dir + "/root";
    const sp<Service> service = sp<Service>::make();
    const sp<RpcServer> server = RpcServer::make();
    Gate gate;
    std::atomic<int32_t> made = 0;
    server->setPerSessionRootObject([&](wp<RpcSession>, const void*, size_t) -> sp<IBinder> {
        if (++made == 1) gate.block();   // the first session's
        return service;
    });
    server->setMaxThreads(ahl::kConnections);
    server->setSupportedFileDescriptorTransportModes({RpcSession::FileDescriptorTransportMode::UNIX});
    if (server->setupUnixDomainServer(path.c_str()) != OK) return false;
    server->start();
    auto connect = [&path](sp<RpcSession>* session) {
        *session = RpcSession::make();
        (*session)->setMaxIncomingThreads(0);
        (*session)->setMaxOutgoingConnections(ahl::kConnections);
        (*session)->setFileDescriptorTransportMode(RpcSession::FileDescriptorTransportMode::UNIX);
        ahl::setCallerIdentity(*session, 0, getuid());
        return (*session)->setupUnixDomainClient(path.c_str()) == OK && (*session)->getRootObject() != nullptr;
    };
    sp<RpcSession> first, second;
    bool firstOk = false;
    std::thread waits([&] { firstOk = connect(&first); });
    const bool reached = gate.reached(1, 3000);
    const auto t = std::chrono::steady_clock::now();
    const bool secondOk = connect(&second);
    const int64_t ms = msSince(t);
    const bool stillMaking = gate.blocked() == 1;
    gate.open();
    waits.join();
    printf("rpcbinder root object: a session whose root object the server is still making (%s), another client's session "
           "meanwhile: %s (%lld ms, the first still waiting: %s); the first one's then: %s\n",
           reached ? "its factory waits" : "its factory not reached", secondOk && ms < kAtOnceMs ? "set up at once" : secondOk ? "set up late" : "failed",
           static_cast<long long>(ms), stillMaking ? "yes" : "no", firstOk ? "set up" : "failed");
    if (first != nullptr) (void)first->shutdownAndWait(true);
    if (second != nullptr) (void)second->shutdownAndWait(true);
    (void)server->shutdown();
    unlink(path.c_str());
    return reached && secondOk && ms < kAtOnceMs && stillMaking && firstOk;
}

// AGAIN: the service calls binder that often oneway, with the numbers from first on, then once with a reply if asked to
bool again(const sp<IBinder>& service, const sp<IBinder>& binder, int32_t first, int32_t calls, bool withReply) {
    Parcel data, reply;
    data.markForBinder(service);
    data.writeInt32(first);
    data.writeInt32(calls);
    data.writeBool(withReply);
    data.writeStrongBinder(binder);
    return service->transact(AGAIN, data, &reply) == OK;
}

// the client's binder of renewed(): each first note of a round asks the service for the next round before it returns
class Renewed : public BBinder {
  public:
    Renewed(const sp<IBinder>& service, bool withReply) : mService(service), mWithReply(withReply) {}

    bool ask(int32_t round) {
        const bool ok = again(mService, sp<IBinder>::fromExisting(this), 2 * round, 2, mWithReply);
        std::lock_guard l(mLock);
        mAnswered = round + 1;
        mCv.notify_all();
        return ok;
    }
    // the notes within ms, the ones that came while another was handled, the ones out of turn
    int32_t notes(int32_t all, int64_t ms, int32_t* beside, int32_t* outOfTurn) {
        std::unique_lock l(mLock);
        mCv.wait_for(l, std::chrono::milliseconds(ms), [&] { return mNotes >= all; });
        *beside = mBeside;
        *outOfTurn = mOutOfTurn;
        return mNotes;
    }

  private:
    status_t onTransact(uint32_t code, const Parcel& data, Parcel* reply, uint32_t flags) override {
        if (code == COUNT) return OK;
        if (code != NOTE) return BBinder::onTransact(code, data, reply, flags);
        const int32_t n = data.readInt32();
        {
            std::unique_lock l(mLock);
            if (mRunning++ > 0) ++mBeside;
            if (n != mNotes) ++mOutOfTurn;
            ++mNotes;
            mCv.wait_for(l, 1s, [&] { return mAnswered > n / 2; });   // the service has let go of this binder
        }
        if (n % 2 == 0 && n / 2 + 1 < kRounds) ask(n / 2 + 1);
        std::lock_guard l(mLock);
        --mRunning;
        mCv.notify_all();
        return OK;
    }

    const sp<IBinder> mService;
    const bool mWithReply;
    std::mutex mLock;
    std::condition_variable mCv;
    int32_t mNotes = 0, mRunning = 0, mBeside = 0, mOutOfTurn = 0, mAnswered = 0;
};

bool renewed(const std::string& dir, bool withReply) {
    Pair p;
    if (!p.connect(dir, "renewed", ahl::kConnections)) return false;
    {   // all connections for the server's calls first: with one for oneway calls, none is read before the handler returns
        const sp<Callback> local = sp<Callback>::make(p.remote);
        Parcel data, reply;
        data.markForBinder(p.remote);
        data.writeStrongBinder(local);
        if (p.remote->transact(SET_CALLBACK, data, &reply) != OK) return false;
        Callers in;
        in.start(static_cast<int32_t>(kAll), p.service->callback(), C_BLOCK);
        const bool grown = settled(1 + kFirstOut, kAll);
        local->gate.open();
        in.join();
        if (!grown) return false;
    }
    const sp<Renewed> mine = sp<Renewed>::make(p.remote, withReply);
    int32_t beside = 0, outOfTurn = 0;
    const bool asked = mine->ask(0);
    const int32_t notes = mine->notes(2 * kRounds, 5000, &beside, &outOfTurn);
    printf("rpcbinder renewed%s: a binder given %d times to a service that keeps no reference: %d of %d oneway calls arrived, "
           "%d beside another one, %d out of turn\n", withReply ? " after a call with a reply" : "", kRounds, notes, 2 * kRounds, beside, outOfTurn);
    return asked && notes == 2 * kRounds && beside == 0 && outOfTurn == 0;
}

// counts the notes
class Tally : public BBinder {
  public:
    std::atomic<int32_t> notes = 0;

  private:
    status_t onTransact(uint32_t code, const Parcel& data, Parcel* reply, uint32_t flags) override {
        if (code != NOTE) return BBinder::onTransact(code, data, reply, flags);
        ++notes;
        return OK;
    }
};

bool renewedAtOnce(const std::string& dir) {
    constexpr int32_t kTimes = 20000;
    Pair p;
    if (!p.connect(dir, "atonce", ahl::kConnections)) return false;
    const sp<Tally> mine = sp<Tally>::make();
    std::atomic<int32_t> made = 0;
    std::vector<std::thread> threads;
    for (unsigned t = 0; t < 2; ++t) {
        threads.emplace_back([&, seed = t + 1]() mutable {
            for (int32_t i = 0; i < kTimes; ++i) {
                const int32_t calls = 1 + rand_r(&seed) % 3;
                if (rand_r(&seed) % 2 == 0) std::this_thread::sleep_for(std::chrono::microseconds(rand_r(&seed) % 60));
                if (!again(p.remote, mine, 0, calls, false)) return;
                made += calls;
            }
        });
    }
    for (std::thread& t : threads) t.join();
    for (int32_t i = 0; i < 500 && mine->notes < made; ++i) std::this_thread::sleep_for(10ms);
    printf("rpcbinder renewed at once: a binder given by 2 threads %d times each to a service that keeps no reference: %s oneway calls arrived\n",
           kTimes, mine->notes == made ? "all" : "not all");
    if (mine->notes != made) printf("rpcbinder renewed at once: %d of %d\n", mine->notes.load(), made.load());
    return made >= 2 * kTimes && mine->notes == made;
}

// says who called it, or hands out the service of another session
class Who : public BBinder {
  public:
    enum : uint32_t { ASK = IBinder::FIRST_CALL_TRANSACTION, NOTE, NOTED, NEXT };
    explicit Who(const sp<IBinder>& next = nullptr) : mNext(next) {}

  private:
    status_t onTransact(uint32_t code, const Parcel& data, Parcel* reply, uint32_t flags) override {
        if (code == NEXT) return reply->writeStrongBinder(mNext);
        if (code != ASK && code != NOTE && code != NOTED) return BBinder::onTransact(code, data, reply, flags);
        std::unique_lock l(mLock);
        if (code == NOTED) {
            mCv.wait_for(l, 5s, [&] { return !mNoted.empty(); });
            return reply->writeUtf8AsUtf16(mNoted);
        }
        const char* sid = IPCThreadState::self()->getCallingSid();
        std::string who = std::to_string(IPCThreadState::self()->getCallingUid()) + " " + (sid != nullptr ? sid : "-");
        if (data.readStrongBinder() == nullptr) who = "lost its binder";   // the context is behind the Parcel's objects
        if (code == ASK) return reply->writeUtf8AsUtf16(who);
        mNoted = who;
        mCv.notify_all();
        return OK;
    }

    std::mutex mLock;
    std::condition_variable mCv;
    std::string mNoted;
    const sp<IBinder> mNext;
};

// a server whose callers have uid and sid, and a client's session to it; remote: its Who, with next that one
struct Hop {
    sp<RpcServer> server = RpcServer::make();
    sp<RpcSession> session = RpcSession::make();
    sp<IBinder> remote;
    std::string path;

    Hop(const std::string& dir, const char* name, const sp<IBinder>& next, uid_t uid, const char* sid, bool trust) : path(dir + "/" + name) {
        const sp<IBinder> root = sp<Who>::make(next);
        server->setPerSessionRootObject([=](wp<RpcSession> weak, const void*, size_t) -> sp<IBinder> {
            const sp<RpcSession> s = weak.promote();
            ahl::setCallerIdentity(s, 0, uid, sid);
            ahl::setTrustForwardedCaller(s, trust);
            return root;
        });
        server->setMaxThreads(ahl::kConnections);
        server->setSupportedFileDescriptorTransportModes({RpcSession::FileDescriptorTransportMode::UNIX});
        if (server->setupUnixDomainServer(path.c_str()) != OK) return;
        server->start();
        session->setMaxIncomingThreads(ahl::kConnections);
        session->setMaxOutgoingConnections(ahl::kConnections);
        session->setFileDescriptorTransportMode(RpcSession::FileDescriptorTransportMode::UNIX);
        ahl::setCallerIdentity(session, 0, getuid());
        if (session->setupUnixDomainClient(path.c_str()) == OK) remote = session->getRootObject();
        if (remote == nullptr || next == nullptr) return;
        Parcel data, reply;
        data.markForBinder(remote);
        remote = remote->transact(Who::NEXT, data, &reply) == OK ? reply.readStrongBinder() : nullptr;
    }
    ~Hop() {
        remote = nullptr;
        (void)session->shutdownAndWait(true);
        (void)server->shutdown();
        unlink(path.c_str());
    }
};

std::string ask(const sp<IBinder>& who, uint32_t code) {
    Parcel data, reply;
    if (who == nullptr) return "no session";
    data.markForBinder(who);
    data.writeStrongBinder(sp<Callback>::make(nullptr));
    std::string answer;
    if (who->transact(code, data, &reply, code == Who::NOTE ? IBinder::FLAG_ONEWAY : 0) != OK) return "failed";
    return code == Who::NOTE ? ask(who, Who::NOTED) : reply.readUtf8FromUtf16(&answer) == OK ? answer : "no answer";
}

bool callers(const std::string& dir) {
    constexpr char kMiddle[] = "u:r:middle:s0", kFar[] = "u:r:far:s0:c1,c2";
    ahl::setForwardForeignBinders(true);
    std::string direct, far, oneway, none, untrusted;
    {
        const Hop service(dir, "who", nullptr, 1000, kMiddle, true), wary(dir, "wary", nullptr, 1000, kMiddle, false);
        const Hop with(dir, "with", service.remote, 1001, kFar, false), without(dir, "without", service.remote, 1001, nullptr, false),
                overWary(dir, "overwary", wary.remote, 1001, kFar, false);
        direct = ask(service.remote, Who::ASK);
        far = ask(with.remote, Who::ASK);
        oneway = ask(with.remote, Who::NOTE);
        none = ask(without.remote, Who::ASK);
        untrusted = ask(overWary.remote, Who::ASK);
    }
    ahl::setForwardForeignBinders(false);
    printf("rpcbinder callers: direct '%s'; over a forwarding process '%s', oneway '%s', without a context '%s', not trusted '%s'\n",
           direct.c_str(), far.c_str(), oneway.c_str(), none.c_str(), untrusted.c_str());
    const std::string middle = std::string("1000 ") + kMiddle, original = std::string("1001 ") + kFar;
    return direct == middle && far == original && oneway == original && none == "1001 -" && untrusted == middle;
}

// binders the server's process holds, all in one reply
class Shelf : public BBinder {
  public:
    explicit Shelf(std::vector<sp<IBinder>> binders) : mBinders(std::move(binders)) {}

  private:
    status_t onTransact(uint32_t, const Parcel&, Parcel* reply, uint32_t) override {
        for (const sp<IBinder>& b : mBinders)
            if (status_t st = reply->writeStrongBinder(b); st != OK) return st;
        return OK;
    }
    const std::vector<sp<IBinder>> mBinders;
};

// a client that took all binders of the Shelf at path
struct Taken {
    sp<RpcSession> session = RpcSession::make();
    std::vector<sp<IBinder>> binders;

    explicit Taken(const std::string& path) {
        session->setMaxIncomingThreads(1);
        session->setMaxOutgoingConnections(1);
        session->setFileDescriptorTransportMode(RpcSession::FileDescriptorTransportMode::UNIX);
        if (session->setupUnixDomainClient(path.c_str()) != OK) return;
        const sp<IBinder> shelf = session->getRootObject();
        Parcel data, reply;
        data.markForBinder(shelf);
        if (shelf->transact(IBinder::FIRST_CALL_TRANSACTION, data, &reply) != OK) return;
        while (reply.dataAvail() > 0) binders.push_back(reply.readStrongBinder());
    }
    ~Taken() {
        binders.clear();
        (void)session->shutdownAndWait(true);
    }
};

sp<RpcServer> shelfAt(const std::string& path, std::vector<sp<IBinder>> binders) {
    const sp<RpcServer> server = RpcServer::make();
    server->setRootObject(sp<Shelf>::make(std::move(binders)));
    server->setMaxThreads(1);
    server->setSupportedFileDescriptorTransportModes({RpcSession::FileDescriptorTransportMode::UNIX});
    if (server->setupUnixDomainServer(path.c_str()) == OK) server->start();
    return server;
}

// forwarders one session holds throughout, sent to many others that end: nothing of those stays with them
bool sessionsGone(const std::string& dir) {
    constexpr size_t kBinders = 200, kSessions = 200;
    const std::string far = dir + "/far", near = dir + "/near";
    ahl::setForwardForeignBinders(true);
    std::vector<sp<IBinder>> own;
    for (size_t i = 0; i < kBinders; ++i) own.push_back(sp<BBinder>::make());
    const sp<RpcServer> first = shelfAt(far, std::move(own));
    size_t taken = 0;
    int64_t bytes = 0;
    {
        const Taken middle(far);
        const sp<RpcServer> second = shelfAt(near, middle.binders);
        const Taken holds(near);
        taken = holds.binders.size();
        const auto more = [&] {
            for (size_t i = 0; i < kSessions; ++i) taken = std::min(taken, Taken(near).binders.size());
            return static_cast<int64_t>(mallinfo().uordblks);
        };
        const int64_t before = more();   // the process has what it keeps for itself then
        bytes = more() - before;
        (void)second->shutdown();
    }
    (void)first->shutdown();
    unlink(far.c_str()), unlink(near.c_str());
    ahl::setForwardForeignBinders(false);
    const bool ok = taken == kBinders && bytes < static_cast<int64_t>(kBinders * kSessions * 8);   // less than a pointer for each
    printf("rpcbinder sessions gone: %zu binders over a forwarding process to %zu more sessions that ended: %zu taken, nothing kept (%s, %" PRId64 " KB)\n",
           kBinders, kSessions, taken, ok ? "yes" : "no", bytes / 1024);
    return ok;
}

// serve (above): what the peer lets go on, by number
struct Latches {
    void wait(int32_t key) {
        std::unique_lock l(lock);
        ++waiting;
        cv.notify_all();
        cv.wait_for(l, kHold, [&] { return open.count(key) != 0; });
        --waiting;
    }
    void let(int32_t key) {
        std::lock_guard l(lock);
        open.insert(key);
        cv.notify_all();
    }
    // returns when n handlers wait, or after kHold: how many do
    int32_t reached(int32_t n) {
        std::unique_lock l(lock);
        cv.wait_for(l, kHold, [&] { return waiting >= n; });
        return waiting;
    }
    std::mutex lock;
    std::condition_variable cv;
    std::set<int32_t> open;
    int32_t waiting = 0;
};
Latches gLatches;

enum : uint32_t { S_WAIT = IBinder::FIRST_CALL_TRANSACTION, S_LET, S_WAITING, S_OTHER, S_END, S_TAKE };
constexpr auto kEndAfter = 500ms;   // S_END: the server's process ends that long after the callback's call began

// S_WAIT key: returns when the peer lets key go on (S_LET key); S_WAITING n: returns when n handlers wait;
// S_OTHER: another binder like this one, which this one holds;
// S_TAKE binders: takes all there are in the call and lets go of them; the reply: how many had died before;
// S_END callback: calls the callback's C_BLOCK (with a reply) on another thread, then the process ends without a reply
class Stage : public BBinder {
  public:
    sp<Stage> other;

  private:
    status_t onTransact(uint32_t code, const Parcel& data, Parcel* reply, uint32_t flags) override {
        switch (code) {
            case S_WAIT:
                gLatches.wait(data.readInt32());
                return OK;
            case S_LET:
                gLatches.let(data.readInt32());
                return OK;
            case S_WAITING:
                return reply->writeInt32(gLatches.reached(data.readInt32()));
            case S_OTHER:
                return reply->writeStrongBinder(other);
            case S_TAKE: {
                int32_t dead = 0;
                while (data.dataAvail() > 0) {
                    const sp<IBinder> b = data.readStrongBinder();
                    if (b == nullptr) return BAD_VALUE;
                    dead += b->isBinderAlive() ? 0 : 1;
                }
                return reply == nullptr ? OK : reply->writeInt32(dead);
            }
            case S_END: {
                std::thread([callback = data.readStrongBinder()] { send(callback, C_BLOCK, 0, 0); }).detach();
                std::this_thread::sleep_for(kEndAfter);
                _exit(0);
            }
            default:
                return BBinder::onTransact(code, data, reply, flags);
        }
    }
};

int serve(const char* path) {
    const sp<Stage> stage = sp<Stage>::make();
    stage->other = sp<Stage>::make();
    const sp<RpcServer> server = RpcServer::make();
    server->setPerSessionRootObject([stage](wp<RpcSession> session, const void*, size_t) -> sp<IBinder> {
        ahl::setTrustForwardedCaller(session.promote(), true);   // its peer may send obituaries
        return stage;
    });
    server->setMaxThreads(ahl::kConnections);
    server->setSupportedFileDescriptorTransportModes({RpcSession::FileDescriptorTransportMode::UNIX});
    if (server->setupUnixDomainServer(path) != OK) return 1;
    server->start();
    printf("serving\n");
    char c;
    ssize_t n;
    do {
        n = read(STDIN_FILENO, &c, 1);
    } while (n > 0 || (n < 0 && errno == EINTR));
    (void)server->shutdown();
    unlink(path);
    printf("served\n");
    return 0;
}

// death (above): the recipient on the server's root object
class Recipient : public IBinder::DeathRecipient {
  public:
    explicit Recipient(std::mutex* callersLock) : mCallersLock(callersLock) {}
    void binderDied(const wp<IBinder>&) override {
        const pid_t tid = static_cast<pid_t>(syscall(SYS_gettid));
        if (tid != callerTid) std::lock_guard l(*mCallersLock);   // on the caller's thread it would wait for itself
        std::lock_guard l(lock);
        toldOn = tid;
        cv.notify_all();
    }
    std::atomic<pid_t> callerTid = 0;
    std::mutex lock;
    std::condition_variable cv;
    pid_t toldOn = 0;   // the thread the recipient was told on

  private:
    std::mutex* const mCallersLock;
};

bool death(const std::string& dir) {
    const std::string path = dir + "/death";
    int in[2], out[2];
    if (pipe2(in, O_CLOEXEC) != 0) return false;
    if (pipe2(out, O_CLOEXEC) != 0) { close(in[0]); close(in[1]); return false; }
    const pid_t server = fork();
    if (server == 0) {   // the server: this program's serve, its standard input and output the pipes
        dup2(in[0], STDIN_FILENO);
        dup2(out[1], STDOUT_FILENO);
        execl("/proc/self/exe", "ahl_rpcbinder", "serve", path.c_str(), static_cast<char*>(nullptr));
        _exit(127);
    }
    close(in[0]);
    close(out[1]);
    android::base::unique_fd toServer(in[1]), fromServer(out[0]);
    char line[16] = {};
    const bool serving = server > 0 && read(fromServer.get(), line, sizeof(line) - 1) > 0 && strncmp(line, "serving", 7) == 0;
    sp<RpcSession> session = RpcSession::make();
    session->setMaxIncomingThreads(1);   // its one thread for the server's calls is in the callback when the server ends
    session->setMaxOutgoingConnections(ahl::kConnections);
    session->setFileDescriptorTransportMode(RpcSession::FileDescriptorTransportMode::UNIX);
    ahl::setCallerIdentity(session, 0, getuid());
    sp<IBinder> root;
    std::mutex callersLock;
    const sp<Recipient> recipient = sp<Recipient>::make(&callersLock);
    const bool linked = serving && session->setupUnixDomainClient(path.c_str()) == OK &&
            (root = session->getRootObject()) != nullptr && root->linkToDeath(recipient) == OK;
    const sp<Callback> callback = sp<Callback>::make(nullptr);
    status_t status = OK;
    bool busy = false;
    if (linked) {
        std::unique_lock held(callersLock);
        recipient->callerTid = static_cast<pid_t>(syscall(SYS_gettid));
        Parcel data, reply;
        data.markForBinder(root);
        data.writeStrongBinder(callback);
        status = root->transact(S_END, data, &reply);
        busy = callback->gate.blocked() == 1;
        std::this_thread::sleep_for(200ms);   // still held: a recipient on another thread waits for it
    }
    bool told;
    pid_t toldOn;
    {
        std::unique_lock l(recipient->lock);
        told = recipient->cv.wait_for(l, 5s, [&] { return recipient->toldOn != 0; });
        toldOn = recipient->toldOn;
    }
    callback->gate.open();
    toServer.reset();
    int st = 0;
    for (int32_t i = 0; server > 0 && i < 500 && waitpid(server, &st, WNOHANG) == 0; ++i) std::this_thread::sleep_for(10ms);
    if (server > 0 && waitpid(server, &st, WNOHANG) == 0) { kill(server, SIGKILL); waitpid(server, &st, 0); }
    unlink(path.c_str());
    const bool elsewhere = told && toldOn != recipient->callerTid;
    printf("rpcbinder death: a call whose server's process ends while it handles it (%s; the client's thread for the server's "
           "calls busy meanwhile: %s): %s; the death recipient %s\n",
           linked ? "recipient linked" : "FAILED to link a recipient", busy ? "yes" : "no",
           status == OK ? "returned OK" : "returned an error", !told ? "NOT told" : elsewhere ? "told on another thread than the caller's, after the caller let go of its lock" : "told on the caller's thread, inside its call");
    return linked && busy && status != OK && elsewhere;
}

// ahl_rpcbinder bus ADDRESS: asks the broker whose this app bus is, as the audio HAL does (ahl.AudioDevices), at the service manager
// socket this process has: the smoke part devhal gives it the HAL's own and the shell's, and the broker has to refuse both
int askAppOfBus(const char* bus) {
    sp<IBinder> b = defaultServiceManager()->checkService(String16("ahl.audio_devices"));
    if (b == nullptr) { printf("bus: no service\n"); return 1; }
    Parcel d, r;
    d.markForBinder(b);
    d.writeInterfaceToken(String16("ahl.IAudioDevices"));
    d.writeString16(String16(bus));
    const status_t st = b->transact(IBinder::FIRST_CALL_TRANSACTION + 1, d, &r);
    printf("bus: %s, %zu bytes\n", statusToString(st).c_str(), st == OK ? r.dataAvail() : 0);
    return 0;
}

int main(int argc, char** argv) {
    __android_log_set_logger(__android_log_stderr_logger);   // libbinder's log to the test, no logd here
    if (argc == 3 && strcmp(argv[1], "bus") == 0) return askAppOfBus(argv[2]);
    setvbuf(stdout, nullptr, _IOLBF, 0);   // a case's line is out before the next case runs
    // Made before the process knows that it has no kernel binder (ProcessState, with the first interface token): Parcels of
    // the kernel's format. Every Parcel made afterwards has the RPC format.
    Parcel early, earlyObjects, later;
    Pipe pipe;
    if (!pipe.make(1) || !fill(&early, false, nullptr, nullptr, -1) ||
        !fill(&earlyObjects, true, sp<Callback>::make(nullptr), nullptr, pipe.in.get())) {
        return 1;
    }
    later.freeData();
    if (early.isForRpc() || earlyObjects.isForRpc() || ProcessState::self() == nullptr || !later.isForRpc()) {
        printf("rpcbinder: this process has the kernel's binder (/dev/binder): not the world's case\n");
        return 1;
    }
    if (argc == 3 && strcmp(argv[1], "serve") == 0) return serve(argv[2]);
    char dir[] = "/tmp/ahl-rpcbinder.XXXXXX";
    if (mkdtemp(dir) == nullptr) { perror("mkdtemp"); return 1; }
    const bool onewayOk = oneway(dir, false) && oneway(dir, true);
    const bool onDemandOk = onDemandGrows(dir) && onDemandChain(dir) && onDemandFails(dir) && onDemandEnds(dir);
    const bool nestedOk = nested(dir, "nested", ahl::kConnections);
    const bool single = nested(dir, "single", 1);   // tells the difference: one incoming thread does not take them
    const bool handWrittenOk = handWritten(dir, early, earlyObjects);
    const bool withoutSessionOk = withoutSession(dir);
    const bool largeOk = large(dir);
    const bool objectsOk = objectsKept();
    const bool rootOk = rootWithoutLock(dir);
    const bool deathOk = death(dir);
    const bool againOk = sentAgain(dir);
    const bool callersOk = callers(dir);
    const bool renewedOk = renewed(dir, false) && renewed(dir, true) && renewedAtOnce(dir);
    const bool refusedOk = refusedOneway(dir);
    const bool appendedOk = appendedDescriptor(dir);
    const bool frozenOk = frozenCallback(dir);
    const bool goneOk = sessionsGone(dir);
    rmdir(dir);
    return goneOk && onewayOk && onDemandOk && nestedOk && !single && handWrittenOk && withoutSessionOk && largeOk && objectsOk && rootOk && deathOk && againOk && callersOk && renewedOk && refusedOk && appendedOk && frozenOk ? 0 : 1;
}
